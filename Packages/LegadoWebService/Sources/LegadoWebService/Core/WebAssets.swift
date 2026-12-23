import Foundation
import LegadoCore
import LegadoNetwork

struct WebHelpSummary: Codable, Sendable, Equatable {
    let name: String
    let title: String
    let summary: String
    let uri: String
}

struct WebHelpDocument: Codable, Sendable, Equatable {
    let name: String
    let title: String
    let uri: String
    let markdown: String
}

/// 内置 Web 书架静态资源与接口文档（来自包资源 `Resources/web`、`Resources/api.md`）。
enum WebAssets {
    static func serve(_ name: String, contentType: String = "text/html; charset=utf-8") -> HTTPServerResponse {
        guard let data = resourceData(named: name) else {
            return APIEnvelope.failure("内置 Web 资源缺失：\(name)", status: 500)
        }
        return HTTPServerResponse(status: 200, headers: [
            "Content-Type": contentType,
            "Content-Security-Policy": "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src * data: blob:; connect-src 'self' ws: wss:; object-src 'none'; base-uri 'self'; frame-ancestors 'none'"
        ], body: data)
    }

    static func apiMarkdown() -> HTTPServerResponse {
        guard let data = resourceData(named: "api.md", subdirectory: nil, resourceRoot: true) else {
            return APIEnvelope.failure("接口文档缺失", status: 500)
        }
        return HTTPServerResponse(status: 200, headers: ["Content-Type": "text/markdown; charset=utf-8"], body: data)
    }

    static func resourceData(named name: String, subdirectory: String? = "web", resourceRoot: Bool = false) -> Data? {
        if resourceRoot {
            if let url = Bundle.module.url(forResource: "api", withExtension: "md") {
                return try? Data(contentsOf: url)
            }
            return nil
        }
        if let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: subdirectory) {
            return try? Data(contentsOf: url)
        }
        let base = Bundle.module.bundleURL.appendingPathComponent(subdirectory ?? "", isDirectory: true)
        return try? Data(contentsOf: base.appendingPathComponent(name))
    }
}

extension LegadoWebService {
    func webHelpDocs() -> HTTPServerResponse {
        let summaries = WebHelpResources.all().map {
            WebHelpSummary(name: $0.name, title: $0.title, summary: $0.summary, uri: $0.resourceURI)
        }
        return APIEnvelope.ok(summaries)
    }

    func webHelpDoc(_ request: HTTPServerRequest) -> HTTPServerResponse {
        guard let name = request.queryValue("name") else {
            return APIEnvelope.failure("参数name不能为空")
        }
        guard let document = WebHelpResources.document(named: name) else {
            return APIEnvelope.failure("未找到帮助文档：\(name)")
        }
        return APIEnvelope.ok(WebHelpDocument(name: document.name, title: document.title, uri: document.resourceURI, markdown: document.markdown))
    }
}
