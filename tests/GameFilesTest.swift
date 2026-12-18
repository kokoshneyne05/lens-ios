import Foundation

@main
struct GameFilesTest {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let site = URL(string:"https://lab.test/play?token=hidden#hidden")!
        let asset = URL(string:"https://cdn.test/game.bin?sig=hidden")!
        var game = Game(name: "../Игра/1", page: site)
        let other = Game(name: "Игра 2", page: site)
        try GameFiles.write(game,root:root)
        try GameFiles.write(other,root:root)
        let dir = GameFiles.directory(game,root:root)
        precondition(dir != GameFiles.directory(other,root:root))
        precondition(GameFiles.canDownload(asset,allowHTTP:false))
        precondition(!GameFiles.canDownload(URL(string:"file:///etc/hosts")!,allowHTTP:true))
        let file = GameFiles.destination("game.bin",in:dir,reserved:[])
        for name in ["..", "/", "manifest.json", "MANIFEST.json", "../../a", String(repeating:"я",count:250)] {
            let path = GameFiles.destination(name,in:dir,reserved:[])
            precondition(path.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL)
            precondition(path.lastPathComponent.lowercased() != "manifest.json")
        }
        try Data([1,2,3]).write(to:file)
        let copy = GameFiles.destination("game.bin",in:dir,reserved:["game (2).bin"])
        precondition(copy.lastPathComponent == "game (3).bin")
        game.files.append(GameFile(filename:"game.bin",page:game.page,original:GameFiles.source(asset),
            final:GameFiles.source(asset),redirects:[],method:"GET",mime:"application/octet-stream",bytes:3))
        var large = game
        large.files.append(GameFile(filename:"large.bin",page:game.page,original:"",final:"",redirects:[],method:"GET",mime:"application/octet-stream",bytes:2_500_000_000))
        precondition(large.totalBytes == 2_500_000_003 && large.exportEstimate > 5_000_000_000)
        let resource = GameResource(id:"one", page:game.page,url:GameFiles.source(asset),source:"fetch",
            transport:"h2",delivery:"",worker:false,bytes:3,transferred:20,status:200,duration:12,timestamp:1000)
        let batch = GameBatch(resources:[resource,resource],limited:false)
        GameFiles.merge(batch,into:&game)
        GameFiles.merge(batch,into:&game)
        try GameFiles.write(game,root:root)
        let saved = GameFiles.read(root:root)
        precondition(saved.count == 2)
        precondition(saved.first(where: { $0.id == game.id })?.resources.count == 1)
        precondition(saved.first(where: { $0.id == other.id })?.files.isEmpty == true)
        let manifest = try String(contentsOf:dir.appendingPathComponent("manifest.json"), encoding:.utf8)
        precondition(!manifest.contains("hidden") && manifest.contains("https://cdn.test/game.bin"))
        print("Game folders, collisions, source redaction and persistent manifest OK")
    }
}
