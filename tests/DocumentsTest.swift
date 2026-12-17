import Foundation

@main
struct DocumentsTest {
    static func main() throws {
        for s in ["", "http://example.test", "https://user:password@example.test", "file:///etc/hosts", "https://bad\\site"] {
            precondition((try? Documents.address(s)) == nil)
        }
        let http = try Documents.address("http://127.0.0.1:8080/a?key=secret", allowHTTP: true)
        precondition(Documents.redacted(http) == "http://127.0.0.1:8080/a")
        for raw in ["file:///tmp/x", "javascript:alert(1)", "data:text/html,test", "http://u:p@lab.test",
                    "https://lab.test:65536/", "http://", "ftp://lab.test", "custom:address"] {
            precondition((try? Documents.address(raw, allowHTTP: true)) == nil, raw)
        }
        for raw in ["javascript:123", "data:text/plain,x", "file:///x", "about:blank", "ws://foo", "wss://foo",
                    "ftp://u:p@lab.test", "https://lab.test", "http://lab.test", "localhost:8080", "lab.test:8090/a"] {
            precondition((try? Documents.external(raw)) == nil, raw)
        }
        for raw in ["ssh://lab.test", "ftp://files.test", "mailto:test@lab.test", "tel:12345", "my-app:launch"] {
            precondition((try? Documents.external(raw))?.absoluteString == raw, raw)
        }
        let url = try Documents.address("example.test/a?token=sample#section")
        precondition(Documents.redacted(url) == "https://example.test/a")
        let path = try Documents.output(Data("hello".utf8), extension: "txt")
        defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
        let files = try Documents.localFiles([path])
        precondition(files[0].text == "hello")
        let dump = path.deletingLastPathComponent().appendingPathComponent("sample.pcapng")
        let bytes = Data([0, 0xff, 0x0d, 0x0a])
        try bytes.write(to: dump)
        let binary = try Documents.localFiles([dump])
        precondition(binary.first?.role == "packets" && binary.first?.text == bytes.base64EncodedString())
        let report = try Inspection(files: files)
        precondition(report.json.contains("hello"))
        precondition((try? Documents.output(Data(), extension: "html")) == nil)
        precondition((try? Documents.localFiles(Array(repeating: path, count: 31))) == nil)
        print("Swift URL, document and export tests passed")
    }
}
