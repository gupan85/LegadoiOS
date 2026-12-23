import Foundation
import Network
import LegadoCore

/// 基于 Network.framework `NWListener` 的轻量 HTTP/1.1 服务。
/// 每个连接只处理一个请求，响应后关闭（`Connection: close`）；不支持 keep-alive / chunked。
public final class WebServer: @unchecked Sendable {
    public enum ServerError: Error, LocalizedError, Sendable, Equatable {
        case timeout
        case cancelled
        case listener(String)

        public var errorDescription: String? {
            switch self {
            case .timeout: "启动超时"
            case .cancelled: "已取消"
            case .listener(let message): "监听失败：\(message)"
            }
        }
    }

    public typealias RequestHandler = @Sendable (HTTPServerRequest) async -> HTTPServerResponse

    private let port: UInt16
    private let maxBodyBytes: Int
    private let handler: RequestHandler
    private let queue = DispatchQueue(label: "app.legado.webserver.\(UUID().uuidString)", qos: .userInitiated)
    private let lock = NSLock()
    private var listener: NWListener?
    private var activePort: UInt16 = 0
    private var running = false

    public init(port: UInt16, maxBodyBytes: Int = 128 * 1024 * 1024, handler: @escaping RequestHandler) {
        self.port = port
        self.maxBodyBytes = maxBodyBytes
        self.handler = handler
    }

    public var listeningPort: UInt16 { lock.withLock { activePort } }
    public var isRunning: Bool { lock.withLock { running } }

    /// 启动监听并返回实际端口（`port == 0` 时由系统分配临时端口）。
    public func start() async throws -> UInt16 {
        let existing: UInt16? = lock.withLock { running ? activePort : nil }
        if let existing { return existing }

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let endpointPort = NWEndpoint.Port(rawValue: port) ?? .any
        let listener = try NWListener(using: parameters, on: endpointPort)
        let waiter = StartWaiter()
        let maxBodyBytes = self.maxBodyBytes
        let handler = self.handler
        let queue = self.queue

        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready:
                let actual = listener?.port?.rawValue ?? 0
                waiter.resolve(.success(actual))
            case .failed(let error):
                waiter.resolve(.failure(error))
            case .cancelled:
                waiter.resolve(.failure(ServerError.cancelled))
            default:
                break
            }
        }
        listener.newConnectionHandler = { connection in
            let connectionHandler = HTTPConnectionHandler(
                connection: connection, queue: queue, maxBodyBytes: maxBodyBytes, handler: handler
            )
            connectionHandler.start()
        }
        listener.start(queue: queue)
        lock.withLock { self.listener = listener }

        let watchdog = Task { [waiter] in
            try? await Task.sleep(for: .seconds(6))
            waiter.resolve(.failure(ServerError.timeout))
        }
        defer { watchdog.cancel() }

        do {
            let actual = try await waiter.wait()
            lock.withLock {
                running = true
                activePort = actual
            }
            return actual
        } catch {
            listener.cancel()
            lock.withLock {
                self.listener = nil
                running = false
                activePort = 0
            }
            throw error
        }
    }

    public func stop() {
        let current: NWListener? = lock.withLock {
            let current = listener
            listener = nil
            running = false
            activePort = 0
            return current
        }
        current?.cancel()
    }

    deinit {
        listener?.cancel()
    }
}

/// 一次性启动等待器：允许在 continuation 建立前先得到结果，并保证只 resume 一次。
final class StartWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<UInt16, Error>?
    private var result: Result<UInt16, Error>?
    private var finished = false

    func wait() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            let ready: Result<UInt16, Error>? = lock.withLock {
                if let result { return result }
                continuation = cont
                return nil
            }
            if let ready {
                cont.resume(with: ready)
            }
        }
    }

    func resolve(_ result: Result<UInt16, Error>) {
        let cont: CheckedContinuation<UInt16, Error>? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            let pending = continuation
            continuation = nil
            if pending == nil { self.result = result }
            return pending
        }
        cont?.resume(with: result)
    }
}

/// 单连接 HTTP 处理器：读请求 → 交给 handler → 写响应 → 关闭连接。
final class HTTPConnectionHandler: @unchecked Sendable {
    private enum Phase { case receiving, handling, done }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let maxBodyBytes: Int
    private let handler: WebServer.RequestHandler
    private var buffer = Data()
    private var phase: Phase = .receiving
    private var didSendContinue = false
    /// 自持有：`NWListener.newConnectionHandler` 返回后没有其他强引用，需存活到响应写完。
    private var selfRef: HTTPConnectionHandler?

    init(connection: NWConnection, queue: DispatchQueue, maxBodyBytes: Int, handler: @escaping WebServer.RequestHandler) {
        self.connection = connection
        self.queue = queue
        self.maxBodyBytes = maxBodyBytes
        self.handler = handler
    }

    func start() {
        selfRef = self
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.connection.cancel()
            default:
                break
            }
        }
        connection.start(queue: queue)
        // 空闲连接看门狗：30 秒内未收到完整请求则断开。
        queue.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, self.phase == .receiving else { return }
            self.phase = .done
            self.connection.cancel()
            self.selfRef = nil
        }
        receive()
    }

    private func receive() {
        guard phase == .receiving else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.buffer.append(data) }
            self.handleReceive(isComplete: isComplete, error: error)
        }
    }

    private func handleReceive(isComplete: Bool, error: NWError?) {
        guard phase == .receiving else { return }
        if error != nil {
            phase = .done
            connection.cancel()
            selfRef = nil
            return
        }
        switch HTTPRequestParser.parse(buffer, maxBodyBytes: maxBodyBytes) {
        case .needMore(let expectContinue):
            if expectContinue && !didSendContinue {
                didSendContinue = true
                connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
            }
            if isComplete {
                phase = .done
                connection.cancel()
                selfRef = nil
            } else {
                receive()
            }
        case .invalid(let response):
            respond(response)
        case .request(let request):
            phase = .handling
            buffer.removeAll(keepingCapacity: false)
            Task { [handler] in
                let response = await handler(request)
                self.queue.async { self.respond(response) }
            }
        }
    }

    private func respond(_ response: HTTPServerResponse) {
        guard phase != .done else { return }
        phase = .done
        let data = response.serialized()
        connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            self?.connection.cancel()
            self?.selfRef = nil
        })
    }
}
