import Testing
import Foundation
import ImageIO
import UniformTypeIdentifiers
import AVFoundation
import CoreLocation
@testable import PhotoSlimCore

@Suite("エンコーダ統合(実ImageIO/AVFoundation)")
struct EngineTests {
    let tokyo = (35.6812, 139.7671)

    @Test func jpegCompressesUnderOneMBKeepsMetadata() throws {   // T01/T04相当
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.jpg"), out = dir.appendingPathComponent("out.jpg")
        try TestSupport.makeJPEG(at: src, width: 2400, height: 1600, gps: tokyo)
        #expect(TestSupport.fileSize(src) > 1_000_000)
        let req = ImageEncodeRequest(input: src, output: out, outputType: .jpeg,
                                     settings: PhotoSettings(mode: .compressOnly, targetBytes: 1_000_000))
        guard case .encoded(let r) = try ImageIOCompressor().encode(req) else { Issue.record("unreachable"); return }
        #expect(r.bytes <= 1_000_000)
        #expect(TestSupport.fileSize(out) == r.bytes)
        let v = ImageVerifier.verify(output: out, expectedType: .jpeg, limit: 1_000_000, enforceLimit: true)
        #expect(v.decodable && v.sizeWithinLimit && v.orientationOK)
        let md = try #require(ImageMetadata.read(url: out))
        #expect(abs((md.latitude ?? 0) - tokyo.0) < 1e-4 && abs((md.longitude ?? 0) - tokyo.1) < 1e-4)
        #expect(md.exifDate == ImageMetadata.exifDateFormatter.date(from: "2024:05:06 07:08:09"))
    }

    @Test func keepOffStripsGPSAndDateButNeverInvents() throws {   // T05
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.jpg"), out = dir.appendingPathComponent("out.jpg")
        try TestSupport.makeJPEG(at: src, width: 800, height: 600, gps: tokyo)
        _ = try ImageIOCompressor().encode(ImageEncodeRequest(
            input: src, output: out, outputType: .jpeg, settings: PhotoSettings(mode: .convertOnly),
            keepDate: false, keepLocation: false))
        let md = try #require(ImageMetadata.read(url: out))
        #expect(!md.hasGPS); #expect(md.exifDate == nil)

        // 元にGPSなし + 保持ON → 捏造しない
        let src2 = dir.appendingPathComponent("in2.jpg"), out2 = dir.appendingPathComponent("out2.jpg")
        try TestSupport.makeJPEG(at: src2, width: 800, height: 600, gps: nil, date: nil)
        _ = try ImageIOCompressor().encode(ImageEncodeRequest(input: src2, output: out2, outputType: .jpeg,
                                                              settings: PhotoSettings(mode: .convertOnly)))
        let md2 = try #require(ImageMetadata.read(url: out2))
        #expect(!md2.hasGPS); #expect(md2.exifDate == nil)
    }

