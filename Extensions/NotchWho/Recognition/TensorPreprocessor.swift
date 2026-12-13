import CoreML
import CoreVideo
import Foundation

/// Errors raised while loading or running an installed Core ML model.
enum ModelRuntimeError: Error, Equatable {
    case wrongRole
    case checksumMismatch
    case inputMissing(String)
    case unsupportedInput(String)
    case outputMissing(String)
    case shapeMismatch(String)
    case dimensionMismatch(expected: Int, actual: Int)
    case unsupportedPixelFormat(OSType)
    case pixelBufferSize(expected: String, actual: String)
    case classIndexOutOfRange
    case nonFiniteOutput
}

/// Turns an aligned face crop into model input:
/// value = (pixel - mean[c]) * scale[c], channels in `channelOrder`, pixels 0…255.
/// Layout (CHW for PyTorch/ONNX exports, HWC for TensorFlow exports) comes from the
/// model's declared input shape. The crop must already be the configured size; the
/// face analyzer produces it at that size, and resampling here would hide mistakes.
struct TensorPreprocessor: Sendable {
    enum Layout: Equatable, Sendable { case chw, hwc }

    let configuration: PreprocessingConfiguration
    private let mean: [Float]   // always 3 values, in output channel order
    private let scale: [Float]

    init(_ configuration: PreprocessingConfiguration) throws {
        if let problem = ModelValidation.problem(in: configuration) { throw ModelRuntimeError.shapeMismatch(problem) }
        self.configuration = configuration
        mean = configuration.mean.count == 1 ? Array(repeating: configuration.mean[0], count: 3) : configuration.mean
        scale = configuration.scale.count == 1 ? Array(repeating: configuration.scale[0], count: 3) : configuration.scale
    }

    /// Picks the layout from a shape such as [1,3,H,W] or [1,H,W,3]. Leading
    /// dimensions must be 1. A square 3×3 input is ambiguous and resolves to CHW.
    static func layout(for shape: [Int], width: Int, height: Int) throws -> Layout {
        guard shape.count >= 3, shape.dropLast(3).allSatisfy({ $0 == 1 }) else {
            throw ModelRuntimeError.shapeMismatch("input shape \(shape) is not an image tensor")
        }
        let dims = Array(shape.suffix(3))
        if dims == [3, height, width] { return .chw }
        if dims == [height, width, 3] { return .hwc }
        throw ModelRuntimeError.shapeMismatch("input shape \(shape) does not match \(width)×\(height)×3")
    }

    /// Normalised values in logical row-major order for `layout`. Used by tests and
    /// any caller that wants a plain array.
    func values(from buffer: CVPixelBuffer, layout: Layout) throws -> [Float] {
        let (w, h) = (configuration.width, configuration.height)
        var output = [Float](repeating: 0, count: 3 * w * h)
        try forEachValue(in: buffer) { c, y, x, value in
            output[layout == .chw ? (c * h + y) * w + x : (y * w + x) * 3 + c] = value
        }
        return output
    }

    /// Writes into a reusable MLMultiArray (Float32 or Float16), honouring its strides.
    func fill(_ array: MLMultiArray, from buffer: CVPixelBuffer, layout: Layout) throws {
        let shape = array.shape.map(\.intValue)
        guard try Self.layout(for: shape, width: configuration.width, height: configuration.height) == layout else {
            throw ModelRuntimeError.shapeMismatch("tensor layout changed")
        }
        let strides = array.strides.map(\.intValue).suffix(3).map { $0 }
        // Map (channel, y, x) to the element offset for this layout.
        let (sc, sy, sx) = layout == .chw ? (strides[0], strides[1], strides[2]) : (strides[2], strides[0], strides[1])
        switch array.dataType {
        case .float32:
            let pointer = array.dataPointer.assumingMemoryBound(to: Float.self)
            try forEachValue(in: buffer) { c, y, x, value in pointer[c * sc + y * sy + x * sx] = value }
        case .float16:
            #if arch(arm64)
            let pointer = array.dataPointer.assumingMemoryBound(to: Float16.self)
            try forEachValue(in: buffer) { c, y, x, value in pointer[c * sc + y * sy + x * sx] = Float16(value) }
            #else
            // Float16 is not a native Swift type on Intel Macs; go through NSNumber.
            let lead = [NSNumber](repeating: 0, count: shape.count - 3)
            try forEachValue(in: buffer) { c, y, x, value in
                let index = layout == .chw ? [c, y, x] : [y, x, c]
                array[lead + index.map { NSNumber(value: $0) }] = NSNumber(value: value)
            }
            #endif
        default:
            throw ModelRuntimeError.unsupportedInput("input tensor must be Float32 or Float16")
        }
    }

