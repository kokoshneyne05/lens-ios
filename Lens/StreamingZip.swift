// ZIP64 layout adapted from olduserii/lens @ 95e5766, lens-ios-upgraded/Lens/StreamingZip.swift.
import Foundation

/// Streaming chunked ZIP/ZIP64 writer that archives multi-gigabyte game folders
/// without buffering entire files in RAM (constant ~1 MB IO buffer).
enum StreamingZip {
    private static let chunkSize = 1_048_576 // 1 MB read buffer

    private struct CentralEntry {
        let nameData: Data
        let crc32: UInt32
        let size: UInt64
        let localHeaderOffset: UInt64
        let modTime: UInt16
        let modDate: UInt16
    }

    static func archiveDirectory(_ directory: URL, to destination: URL, checksums: [String:String] = [:], progress: (Int64) -> Void = { _ in }) throws {
        let fm = FileManager.default
        let base = directory.standardizedFileURL.resolvingSymlinksInPath()
        guard !fm.fileExists(atPath:destination.path),
              !destination.resolvingSymlinksInPath().path.hasPrefix(base.path + "/"),
              fm.createFile(atPath:destination.path,contents:nil) else {
            throw LensError("Не удалось создать временный ZIP.")
        }
        var finished = false
        defer { if !finished { try? fm.removeItem(at:destination) } }
        let out = try FileHandle(forWritingTo: destination)
        defer { if !finished { try? out.close() } }

        var enumerationError: Error?
        let keys: [URLResourceKey] = [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]
        guard let enumerator = fm.enumerator(at:base,includingPropertiesForKeys:keys,options:[],
            errorHandler:{ _,error in enumerationError = error; return false }) else {
            throw LensError("Не удалось прочитать папку для экспорта.")
        }
        let basePath = base.path + "/"
        var entries: [CentralEntry] = []
        var offset: UInt64 = 0
        var written: Int64 = 0

        for case let fileURL as URL in enumerator {
            try Task.checkCancellation()
            let values = try fileURL.resourceValues(forKeys:Set(keys))
            if values.isSymbolicLink == true { enumerator.skipDescendants(); continue }
            guard values.isRegularFile == true else { continue }
            let fullPath = fileURL.standardizedFileURL.path
            guard fullPath.hasPrefix(basePath), let length = values.fileSize, length >= 0 else {
                throw LensError("Не удалось проверить файл при экспорте.")
            }
            let relative = String(fullPath.dropFirst(basePath.count))
            guard !relative.isEmpty, !relative.contains("\\"), relative.utf8.count < 65535 else {
                throw LensError("Имя файла не подходит для ZIP.")
            }
            let nameData = Data(relative.utf8)
            // Time of export, with no reads of filesystem timestamps.
            let (dosTime, dosDate) = dosDateTime(from: Date())
            let localOffset = offset
            let fileSize = UInt64(length)
            let needsZip64 = fileSize >= UInt64(UInt32.max)
            var header = Data()
            header.appendLE(UInt32(0x04034B50)) // Local file header signature
            header.appendLE(UInt16(needsZip64 ? 45 : 20)) // Version needed
            header.appendLE(UInt16(0x0800)) // UTF-8 flag
            header.appendLE(UInt16(0)) // Compression: Store (0) for multi-GB speed & streaming
            header.appendLE(dosTime)
            header.appendLE(dosDate)
            header.appendLE(UInt32(0))
            header.appendLE(needsZip64 ? UInt32.max : UInt32(fileSize))
            header.appendLE(needsZip64 ? UInt32.max : UInt32(fileSize))
            header.appendLE(UInt16(nameData.count))

            var extra = Data()
            if needsZip64 {
                extra.appendLE(UInt16(0x0001)) // ZIP64 extended info tag
                extra.appendLE(UInt16(16))     // Size of two UInt64 fields
                extra.appendLE(fileSize)
                extra.appendLE(fileSize)
            }
            header.appendLE(UInt16(extra.count))
            header.append(nameData)
            header.append(extra)

            try out.write(contentsOf: header)
            offset += UInt64(header.count)

            // One pass. Backfill the CRC after writing uncompressed bytes.
            let input = try FileHandle(forReadingFrom: fileURL)
            defer { try? input.close() }
            let start = offset
            var checksum = UInt32.max
            while true {
                try Task.checkCancellation()
                #if canImport(ObjectiveC)
                let chunk = try autoreleasepool { try input.read(upToCount:chunkSize) }
                #else
                let chunk = try input.read(upToCount:chunkSize)
                #endif
                guard let chunk, !chunk.isEmpty else { break }
                chunk.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                    for byte in bytes {
                        let position = Int((checksum ^ UInt32(byte)) & 255)
                        checksum = crcTable[position] ^ (checksum >> 8)
                    }
                }
                try out.write(contentsOf:chunk)
                offset += UInt64(chunk.count)
                written += Int64(chunk.count)
                progress(written)
                guard offset - start <= fileSize else { throw LensError("Файл изменился при экспорте.") }
            }
            guard offset - start == fileSize else { throw LensError("Размер файла изменился.") }
            let crc = ~checksum
            if let expected = checksums[relative], expected != String(format:"%08x",crc) {
                throw LensError("Изменилось содержимое файла. Повторите импорт.")
            }
            var stored = Data()
            stored.appendLE(crc)
            try out.seek(toOffset:localOffset+14)
            try out.write(contentsOf:stored)
            try out.seek(toOffset:offset)
            entries.append(CentralEntry(
                nameData: nameData,
                crc32: crc,
                size: fileSize,
                localHeaderOffset: localOffset,
                modTime: dosTime,
                modDate: dosDate
            ))
        }

