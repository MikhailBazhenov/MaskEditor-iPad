import Foundation

enum LibraryPaths {
    static var url: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MaskLibrary", isDirectory: true)
    }

    @discardableResult
    static func makeLibrary() throws -> URL {
        let root = url
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// Accepts a slash-separated relative path from a browser. Reject absolute paths,
    /// dot directories, backslashes and control chars. No URLs outside MaskLibrary.
    static func checkedURL(for relativePath: String) throws -> URL {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/"),
              !relativePath.contains("\\"), parts.count <= 24,
              parts.allSatisfy({ segment in
                  !segment.isEmpty && segment != "." && segment != ".." &&
                  !segment.hasPrefix(".") && segment.utf8.count <= 240 &&
                  !segment.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
              }),
              parts.last?.lowercased().hasSuffix(".png") == true
        else { throw TransferError.invalidPath }
        let root = try makeLibrary()
        return parts.reduce(root) { $0.appendingPathComponent($1, isDirectory: false) }
    }

    /// Resolves a download against the same enumerated filesystem URLs used by
    /// /api/files. Rebuilding a URL from a query string can disagree with the
    /// FileManager URL for names with different Unicode normalization forms.
    /// Never serve an arbitrary URL outside the enumerated PNG library.
    static func existingPNG(relativePath: String) throws -> URL {
        // Apply the same traversal and extension restrictions as uploading.
        _ = try checkedURL(for: relativePath)
        let files = try pngFiles()
        if let exact = files.first(where: { $0.relative == relativePath }) {
            return exact.file
        }
        let normalized = relativePath.precomposedStringWithCanonicalMapping
        let equivalent = files.filter {
            $0.relative.precomposedStringWithCanonicalMapping == normalized
        }
        // Do not guess if canonical normalization leads to an ambiguous name.
        guard equivalent.count == 1 else { throw TransferError.notFound }
        return equivalent[0].file
    }

    static func pngFiles() throws -> [(relative: String, file: URL, size: Int64)] {
        let root = try makeLibrary()
        guard let enumerator = FileManager.default.enumerator(at: root,
                includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var result: [(String, URL, Int64)] = []
        for case let file as URL in enumerator where file.pathExtension.lowercased() == "png" {
            let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            let rel = String(file.path.dropFirst(root.path.count + 1))
            result.append((rel, file, Int64(values.fileSize ?? 0)))
        }
        return result.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    }
}

enum TransferError: LocalizedError {
    case invalidPath, invalidFile, tooLarge, notFound, zipTooLarge
    var errorDescription: String? {
        switch self {
        case .invalidPath: return "Invalid path. Only PNGs inside the library are allowed."
        case .invalidFile: return "File is not a PNG."
        case .tooLarge: return "PNG exceeds the 150 MB limit."
        case .notFound: return "File not found in library."
        case .zipTooLarge: return "ZIP is too large. Select another batch."
        }
    }
}
