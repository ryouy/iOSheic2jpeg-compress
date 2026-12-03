import SwiftUI
#if canImport(Photos)
import Photos
#endif
import PhotoSlimCore
#if canImport(UIKit)
import UIKit
#if canImport(PhotosUI)
import PhotosUI
#endif
#endif

/// 既定の圧縮条件(UserDefaultsに保存)。
@MainActor
final class DefaultsStore: ObservableObject {
    private let key = "compressionSettings.v1"
    @Published var settings: CompressionSettings { didSet { save() } }
    @Published var language: AppLanguage {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: "appLanguage"); LanguageStore.apply(language) }
    }
    @Published var keepScreenAwake: Bool { didSet { UserDefaults.standard.set(keepScreenAwake, forKey: "keepScreenAwake") } }

    init() {
        if let d = UserDefaults.standard.data(forKey: key), let s = try? JSONDecoder().decode(CompressionSettings.self, from: d) {
            settings = s
        } else { settings = .default }
        keepScreenAwake = UserDefaults.standard.bool(forKey: "keepScreenAwake")
        language = AppLanguage(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "") ?? .system
        LanguageStore.apply(language)
    }
    private func save() {
        if let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: key) }
    }
}

/// 依存関係の集約。UIはMainActor、処理はJobRunner(actor)で排他制御。
@MainActor
public final class AppEnvironment: ObservableObject {
    let library: PhotoLibraryProviding
    let store: JobStore
    let workspace: TempWorkspace
    let outputs: OutputStore
    let sizeCache: SizeCache
    let runner: JobRunner
    let defaults = DefaultsStore()
    let thumbnails: ThumbnailLoader
    let coordinator: JobCoordinator

    public init(library: PhotoLibraryProviding, store: JobStore, workspace: TempWorkspace, sizeCache: SizeCache,
                outputs: OutputStore = OutputStore(), governor: ProcessingGovernor = NoGovernor()) {
        self.library = library; self.store = store; self.workspace = workspace; self.sizeCache = sizeCache
        self.outputs = outputs
        let deps = JobRunnerDependencies(library: library, store: store, workspace: workspace, outputs: outputs, governor: governor)
        runner = JobRunner(deps)
        thumbnails = ThumbnailLoader(library: library)
        coordinator = JobCoordinator(runner: runner, library: library, store: store, outputs: outputs, workspace: workspace)
        #if canImport(UIKit)
        // メモリ警告: 表示用キャッシュを即座に解放(処理中の原本は都度ファイルで扱うため保持しない)
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.thumbnails.clear() }
        }
        #endif
    }

    #if canImport(Photos)
    /// 実機/シミュレータ用の本番構成。
    public static func live() -> AppEnvironment {
        let support = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true)) ?? FileManager.default.temporaryDirectory
        let base = support.appendingPathComponent("PhotoSlim", isDirectory: true)
        let cache = SizeCache(url: base.appendingPathComponent("sizes.json"))
        let ws = TempWorkspace()
        // 起動時: 前回の未使用一時ファイルを削除し、中断ジョブを復旧状態にする
        ws.removeAll()
        let store = JobStore(directory: base.appendingPathComponent("jobs", isDirectory: true))
        Task { await store.recoverInterrupted() }
        return AppEnvironment(library: PhotoKitLibrary(sizeCache: cache), store: store, workspace: ws, sizeCache: cache,
                              governor: SystemGovernor())
    }
    #endif
}

/// サムネイル読み込み(NSCacheでメモリ上限を持つ)。原本・フル解像度は保持しない。
@MainActor
final class ThumbnailLoader {
    private let library: PhotoLibraryProviding
    private let cache = NSCache<NSString, CGImageBox>()
    final class CGImageBox { let image: CGImage; init(_ i: CGImage) { image = i } }

    init(library: PhotoLibraryProviding) {
        self.library = library
        cache.countLimit = 600
        cache.totalCostLimit = 64 * 1024 * 1024
    }

    func clear() { cache.removeAllObjects() }

    func image(for id: String, side: CGFloat) async -> CGImage? {
        let key = "\(id)@\(Int(side))" as NSString
        if let c = cache.object(forKey: key) { return c.image }
        guard let img = await library.thumbnail(for: id, pixelSize: CGSize(width: side, height: side)) else { return nil }
        cache.setObject(CGImageBox(img), forKey: key, cost: img.bytesPerRow * img.height)
        return img
    }
}

@MainActor
func openSystemSettings() {
    #if canImport(UIKit)
    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    #endif
}

@MainActor
func presentLimitedPicker() {
    #if canImport(UIKit) && canImport(Photos)
    guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
          let root = scene.keyWindow?.rootViewController else { return }
    var top = root
    while let p = top.presentedViewController { top = p }
    PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top)
    #endif
}

/// iOS標準の共有シート(複数ファイル可)。完了/キャンセル時にcompletionを呼ぶ。
@MainActor
func presentShareSheet(_ urls: [URL], completion: @escaping () -> Void = {}) {
    #if canImport(UIKit)
    guard !urls.isEmpty,
          let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
          let root = scene.keyWindow?.rootViewController else { completion(); return }
    var top = root
    while let p = top.presentedViewController { top = p }
    let vc = UIActivityViewController(activityItems: urls, applicationActivities: nil)
    vc.completionWithItemsHandler = { _, _, _, _ in completion() }
    vc.popoverPresentationController?.sourceView = top.view
    top.present(vc, animated: true)
    #else
    completion()
    #endif
}
