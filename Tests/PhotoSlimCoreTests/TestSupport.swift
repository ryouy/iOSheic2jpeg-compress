import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import AVFoundation
import CoreVideo
@testable import PhotoSlimCore

enum TestSupport {
    static func tempDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("photoslim-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// ノイズ入り画像(圧縮しにくい)。orientation/GPS/日時付きで書き出す。
    static func makeJPEG(at url: URL, width: Int, height: Int, orientation: Int = 1,
                         gps: (Double, Double)? = nil, date: String? = "2024:05:06 07:08:09",
                         type: UTType = .jpeg, offset: String? = nil, camera: Bool = false, altitude: Double? = nil,
                         displayP3: Bool = false, flat: Bool = false) throws {
        let cs = displayP3 ? CGColorSpace(name: CGColorSpace.displayP3)! : CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var seed: UInt64 = 12345
        for i in stride(from: 0, to: pixels.count, by: 4) {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let x = (i / 4) % width, y = (i / 4) / width
            pixels[i] = UInt8(truncatingIfNeeded: (seed >> 33) ^ UInt64(x))
            pixels[i + 1] = UInt8(truncatingIfNeeded: (seed >> 40) ^ UInt64(y))
            pixels[i + 2] = UInt8(truncatingIfNeeded: seed >> 50)
            pixels[i + 3] = 255
            if flat {   // 滑らかなグラデーション(黒つぶれ/白飛びの検査用): 左端=黒、右端=白
                let g = UInt8(truncatingIfNeeded: x * 255 / max(width - 1, 1))
                pixels[i] = g; pixels[i + 1] = g; pixels[i + 2] = g
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                          space: cs, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        var props: [CFString: Any] = [kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: 0.98]
        var exif: [CFString: Any] = [:]
        if let date { exif[kCGImagePropertyExifDateTimeOriginal] = date }
        if let offset { exif[kCGImagePropertyExifOffsetTimeOriginal] = offset }
        if camera {
            exif[kCGImagePropertyExifISOSpeedRatings] = [200]; exif[kCGImagePropertyExifExposureTime] = 0.008
            exif[kCGImagePropertyExifFNumber] = 1.8; exif[kCGImagePropertyExifLensModel] = "Test Lens 6.9mm"
            exif[kCGImagePropertyExifFocalLength] = 6.9
            props[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFMake: "TestCam", kCGImagePropertyTIFFModel: "TC-1"]
        }
        if !exif.isEmpty { props[kCGImagePropertyExifDictionary] = exif }
        if let gps {
            props[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: abs(gps.0), kCGImagePropertyGPSLatitudeRef: gps.0 >= 0 ? "N" : "S",
                kCGImagePropertyGPSLongitude: abs(gps.1), kCGImagePropertyGPSLongitudeRef: gps.1 >= 0 ? "E" : "W",
            ].merging(altitude.map { [kCGImagePropertyGPSAltitude: abs($0), kCGImagePropertyGPSAltitudeRef: $0 < 0 ? 1 : 0] } ?? [:]) { a, _ in a }
        }
        let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        precondition(CGImageDestinationFinalize(dest))
    }

    static func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? -1
    }

    /// 合成動画(動くグラデーション+ノイズ)。無音/音声なし。
    static func makeVideo(at url: URL, width: Int, height: Int, seconds: Double, fps: Int = 30,
                          rotate90: Bool = false, bitrate: Int = 8_000_000, fast: Bool = false) async throws {
        try? FileManager.default.removeItem(at: url)
        let w = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitrate],
        ])
        if rotate90 { input.transform = CGAffineTransform(rotationAngle: .pi / 2).translatedBy(x: 0, y: -CGFloat(height)) }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        w.add(input)
        precondition(w.startWriting()); w.startSession(atSourceTime: .zero)
        let frames = Int(seconds * Double(fps))
        var seed: UInt64 = 99
        for f in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            let buf = pb!
            CVPixelBufferLockBaseAddress(buf, [])
            let base = CVPixelBufferGetBaseAddress(buf)!.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(buf)
            if fast {   // 大きい解像度用: 1行だけノイズを作り、行ごとにずらして複製(高速)
                var row = [UInt8](repeating: 0, count: width * 4)
                for x in 0..<width { seed = seed &* 6364136223846793005 &+ 1442695040888963407; row[x*4] = UInt8(truncatingIfNeeded: seed >> 56); row[x*4+1] = UInt8(truncatingIfNeeded: seed >> 48 + UInt64(f)); row[x*4+2] = UInt8(truncatingIfNeeded: seed >> 40); row[x*4+3] = 255 }
                row.withUnsafeBufferPointer { rp in for y in 0..<height { memcpy(base + y * stride, rp.baseAddress!.advanced(by: 0), width * 4); base[y * stride] = UInt8(truncatingIfNeeded: y + f) } }
            } else {
            for y in 0..<height { for x in 0..<width {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let o = y * stride + x * 4
                base[o] = UInt8(truncatingIfNeeded: x + f * 3 + Int(seed >> 60))
                base[o + 1] = UInt8(truncatingIfNeeded: y + f * 2)
                base[o + 2] = UInt8(truncatingIfNeeded: (x ^ y) + Int(seed >> 61))
                base[o + 3] = 255
            } }
            }
            CVPixelBufferUnlockBaseAddress(buf, [])
            adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        await w.finishWriting()
        precondition(w.status == .completed, "\(String(describing: w.error))")
    }
}

extension TestSupport {
    /// 映像のみのMOVに、指定秒数の正弦波音声を合成してMOVを作る(音声が映像より短い場合は同期ずれの検査用)。
    static func makeVideoWithAudio(at url: URL, width: Int = 480, height: Int = 270, videoSeconds: Double,
                                   audioSeconds: Double? = nil) async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let v = dir.appendingPathComponent("v.mov"), a = dir.appendingPathComponent("a.m4a")
        try await makeVideo(at: v, width: width, height: height, seconds: videoSeconds)
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        do {   // AVAudioFileは解放されるまでm4aを確定しないため、スコープで閉じる
            let file = try AVAudioFile(forWriting: a, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1])
            let frames = AVAudioFrameCount(44100 * (audioSeconds ?? videoSeconds))
            let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames)!
            buf.frameLength = frames
            for i in 0..<Int(frames) { buf.floatChannelData![0][i] = 0.3 * sinf(Float(i) * 2 * .pi * 440 / 44100) }
            try file.write(from: buf)
        }
        let comp = AVMutableComposition()
        let va = AVURLAsset(url: v), aa = AVURLAsset(url: a)
        let vt = try await va.loadTracks(withMediaType: .video)[0], at = try await aa.loadTracks(withMediaType: .audio)[0]
        let vd = try await va.load(.duration), ad = try await aa.load(.duration)
        try comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
            .insertTimeRange(CMTimeRange(start: .zero, duration: vd), of: vt, at: .zero)
        try comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
            .insertTimeRange(CMTimeRange(start: .zero, duration: min(ad, vd)), of: at, at: .zero)
        try? FileManager.default.removeItem(at: url)
        let ex = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough)!
        ex.outputURL = url; ex.outputFileType = .mov
        await ex.export()
        precondition(ex.status == .completed, "\(String(describing: ex.error))")
    }
}
