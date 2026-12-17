import Foundation

// Only packages deliberately selected in the extensions panel pass through this loader.
// A file imported for analysis never takes this path.
struct Addon: Identifiable {
    let id = UUID()
    let site: URL
    let label: String
    let files: [String:Data]
    let manifest: Data
    let paths: [String]
    var runsCode: Bool { files.keys.contains { $0.hasSuffix(".js") } }

    private static let limit = 1_000_000

    static func prepare(_ file: URL, site: URL) throws -> Addon {
        guard site.scheme == "https", let host = site.host,
              host.range(of: #"^[a-zA-Z0-9.-]+$"#, options: .regularExpression) != nil else {
            throw LensError("Откройте страницу HTTPS с доменным именем.")
        }
        #if os(iOS)
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        #endif
        var remaining = limit
        func read(_ url: URL) throws -> Data {
            let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard properties.isRegularFile == true, properties.isSymbolicLink != true else {
                throw LensError("Нужен обычный файл без символьных ссылок.")
            }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: remaining + 1) ?? Data()
            remaining -= data.count
            guard remaining >= 0, !data.isEmpty, String(data: data, encoding: .utf8) != nil else {
                throw LensError("Поддерживаются текстовые расширения UTF-8 до 1 МБ.")
            }
            return data
        }

        // Restrict imported patterns to one approved HTTPS host. Preserve path constraints.
        func narrow(_ raw: [String]) throws -> [String] {
            guard raw.count <= 100 else { throw LensError("Слишком много правил адресов.") }
            let prefix = "https://" + host
            var selected = Set<String>()
            for value in raw {
                if value == "<all_urls>" { selected.insert(prefix + "/*"); continue }
                let parts = value.components(separatedBy: "://")
                guard parts.count == 2, ["https", "*"].contains(parts[0]),
                      let slash = parts[1].firstIndex(of: "/"), value.utf8.count <= 500 else { continue }
                let name = String(parts[1][..<slash]).lowercased()
                let suffix = String(parts[1][slash...])
                if name == "*" || name == host ||
                   (name.hasPrefix("*.") && (host == String(name.dropFirst(2)) || host.hasSuffix(String(name.dropFirst())))) {
                    selected.insert(prefix + suffix)
                }
            }
            guard !selected.isEmpty else { throw LensError("Правила расширения не относятся к этому сайту.") }
            return selected.sorted()
        }

        var label = file.lastPathComponent
        var files: [String:Data] = [:]
        var block: [String:Any] = [:]
        let paths: [String]
        if file.lastPathComponent.lowercased().hasSuffix(".user.js") {
            let data = try read(file)
            let userscript = String(decoding: data, as: UTF8.self)
            var found = false, closed = false, none = false
            var matches: [String] = []
            var phase = "document_idle"
            for row in userscript.prefix(32768).components(separatedBy: .newlines) {
                let line = row.trimmingCharacters(in: .whitespaces)
                if line == "// ==UserScript==" { found = true; continue }
                if line == "// ==/UserScript==" { closed = found; break }
                if !found || !line.hasPrefix("//") { continue }
                let fields = line.dropFirst(2).split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
                guard let key = fields.first, key.hasPrefix("@") else { continue }
                let value = fields.count == 2 ? String(fields[1]).trimmingCharacters(in: .whitespaces) : ""
                switch key {
                case "@match": matches.append(value)
                case "@grant" where value == "none": none = true
                case "@run-at" where value == "document-end": phase = "document_end"
                case "@run-at" where value == "document-idle": phase = "document_idle"
                case "@name", "@namespace", "@author", "@description", "@version", "@license", "@noframes",
                     "@homepage", "@homepageURL", "@icon", "@supportURL", "@updateURL", "@downloadURL": break
                default: throw LensError("Директива \(key.prefix(50)) не поддерживается. Файл можно изучить в инспекторе.")
                }
            }
            guard closed && none else { throw LensError("Нужны заголовок UserScript, @match и явное @grant none.") }
            paths = try narrow(matches)
            block = ["js":["content.js"], "run_at":phase]
            files["content.js"] = data
        } else {
            // Copy only referenced plain JS and CSS. Never load the original folder as an extension.
            let data = try read(file.appendingPathComponent("manifest.json"))
            guard let m = try JSONSerialization.jsonObject(with: data) as? [String:Any],
                  m["manifest_version"] as? Int == 3,
                  let groups = m["content_scripts"] as? [[String:Any]], groups.count == 1,
                  let group = groups.first, let matches = group["matches"] as? [String],
                  Set(m.keys).isSubset(of: ["manifest_version","name","version","description","icons","content_scripts","host_permissions","permissions"]),
                  (m["permissions"] == nil || (m["permissions"] as? [String])?.isEmpty == true),
                  Set(group.keys).isSubset(of: ["matches","js","css","all_frames","world","run_at"]),
                  (group["world"] == nil || group["world"] as? String == "ISOLATED"),
                  (group["all_frames"] == nil || group["all_frames"] as? Bool == false) else {
                throw LensError("Нужен Manifest V3 с одной группой content_scripts без привилегий и фоновых процессов.")
            }
            paths = try narrow(matches)
            label = String((m["name"] as? String ?? label).prefix(80))
            let phase = group["run_at"] as? String ?? "document_idle"
            guard ["document_end", "document_idle"].contains(phase) else {
                throw LensError("Доступен только запуск после разбора документа.")
            }
            block["run_at"] = phase
            for ext in ["css","js"] where group[ext] != nil {
                guard let names = group[ext] as? [String], names.count <= 10 else {
                    throw LensError("Поддерживается до 10 файлов каждого типа.")
                }
                for name in names {
                    guard name.range(of: #"^[a-zA-Z0-9_-][a-zA-Z0-9_.-]{0,100}$"#, options: .regularExpression) != nil,
                          name.hasSuffix("." + ext), !name.contains("..") else {
                        throw LensError("Файлы JS и CSS должны лежать рядом с manifest.json.")
                    }
                    files[name] = try read(file.appendingPathComponent(name))
                }
                if !names.isEmpty { block[ext] = names }
            }
            guard !files.isEmpty else { throw LensError("В пакете не найдено CSS или JS.") }
        }
        block["matches"] = paths
        block["all_frames"] = false
        let config: [String:Any] = ["manifest_version":3, "name":"Lens Local", "version":"1.0",
                                    "host_permissions":["https://" + host + "/*"], "content_scripts":[block]]
        return Addon(site: site, label: String(label.prefix(80)), files: files,
                     manifest: try JSONSerialization.data(withJSONObject: config), paths: paths)
    }
}

final class AddonDirectory {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    init(_ package: Addon) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        do {
            try package.manifest.write(to: url.appendingPathComponent("manifest.json"), options: .atomic)
            for (name,data) in package.files { try data.write(to: url.appendingPathComponent(name), options: .atomic) }
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}
