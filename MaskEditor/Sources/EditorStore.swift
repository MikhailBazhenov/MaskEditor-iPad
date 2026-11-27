import Foundation
import SwiftUI
import CryptoKit

@MainActor
final class EditorStore: ObservableObject {
    @Published private(set) var pairs: [MaskPair] = []
    @Published private(set) var selectedIndex: Int?
    @Published private(set) var document: MaskDocument?
    @Published private(set) var folderName: String = "No folder selected"
    @Published private(set) var dirty: Bool = false
    @Published private(set) var savedIDs: Set<String> = []
    @Published private(set) var revision: Int = 0
    @Published var searchText: String = ""
    @Published var tool: PaintTool = .brush
    @Published var brushSize: Double = 12
    @Published var mode: PreviewMode = .overlay
    @Published var opacity: Double = 0.48
    @Published var showGrid: Bool = false
    @Published var fingerDrawing: Bool = false
    @Published var showDirtyPrompt: Bool = false
    @Published var errorMessage: String?
    @Published var scanNote: String?
    @Published private(set) var busy: Bool = false

    private var folderURL: URL?
    private var accessStarted = false
    private var pendingIndex: Int?
    weak var canvas: MaskCanvasView?

    init() {
        openLocalLibrary()
    }

    deinit {
        if accessStarted { folderURL?.stopAccessingSecurityScopedResource() }
    }

