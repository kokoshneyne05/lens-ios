import Foundation

// Offline reader for independent STORE archives produced by Blur and Lens.
// Validate the directory, local offsets, names and CRC before committing a batch.
enum StoredArchive {
    private static let broken = LensError("Неполный или повреждённый ZIP. Выберите отдельные целые архивы.")
    private static let unsupported = LensError("Нужны ZIP без сжатия и пароля. Другой ZIP распакуйте в «Файлах» и выберите полученную папку.")

    private struct Entry {
        let path: String
        let offset: UInt64
        let length: UInt64
        let crc: UInt32
        let flags: UInt16
        let name: Data
    }

    static func unpack(_ input: FileHandle, into writer: AssetWriter) throws {
        let size = try input.seekToEnd()
        func read(_ pos: UInt64, _ count: Int) throws -> Data {
            guard pos <= size, count >= 0, UInt64(count) <= size - pos else { throw broken }
            if count == 0 { return Data() }
            try input.seek(toOffset:pos)
            guard let data = try input.read(upToCount:count), data.count == count else { throw broken }
            return data
        }
        guard size >= 22 else { throw broken }
        let start = size - min(size,65_557)
        let tail = try read(start,Int(size-start))
        guard let i = stride(from:tail.count-22,through:0,by:-1).first(where:{
            tail.u32($0) == 0x06054b50 && $0 + 22 + Int(tail.u16($0+20)) == tail.count
        }) else { throw broken }
        guard tail.u32(i+4) == 0, tail.u16(i+8) == tail.u16(i+10) else { throw unsupported }
        var count = UInt64(tail.u16(i+10))
        var bytes = UInt64(tail.u32(i+12))
        var position = UInt64(tail.u32(i+16))
        var end = start + UInt64(i)
        if count == UInt16.max || bytes == UInt32.max || position == UInt32.max {
            guard end >= 20 else { throw broken }
            let locator = try read(end-20,20)
            guard locator.u32(0) == 0x07064b50, locator.u32(4) == 0, locator.u32(16) == 1,
                  end >= 76, locator.u64(8) == end - 76 else { throw broken }
            end = locator.u64(8)
            let z = try read(end,56)
            guard z.u32(0) == 0x06064b50, z.u64(4) == 44, z.u64(16) == 0, z.u64(24) == z.u64(32)
            else { throw broken }
            count = z.u64(32)
            bytes = z.u64(40)
            position = z.u64(48)
        }
        guard position <= end, bytes == end-position, count <= bytes/46, count <= 500_000 else { throw broken }
        let directory = position
        var entries: [Entry] = []
        for _ in 0..<count {
            try Task.checkCancellation()
            let header = try read(position,46)
            guard header.u32(0) == 0x02014b50 else { throw broken }
            let flags = header.u16(8)
            let kind = (header.u32(38) >> 16) & 0xf000
            guard header.u16(10) == 0, flags & ~UInt16(0x800) == 0, header.u16(34) == 0,
                  kind == 0 || kind == 0x8000 || kind == 0x4000 else { throw unsupported }
            let n = Int(header.u16(28)), extra = Int(header.u16(30))
            guard (1...701).contains(n) else { throw broken }
            let name = try read(position+46,n)
            guard let path = String(data:name,encoding:.utf8) else { throw broken }
            var packed = UInt64(header.u32(20)), length = UInt64(header.u32(24)), offset = UInt64(header.u32(42))
            if packed == UInt32.max || length == UInt32.max || offset == UInt32.max {
                let info = try read(position+46+UInt64(n),extra)
                guard extra >= 4, info.u16(0) == 1, Int(info.u16(2))+4 <= extra else { throw broken }
                var k = 4
                func extend(_ number: inout UInt64) throws {
                    if number != UInt32.max { return }
                    guard k+8 <= Int(info.u16(2))+4 else { throw broken }
                    number = info.u64(k)
                    k += 8
                }
                try extend(&length)
                try extend(&packed)
                try extend(&offset)
            }
            guard packed == length, offset < directory else { throw broken }
            try AssetCatalog.validate(path.hasSuffix("/") ? String(path.dropLast()) : path)
            entries.append(Entry(path:path,offset:offset,length:length,crc:header.u32(16),flags:flags,name:name))
            position += UInt64(46+n+extra+Int(header.u16(32)))
            guard position <= end else { throw broken }
        }
        guard position == end else { throw broken }
        var isBundle = entries.filter({$0.path == "index.json"}).count == 1 &&
            entries.allSatisfy({ $0.path == "index.json" || $0.path.hasPrefix("files/") }) &&
            entries.contains(where:{$0.path.hasPrefix("files/")})
        // An ordinary ZIP may coincidentally have files/ and index.json.
        // Flatten only a Lens export with its own format marker and valid index CRC.
        if isBundle, let index = entries.first(where:{$0.path == "index.json"}) {
            let local = try read(index.offset,30)
            let at = index.offset + 30 + UInt64(local.u16(26)) + UInt64(local.u16(28))
            isBundle = false
            if index.length <= 64 * 1024 * 1024 {
                struct Marker: Decodable { let format: String }
                let data = try read(at,Int(index.length))
                if let marker = try? JSONDecoder().decode(Marker.self,from:data), marker.format == "lens.assets/1" {
                    var c = UInt32.max
                    for b in data { c = StreamingZip.crcTable[Int((c ^ UInt32(b)) & 255)] ^ (c >> 8) }
                    guard ~c == index.crc else { throw broken }
                    isBundle = true
                }
            }
        }
        var previous: UInt64 = 0
        for item in entries.sorted(by:{$0.offset < $1.offset}) {
            try Task.checkCancellation()
            guard item.offset >= previous else { throw broken }
            let head = try read(item.offset,30)
            let n = Int(head.u16(26))
            guard head.u32(0) == 0x04034b50, head.u16(6) == item.flags, head.u16(8) == 0,
                  head.u32(14) == item.crc, head.u32(18) == head.u32(22),
                  UInt64(head.u32(22)) == min(item.length,UInt64(UInt32.max)),
                  n == item.name.count, try read(item.offset+30,n) == item.name else { throw broken }
            let payload = item.offset + UInt64(30+n+Int(head.u16(28)))
            guard payload <= directory, item.length <= directory-payload else { throw broken }
            previous = payload + item.length
            if item.path.hasSuffix("/") {
                guard item.length == 0 else { throw broken }
                continue
            }
            try input.seek(toOffset:payload)
            if isBundle && item.path == "index.json" {
                continue
            } else {
                let path = isBundle ? String(item.path.dropFirst(6)) : item.path
                try writer.copy(input,path:path,length:item.length,crc:item.crc)
            }
        }
    }
}

private extension Data {
    func u16(_ i: Int) -> UInt16 { UInt16(self[i]) | (UInt16(self[i+1]) << 8) }
    func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | (UInt32(u16(i+2)) << 16) }
    func u64(_ i: Int) -> UInt64 { UInt64(u32(i)) | (UInt64(u32(i+4)) << 32) }
}