    /// Reads one 8-bit 4-channel buffer and reports each normalised channel value.
    private func forEachValue(in buffer: CVPixelBuffer, _ body: (Int, Int, Int, Float) -> Void) throws {
        let (w, h) = (CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
        guard w == configuration.width, h == configuration.height else {
            throw ModelRuntimeError.pixelBufferSize(expected: "\(configuration.width)×\(configuration.height)", actual: "\(w)×\(h)")
        }
        // Byte offsets of R, G, B within one pixel.
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let rgb: [Int]
        switch format {
        case kCVPixelFormatType_32BGRA: rgb = [2, 1, 0]
        case kCVPixelFormatType_32RGBA: rgb = [0, 1, 2]
        case kCVPixelFormatType_32ARGB: rgb = [1, 2, 3]
        case kCVPixelFormatType_32ABGR: rgb = [3, 2, 1]
        default: throw ModelRuntimeError.unsupportedPixelFormat(format)
        }
        let source = configuration.channelOrder == .rgb ? rgb : rgb.reversed()
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw ModelRuntimeError.unsupportedPixelFormat(format) }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<h {
            let row = bytes + y * rowBytes
            for x in 0..<w {
                let pixel = row + x * 4
                for c in 0..<3 { body(c, y, x, (Float(pixel[source[c]]) - mean[c]) * scale[c]) }
            }
        }
    }

    /// Model output as Float values in logical row-major order, honouring strides.
    static func floats(from array: MLMultiArray) throws -> [Float] {
        let shape = array.shape.map(\.intValue), strides = array.strides.map(\.intValue)
        let count = shape.reduce(1, *)
        guard count > 0, count <= 1 << 20 else { throw ModelRuntimeError.shapeMismatch("output shape \(shape)") }
        // Offsets of every logical element, walking the shape like an odometer.
        var offsets = [Int](), index = [Int](repeating: 0, count: shape.count)
        offsets.reserveCapacity(count)
        for _ in 0..<count {
            offsets.append(zip(index, strides).reduce(0) { $0 + $1.0 * $1.1 })
            var axis = shape.count - 1
            while axis >= 0 { index[axis] += 1; if index[axis] < shape[axis] { break }; index[axis] = 0; axis -= 1 }
        }
        let values: [Float]
        switch array.dataType {
        case .float32:
            let p = array.dataPointer.assumingMemoryBound(to: Float.self); values = offsets.map { p[$0] }
        case .double:
            let p = array.dataPointer.assumingMemoryBound(to: Double.self); values = offsets.map { Float(p[$0]) }
        case .float16:
            #if arch(arm64)
            let p = array.dataPointer.assumingMemoryBound(to: Float16.self); values = offsets.map { Float(p[$0]) }
            #else
            values = (0..<count).map { array[$0].floatValue }
            #endif
        default:
            throw ModelRuntimeError.unsupportedInput("output tensor must be floating point")
        }
        guard values.allSatisfy(\.isFinite) else { throw ModelRuntimeError.nonFiniteOutput }
        return values
    }
}
