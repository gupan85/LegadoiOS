import Foundation

/// MCP Streamable HTTP 处理器（JSON-RPC 2.0 over HTTP，端点 `/mcp`）。
/// 支持：initialize / ping / tools/list / tools/call / resources/list / resources/read /
/// resources/templates/list / logging/setLevel，以及通知（返回 202 Accepted）。
public struct MCPHTTPHandler: Sendable {
    public static let path = "/mcp"
    public static let supportedProtocolVersions = ["2024-11-05", "2025-03-26", "2025-06-18"]
    public static let defaultProtocolVersion = "2025-03-26"

    let service: LegadoWebService

    public init(service: LegadoWebService) {
        self.service = service
    }

    public func handle(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard request.path == Self.path else {
            return APIEnvelope.failure("接口不存在：\(request.path)", status: 404)
        }
        switch request.method {
        case "POST":
            return await handlePOST(request)
        case "DELETE":
            return .empty(status: 204)
        case "GET":
            return APIEnvelope.failure("MCP 端点仅支持 POST（不提供 SSE 推送流）", status: 405)
                .withHeader("Allow", "POST, DELETE")
        default:
            return APIEnvelope.failure("请求方法不支持", status: 405).withHeader("Allow", "POST, DELETE")
        }
    }

    private func handlePOST(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let json = JSONValue.parse(request.body) else {
            return Self.errorResponse(id: .null, code: -32700, message: "JSON 解析失败", status: 400)
        }
        guard case .object(let message) = json else {
            return Self.errorResponse(id: .null, code: -32600, message: "请求必须为单个 JSON-RPC 对象", status: 400)
        }
        guard let method = message["method"]?.stringValue, !method.isEmpty else {
            return Self.errorResponse(id: message["id"] ?? .null, code: -32600, message: "缺少 method")
        }
        if let version = message["jsonrpc"]?.stringValue, version != "2.0" {
            return Self.errorResponse(id: message["id"] ?? .null, code: -32600, message: "jsonrpc 必须为 2.0")
        }

        // 无 id 视为通知（如 notifications/initialized、notifications/cancelled）：202 且无正文。
        guard let id = message["id"] else {
            return .empty(status: 202)
        }

        let params = message["params"]
        switch method {
        case "initialize":
            return handleInitialize(id: id, params: params)
        case "ping":
            return Self.resultResponse(id: id, result: [:])
        case "tools/list":
            let tools = MCPToolCatalog.tools.map(\.jsonValue)
            return Self.resultResponse(id: id, result: ["tools": .array(tools)])
        case "tools/call":
            return await handleToolCall(id: id, params: params)
        case "resources/list":
            let resources: [JSONValue] = WebHelpResources.all().map { doc in
                [
                    "uri": .string(doc.resourceURI),
                    "name": .string(doc.name),
                    "description": .string("Legado 应用内帮助文档：\(doc.name)"),
                    "mimeType": .string("text/markdown")
                ]
            }
            return Self.resultResponse(id: id, result: ["resources": .array(resources)])
        case "resources/templates/list":
            return Self.resultResponse(id: id, result: ["resourceTemplates": .array([])])
        case "resources/read":
            return handleResourceRead(id: id, params: params)
        case "logging/setLevel":
            return Self.resultResponse(id: id, result: [:])
        case "completion/complete":
            return Self.resultResponse(id: id, result: ["completion": ["values": .array([])]])
        default:
            return Self.errorResponse(id: id, code: -32601, message: "方法不存在：\(method)")
        }
    }

    // MARK: - Methods

    private func handleInitialize(id: JSONValue, params: JSONValue?) -> HTTPServerResponse {
        let requested = params?["protocolVersion"]?.stringValue
        let negotiated = requested.flatMap { Self.supportedProtocolVersions.contains($0) ? $0 : nil } ?? Self.defaultProtocolVersion
        let result: JSONValue = [
            "protocolVersion": .string(negotiated),
            "capabilities": [
                "tools": ["listChanged": false],
                "resources": ["subscribe": false, "listChanged": false],
                "logging": [:]
            ],
            "serverInfo": [
                "name": "legado",
                "version": .string(service.currentConfiguration.version)
            ],
            "instructions": "阅读（LegadoiOS）本地 MCP 服务：提供 13 个书源/日志/Cookie/JS 工具与 legado://help/*.md 帮助资源。请仅向可信客户端开放。"
        ]
        return Self.resultResponse(id: id, result: result, extraHeaders: [
            "Mcp-Session-Id": UUID().uuidString.lowercased(),
            "MCP-Protocol-Version": negotiated
        ])
    }

    private func handleToolCall(id: JSONValue, params: JSONValue?) async -> HTTPServerResponse {
        guard let params = params?.objectValue, let name = params["name"]?.stringValue, !name.isEmpty else {
            return Self.errorResponse(id: id, code: -32602, message: "缺少工具名称 name")
        }
        if let arguments = params["arguments"], arguments != .null, arguments.objectValue == nil {
            return Self.errorResponse(id: id, code: -32602, message: "arguments 必须为 JSON 对象")
        }
        guard MCPToolCatalog.tool(named: name) != nil else {
            return Self.errorResponse(id: id, code: -32602, message: "未知工具：\(name)")
        }
        let executor = MCPToolExecutor(service: service)
        let outcome = await executor.call(name: name, arguments: params["arguments"])
        return Self.resultResponse(id: id, result: outcome.jsonValue)
    }

    private func handleResourceRead(id: JSONValue, params: JSONValue?) -> HTTPServerResponse {
        guard let uri = params?["uri"]?.stringValue, !uri.isEmpty else {
            return Self.errorResponse(id: id, code: -32602, message: "缺少资源 uri")
        }
        guard let document = WebHelpResources.document(forResourceURI: uri) ?? WebHelpResources.document(named: uri) else {
            return Self.errorResponse(id: id, code: -32002, message: "资源不存在：\(uri)")
        }
        let result: JSONValue = [
            "contents": [
                [
                    "uri": .string(document.resourceURI),
                    "mimeType": .string("text/markdown"),
                    "text": .string(document.markdown)
                ]
            ]
        ]
        return Self.resultResponse(id: id, result: result)
    }

    // MARK: - Responses

    static func resultResponse(id: JSONValue, result: JSONValue, extraHeaders: [String: String] = [:]) -> HTTPServerResponse {
        let payload: JSONValue = [
            "jsonrpc": .string("2.0"),
            "id": id,
            "result": result
        ]
        var headers = extraHeaders
        headers["Content-Type"] = "application/json; charset=utf-8"
        return HTTPServerResponse(status: 200, headers: headers, body: Data(payload.encodedString().utf8))
    }

    static func errorResponse(id: JSONValue, code: Int, message: String, status: Int = 200) -> HTTPServerResponse {
        let payload: JSONValue = [
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": [
                "code": .int(Int64(code)),
                "message": .string(message)
            ]
        ]
        return HTTPServerResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(payload.encodedString().utf8))
    }
}
