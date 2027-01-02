import CoreMedia
import Foundation
import VideoToolbox

/// Makes pictures out of H.264 with the system's decoder. For one owner, which calls it from one place at a time.
final class H264Decoder {
    private(set) var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var sets: H264ParameterSets?

    deinit { end() }

    private func end() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
    }

    /// nil when it does not work. The next one has to be a key picture then.
    func decode(_ picture: H264Picture) -> CameraFrame? {
        if picture.sets != sets {
            sets = picture.sets
            format = try? CMVideoFormatDescription(h264ParameterSets: picture.sets.all, nalUnitHeaderLength: 4)
            // A new size needs a new decoder.
            if let session, let format, !VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: format) { end() }
        }
        guard let format, let sample = Self.sample(picture, format) else { return nil }
        if session == nil { start(format) }
        guard let session else { return nil }
        // Without flags the system calls the block before the function returns, so nothing happens at the same time.
        nonisolated(unsafe) var result: CameraFrame?
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, pixels, _, _ in
            if status == noErr, let pixels { result = CameraFrame(pixels) }
        }
        // For example because the app was in the background. A decoder that failed once is not used again.
        if status != noErr || result == nil { end() }
        return result
    }

    private func start(_ format: CMVideoFormatDescription) {
        guard CameraLimits.allows(width: Int(format.dimensions.width), height: Int(format.dimensions.height)) else { return }
        // In memory that the screen can read too.
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil, imageBufferAttributes: attributes, outputCallback: nil, decompressionSessionOut: &session)
        if let session { VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue) }
    }

    /// Each slice after its length, as the system wants it.
    private static func sample(_ picture: H264Picture, _ format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var data = Data(capacity: picture.slices.reduce(0) { $0 + $1.count + 4 })
        for slice in picture.slices {
            withUnsafeBytes(of: UInt32(slice.count).bigEndian) { data.append(contentsOf: $0) }
            data.append(slice)
        }
        guard let block = try? CMBlockBuffer(length: data.count), (try? data.withUnsafeBytes { try block.replaceDataBytes(with: $0) }) != nil else { return nil }
        return try? CMSampleBuffer(dataBuffer: block, formatDescription: format, numSamples: 1, sampleTimings: [], sampleSizes: [data.count])
    }
}
