import Foundation

/// MCP 工具定义（名称、描述、JSON Schema 与行为注解）。
public struct MCPToolDefinition: Sendable, Equatable {
    public let name: String
    public let description: String
    public let inputSchema: JSONValue
    public let annotations: JSONValue

    public var jsonValue: JSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": inputSchema,
            "annotations": annotations
        ])
    }
}

/// MCP 13 个工具的静态目录（对齐 Android `McpToolServer`）。
public enum MCPToolCatalog {
    public static let toolNames: [String] = [
        "save_source", "debug_source", "list_sources", "get_source", "delete_sources",
        "get_http_logs", "get_http_log", "set_http_log_recording",
        "get_cookies", "set_cookie", "clear_cookies", "eval_js", "check_source"
    ]

    static let readOnlyLocal: JSONValue = [
        "readOnlyHint": true,
        "openWorldHint": false
    ]
    static let writeLocal: JSONValue = [
        "readOnlyHint": false,
        "destructiveHint": true,
        "idempotentHint": true,
        "openWorldHint": false
    ]
    static let writeOpenWorld: JSONValue = [
        "readOnlyHint": false,
        "destructiveHint": true,
        "idempotentHint": false,
        "openWorldHint": true
    ]

    private static func stringProp(_ description: String) -> JSONValue {
        ["type": "string", "description": .string(description)]
    }

    private static func intProp(_ description: String) -> JSONValue {
        ["type": "integer", "description": .string(description)]
    }

    private static func boolProp(_ description: String) -> JSONValue {
        ["type": "boolean", "description": .string(description)]
    }

    private static func stringArrayProp(_ description: String) -> JSONValue {
        [
            "type": "array",
            "items": ["type": "string"],
            "description": .string(description)
        ]
    }

    private static func schema(properties: [String: JSONValue], required: [String]) -> JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object(properties),
            "required": .array(required.map { .string($0) })
        ])
    }

    public static let tools: [MCPToolDefinition] = [
        MCPToolDefinition(
            name: "save_source",
            description: "保存单个书源。纯 JavaScript 单文件源传脚本原文；声明式源传 BookSource JSON 对象。同 bookSourceUrl 重复保存时保留启用、排序和权重；传入分组为空时保留已有分组。",
            inputSchema: schema(properties: [
                "source": stringProp("JS 脚本原文或 BookSource JSON 对象"),
                "format": stringProp("js|json；缺省时自动识别")
            ], required: ["source"]),
            annotations: writeOpenWorld
        ),
        MCPToolDefinition(
            name: "debug_source",
            description: "运行应用内书源调试并返回逐步日志。key 可为关键词、绝对 URL、::URL、++URL 或 --URL。",
            inputSchema: schema(properties: [
                "url": stringProp("书源 bookSourceUrl"),
                "key": stringProp("调试关键词或入口 URL"),
                "timeoutSec": intProp("超时秒数，默认 120，范围 10..600")
            ], required: ["url", "key"]),
            annotations: writeOpenWorld
        ),
        MCPToolDefinition(
            name: "list_sources",
            description: "列出书源摘要，可按名称或 URL 子串过滤。",
            inputSchema: schema(properties: [
                "search": stringProp("名称或 URL 子串，大小写不敏感")
            ], required: []),
            annotations: readOnlyLocal
        ),
        MCPToolDefinition(
            name: "get_source",
            description: "按 bookSourceUrl 读取书源 JSON，超长内容最多返回 200000 字符。",
            inputSchema: schema(properties: [
                "url": stringProp("书源 bookSourceUrl")
            ], required: ["url"]),
            annotations: readOnlyLocal
        ),
        MCPToolDefinition(
            name: "delete_sources",
            description: "按 bookSourceUrl 删除一个或多个书源。",
            inputSchema: schema(properties: [
                "urls": stringArrayProp("bookSourceUrl 列表")
            ], required: ["urls"]),
            annotations: writeLocal
        ),
        MCPToolDefinition(
            name: "get_http_logs",
            description: "读取最新的已脱敏 HTTP 请求日志摘要；内存最多保留 50 条。",
            inputSchema: schema(properties: [
                "limit": intProp("条数，默认 50")
            ], required: []),
            annotations: readOnlyLocal
        ),
        MCPToolDefinition(
            name: "get_http_log",
            description: "按 id 读取单条已脱敏 HTTP 请求详情；请求和响应正文记录上限各为 8 KiB。",
            inputSchema: schema(properties: [
                "id": intProp("get_http_logs 返回的记录 id")
            ], required: ["id"]),
            annotations: readOnlyLocal
        ),
        MCPToolDefinition(
            name: "set_http_log_recording",
            description: "开启或关闭应用内 HTTP 日志记录；设置会持久化，切换不会清空已有记录。",
            inputSchema: schema(properties: [
                "enabled": boolProp("true 开启，false 关闭")
            ], required: ["enabled"]),
            annotations: writeLocal
        ),
        MCPToolDefinition(
            name: "get_cookies",
            description: "非破坏性读取指定 URL 所属二级域名的 Cookie，返回持久层与会话层合并结果。",
            inputSchema: schema(properties: [
                "url": stringProp("URL 或域名")
            ], required: ["url"]),
            annotations: readOnlyLocal
        ),
        MCPToolDefinition(
            name: "set_cookie",
            description: "合并写入指定 URL 所属二级域名的持久层 Cookie，不删除其他持久键；同名会话 Cookie 在当前会话中仍优先。",
            inputSchema: schema(properties: [
                "url": stringProp("URL 或域名"),
                "cookie": stringProp("分号分隔的 Cookie 键值对")
            ], required: ["url", "cookie"]),
            annotations: writeLocal
        ),
        MCPToolDefinition(
            name: "clear_cookies",
            description: "清除指定 URL 所属二级域名的持久、会话和 WebView Cookie。",
            inputSchema: schema(properties: [
                "url": stringProp("URL 或域名")
            ], required: ["url"]),
            annotations: writeLocal
        ),
        MCPToolDefinition(
            name: "eval_js",
            description: "在应用内书源 JavaScript 环境执行脚本，返回求值结果和 java.log 输出。可按 bookSourceUrl 绑定已保存书源的运行时身份，但不自动执行其 mainJs；不传时使用空白书源。与书源调试共用通道。",
            inputSchema: schema(properties: [
                "js": stringProp("要执行的 JavaScript 脚本"),
                "url": stringProp("可选的书源 bookSourceUrl"),
                "timeoutSec": intProp("超时秒数，默认 60，范围 5..600")
            ], required: ["js"]),
            annotations: writeOpenWorld
        ),
        MCPToolDefinition(
            name: "check_source",
            description: "按应用当前校验配置批量校验书源，独立保存本地检验状态、错误详情和响应时间，不修改书源分组或备注。单批最多 50 个；校验期间书源调试不可用。",
            inputSchema: schema(properties: [
                "urls": stringArrayProp("要校验的 bookSourceUrl 列表，单批最多 50 个")
            ], required: ["urls"]),
            annotations: writeOpenWorld
        )
    ]

    public static func tool(named name: String) -> MCPToolDefinition? {
        tools.first { $0.name == name }
    }
}
