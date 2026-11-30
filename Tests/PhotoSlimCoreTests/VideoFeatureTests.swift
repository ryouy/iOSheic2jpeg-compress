import Testing
import Foundation
import AVFoundation
@testable import PhotoSlimCore

@Suite("動画: モード・音声同期・4K60・長時間")
struct VideoFeatureTests {
    @Test func autoModeKeepsResolutionAndFpsAndIsSmaller() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.mov"), out = dir.appendingPathComponent("out.mp4")
        try await TestSupport.makeVideo(at: src, width: 640, height: 360, seconds: 3, bitrate: 12_000_000)
        let (info, _) = try await VideoInspector.inspect(url: src)
        let o = try await VideoCompressionService().compress(input: src, output: out, source: info, settings: VideoSettings(mode: .auto), metadata: .init())
        #expect(o.kind == .encoded && o.bytes < info.bytes)
        let p = try #require(o.params)
        #expect(p.outputWidth == 640 && p.outputHeight == 360)          // 解像度維持・アップスケールなし
        #expect(abs(p.frameRate - info.frameRate) < 1)
    }

    @Test func convertOnlyRemuxesWithoutReencodingAndKeepsMetadata() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.mov"), out = dir.appendingPathComponent("out.mp4")
        try await TestSupport.makeVideoWithAudio(at: src, videoSeconds: 2)
        let (info, _) = try await VideoInspector.inspect(url: src)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        var s = VideoSettings(mode: .convertOnly); s.container = .mp4
        let o = try await VideoCompressionService().compress(input: src, output: out, source: info, settings: s,
                                                             metadata: .init(creationDate: date, latitude: 35.6812, longitude: 139.7671))
        #expect(o.kind == .encoded && o.passthrough)                          // 再エンコードなし
        #expect(abs(Double(o.bytes) - Double(info.bytes)) / Double(info.bytes) < 0.2)   // 容量はほぼ同じ(画質劣化なし)
        let a = try #require(await MediaFileInfo.read(url: src, kind: .video)), b = try #require(await MediaFileInfo.read(url: out, kind: .video))
        #expect(b.formatName == "MP4" && b.codec == a.codec && b.width == a.width && b.height == a.height)
        #expect(b.hasAudio == true && abs((b.duration ?? 0) - (a.duration ?? 0)) < 0.1)
        #expect(MetadataCompare.sameDate(b.creationDate, date) && MetadataCompare.sameLocation(b.latitude, b.longitude, 35.6812, 139.7671))
        let r = ComparisonReport.make(original: a, processed: b, keepDate: true, keepLocation: true)
        #expect(!r.dimensionsChanged && !r.fpsChanged && r.hdr == .none)
        #expect(o.verification?.audioOK == true && o.verification?.durationOK == true)
    }

    @Test func audioSyncIsPreservedByCompression() async throws {   // T19(macOS上の自動確認分)
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.mov"), out = dir.appendingPathComponent("out.mp4")
        try await TestSupport.makeVideoWithAudio(at: src, videoSeconds: 3)
        let (info, _) = try await VideoInspector.inspect(url: src)
        #expect(info.hasAudio)
        let o = try await VideoCompressionService().compress(input: src, output: out, source: info,
                                                             settings: VideoSettings(mode: .reduction(percent: 50)), metadata: .init())
        #expect(o.kind == .encoded)
        let v = try #require(o.verification)
        #expect(v.audioOK == true && v.durationOK == true)
        // 音声・映像トラックの開始/終了が近い
        let asset = AVURLAsset(url: out)
        let vt = try await asset.loadTracks(withMediaType: .video)[0].load(.timeRange), at = try await asset.loadTracks(withMediaType: .audio)[0].load(.timeRange)
        #expect(abs(vt.start.seconds - at.start.seconds) < VideoVerifier.syncTolerance)
        #expect(abs(vt.end.seconds - at.end.seconds) < VideoVerifier.syncTolerance)
    }

    @Test func verifierDetectsAudioDesync() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let bad = dir.appendingPathComponent("bad.mov")
        try await TestSupport.makeVideoWithAudio(at: bad, videoSeconds: 3, audioSeconds: 1)   // 音声が途中で終わる
        let (info, _) = try await VideoInspector.inspect(url: bad)
        let v = await VideoVerifier.verify(output: bad, source: info, params: nil, limit: nil, expectAudio: true)
        #expect(v.audioOK == false)
    }

    @Test func fourKSixtyFpsAutoModeKeepsResolutionAndFrameRate() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.mov"), out = dir.appendingPathComponent("out.mp4")
        try await TestSupport.makeVideo(at: src, width: 3840, height: 2160, seconds: 1, fps: 60, bitrate: 60_000_000, fast: true)
        let (info, special) = try await VideoInspector.inspect(url: src)
        #expect(special == nil && info.displayWidth == 3840 && abs(info.frameRate - 60) < 1)
        let o = try await VideoCompressionService().compress(input: src, output: out, source: info, settings: VideoSettings(mode: .auto), metadata: .init())
        #expect(o.kind == .encoded, "kind=\(o.kind) bytes=\(o.bytes)")
        #expect(o.bytes < info.bytes)
        let b = try #require(await MediaFileInfo.read(url: out, kind: .video))
        #expect(b.width == 3840 && b.height == 2160)                 // 4K維持
        #expect(abs((b.frameRate ?? 0) - 60) < 1)                    // 60fps維持
    }

    @Test func fourKSixtyFpsFixedResolutionIsNotSilentlyDowngraded() async throws {
        // 合成素材は低ビットレート(約19Mbps)。50%削減は4K60の品質下限(約12Mbps)を割る。
        // 解像度の自動引き下げを許可しない場合は、無理に圧縮せず未達にする(無断の画質低下をしない)。
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.mov"), out = dir.appendingPathComponent("out.mp4")
        try await TestSupport.makeVideo(at: src, width: 3840, height: 2160, seconds: 1, fps: 60, bitrate: 60_000_000, fast: true)
        let (info, _) = try await VideoInspector.inspect(url: src)
        var s = VideoSettings(mode: .reduction(percent: 50)); s.allowAutoDownscale = false
        let o = try await VideoCompressionService().compress(input: src, output: out, source: info, settings: s, metadata: .init())
        #expect(o.kind == .unreachable)
        #expect(!FileManager.default.fileExists(atPath: out.path))
        // 許可すれば段階的に解像度を下げて達成する(FPSは維持)
        s.allowAutoDownscale = true
        let o2 = try await VideoCompressionService().compress(input: src, output: out, source: info, settings: s, metadata: .init())
        #expect(o2.kind == .encoded && o2.bytes <= info.bytes / 2)
        #expect(abs((o2.params?.frameRate ?? 0) - 60) < 1 && (o2.params?.outputWidth ?? 9999) < 3840)
    }

    @Test func frameRateCapDropsFramesWhenRequested() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.mov"), out = dir.appendingPathComponent("out.mp4")
        try await TestSupport.makeVideo(at: src, width: 640, height: 360, seconds: 2, fps: 60, bitrate: 10_000_000)
        let (info, _) = try await VideoInspector.inspect(url: src)
        var s = VideoSettings(mode: .reduction(percent: 50)); s.frameRateCap = .fps30
        let o = try await VideoCompressionService().compress(input: src, output: out, source: info, settings: s, metadata: .init())
        #expect(o.kind == .encoded)
        let b = try #require(await MediaFileInfo.read(url: out, kind: .video))
        #expect(abs((b.frameRate ?? 0) - 30) < 3 && abs((b.duration ?? 0) - 2) < 0.1)   // FPSのみ下げ、尺は維持
    }

    @Test func longHugeVideoBudgetMath() {   // 長時間・大容量: 実ファイルは未テスト(計算のみ)
        let src = VideoSourceInfo(displayWidth: 3840, displayHeight: 2160, duration: 2 * 3600, frameRate: 60, hasAudio: true,
                                  bytes: 90_000_000_000, estimatedVideoBitrate: 100_000_000)
        var pl = VideoPlanner.Planner(source: src, settings: VideoSettings(mode: .reduction(percent: 50)))
        guard case .params(let p) = pl.initial() else { Issue.record("unreachable"); return }
        #expect(p.videoBitrate > 0 && p.videoBitrate < 100_000_000)
        // 目標容量から計算した総ビット量が目標を超えない
        let total = Double(p.videoBitrate + p.audioBitrate) * src.duration / 8
        #expect(total <= 45_000_000_000 * 1.0)
        // 2時間を50MBに: 達成不能を圧縮前に検出
        var tiny = VideoPlanner.Planner(source: src, settings: VideoSettings(mode: .targetSize(bytes: 50_000_000)))
        #expect(tiny.initial() == .unreachable(reason: "belowQualityFloor"))
    }

    @Test func cancellationRightAfterEncodeStartsLeavesNoOutput() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.mov"), out = dir.appendingPathComponent("out.mp4")
        try await TestSupport.makeVideo(at: src, width: 640, height: 360, seconds: 5)
        let (info, _) = try await VideoInspector.inspect(url: src)
        let holder = Box<Task<VideoCompressionOutcome, Error>?>(nil)
        let task = Task { () -> VideoCompressionOutcome in
            try await VideoCompressionService().compress(input: src, output: out, source: info,
                settings: VideoSettings(mode: .reduction(percent: 50)), metadata: .init()) { _ in holder.value?.cancel() }   // エンコード開始直前に取り消し
        }
        holder.mutate { $0 = task }
        do { _ = try await task.value; Issue.record("should be cancelled") }
        catch { #expect(error as? PipelineError == .cancelled || error is CancellationError) }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }
}