    var count: Int { pairs.count }
    var position: Int { (selectedIndex ?? -1) + 1 }
    var canUndo: Bool { document?.canUndo ?? false }
    var canRedo: Bool { document?.canRedo ?? false }
    var currentPair: MaskPair? {
        guard let selectedIndex, pairs.indices.contains(selectedIndex) else { return nil }
        return pairs[selectedIndex]
    }
    var filteredIndices: [Int] {
        guard !searchText.trimmingCharacters(in: .whitespaces).isEmpty else { return Array(pairs.indices) }
        let query = searchText.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        return pairs.indices.filter { idx in
            let pair = pairs[idx]
            return [pair.identifier, pair.maskSuffix, pair.relativePath, pair.imageURL.lastPathComponent]
                .contains { $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).contains(query) }
        }
    }

    func selectFolder(_ url: URL) {
        do { try openFolder(url, remember: true) }
        catch { errorMessage = error.localizedDescription }
    }

    func openSampleFiles() { importSamples() }

    /// The app-owned Documents/MaskLibrary folder is always available offline.
    func openLocalLibrary() {
        do {
            let root = try LibraryPaths.makeLibrary()
            try openFolder(root, remember: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func rescan() {
        guard !dirty, let folderURL else { return }
        let oldID = currentPair?.id
        do {
            let scan = try? FolderRepository.scan(folderURL)
            pairs = scan?.pairs ?? []
            scanNote = (scan?.warnings.isEmpty ?? true) ? nil : "Ambiguous groups skipped: \(scan?.warnings.count ?? 0)"
            if let oldID, let i = pairs.firstIndex(where: { $0.id == oldID }) { _ = open(i) }
            else if !pairs.isEmpty { _ = open(0) }
            else { selectedIndex = nil; document = nil; dirty = false }
        }
    }

    private func openFolder(_ url: URL, remember: Bool) throws {
        if dirty { throw PNGCodecError.unsupported("Save the current mask before changing folders") }
        let started = url.startAccessingSecurityScopedResource()
        let insideSandbox = url.standardizedFileURL.path.hasPrefix(NSHomeDirectory())
        guard started || insideSandbox else { throw FolderError.accessDenied }
        do {
            let scan = try? FolderRepository.scan(url)
            if accessStarted { folderURL?.stopAccessingSecurityScopedResource() }
            folderURL = url
            accessStarted = started
            folderName = url.standardizedFileURL == LibraryPaths.url ? "iPad library" : url.lastPathComponent
            pairs = scan?.pairs ?? []
            savedIDs = []
            scanNote = (scan?.warnings.isEmpty ?? true) ? nil : "Ambiguous groups skipped: \(scan?.warnings.count ?? 0)"
            selectedIndex = nil
            document = nil
            if !pairs.isEmpty { _ = open(0) }
            if remember {
                if let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                    UserDefaults.standard.set(bookmark, forKey: "MaskEditorSelectedFolderBookmark")
                }
            }
        } catch {
            if started { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    /// Samples are copied once into the normal library, making them transferable too.
    func importSamples() {
        guard !dirty else { errorMessage = "Save the current mask first"; return }
        do {
            let bundled = try FolderRepository.sampleDirectory()
            let destination = try LibraryPaths.makeLibrary()
            for file in try FileManager.default.contentsOfDirectory(at: bundled, includingPropertiesForKeys: nil) where file.pathExtension.lowercased() == "png" {
                let target = destination.appendingPathComponent(file.lastPathComponent)
                if !FileManager.default.fileExists(atPath: target.path) {
                    try FileManager.default.copyItem(at: file, to: target)
                }
            }
            try openFolder(destination, remember: false)
        } catch { errorMessage = error.localizedDescription }
    }

    @discardableResult
    private func open(_ index: Int) -> Bool {
        guard pairs.indices.contains(index) else { return false }
        do {
            let pair = pairs[index]
            let imageData = try FolderRepository.read(pair.imageURL)
            let maskData = try FolderRepository.read(pair.maskURL)
            guard let photo = UIImage(data: imageData) else {
                throw PNGCodecError.unsupported("Cannot open RGB file \(pair.imageURL.lastPathComponent)")
            }
            let decoded = try PNGCodec.decodeMask(maskData)
            guard let cgPhoto = photo.cgImage,
                  cgPhoto.width == decoded.width, cgPhoto.height == decoded.height else {
                throw FolderError.dimensions
            }
            document = MaskDocument(pair: pair, photo: photo, raster: decoded,
                                    fingerprint: Data(SHA256.hash(data: maskData)))
            selectedIndex = index
            dirty = false
            revision &+= 1
            return true
        } catch {
            errorMessage = "\(pairs[index].identifier): \(error.localizedDescription)"
            return false
        }
    }

    func requestOpen(_ index: Int) {
        guard !busy, pairs.indices.contains(index), selectedIndex != index else { return }
        if dirty {
            pendingIndex = index
            showDirtyPrompt = true
        } else { _ = open(index) }
    }
    func previous() { if let i = selectedIndex { requestOpen(i - 1) } }
    func next() { if let i = selectedIndex { requestOpen(i + 1) } }

    @discardableResult
    func save() async -> Bool {
        guard let document, !busy else { return false }
        guard dirty else { return true }
        busy = true
        defer { busy = false }
        do {
            let png = try PNGCodec.encode(document)
            try FolderRepository.replaceExisting(document.pair.maskURL, with: png,
                expectedFingerprint: document.fileFingerprint)
            document.fileFingerprint = Data(SHA256.hash(data: png))
            savedIDs.insert(document.pair.id)
            dirty = false
            return true
        } catch {
            errorMessage = "Save FAILED: \(error.localizedDescription)"
            return false
        }
    }

    func saveAndNext() async {
        if await save() { next() }
    }
    func resolveSaveAndContinue() async {
        let dest = pendingIndex
        pendingIndex = nil
        if await save(), let dest { _ = open(dest) }
    }
    func resolveDiscardAndContinue() {
        let dest = pendingIndex
        pendingIndex = nil
        if let dest { _ = open(dest) }
    }
    func cancelNavigation() { pendingIndex = nil }

    func strokeFinished(changed: Bool) {
        guard changed else { return }
        dirty = true
    }
    func undo() {
        guard document?.undo() == true else { return }
        dirty = true
        revision &+= 1
        canvas?.maskDidChange()
    }
    func redo() {
        guard document?.redo() == true else { return }
        dirty = true
        revision &+= 1
        canvas?.maskDidChange()
    }
}
