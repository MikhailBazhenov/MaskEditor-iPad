import Foundation

/// A dependency-free ZIP archive writer (STORE mode). Does not re-compress PNG files.
/// Writes in 256 KB chunks and uses a bounded number of files per download.
enum ZIPExporter {
    private struct Entry {
        let name: Data
        let file: URL
        let size: UInt32
        let crc: UInt32
        let offset: UInt32
    }

    static func create(mode: String, batch: Int) throws -> URL {
        let all = try LibraryPaths.pngFiles().filter {
            mode != "masks" || $0.relative.contains("__MASK__")
        }
        let pageSize = mode == "masks" ? 300 : 100
        let start = min(all.count, max(0, batch) * pageSize)
        let chosen = Array(all.dropFirst(start).prefix(pageSize))
        guard !chosen.isEmpty else { throw TransferError.notFound }

        let archive = FileManager.default.temporaryDirectory
            .appendingPathComponent("maskeditor-transfer-\(UUID().uuidString).zip")
        guard FileManager.default.createFile(atPath: archive.path, contents: nil) else {
            throw TransferError.invalidFile
        }
        let output = try FileHandle(forWritingTo: archive)
        defer { try? output.close() }
        do {
            var entries: [Entry] = []
            var position: UInt64 = 0
            func put(_ bytes: Data) throws { try output.write(contentsOf: bytes); position += UInt64(bytes.count) }
            for item in chosen {
                guard item.size >= 0 && item.size < Int64(UInt32.max) else { throw TransferError.zipTooLarge }
                let filename = Data(item.relative.replacingOccurrences(of: "\\", with: "/").utf8)
                guard filename.count <= 65535, position < UInt32.max else { throw TransferError.zipTooLarge }
                let size = UInt32(item.size)
                let crc = try crc32(item.file)
                var local = Data()
                local.appendLE(UInt32(0x04034b50))
                local.appendLE(UInt16(20))
                local.appendLE(UInt16(0x0800))  // UTF-8 filenames
                local.appendLE(UInt16(0))       // stored, not deflated
                local.appendLE(UInt16(0))
                local.appendLE(UInt16(0))
                local.appendLE(crc)
                local.appendLE(size)
                local.appendLE(size)
                local.appendLE(UInt16(filename.count))
                local.appendLE(UInt16(0))
                try put(local)
                try put(filename)
                let input = try FileHandle(forReadingFrom: item.file)
                do {
                    while true {
                        let chunk = try input.read(upToCount: 256 * 1024) ?? Data()
                        if chunk.isEmpty { break }
                        try put(chunk)
                    }
                    try input.close()
                } catch { try? input.close(); throw error }
                entries.append(Entry(name: filename, file: item.file, size: size, crc: crc,
                                     offset: UInt32(position - UInt64(size) - UInt64(filename.count) - UInt64(local.count))))
                guard position < UInt32.max else { throw TransferError.zipTooLarge }
            }
            let centralStart = position
            for e in entries {
                var h = Data()
                h.appendLE(UInt32(0x02014b50))
                h.appendLE(UInt16(20))
                h.appendLE(UInt16(20))
                h.appendLE(UInt16(0x0800))
                h.appendLE(UInt16(0))
                h.appendLE(UInt16(0)); h.appendLE(UInt16(0))
                h.appendLE(e.crc)
                h.appendLE(e.size); h.appendLE(e.size)
                h.appendLE(UInt16(e.name.count))
                h.appendLE(UInt16(0)); h.appendLE(UInt16(0)); h.appendLE(UInt16(0))
                h.appendLE(UInt16(0)); h.appendLE(UInt32(0))
                h.appendLE(e.offset)
                try put(h); try put(e.name)
            }
            guard position < UInt32.max, centralStart < UInt32.max,
                  entries.count <= Int(UInt16.max) else { throw TransferError.zipTooLarge }
            var end = Data()
            end.appendLE(UInt32(0x06054b50))
            end.appendLE(UInt16(0)); end.appendLE(UInt16(0))
            end.appendLE(UInt16(entries.count)); end.appendLE(UInt16(entries.count))
            end.appendLE(UInt32(position - centralStart))
            end.appendLE(UInt32(centralStart))
            end.appendLE(UInt16(0))
            try put(end)
            return archive
        } catch {
            try? FileManager.default.removeItem(at: archive)
            throw error
        }
    }

    private static let table: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) == 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }
    private static func crc32(_ file: URL) throws -> UInt32 {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var crc: UInt32 = 0xFFFFFFFF
        while true {
            let block = try input.read(upToCount: 256 * 1024) ?? Data()
            if block.isEmpty { break }
            for byte in block {
                crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFFFFFF
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var value = value.littleEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }
}
