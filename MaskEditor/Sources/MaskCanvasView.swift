import UIKit
import SwiftUI
import Metal
import MetalKit

/// GPU image rendering + live compute-shader mask painting.
/// CPU MaskDocument remains the lossless source of truth for undo and PNG writing.
@MainActor
final class MaskCanvasView: MTKView, MTKViewDelegate, UIGestureRecognizerDelegate {
    weak var store: EditorStore?
    var shownDocument: MaskDocument? {
        didSet {
            if shownDocument !== oldValue {
                zoom = 1
                pan = .zero
                hoverPoint = nil
                updateHoverPreview()
                loadDocumentTextures()
            }
        }
    }

    private struct ViewParams {
        var viewSize: SIMD2<Float>
        var imageSize: SIMD2<Float>
        var imageOrigin: SIMD2<Float>
        var scale: Float
        var opacity: Float
        var mode: UInt32
        var showGrid: UInt32
    }
    private struct StrokeParams {
        var start: SIMD2<Float>
        var end: SIMD2<Float>
        var radius: Float
        var pixelValue: UInt32
        var origin: SIMD2<UInt32>
    }

    private var gpuQueue: MTLCommandQueue?
    private var renderPipeline: MTLRenderPipelineState?
    private var paintPipeline: MTLComputePipelineState?
    private var imageTexture: MTLTexture?
    private var maskTexture: MTLTexture?
    private var zoom: CGFloat = 1
    private var pan: CGPoint = .zero
    private var lastSeenRevision = -1
    private var activeTouch: UITouch?
    private var lastImagePoint: CGPoint?
    private var paintBounds: CGRect = .null
    private var strokeDiameter = 12
    private var strokeColor: UInt8 = 255
    private var strokeStart: CGPoint?
    private var strokeSegments: [(CGPoint, CGPoint)] = []
    // The cursor lives in Core Animation, outside the Metal texture. Hover
    // updates never modify mask pixels and never trigger a full GPU redraw.
    private var hoverPoint: CGPoint?
    private let hoverOuter = CAShapeLayer()
    private let hoverInner = CAShapeLayer()

