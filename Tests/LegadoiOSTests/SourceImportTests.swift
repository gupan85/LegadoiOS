import Testing
import Foundation
import UIKit
import CoreImage
@testable import LegadoiOS
import LegadoCore
import LegadoNetwork
import LegadoStorage

@Suite("书源网络/二维码导入")
struct SourceImportTests {

    @Test("链接解析：HTTP/HTTPS、无协议补全、legado/yuedu 深链、JSON/JS 与非法协议")
    func parseLinks() throws {
        let https = URL(string: "https://example.test/sources.json")!
        #expect(try SourceImportLinkParser.parse("  https://example.test/sources.json\n") == .remote(https))
        #expect(try SourceImportLinkParser.parse("example.test/sources.json") == .remote(https))
        #expect(try SourceImportLinkParser.parse("legado://import/bookSource?src=https%3A%2F%2Fexample.test%2Fsources.json") == .remote(https))
        #expect(try SourceImportLinkParser.parse("yuedu://import/bookSource?src=https%3A%2F%2Fexample.test%2Fsources.json") == .remote(https))

        let json = #"[{"bookSourceUrl":"https://a.test"}]"#
        #expect(try SourceImportLinkParser.parse(json) == .inline(json))
        let js = "const config = { bookSourceUrl: 'https://a.test' }; function search() {}"
        #expect(try SourceImportLinkParser.parse(js) == .inline(js))

        #expect(throws: SourceImportLinkError.self) { try SourceImportLinkParser.parse("") }
        #expect(throws: SourceImportLinkError.self) { try SourceImportLinkParser.parse("file:///tmp/a.json") }
        #expect(throws: SourceImportLinkError.self) { try SourceImportLinkParser.parse("javascript:alert(1)") }
        #expect(throws: SourceImportLinkError.self) { try SourceImportLinkParser.parse("legado://import/rssSource?src=https://a.test") }
        #expect(throws: SourceImportLinkError.self) { try SourceImportLinkParser.parse("legado://import/bookSource?src=ftp://a.test") }
    }

    @Test("最近导入地址：去重置顶、上限与清空")
    func recentHistory() {
        let suiteName = "SourceImportTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let history = SourceImportHistory(defaults: defaults)

        for index in 0..<12 {
            history.record(URL(string: "https://example.test/\(index).json")!)
        }
        #expect(history.urls().count == SourceImportHistory.maxCount)
        #expect(history.urls().first == "https://example.test/11.json")

        history.record(URL(string: "https://example.test/5.json")!)
        #expect(history.urls().first == "https://example.test/5.json")
        #expect(history.urls().filter { $0 == "https://example.test/5.json" }.count == 1)

        history.clear()
        #expect(history.urls().isEmpty)
    }

    @Test("网络导入：成功解析入库、重复跳过、HTTP 错误、超限与非法 JSON")
    @MainActor
    func remoteImport() async throws {
        let store = try LegadoStore.inMemory()
        let client = MockHTTPClient()
        let json = #"[{"bookSourceUrl":"https://remote1.test","bookSourceName":"远程源1"},{"bookSourceUrl":"https://remote2.test","bookSourceName":"远程源2"}]"#
        await client.add { request in
            let url = request.url!
            if url.path.contains("404") {
                return HTTPResponse(url: url, statusCode: 404, data: Data())
            }
            if url.path.contains("huge") {
                return HTTPResponse(url: url, statusCode: 200, data: Data(count: SourceImportExport.maxRemoteBytes + 1))
            }
            if url.path.contains("bad") {
                return HTTPResponse(url: url, statusCode: 200, data: Data("not json".utf8))
            }
            return HTTPResponse(url: url, statusCode: 200, headers: ["Content-Type": "application/json"], data: Data(json.utf8))
        }
        let app = AppEnvironment(store: store, http: client)
        await app.refreshSources()

        let url = URL(string: "https://example.test/sources.json")!
        let first = try await app.importSources(fromRemote: url)
        #expect(first.added == 2)
        #expect(app.bookSources.map(\.bookSourceUrl).sorted() == ["https://remote1.test", "https://remote2.test"])
        let request = await client.recordedRequests().first
        #expect(request?.value(forHTTPHeaderField: "Accept")?.contains("application/json") == true)

        let again = try await app.importSources(fromRemote: url)
        #expect(again.skipped == 2)
        #expect(again.added == 0)

        await #expect(throws: LegadoError.self) {
            _ = try await app.importSources(fromRemote: URL(string: "https://example.test/404.json")!)
        }
        await #expect(throws: LegadoError.self) {
            _ = try await app.importSources(fromRemote: URL(string: "https://example.test/huge.json")!)
        }
        await #expect(throws: Error.self) {
            _ = try await app.importSources(fromRemote: URL(string: "https://example.test/bad.json")!)
        }
    }

    @Test("二维码图片识别：ImageIO 降采样 + Vision 可解码")
    func decodeQRCodeImage() throws {
        let payload = "https://example.test/sources.json"
        let filter = CIFilter(name: "CIQRCodeGenerator")!
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        let ciImage = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let cgImage = CIContext().createCGImage(ciImage, from: ciImage.extent)!
        let data = UIImage(cgImage: cgImage).pngData()!
        #expect(SourceQRCodeDecoder.decode(from: data) == payload)
    }
}
