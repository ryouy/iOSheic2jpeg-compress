import Testing
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PhotoSlimCore

@Suite struct PNGTests {
    /// RGBAのPNGを作る。transparentCorner=true なら左上に半透明領域を入れる。
    static func makePNG(at url: URL, w: Int, h: Int, transparentCorner: Bool) throws {
        var px = [UInt8](repeating: 255, count: w * h * 4)
        var seed: UInt64 = 99
        for i in stride(from: 0, to: px.count, by: 4) {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            px[i] = UInt8(truncatingIfNeeded: seed >> 33); px[i + 1] = UInt8(truncatingIfNeeded: seed >> 41)
            px[i + 2] = UInt8(truncatingIfNeeded: seed >> 49)
            let x = (i / 4) % w, y = (i / 4) / w
            if transparentCorner && x < w / 4 && y < h / 4 { px[i] = 0; px[i + 1] = 0; px[i + 2] = 0; px[i + 3] = 0 }
        }
        let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                          provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        precondition(CGImageDestinationFinalize(dest))
    }

    @Test func opaquePNGWithAlphaChannelCompressesToJPEG() throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.png"), out = dir.appendingPathComponent("out.jpg")
        try Self.makePNG(at: src, w: 1600, h: 1200, transparentCorner: false)
        let before = TestSupport.fileSize(src)
        #expect(before > 1_000_000)
        let req = ImageEncodeRequest(input: src, output: out, outputType: .jpeg,
                                     settings: PhotoSettings(mode: .compressOnly, targetBytes: 500_000))
        guard case .encoded(let r) = try ImageIOCompressor().encode(req) else { Issue.record("unreachable"); return }
        #expect(r.bytes <= 500_000 && r.bytes < before)
        let v = ImageVerifier.verify(output: out, expectedType: .jpeg, limit: 500_000, enforceLimit: true)
        #expect(v.decodable && v.sizeWithinLimit)
    }

    @Test func opaquePNGConvertsToHEIC() throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.png"), out = dir.appendingPathComponent("out.heic")
        try Self.makePNG(at: src, w: 800, h: 600, transparentCorner: false)
        let req = ImageEncodeRequest(input: src, output: out, outputType: .heic, settings: PhotoSettings(mode: .convertOnly))
        guard case .encoded = try ImageIOCompressor().encode(req) else { Issue.record("not encoded"); return }
        #expect(ImageVerifier.verify(output: out, expectedType: .heic, limit: nil, enforceLimit: false).decodable)
    }

    @Test func transparentPNGIsRejectedNotFlattened() throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("t.png"), out = dir.appendingPathComponent("t.jpg")
        try Self.makePNG(at: src, w: 800, h: 600, transparentCorner: true)
        let req = ImageEncodeRequest(input: src, output: out, outputType: .jpeg, settings: PhotoSettings(mode: .convertOnly))
        #expect(throws: PipelineError.self) { try ImageIOCompressor().encode(req) }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }
}