    override init(frame: CGRect, device: MTLDevice?) {
        super.init(frame: frame, device: device ?? MTLCreateSystemDefaultDevice())
        configureMetal()
    }
    convenience init(frame: CGRect) { self.init(frame: frame, device: MTLCreateSystemDefaultDevice()) }
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func configureMetal() {
        isMultipleTouchEnabled = true
        colorPixelFormat = .bgra8Unorm
        framebufferOnly = true
        isPaused = true
        enableSetNeedsDisplay = true
        preferredFramesPerSecond = 120
        delegate = self
        backgroundColor = UIColor(red: 0.07, green: 0.085, blue: 0.10, alpha: 1)
        guard let device else { return }
        gpuQueue = device.makeCommandQueue()
        do {
            guard let library = device.makeDefaultLibrary(),
                  let vertex = library.makeFunction(name: "maskQuad"),
                  let fragment = library.makeFunction(name: "maskComposite"),
                  let painter = library.makeFunction(name: "maskPaint") else { return }
            let description = MTLRenderPipelineDescriptor()
            description.vertexFunction = vertex
            description.fragmentFunction = fragment
            description.colorAttachments[0].pixelFormat = colorPixelFormat
            renderPipeline = try device.makeRenderPipelineState(descriptor: description)
            paintPipeline = try device.makeComputePipelineState(function: painter)
        } catch {
            NSLog("MaskEditor Metal pipeline: %@", error.localizedDescription)
        }
        let drag = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        drag.delegate = self
        drag.minimumNumberOfTouches = 1
        drag.maximumNumberOfTouches = 2
        addGestureRecognizer(drag)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.delegate = self
        addGestureRecognizer(pinch)

        // Pencil hover exists only on supported iPad / Apple Pencil combinations.
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handlePencilHover(_:)))
        hover.allowedTouchTypes = [UITouch.TouchType.pencil.rawValue as NSNumber]
        addGestureRecognizer(hover)
        hoverOuter.fillColor = UIColor.clear.cgColor
        hoverOuter.strokeColor = UIColor.black.withAlphaComponent(0.85).cgColor
        hoverOuter.lineWidth = 3.2
        hoverInner.fillColor = UIColor.clear.cgColor
        hoverInner.lineWidth = 1.6
        hoverOuter.isHidden = true
        hoverInner.isHidden = true
        layer.addSublayer(hoverOuter)
        layer.addSublayer(hoverInner)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateHoverPreview()
    }

    @objc private func handlePencilHover(_ gesture: UIHoverGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
            hoverPoint = gesture.location(in: self)
        case .ended, .cancelled, .failed:
            hoverPoint = nil
        default: return
        }
        updateHoverPreview()
    }

    private func updateHoverPreview() {
        guard activeTouch == nil, let point = hoverPoint,
              let doc = shownDocument else {
            hoverOuter.isHidden = true
            hoverInner.isHidden = true
            return
        }
        let imagePosition = imagePoint(point)
        guard imagePosition.x >= 0, imagePosition.y >= 0,
              imagePosition.x < CGFloat(doc.width),
              imagePosition.y < CGFloat(doc.height) else {
            hoverOuter.isHidden = true
            hoverInner.isHidden = true
            return
        }
        // Brush diameter is in source pixels; convert it using the same image
        // transform as the Metal canvas so zooming does not change the brush.
        let diameter = max(1, CGFloat(store?.brushSize ?? 12) * actualScale)
        let circle = CGRect(x: point.x - diameter / 2, y: point.y - diameter / 2,
                            width: diameter, height: diameter)
        let outline = UIBezierPath(ovalIn: circle).cgPath
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for ring in [hoverOuter, hoverInner] {
            ring.frame = bounds
            ring.path = outline
            ring.isHidden = false
        }
        hoverInner.strokeColor = (store?.tool.pixel == 0
                                 ? UIColor.systemOrange : UIColor.white).cgColor
        CATransaction.commit()
    }

    func updateFromStore() {
        guard let store else { return }
        shownDocument = store.document
        // Dirty revision changes only when the stroke is finished or undo/redo occurs.
        if lastSeenRevision != store.revision {
            lastSeenRevision = store.revision
            if activeTouch == nil { maskDidChange() }
        }
        updateHoverPreview()
        setNeedsDisplay()
    }

    func maskDidChange() {
        lastSeenRevision = store?.revision ?? lastSeenRevision
        // Full texture refresh only after undo/redo or document load, NEVER each touch event.
        if let doc = shownDocument, let texture = maskTexture {
            uploadMask(rect: CGRect(x: 0, y: 0, width: doc.width, height: doc.height), to: texture, document: doc)
        }
        setNeedsDisplay()
    }

    private func loadDocumentTextures() {
        imageTexture = nil
        maskTexture = nil
        guard let doc = shownDocument, let device else { setNeedsDisplay(); return }
        do {
            if let cgImage = doc.photo.cgImage {
                imageTexture = try MTKTextureLoader(device: device).newTexture(cgImage: cgImage, options: [
                    MTKTextureLoader.Option.SRGB: false,
                    MTKTextureLoader.Option.generateMipmaps: false
                ])
            }
        } catch {
            NSLog("Image texture: %@", error.localizedDescription)
        }
        let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Uint,
            width: doc.width, height: doc.height, mipmapped: false)
        description.storageMode = .shared
        description.usage = [.shaderRead, .shaderWrite]
        if let texture = device.makeTexture(descriptor: description) {
            maskTexture = texture
            uploadMask(rect: CGRect(x: 0, y: 0, width: doc.width, height: doc.height), to: texture, document: doc)
        }
        setNeedsDisplay()
    }

    private func uploadMask(rect: CGRect, to texture: MTLTexture, document: MaskDocument) {
        let x0 = max(0, Int(rect.minX.rounded(.down)))
        let y0 = max(0, Int(rect.minY.rounded(.down)))
        let x1 = min(document.width, Int(rect.maxX.rounded(.up)))
        let y1 = min(document.height, Int(rect.maxY.rounded(.up)))
        guard x1 > x0, y1 > y0 else { return }
        // Metal replace(region:) supports a source stride of the full grayscale raster.
        // Wait for previous GPU compute commands before overwriting their texture region.
        document.values.withUnsafeBytes { ptr in
            guard let base = ptr.baseAddress else { return }
            texture.replace(region: MTLRegionMake2D(x0, y0, x1 - x0, y1 - y0),
                            mipmapLevel: 0,
                            withBytes: base.advanced(by: y0 * document.width + x0),
                            bytesPerRow: document.width)
        }
    }

    private var fitScale: CGFloat {
        guard let doc = shownDocument, bounds.width > 0, bounds.height > 0 else { return 1 }
        return min(bounds.width / CGFloat(doc.width), bounds.height / CGFloat(doc.height))
    }
    private var actualScale: CGFloat { fitScale * zoom }
    private var imageRectangle: CGRect {
        guard let doc = shownDocument else { return .zero }
        let width = CGFloat(doc.width) * actualScale
        let height = CGFloat(doc.height) * actualScale
        return CGRect(x: bounds.midX - width / 2 + pan.x,
                      y: bounds.midY - height / 2 + pan.y, width: width, height: height)
    }
    private func imagePoint(_ screen: CGPoint) -> CGPoint {
        let frame = imageRectangle
        let s = max(actualScale, 0.000001)
        return CGPoint(x: (screen.x - frame.minX) / s, y: (screen.y - frame.minY) / s)
    }
    func zoomBy(_ multiplier: CGFloat, around anchor: CGPoint? = nil) {
        guard let doc = shownDocument else { return }
        let focus = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let at = imagePoint(focus)
        zoom = max(1, min(64, zoom * multiplier))
        let s = actualScale
        pan = CGPoint(x: focus.x - bounds.midX - (at.x - CGFloat(doc.width) / 2) * s,
                      y: focus.y - bounds.midY - (at.y - CGFloat(doc.height) / 2) * s)
        updateHoverPreview()
        setNeedsDisplay()
    }
    func fitImage() { zoom = 1; pan = .zero; updateHoverPreview(); setNeedsDisplay() }
    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .changed else { return }
        let delta = gesture.translation(in: self)
        pan.x += delta.x
        pan.y += delta.y
        gesture.setTranslation(.zero, in: self)
        updateHoverPreview()
        setNeedsDisplay()
    }
    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard gesture.state == .changed else { return }
        zoomBy(gesture.scale, around: gesture.location(in: self))
        gesture.scale = 1
    }
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.type == .pencil { return false }
        if store?.fingerDrawing == true && touch.type == .direct { return false }
        return true
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let store, shownDocument != nil else { return }
        guard let touch = touches.first(where: { $0.type == .pencil || (store.fingerDrawing && $0.type == .direct) }) else { return }
        activeTouch = touch
        updateHoverPreview() // Hide the hover cursor while a real stroke is active.
        strokeDiameter = Int(store.brushSize)
        strokeColor = store.tool.pixel
        paintBounds = .null
        strokeSegments = []
        let p = imagePoint(touch.preciseLocation(in: self))
        lastImagePoint = p
        strokeStart = p
        submitPaint(segments: [(p, p)], diameter: strokeDiameter, color: strokeColor)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch), shownDocument != nil else { return }
        let samples = event?.coalescedTouches(for: touch) ?? [touch]
        var segments: [(CGPoint, CGPoint)] = []
        for sample in samples {
            let p = imagePoint(sample.preciseLocation(in: self))
            if let previous = lastImagePoint {
                segments.append((previous, p))
                strokeSegments.append((previous, p))
            }
            lastImagePoint = p
        }
        submitPaint(segments: segments, diameter: strokeDiameter, color: strokeColor)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let activeTouch, touches.contains(activeTouch) else { return }
        let finalPoint = imagePoint(activeTouch.preciseLocation(in: self))
        if let previous = lastImagePoint, previous != finalPoint {
            strokeSegments.append((previous, finalPoint))
            submitPaint(segments: [(previous, finalPoint)], diameter: strokeDiameter, color: strokeColor)
        }
        finishStroke()
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let activeTouch, touches.contains(activeTouch) { finishStroke() }
    }
    private func finishStroke() {
        guard let doc = shownDocument else { activeTouch = nil; return }
        // The CPU journal is applied once at stroke end, keeping the main thread
        // free to feed Metal while Apple Pencil moves.
        if let begin = strokeStart {
            doc.startStroke(at: begin, brushSize: strokeDiameter, color: strokeColor)
            for (a, b) in strokeSegments {
                doc.continueStroke(from: a, to: b, brushSize: strokeDiameter, color: strokeColor)
            }
        }
        let changed = doc.endStroke()
        activeTouch = nil
        lastImagePoint = nil
        strokeStart = nil
        strokeSegments = []
        // Wait for queued GPU painting once at stroke end before reconciling
        // the exact CPU raster. Do not wait during Pencil movement.
        if !paintBounds.isNull, let texture = maskTexture {
            if let fence = gpuQueue?.makeCommandBuffer() {
                fence.commit()
                fence.waitUntilCompleted()
            }
            uploadMask(rect: paintBounds, to: texture, document: doc)
        }
        paintBounds = .null
        store?.strokeFinished(changed: changed)
        updateHoverPreview()
        setNeedsDisplay()
    }

    private func submitPaint(segments: [(CGPoint, CGPoint)], diameter: Int, color: UInt8) {
        guard !segments.isEmpty, let texture = maskTexture,
              let queue = gpuQueue, let pipeline = paintPipeline,
              let buffer = queue.makeCommandBuffer() else { return }
        let radius = max(0.5, CGFloat(diameter) / 2)
        guard let encoder = buffer.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(texture, index: 0)
        for (a, b) in segments {
            guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite else { continue }
            let left = max(0, Int(floor(min(a.x, b.x) - radius - 1)))
            let top = max(0, Int(floor(min(a.y, b.y) - radius - 1)))
            let right = min(texture.width, Int(ceil(max(a.x, b.x) + radius + 1)))
            let bottom = min(texture.height, Int(ceil(max(a.y, b.y) + radius + 1)))
            guard right > left, bottom > top else { continue }
            let rect = CGRect(x: left, y: top, width: right - left, height: bottom - top)
            paintBounds = paintBounds.isNull ? rect : paintBounds.union(rect)
            var params = StrokeParams(start: SIMD2(Float(a.x), Float(a.y)),
                end: SIMD2(Float(b.x), Float(b.y)), radius: Float(radius),
                pixelValue: UInt32(color), origin: SIMD2(UInt32(left), UInt32(top)))
            encoder.setBytes(&params, length: MemoryLayout<StrokeParams>.stride, index: 0)
            let threads = MTLSize(width: right - left, height: bottom - top, depth: 1)
            let group = MTLSize(width: 8, height: 8, depth: 1)
            encoder.dispatchThreads(threads, threadsPerThreadgroup: group)
        }
        encoder.endEncoding()
        buffer.commit()
        setNeedsDisplay()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { setNeedsDisplay() }
    func draw(in view: MTKView) {
        guard let drawable = currentDrawable, let queue = gpuQueue,
              let pass = currentRenderPassDescriptor, let renderPipeline,
              let imageTexture, let maskTexture,
              let doc = shownDocument,
              let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let frame = imageRectangle
        let mode: UInt32 = store?.mode == .rgb ? 1 : (store?.mode == .mask ? 2 : 0)
        var params = ViewParams(
            viewSize: SIMD2(Float(bounds.width), Float(bounds.height)),
            imageSize: SIMD2(Float(doc.width), Float(doc.height)),
            imageOrigin: SIMD2(Float(frame.minX), Float(frame.minY)),
            scale: Float(max(actualScale, 0.00001)),
            opacity: Float(store?.opacity ?? 0.48),
            mode: mode,
            showGrid: store?.showGrid == true ? 1 : 0)
        encoder.setRenderPipelineState(renderPipeline)
        encoder.setVertexBytes(&params, length: MemoryLayout<ViewParams>.stride, index: 0)
        encoder.setFragmentBytes(&params, length: MemoryLayout<ViewParams>.stride, index: 0)
        encoder.setFragmentTexture(imageTexture, index: 0)
        encoder.setFragmentTexture(maskTexture, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}

struct EditorCanvas: UIViewRepresentable {
    @ObservedObject var store: EditorStore
    func makeUIView(context: Context) -> MaskCanvasView {
        let view = MaskCanvasView(frame: .zero)
        view.store = store
        store.canvas = view
        view.updateFromStore()
        return view
    }
    func updateUIView(_ view: MaskCanvasView, context: Context) {
        view.store = store
        store.canvas = view
        view.updateFromStore()
    }
}
