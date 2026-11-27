import Foundation
import CryptoKit

struct FolderScan {
    let pairs: [MaskPair]
    let warnings: [String]
}

enum FolderError: LocalizedError {
    case accessDenied
    case noPairs
    case conflict
    case dimensions
    case sampleMissing

    var errorDescription: String? {
        switch self {
        case .accessDenied: return "No folder access. Select it again from Files."
        case .noPairs: return "No matching PNG pairs with __IMAGE__ and __MASK__ markers were found."
        case .conflict: return "The mask was modified externally. Saving cancelled to prevent data loss."
        case .dimensions: return "IMAGE and MASK dimensions differ."
        case .sampleMissing: return "Bundled sample PNGs were not found."
        }
    }
}

enum FolderRepository {
    private struct PairGroup {
        var images: [URL] = []
        var masks: [URL] = []
    }

    static func scan(_ root: URL) throws -> FolderScan {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { throw FolderError.accessDenied }

        var groups: [String: PairGroup] = [:]
        for case let file as URL in enumerator {
            guard file.pathExtension.lowercased() == "png" else { continue }
            let name = file.lastPathComponent
            let isImage = name.range(of: "__IMAGE__")
            let isMask = name.range(of: "__MASK__")
            guard let marker = isImage ?? isMask else { continue }
            let identifier = String(name[..<marker.lowerBound])
            guard !identifier.isEmpty else { continue }
            let folder = file.deletingLastPathComponent().standardizedFileURL.path
            let key = folder + "\u{0000}" + identifier
            var group = groups[key] ?? PairGroup()
            if isImage != nil { group.images.append(file) }
            else { group.masks.append(file) }
            groups[key] = group
        }

        var pairs: [MaskPair] = []
        var warnings: [String] = []
        let rootPath = root.standardizedFileURL.path
        for key in groups.keys.sorted() {
            guard let group = groups[key] else { continue }
            let identifier = String(key.split(separator: "\u{0000}", omittingEmptySubsequences: false).last ?? "")
            if group.images.count != 1 {
                if !group.masks.isEmpty {
                    warnings.append("\(identifier): IMAGE file count: \(group.images.count), expected one")
                }
                continue
            }
            guard let image = group.images.first else { continue }
            for mask in group.masks {
                let parent = mask.deletingLastPathComponent().standardizedFileURL.path
                let relative = parent == rootPath ? "." : String(parent.dropFirst(min(rootPath.count + 1, parent.count)))
                pairs.append(MaskPair(identifier: identifier, imageURL: image,
                                      maskURL: mask, relativePath: relative))
            }
        }
        pairs.sort {
            let lhs = "\($0.relativePath)/\($0.identifier)/\($0.maskSuffix)"
            let rhs = "\($1.relativePath)/\($1.identifier)/\($1.maskSuffix)"
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
        if pairs.isEmpty { throw FolderError.noPairs }
        return FolderScan(pairs: pairs, warnings: warnings)
    }

    /// File coordination is required for documents served by Files / iCloud File Provider.
    static func read(_ url: URL) throws -> Data {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var readResult: Result<Data, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
            readResult = Result { try Data(contentsOf: coordinatedURL) }
        }
        if let coordinationError { throw coordinationError }
        guard let readResult else { throw FolderError.accessDenied }
        return try readResult.get()
    }

    /// Replace exactly the existing MASK URL after verifying it was not modified externally.
    /// All errors are returned to the user; no alternative output filename is created.
    static func replaceExisting(_ url: URL, with bytes: Data, expectedFingerprint: Data) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var operationError: Error?
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { coordinatedURL in
            do {
                let existing = try Data(contentsOf: coordinatedURL)
                let currentFingerprint = Data(SHA256.hash(data: existing))
                guard currentFingerprint == expectedFingerprint else { throw FolderError.conflict }
                // Atomically replacing at the same URL where supported by the file provider.
                try bytes.write(to: coordinatedURL, options: .atomic)
            } catch {
                operationError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let operationError { throw operationError }
    }

    static func sampleDirectory() throws -> URL {
        let fm = FileManager.default
        guard let bundled = Bundle.main.resourceURL?.appendingPathComponent("Samples", isDirectory: true),
              fm.fileExists(atPath: bundled.path) else { throw FolderError.sampleMissing }
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dest = docs.appendingPathComponent("Mask Samples", isDirectory: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        for item in try fm.contentsOfDirectory(at: bundled, includingPropertiesForKeys: nil) where item.pathExtension.lowercased() == "png" {
            let target = dest.appendingPathComponent(item.lastPathComponent)
            if !fm.fileExists(atPath: target.path) { try fm.copyItem(at: item, to: target) }
        }
        return dest
    }
}
