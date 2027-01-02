#!/usr/bin/env swift
// Draws the pictures that the mock printer's camera shows, and packs them with the codecs of this Mac:
//
//   swift ios/Printers/mock/make_pictures.swift
//
//   pictures.h264         30 pictures as H.264 (Annex B), of which every 10th can be decoded without the ones before it
//   pictures-small.h264   10 smaller ones
//   pictures.mjpeg        4 pictures as JPEG, one after the other
//
// Each picture has its number in the upper third, as five black or white squares with the highest bit on the left. Below is
// a texture, so that a picture is too large for one network packet, and red, green and blue at the bottom.
// The files are in git, because codecs write other bytes on every system.
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

// The height is not a multiple of 16, like 1080, so that the codec has to tell where the picture ends.
let width = 320, height = 180

/// BGRA, from the top down. A `scale` of 2 gives a picture of half the size.
func draw(_ number: Int, scale: Int = 1, into base: UnsafeMutablePointer<UInt8>, bytesPerRow: Int) {
    for line in 0..<height / scale {
        for column in 0..<width / scale {
            let x = column * scale, y = line * scale
            let color: (Int, Int, Int)
            if y < 60 {
                let bit = number >> (4 - x / 64) & 1
                color = bit == 1 ? (255, 255, 255) : (0, 0, 0)
            } else if y < 120 {
                // The same in every picture but for a bar that moves.
                let noise = (x / 4 &* 7919 &+ y / 4 &* 104_729) % 97
                let isBar = (x + 320 - number * 10) % 320 < 20
                color = isBar ? (255, 200, 0) : (60 + noise, 90 + noise, 120 + noise / 2)
            } else {
                color = x < 107 ? (255, 0, 0) : x < 214 ? (0, 255, 0) : (0, 0, 255)
            }
            let pixel = base + line * bytesPerRow + column * 4
            pixel[0] = UInt8(color.2); pixel[1] = UInt8(color.1); pixel[2] = UInt8(color.0); pixel[3] = 255
        }
    }
}

func check(_ status: OSStatus, _ what: String) {
    guard status == noErr else { fatalError("\(what): \(status)") }
}

let folder = URL(filePath: #filePath).deletingLastPathComponent()

// MARK: H.264

func encode(_ count: Int, scale: Int) -> Data {
    var video = Data()
    let start = Data([0, 0, 0, 1]), width = width / scale, height = height / scale
    var session: VTCompressionSession?
    check(VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
                                     imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session), "encoder")
    for (key, value) in [
        kVTCompressionPropertyKey_RealTime: false,
        kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
        kVTCompressionPropertyKey_AllowFrameReordering: false,
        kVTCompressionPropertyKey_MaxKeyFrameInterval: 10,
        kVTCompressionPropertyKey_AverageBitRate: 300_000,
        // The colours of screens. Without this, decoders guess.
        kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
        kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
        kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
    ] as [CFString: Any] { check(VTSessionSetProperty(session!, key: key, value: value as CFTypeRef), "\(key)") }

    for number in 0..<count {
        var pixels: CVPixelBuffer?
        check(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixels), "picture")
        CVPixelBufferLockBaseAddress(pixels!, [])
        draw(number, scale: scale, into: CVPixelBufferGetBaseAddress(pixels!)!.assumingMemoryBound(to: UInt8.self), bytesPerRow: CVPixelBufferGetBytesPerRow(pixels!))
        CVPixelBufferUnlockBaseAddress(pixels!, [])
        check(VTCompressionSessionEncodeFrame(session!, imageBuffer: pixels!, presentationTimeStamp: CMTime(value: Int64(number), timescale: 15), duration: .invalid,
                                              frameProperties: nil, infoFlagsOut: nil) { status, _, sample in
            check(status, "encoding")
            guard let sample, let format = sample.formatDescription, let data = try? sample.dataBuffer?.dataBytes() else { fatalError("no data") }
            let isDependent = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]])?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
            if !isDependent { for set in format.parameterSets { video += start + set } }
            var rest = data[...]
            while rest.count > 4 {
                let length = rest.prefix(4).reduce(0) { $0 << 8 | Int($1) }
                video += start + rest.dropFirst(4).prefix(length)
                rest = rest.dropFirst(4 + length)
            }
        }, "encoding")
        check(VTCompressionSessionCompleteFrames(session!, untilPresentationTimeStamp: .invalid), "encoding")
    }
    return video
}

try encode(30, scale: 1).write(to: folder.appending(path: "pictures.h264"))
try encode(10, scale: 2).write(to: folder.appending(path: "pictures-small.h264"))

// MARK: JPEG

var pictures = Data()
for number in 0..<4 {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    draw(number, into: context.data!.assumingMemoryBound(to: UInt8.self), bytesPerRow: context.bytesPerRow)
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { fatalError("JPEG") }
    pictures += data as Data
}
try pictures.write(to: folder.appending(path: "pictures.mjpeg"))
