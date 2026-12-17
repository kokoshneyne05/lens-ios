import Foundation

@main
struct DocumentsTest {
    static func main() throws {
        for s in ["", "http://example.test", "https://user:password@example.test", "file:///etc/hosts", "https://bad\\site"] {
            precondition((try? Documents.address(s)) == nil)
        }
        let url = try Documents.address("example.test/a?token=sample#section")
        precondition(Documents.redacted(url) == "https://example.test/a")
        let path = try Documents.output(Data("hello".utf8), extension: "txt")
        defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
        let files = try Documents.localFiles([path])
        precondition(files[0].text == "hello")
        let report = try Inspection(files: files)
        precondition(report.json.contains("hello"))
        precondition((try? Documents.output(Data(), extension: "html")) == nil)
        precondition((try? Documents.localFiles(Array(repeating: path, count: 31))) == nil)
        print("Swift URL, document and export tests passed")
    }
}
