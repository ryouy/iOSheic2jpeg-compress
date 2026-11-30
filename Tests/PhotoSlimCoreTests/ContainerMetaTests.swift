import Testing
import Foundation
@testable import PhotoSlimCore

@Suite("コンテナ別メタデータ")
struct ContainerMetaTests {
    @Test(arguments: [VideoContainer.mov, VideoContainer.mp4])
    func fileLevelMetadata(container: VideoContainer) async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.mov"), out = dir.appendingPathComponent("out.\(container.rawValue)")
        try await TestSupport.makeVideo(at: src, width: 320, height: 240, seconds: 1)
        let (info, _) = try await VideoInspector.inspect(url: src)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        var s = VideoSettings(mode: .preset(.light)); s.container = container
        let o = try await VideoCompressionService().compress(input: src, output: out, source: info, settings: s,
            metadata: .init(creationDate: date, latitude: 35.6812, longitude: 139.7671))
        let m = await VideoMetadataReader.read(url: out)
        #expect(o.kind == .encoded)
        #expect(MetadataCompare.sameDate(m.date, date))
        #expect(MetadataCompare.sameLocation(m.latitude, m.longitude, 35.6812, 139.7671))
    }
}
