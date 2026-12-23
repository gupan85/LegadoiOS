import Foundation
import Testing
@testable import LegadoWebService

@Suite("HTTP 解析、响应与上传安全")
struct HTTPTests {
    @Test("解析 GET 请求与查询参数")
    func parseGet() {
        let raw = Data("GET /getBookContent?url=https%3A%2F%2Fa.com%2Fb&index=2 HTTP/1.1\r\nHost: localhost:1122\r\nX-Token: abc\r\n\r\n".utf8)
        guard case .request(let request) = HTTPRequestParser.parse(raw) else {
            Issue.record("应解析为请求")
            return
        }
        #expect(request.method == "GET")
        #expect(request.path == "/getBookContent")
        #expect(request.query["url"] == "https://a.com/b")
        #expect(request.query["index"] == "2")
        #expect(request.header("host") == "localhost:1122")
        #expect(request.header("x-token") == "abc")
        #expect(request.body.isEmpty)
    }

    @Test("解析 POST 请求体并按 Content-Length 截取")
    func parsePost() {
        let body = #"{"a":1}"#
        let raw = Data("POST /saveBook HTTP/1.1\r\nHost: localhost\r\nContent-Length: \(body.utf8.count)\r\nContent-Type: application/json\r\n\r\n\(body)".utf8)
        guard case .request(let request) = HTTPRequestParser.parse(raw) else {
            Issue.record("应解析为请求")
            return
        }
        #expect(request.bodyText == body)
        #expect(request.contentType == "application/json")
    }

    @Test("请求体不完整时返回 needMore，Expect: 100-continue 时提示")
    func needMore() {
        let raw = Data("POST /saveBook HTTP/1.1\r\nHost: localhost\r\nContent-Length: 10\r\nExpect: 100-continue\r\n\r\nabc".utf8)
        guard case .needMore(let expectContinue) = HTTPRequestParser.parse(raw) else {
            Issue.record("应返回 needMore")
            return
        }
        #expect(expectContinue)
    }

    @Test("非法请求行与分块编码被拒绝")
    func invalidRequests() {
        let bad = Data("HELLO\r\nHost: localhost\r\n\r\n".utf8)
        guard case .invalid(let response) = HTTPRequestParser.parse(bad) else {
            Issue.record("应拒绝非法请求行")
            return
        }
        #expect(response.status == 400)

        let chunked = Data("POST /x HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)
        guard case .invalid(let chunkedResponse) = HTTPRequestParser.parse(chunked) else {
            Issue.record("应拒绝 chunked")
            return
        }
        #expect(chunkedResponse.status == 411)
    }

    @Test("超过请求体上限返回 413")
    func bodyTooLarge() {
        let raw = Data("POST /x HTTP/1.1\r\nHost: localhost\r\nContent-Length: 100\r\n\r\n".utf8)
        guard case .invalid(let response) = HTTPRequestParser.parse(raw, maxBodyBytes: 10) else {
            Issue.record("应返回 413")
            return
        }
        #expect(response.status == 413)
    }

    @Test("绝对 URL 与 + 号查询参数解析")
    func parseTarget() {
        let request = HTTPServerRequest(method: "get", target: "http://192.168.1.2:1122/getBookSource?url=https%3A%2F%2Fx.cn%2F%3Fa%3D1&q=a+b&empty=")
        #expect(request.path == "/getBookSource")
        #expect(request.query["url"] == "https://x.cn/?a=1")
        #expect(request.query["q"] == "a b")
        #expect(request.queryValue("empty") == nil)
        #expect(request.method == "GET")
    }

    @Test("multipart/form-data 解析多个分片")
    func multipartParse() {
        let boundary = "----LegadoBoundary123"
        let body = multipartBody(boundary: boundary, parts: [
            (name: "fileData", filename: "测试书.txt", contentType: "text/plain", data: Data("hello".utf8)),
            (name: "note", filename: nil, contentType: nil, data: Data("备注".utf8))
        ])
        let parts = MultipartFormData.parse(body: body, boundary: boundary)
        #expect(parts.count == 2)
        #expect(parts[0].name == "fileData")
        #expect(parts[0].filename == "测试书.txt")
        #expect(parts[0].contentType == "text/plain")
        #expect(String(decoding: parts[0].data, as: UTF8.self) == "hello")
        #expect(parts[1].name == "note")
        #expect(parts[1].filename == nil)
        #expect(String(decoding: parts[1].data, as: UTF8.self) == "备注")
    }

    @Test("boundary 提取支持引号")
    func boundaryExtraction() {
        #expect(MultipartFormData.boundary(from: "multipart/form-data; boundary=abc") == "abc")
        #expect(MultipartFormData.boundary(from: "multipart/form-data; charset=utf-8; boundary=\"x y\"") == "x y")
        #expect(MultipartFormData.boundary(from: "application/json") == nil)
    }

    @Test("上传文件名清洗：禁止路径穿越、控制字符与超长")
    func uploadFileName() {
        #expect(UploadFileName.sanitize("../../etc/passwd") == "passwd")
        #expect(UploadFileName.sanitize("C:\\Users\\a\\书.txt") == "书.txt")
        #expect(UploadFileName.sanitize("..") == nil)
        #expect(UploadFileName.sanitize(".") == nil)
        #expect(UploadFileName.sanitize("   ") == nil)
        #expect(UploadFileName.sanitize(".hidden.txt") == "hidden.txt")
        #expect(UploadFileName.sanitize("a\u{0}b\nc.txt") == "abc.txt")
        let long = String(repeating: "书", count: 200) + ".txt"
        let sanitized = UploadFileName.sanitize(long)!
        #expect(sanitized.count == 120)
        #expect(sanitized.hasSuffix(".txt"))
    }

    @Test("响应序列化包含状态行、Content-Length 与安全响应头")
    func responseSerialization() {
        let response = HTTPServerResponse.text("ok")
        let text = String(decoding: response.serialized(), as: UTF8.self)
        #expect(text.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(text.contains("Content-Length: 2"))
        #expect(text.contains("X-Content-Type-Options: nosniff"))
        #expect(text.contains("Connection: close"))
        #expect(text.hasSuffix("\r\n\r\nok"))
    }

    @Test("JSONValue 编解码与下标访问")
    func jsonValue() {
        let value = JSONValue.parse(#"{"a":1,"b":[true,null,"x"],"c":{"d":1.5}}"#)!
        #expect(value["a"]?.intValue == 1)
        #expect(value["b"]?.arrayValue?.count == 3)
        #expect(value["b"]?.arrayValue?[0].boolValue == true)
        #expect(value["b"]?.arrayValue?[1].isNull == true)
        #expect(value["c"]?["d"]?.doubleValue == 1.5)
        let encoded = value.encodedString()
        #expect(JSONValue.parse(encoded) == value)
    }
}