        if let enumerationError { throw enumerationError }
        let centralStart = offset
        for entry in entries {
            try Task.checkCancellation()
            let needsZip64Size = entry.size >= UInt64(UInt32.max)
            let needsZip64Offset = entry.localHeaderOffset >= UInt64(UInt32.max)
            let needsZip64 = needsZip64Size || needsZip64Offset

            var extra = Data()
            if needsZip64 {
                var payload = Data()
                if needsZip64Size {
                    payload.appendLE(entry.size)
                    payload.appendLE(entry.size)
                }
                if needsZip64Offset {
                    payload.appendLE(entry.localHeaderOffset)
                }
                extra.appendLE(UInt16(0x0001))
                extra.appendLE(UInt16(payload.count))
                extra.append(payload)
            }

            var cd = Data()
            cd.appendLE(UInt32(0x02014B50)) // Central directory header signature
            cd.appendLE(UInt16(needsZip64 ? 45 : 20)) // Version made by
            cd.appendLE(UInt16(needsZip64 ? 45 : 20)) // Version needed
            cd.appendLE(UInt16(0x0800)) // UTF-8
            cd.appendLE(UInt16(0)) // Store
            cd.appendLE(entry.modTime)
            cd.appendLE(entry.modDate)
            cd.appendLE(entry.crc32)
            cd.appendLE(needsZip64Size ? UInt32.max : UInt32(entry.size))
            cd.appendLE(needsZip64Size ? UInt32.max : UInt32(entry.size))
            cd.appendLE(UInt16(entry.nameData.count))
            cd.appendLE(UInt16(extra.count))
            cd.appendLE(UInt16(0)) // Comment length
            cd.appendLE(UInt16(0)) // Disk number start
            cd.appendLE(UInt16(0)) // Internal attrs
            cd.appendLE(UInt32(0)) // External attrs
            cd.appendLE(needsZip64Offset ? UInt32.max : UInt32(entry.localHeaderOffset))
            cd.append(entry.nameData)
            cd.append(extra)

            try out.write(contentsOf: cd)
            offset += UInt64(cd.count)
        }

        let centralSize = offset - centralStart
        let count = UInt64(entries.count)
        let useZip64EOCD = centralStart >= UInt64(UInt32.max) || centralSize >= UInt64(UInt32.max) || count >= UInt64(UInt16.max)

        if useZip64EOCD {
            let zip64EOCDOffset = offset
            var z64 = Data()
            z64.appendLE(UInt32(0x06064B50))
            z64.appendLE(UInt64(44))
            z64.appendLE(UInt16(45))
            z64.appendLE(UInt16(45))
            z64.appendLE(UInt32(0))
            z64.appendLE(UInt32(0))
            z64.appendLE(count)
            z64.appendLE(count)
            z64.appendLE(centralSize)
            z64.appendLE(centralStart)
            try out.write(contentsOf: z64)
            offset += UInt64(z64.count)

            var locator = Data()
            locator.appendLE(UInt32(0x07064B50))
            locator.appendLE(UInt32(0))
            locator.appendLE(zip64EOCDOffset)
            locator.appendLE(UInt32(1))
            try out.write(contentsOf: locator)
        }

        var eocd = Data()
        eocd.appendLE(UInt32(0x06054B50))
        eocd.appendLE(UInt16(0))
        eocd.appendLE(UInt16(0))
        eocd.appendLE(count >= UInt64(UInt16.max) ? UInt16.max : UInt16(count))
        eocd.appendLE(count >= UInt64(UInt16.max) ? UInt16.max : UInt16(count))
        eocd.appendLE(centralSize >= UInt64(UInt32.max) ? UInt32.max : UInt32(centralSize))
        eocd.appendLE(centralStart >= UInt64(UInt32.max) ? UInt32.max : UInt32(centralStart))
        eocd.appendLE(UInt16(0))
        try out.write(contentsOf: eocd)
        try out.synchronize()
        try out.close()
        finished = true
    }

    static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    private static func dosDateTime(from date: Date) -> (UInt16, UInt16) {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, comps.year ?? 2026)) - 1980
        let month = max(1, min(12, comps.month ?? 1))
        let day = max(1, min(31, comps.day ?? 1))
        let hour = max(0, min(23, comps.hour ?? 0))
        let minute = max(0, min(59, comps.minute ?? 0))
        let sec = max(0, min(59, comps.second ?? 0)) / 2
        let dosTime = UInt16((hour << 11) | (minute << 5) | sec)
        let dosDate = UInt16((year << 9) | (month << 5) | day)
        return (dosTime, dosDate)
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
