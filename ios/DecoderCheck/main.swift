// Runs on the build machine: compresses a red/blue test video like the glasses do
// and checks that HEVCFrameDecoder turns it back into the right pictures.
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

let width = 504
let height = 896

func fail(_ message: String) -> Never {
    print("FAILED: \(message)")
    exit(1)
}

func testFrame() -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
    guard let buffer else { fail("no pixel buffer") }
    CVPixelBufferLockBaseAddress(buffer, [])
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
    for y in 0..<height {
        for x in 0..<width {
            let p = base + y * rowBytes + x * 4
            let left = x < width / 2
            p[0] = left ? 0 : 230; p[1] = 0; p[2] = left ? 230 : 0; p[3] = 255
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    return buffer
}

var encoder: VTCompressionSession?
let created = VTCompressionSessionCreate(
    allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_HEVC,
    encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
    outputCallback: nil, refcon: nil, compressionSessionOut: &encoder
)
guard created == noErr, let encoder else {
    print("SKIPPED: this machine cannot create HEVC video (\(created))")
    exit(0)
}
VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)

var samples: [CMSampleBuffer] = []
let lock = NSLock()
for index in 0..<15 {
    let status = VTCompressionSessionEncodeFrame(
        encoder, imageBuffer: testFrame(), presentationTimeStamp: CMTime(value: CMTimeValue(index), timescale: 15),
        duration: .invalid, frameProperties: nil, infoFlagsOut: nil
    ) { status, _, sample in
        guard status == noErr, let sample else { return }
        lock.lock(); samples.append(sample); lock.unlock()
    }
    if status != noErr { fail("encode \(status)") }
}
VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid)
guard samples.count > 5 else {
    print("SKIPPED: this machine delivered only \(samples.count) compressed frames")
    exit(0)
}

let decoder = HEVCFrameDecoder()
let images = samples.compactMap { decoder.decode($0) }
guard images.count == samples.count else { fail("only \(images.count) of \(samples.count) frames readable") }
guard let last = images.last, last.width == width, last.height == height else { fail("wrong size") }

var pixels = [UInt8](repeating: 0, count: width * height * 4)
pixels.withUnsafeMutableBytes { raw in
    let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    context?.draw(last, in: CGRect(x: 0, y: 0, width: width, height: height))
}
func color(_ x: Int) -> (red: UInt8, blue: UInt8) {
    let p = (height / 2 * width + x) * 4
    return (pixels[p], pixels[p + 2])
}
let left = color(width / 4), right = color(width * 3 / 4)
guard left.red > 150, left.blue < 90, right.blue > 150, right.red < 90 else { fail("wrong colors \(left) \(right)") }

// Joining in the middle of the video: wait for a complete picture instead of showing garbage
let late = HEVCFrameDecoder()
guard late.decode(samples[1]) == nil else { fail("picture without a keyframe") }
guard late.decode(samples[0]) != nil else { fail("keyframe not readable") }

print("OK: \(images.count) frames unpacked, size and colors correct")
