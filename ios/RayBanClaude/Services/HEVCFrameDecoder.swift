import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Unpacks the compressed video of the glasses (hvc1) into pictures. The Meta SDK hands compressed
/// frames through as they are – without this step live mode never gets an image.
/// Every frame has to go through here in order, because each one builds on the previous one.
/// No UIKit, so that DecoderCheck can test it on a Mac.
final class HEVCFrameDecoder: @unchecked Sendable {
    private let lock = NSLock()
    private var session: VTDecompressionSession?
    private var needsKeyframe = true
    private var failures = 0
    private var received = 0
    private let maxFailures = 3

    deinit {
        if let session { VTDecompressionSessionInvalidate(session) }
    }

    /// Frames that arrived, readable or not
    var receivedCount: Int {
        lock.lock(); defer { lock.unlock() }
        return received
    }

    /// nil = no usable picture from this frame (e.g. still waiting for a complete one)
    func decode(_ sample: CMSampleBuffer) -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        received += 1
        // Already unpacked by the SDK
        if let pixels = CMSampleBufferGetImageBuffer(sample) { return Self.image(from: pixels) }
        guard CMSampleBufferGetDataBuffer(sample) != nil,
              let format = CMSampleBufferGetFormatDescription(sample) else { return nil }

        if let session, !VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: format) { reset() }
        if session == nil { open(format) }
        guard let session else { return nil }
        if needsKeyframe, !Self.isKeyframe(sample) { return nil }

        var pixels: CVImageBuffer?
        // No flags: the handler runs before the call returns
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, buffer, _, _ in
            if status == noErr { pixels = buffer }
        }
        guard status == noErr, let pixels else {
            failures += 1
            if failures >= maxFailures { reset() }
            return nil
        }
        failures = 0
        needsKeyframe = false
        return Self.image(from: pixels)
    }

    private func open(_ format: CMFormatDescription) {
        // Software decoding: iOS takes the hardware decoder away as soon as the iPhone is locked
        let decoder = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: false] as CFDictionary
        let output = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
        var created: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault, formatDescription: format, decoderSpecification: decoder,
            imageBufferAttributes: output, outputCallback: nil, decompressionSessionOut: &created
        )
        if status != noErr { print("[Video] Decoder not available: \(status)") }
        session = created
    }

    private func reset() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        needsKeyframe = true
        failures = 0
    }

    private static func image(from pixels: CVImageBuffer) -> CGImage? {
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image)
        return image
    }

    /// Complete picture that does not need earlier ones? Read from the data itself – the marker on the frame may be missing.
    private static func isKeyframe(_ sample: CMSampleBuffer) -> Bool {
        guard let data = CMSampleBufferGetDataBuffer(sample) else { return false }
        let total = CMBlockBufferGetDataLength(data)
        var offset = 0
        // Units: 4 bytes of length, then the unit; its type sits in bits 1–6 of the first byte
        while offset + 5 <= total {
            var head = [UInt8](repeating: 0, count: 5)
            guard CMBlockBufferCopyDataBytes(data, atOffset: offset, dataLength: 5, destination: &head) == kCMBlockBufferNoErr else { return false }
            let length = head[0..<4].reduce(0) { $0 << 8 | Int($1) }
            let type = (head[4] >> 1) & 0x3F
            if (16...21).contains(type) { return true }
            guard length > 0 else { return false }
            offset += 4 + length
        }
        return false
    }
}
