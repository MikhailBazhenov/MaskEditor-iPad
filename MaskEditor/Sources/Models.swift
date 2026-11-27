import Foundation
import UIKit

struct MaskPair: Identifiable, Hashable {
    let identifier: String                   // Everything BEFORE __IMAGE__ / __MASK__
    let imageURL: URL
    let maskURL: URL
    let relativePath: String

    var id: String { maskURL.path }
    var maskSuffix: String {
        let name = maskURL.lastPathComponent
        guard let range = name.range(of: "__MASK__") else { return name }
        return String(name[range.upperBound...])
    }
    var shortTitle: String { identifier }
    var subtitle: String { "\(maskSuffix)  ·  \(relativePath)" }
}

enum PaintTool: String, CaseIterable, Identifiable {
    case brush, eraser
    var id: Self { self }
    var label: String { self == .brush ? "Brush (+)" : "Eraser (−)" }
    var icon: String { self == .brush ? "paintbrush.pointed.fill" : "eraser.fill" }
    var pixel: UInt8 { self == .brush ? 255 : 0 }
}

enum PreviewMode: String, CaseIterable, Identifiable {
    case overlay, rgb, mask
    var id: Self { self }
    var label: String {
        switch self {
        case .overlay: return "Overlay"
        case .rgb: return "RGB"
        case .mask: return "Mask"
        }
    }
}

struct PixelDelta {
    let offset: Int
    let before: UInt8
    let after: UInt8
}

/// Mutable single-channel editing data; original raw PNG bytes are retained separately.
final class MaskDocument {
    let pair: MaskPair
    let photo: UIImage
    let width: Int
    let height: Int
    let colorType: UInt8
    let channels: Int
    let initialRaster: [UInt8]
    var values: [UInt8]
    var fileFingerprint: Data

    private(set) var undoStack: [[PixelDelta]] = []
    private(set) var redoStack: [[PixelDelta]] = []
    private var strokePrevious: [Int: UInt8] = [:]

    init(pair: MaskPair, photo: UIImage, raster: PNGMaskRaster, fingerprint: Data) {
        self.pair = pair
        self.photo = photo
        self.width = raster.width
        self.height = raster.height
        self.colorType = raster.colorType
        self.channels = raster.channels
        self.initialRaster = raster.interleavedChannels
        self.values = raster.grayscale
        self.fileFingerprint = fingerprint
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func startStroke(at point: CGPoint, brushSize: Int, color: UInt8) {
        strokePrevious.removeAll(keepingCapacity: true)
        paintDisk(at: point, diameter: brushSize, color: color)
    }

    func continueStroke(from first: CGPoint, to last: CGPoint, brushSize: Int, color: UInt8) {
        let distance = hypot(last.x - first.x, last.y - first.y)
        let spacing = max(0.65, min(5, CGFloat(brushSize) / 3))
        let count = max(1, Int(ceil(distance / spacing)))
        for step in 1...count {
            let t = CGFloat(step) / CGFloat(count)
            paintDisk(at: CGPoint(x: first.x + (last.x - first.x) * t,
                                  y: first.y + (last.y - first.y) * t),
                      diameter: brushSize, color: color)
        }
    }

    private func paintDisk(at point: CGPoint, diameter: Int, color: UInt8) {
        guard point.x.isFinite, point.y.isFinite else { return }
        let safeDiameter = max(1, min(diameter, 400))
        if safeDiameter == 1 {
            setPixel(x: Int(floor(point.x)), y: Int(floor(point.y)), color: color)
            return
        }
        let radius = CGFloat(safeDiameter) / 2
        let x0 = max(0, Int(floor(point.x - radius)))
        let x1 = min(width - 1, Int(ceil(point.x + radius)))
        let y0 = max(0, Int(floor(point.y - radius)))
        let y1 = min(height - 1, Int(ceil(point.y + radius)))
        if x0 > x1 || y0 > y1 { return }
        let radiusSquared = radius * radius
        for y in y0...y1 {
            let deltaY = CGFloat(y) + 0.5 - point.y
            for x in x0...x1 {
                let deltaX = CGFloat(x) + 0.5 - point.x
                if deltaX * deltaX + deltaY * deltaY <= radiusSquared {
                    setPixel(x: x, y: y, color: color)
                }
            }
        }
    }

    private func setPixel(x: Int, y: Int, color: UInt8) {
        guard x >= 0, x < width, y >= 0, y < height else { return }
        let i = y * width + x
        guard values[i] != color else { return }
        if strokePrevious[i] == nil { strokePrevious[i] = values[i] }
        values[i] = color
    }

    @discardableResult
    func endStroke() -> Bool {
        let change = strokePrevious.compactMap { entry -> PixelDelta? in
            let offset = entry.key
            let old = entry.value
            let new = values[offset]
            return old == new ? nil : PixelDelta(offset: offset, before: old, after: new)
        }
        strokePrevious.removeAll(keepingCapacity: true)
        guard !change.isEmpty else { return false }
        undoStack.append(change)
        if undoStack.count > 40 { undoStack.removeFirst() }
        redoStack.removeAll()
        return true
    }

    func undo() -> Bool {
        guard let action = undoStack.popLast() else { return false }
        for delta in action { values[delta.offset] = delta.before }
        redoStack.append(action)
        return true
    }

    func redo() -> Bool {
        guard let action = redoStack.popLast() else { return false }
        for delta in action { values[delta.offset] = delta.after }
        undoStack.append(action)
        return true
    }
}
