import Foundation

struct PNGMaskRaster {
    let width: Int
    let height: Int
    let colorType: UInt8
    let channels: Int
    let interleavedChannels: [UInt8]
    let grayscale: [UInt8]
}

enum PNGCodecError: LocalizedError {
    case unsupported(String)
    case encoding(String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let detail): return detail
        case .encoding(let detail): return detail
        }
    }
}

enum PNGCodec {
    /// Decodes PNG scanlines without applying any color profile or gamma conversion.
    /// Thus unchanged RGB/gray byte values, including intermediate grayscale, survive.
    static func decodeMask(_ data: Data) throws -> PNGMaskRaster {
        var png = MaskPNGImage()
        var failure: UnsafeMutablePointer<CChar>?
        let success = data.withUnsafeBytes { raw -> Bool in
            guard let pointer = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            return mask_png_decode(pointer, raw.count, &png, &failure)
        }
        defer {
            if let failure { mask_png_free(failure) }
        }
        guard success else {
            let explanation = failure.map { String(cString: $0) } ?? "Unknown PNG decoding error"
            throw PNGCodecError.unsupported(explanation)
        }
        defer { mask_png_free(png.pixels) }
        let width = Int(png.width), height = Int(png.height), channels = Int(png.channels)
        let count = width * height
        guard let pointer = png.pixels, count > 0 else {
            throw PNGCodecError.unsupported("PNG contains no pixel data")
        }
        let interleaved = Array(UnsafeBufferPointer(start: pointer, count: count * channels))
        var grayscale = [UInt8](repeating: 0, count: count)
        for pixel in 0..<count {
            let base = pixel * channels
            let value = interleaved[base]
            if channels >= 3 && (interleaved[base + 1] != value || interleaved[base + 2] != value) {
                throw PNGCodecError.unsupported("MASK contains color pixels instead of grayscale")
            }
            grayscale[pixel] = value
        }
        return PNGMaskRaster(width: width, height: height, colorType: png.color_type,
                             channels: channels, interleavedChannels: interleaved, grayscale: grayscale)
    }

    /// Builds a fresh PNG of the same type, without changing the original alpha bytes.
    /// Gray=0 or RGB=0,0,0 represents background; 255 represents foreground.
    static func encode(_ doc: MaskDocument) throws -> Data {
        var channels = doc.initialRaster
        let n = doc.width * doc.height
        let colorComponents = (doc.channels == 1 || doc.channels == 2) ? 1 : 3
        for i in 0..<n {
            let value = doc.values[i]
            let base = i * doc.channels
            if channels[base] != value {
                for c in 0..<colorComponents { channels[base + c] = value }
            }
        }
        var errorPointer: UnsafeMutablePointer<CChar>?
        var output: UnsafeMutablePointer<UInt8>?
        var outputLength: Int = 0
        let success = channels.withUnsafeMutableBufferPointer { buffer -> Bool in
            var png = MaskPNGImage(width: UInt32(doc.width), height: UInt32(doc.height),
                                    color_type: doc.colorType, channels: UInt8(doc.channels),
                                    pixels: buffer.baseAddress)
            return mask_png_encode(&png, &output, &outputLength, &errorPointer)
        }
        defer {
            if let errorPointer { mask_png_free(errorPointer) }
            if let output { mask_png_free(output) }
        }
        guard success, let output else {
            throw PNGCodecError.encoding(errorPointer.map { String(cString: $0) } ?? "PNG encoding error")
        }
        return Data(bytes: output, count: outputLength)
    }
}