    @Test func overridesFromPHAssetTakePriority() throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.jpg"), out = dir.appendingPathComponent("out.jpg")
        try TestSupport.makeJPEG(at: src, width: 800, height: 600, gps: (10, 20))
        let d = Date(timeIntervalSince1970: 1_700_000_000)
        _ = try ImageIOCompressor().encode(ImageEncodeRequest(
            input: src, output: out, outputType: .jpeg, settings: PhotoSettings(mode: .convertOnly),
            overrides: MetadataOverrides(creationDate: d, location: CLLocationCoordinate2D(latitude: -33.5, longitude: 151.25))))
        let md = try #require(ImageMetadata.read(url: out))
        #expect(abs((md.latitude ?? 0) + 33.5) < 1e-4 && abs((md.longitude ?? 0) - 151.25) < 1e-4)
        #expect(abs((md.exifDate ?? .distantPast).timeIntervalSince(d)) < 1)   // 秒精度
    }

    @Test func orientationAppliedToPixelsNotDoubled() throws {   // T06
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.jpg"), out = dir.appendingPathComponent("out.jpg")
        try TestSupport.makeJPEG(at: src, width: 1200, height: 800, orientation: 6)   // 表示は縦(800x1200)
        _ = try ImageIOCompressor().encode(ImageEncodeRequest(input: src, output: out, outputType: .jpeg,
                                                              settings: PhotoSettings(mode: .convertOnly)))
        let md = try #require(ImageMetadata.read(url: out))
        #expect(md.orientation == 1)
        #expect(md.pixelWidth == 800 && md.pixelHeight == 1200)   // 実画素が縦向き
    }

    @Test func unreachableWhenTargetImpossible() throws {   // T10
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.jpg"), out = dir.appendingPathComponent("out.jpg")
        try TestSupport.makeJPEG(at: src, width: 2000, height: 1500)
        let o = try ImageIOCompressor().encode(ImageEncodeRequest(
            input: src, output: out, outputType: .jpeg, settings: PhotoSettings(mode: .compressOnly, targetBytes: 2_000)))
        guard case .unreachable = o else { Issue.record("expected unreachable"); return }
        #expect(!FileManager.default.fileExists(atPath: out.path))   // 保存対象を残さない
    }

    @Test func downscalesWhenQualityAloneInsufficient() throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.jpg"), out = dir.appendingPathComponent("out.jpg")
        try TestSupport.makeJPEG(at: src, width: 3000, height: 2000)
        guard case .encoded(let r) = try ImageIOCompressor().encode(ImageEncodeRequest(
            input: src, output: out, outputType: .jpeg, settings: PhotoSettings(mode: .compressOnly, targetBytes: 300_000)))
        else { Issue.record("unreachable"); return }
        #expect(r.bytes <= 300_000)
        #expect(max(r.width, r.height) < 3000 && max(r.width, r.height) >= 640)
        #expect(abs(Double(r.width) / Double(r.height) - 1.5) < 0.01)   // 縦横比保持
    }

    @Test func heicToJPEG() throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.heic"), out = dir.appendingPathComponent("out.jpg")
        do { try TestSupport.makeJPEG(at: src, width: 2000, height: 1500, gps: tokyo, type: .heic) }
        catch { return }   // HEICエンコーダ非対応環境ではスキップ
        guard case .encoded(let r) = try ImageIOCompressor().encode(ImageEncodeRequest(
            input: src, output: out, outputType: .jpeg, settings: PhotoSettings(mode: .convertAndCompress, targetBytes: 1_000_000)))
        else { Issue.record("unreachable"); return }
        #expect(r.bytes <= 1_000_000)
        #expect(ImageVerifier.verify(output: out, expectedType: .jpeg, limit: 1_000_000, enforceLimit: true).decodable)
        #expect(ImageMetadata.read(url: out)?.hasGPS == true)
    }

    // MARK: 動画

    @Test func videoReductionHalvesSize() async throws {   // T08
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.mov"), out = dir.appendingPathComponent("out.mp4")
        try await TestSupport.makeVideo(at: src, width: 640, height: 360, seconds: 3)
        let (info, special) = try await VideoInspector.inspect(url: src)
        #expect(special == nil && info.duration > 2.9 && !info.hasAudio)
        let svc = VideoCompressionService()
        let o = try await svc.compress(input: src, output: out, source: info,
                                       settings: VideoSettings(mode: .reduction(percent: 50)),
                                       metadata: VideoMetadataOverrides(creationDate: Date(timeIntervalSince1970: 1_700_000_000),
                                                                        latitude: 35.68, longitude: 139.76))
        #expect(o.kind == .encoded)
        #expect(o.bytes <= info.bytes / 2)
        #expect(TestSupport.fileSize(out) == o.bytes)
        let v = try #require(o.verification)
        #expect(v.decodable && v.sizeWithinLimit && v.durationOK == true && v.audioOK == true && v.orientationOK)
    }

    @Test func videoTargetSizeAndPortraitKeepsOrientation() async throws {   // T07/T09
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.mov"), out = dir.appendingPathComponent("out.mp4")
        try await TestSupport.makeVideo(at: src, width: 640, height: 360, seconds: 3, rotate90: true)
        let (info, _) = try await VideoInspector.inspect(url: src)
        #expect(info.displayHeight > info.displayWidth)   // 縦動画
        let target: Int64 = 400_000
        let o = try await VideoCompressionService().compress(input: src, output: out, source: info,
            settings: VideoSettings(mode: .targetSize(bytes: target)), metadata: .init())
        #expect(o.kind == .encoded, "kind=\(o.kind) bytes=\(o.bytes) attempts=\(o.attempts)")
        #expect(o.bytes <= target)
        #expect(o.attempts <= 4)
        let v = try #require(o.verification)
        #expect(v.orientationOK && v.durationOK == true)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("none").path))
    }

    @Test func videoUnreachableLeavesNoOutput() async throws {   // T10
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.mov"), out = dir.appendingPathComponent("out.mp4")
        try await TestSupport.makeVideo(at: src, width: 640, height: 360, seconds: 2)
        let (info, _) = try await VideoInspector.inspect(url: src)
        let o = try await VideoCompressionService().compress(input: src, output: out, source: info,
            settings: VideoSettings(mode: .targetSize(bytes: 2_000)), metadata: .init())
        #expect(o.kind == .unreachable)
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    @Test func videoCancellation() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.mov"), out = dir.appendingPathComponent("out.mp4")
        try await TestSupport.makeVideo(at: src, width: 1280, height: 720, seconds: 6)
        let (info, _) = try await VideoInspector.inspect(url: src)
        let task = Task { try await VideoCompressionService().compress(input: src, output: out, source: info,
            settings: VideoSettings(mode: .reduction(percent: 50)), metadata: .init()) }
        task.cancel()
        do { _ = try await task.value; Issue.record("should be cancelled") }
        catch { #expect(error as? PipelineError == .cancelled || error is CancellationError) }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }
}
