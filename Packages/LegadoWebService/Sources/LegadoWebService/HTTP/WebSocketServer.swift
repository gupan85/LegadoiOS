import Foundation
import Network
import LegadoCore

/// 基于 `NWListener` + `NWProtocolWebSocket` 的 WebSocket 服务（端口 = Web 端口 + 1）。
/// 仅支持文本消息；消息协议见 `api.md`（ping / searchBook / debugSource）。
public final class WebSocketServer: @unchecked Sendable {
    public typealias MessageHandler = @Sendable (String) async -> String?

    private let port: UInt16
    private let handler: MessageHandler
    private let queue = DispatchQueue(label: "app.legado.websocket.\(UUID().uuidString)", qos: .userInitiated)
    private let lock = NSLock()
    private var listener: NWListener?
    private var activePort: UInt16 = 0
    private var running = false

    public init(port: UInt16, handler: @escaping MessageHandler) {
        self.port = port
        self.handler = handler
    }

    public var listeningPort: UInt16 { lock.withLock { activePort } }
    public var isRunning: Bool { lock.withLock { running } }

    public func start() async throws -> UInt16 {
        let existing: UInt16? = lock.withLock { running ? activePort : nil }
        if let existing { return existing }

        let parameters = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        parameters.allowLocalEndpointReuse = true
        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true
        wsOptions.maximumMessageSize = 1 << 20
        parameters.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)

        let endpointPort = NWEndpoint.Port(rawValue: port) ?? .any
        let listener = try NWListener(using: parameters, on: endpointPort)
        let waiter = StartWaiter()
        let handler = self.handler
        let queue = self.queue

        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready:
                waiter.resolve(.success(listener?.port?.rawValue ?? 0))
            case .failed(let error):
                waiter.resolve(.failure(error))
            case .cancelled:
                waiter.resolve(.failure(WebServer.ServerError.cancelled))
            default:
                break
            }
        }
        listener.newConnectionHandler = { connection in
            let connectionHandler = WSConnectionHandler(connection: connection, queue: queue, handler: handler)
            connectionHandler.start()
        }
        listener.start(queue: queue)
        lock.withLock { self.listener = listener }

        let watchdog = Task { [waiter] in
            try? await Task.sleep(for: .seconds(6))
            waiter.resolve(.failure(WebServer.ServerError.timeout))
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

/// 单条 WebSocket 连接：接收文本消息 → handler 返回文本 → 回写。
final class WSConnectionHandler: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let handler: WebSocketServer.MessageHandler
    private var selfRef: WSConnectionHandler?
    private var closed = false

    init(connection: NWConnection, queue: DispatchQueue, handler: @escaping WebSocketServer.MessageHandler) {
        self.connection = connection
        self.queue = queue
        self.handler = handler
    }

    func start() {
        selfRef = self
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.close()
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveNext()
    }

    private func receiveNext() {
        guard !closed else { return }
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self, !self.closed else { return }
            if error != nil {
                self.close()
                return
            }
            if let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata,
               metadata.opcode == .close {
                self.close()
                return
            }
            if let data, !data.isEmpty, let text = String(data: data, encoding: .utf8) {
                Task { [handler] in
                    let reply = await handler(text)
                    self.queue.async {
                        if let reply { self.send(text: reply) }
                    }
                }
            }
            self.receiveNext()
        }
    }

    private func send(text: String) {
        guard !closed else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        // 不能用带 `isFinal: true` 的 ContentContext：会让 Network 在首条消息后结束该连接（半关闭）。
        let context = NWConnection.ContentContext(identifier: "websocket", metadata: [metadata])
        connection.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }

    private func close() {
        guard !closed else { return }
        closed = true
        connection.cancel()
        selfRef = nil
    }
}
