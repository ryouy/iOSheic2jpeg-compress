import SwiftUI
import PhotoSlimCore

struct LibraryView: View {
    @EnvironmentObject var env: AppEnvironment
    @StateObject private var vm: LibraryViewModel
    @State private var showSettingsSheet = false
    @State private var pendingTargets: [MediaAsset] = []
    @State private var detailID: String?

    init(env: AppEnvironment) { _vm = StateObject(wrappedValue: LibraryViewModel(env: env)) }

    var body: some View {
        NavigationStack {
            Group {
                switch vm.authorization {
                case .notDetermined: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                case .denied, .restricted: PermissionDeniedView(state: vm.authorization)
                case .authorized, .limited: content
                }
            }
            .navigationTitle(navTitle)
            .toolbar { toolbarContent }
            // 選択中は純正どおりタブバーを隠して下部ツールバーを出す
            .tabBarHidden(vm.isSelecting)
            .navigationDestination(item: $detailID) { id in
                AssetPager(startID: id, vm: vm) { compressOne($0) }
            }
        }
        .task { await vm.start() }
        .sheet(isPresented: $showSettingsSheet) {
            CompressionSettingsSheet(targets: pendingTargets, initial: env.defaults.settings) { settings in
                showSettingsSheet = false
                env.defaults.settings = settings        // 次回も同じ設定で素早く実行できる
                env.coordinator.keepScreenAwake = env.defaults.keepScreenAwake
                env.coordinator.start(assets: pendingTargets, settings: settings)
            }
        }
    }

    private var navTitle: String {
        guard vm.isSelecting else { return loc("tab.library") }
        return vm.selection.isEmpty ? loc("select.title") : loc("select.count", vm.selection.count)
    }

    private func compress(_ ids: [String]) {
        Task {
            let t = await vm.targets(ids: ids)
            pendingTargets = t
            showSettingsSheet = !t.isEmpty
        }
    }
    private func compressOne(_ id: String) { compress([id]) }

    // MARK: 本体

    private var content: some View {
        VStack(spacing: 0) {
            if vm.authorization == .limited { LimitedBanner() }
            if vm.visibleIDs.isEmpty { emptyState } else { grid }
        }
        .overlay(alignment: .bottom) { if !vm.isSelecting { typeSwitcher } }
    }

    /// 純正の「年/月/日/すべて」のような、下部に浮かぶカプセル型の切替。
    private var typeSwitcher: some View {
        HStack(spacing: 0) {
            ForEach([(LibraryTypeFilter.photos, "type.photos"), (.videos, "type.videos"), (.all, "type.all")], id: \.0) { t, key in
                Button { vm.query.type = t } label: {
                    Text(loc(key)).font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .foregroundStyle(vm.query.type == t ? Color.primary : Color.secondary)
                        .background { if vm.query.type == t { Capsule().fill(Color.primary.opacity(0.12)) } }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .padding(.bottom, 10)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: vm.filters.isActive ? "line.3.horizontal.decrease.circle" : "photo.on.rectangle")
                .font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(vm.isIndexing && vm.filters.isActive ? loc("library.indexing") : loc("library.empty"))
                .foregroundStyle(.secondary)
            Spacer()
        }.frame(maxWidth: .infinity)
    }

    /// 純正の写真アプリに倣い、1pt間隔の正方形グリッド。件数・容量は末尾に1行で表示(高さ固定で再計測時にずれない)。
    private var grid: some View {
        GeometryReader { geo in
            let spacing: CGFloat = 1
            let side = floor((geo.size.width - spacing * 2) / 3)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: spacing), count: 3), spacing: spacing) {
                    ForEach(vm.visibleIDs, id: \.self) { id in
                        AssetCell(id: id, side: side, asset: vm.asset(id), selecting: vm.isSelecting,
                                  selected: vm.selection.contains(id))
                            .onTapGesture {
                                if vm.isSelecting { vm.toggle(id) } else { detailID = id }
                            }
                    }
                }
                SummaryFooter(vm: vm)
                Color.clear.frame(height: 56)   // 浮かぶ切替の分の余白
            }
        }
    }

    // MARK: ツールバー

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if vm.isSelecting {
            ToolbarItem(placement: .cancellationAction) {
                Button(vm.selection.count == vm.visibleIDs.count ? loc("action.clearSelectionShort") : loc("action.selectAllShort")) {
                    vm.selection.count == vm.visibleIDs.count ? vm.clearSelection() : vm.selectAllVisible()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(loc("action.cancel")) { vm.endSelecting() }
            }
            ToolbarItem(placement: .bottomBarCompat) {
                Button { compress(Array(vm.selection)) } label: {
                    Label(loc("action.compress"), systemImage: "arrow.down.right.and.arrow.up.left")
                }
                .disabled(vm.selection.isEmpty || env.coordinator.isRunning)
            }
        } else {
            ToolbarItem(placement: .primaryAction) {
                Button(loc("action.select")) { vm.isSelecting = true }.disabled(!vm.authorization.canRead)
            }
            ToolbarItem(placement: .primaryAction) { filterMenu }
        }
    }

    private var filterMenu: some View {
        Menu {
            Menu(loc("menu.album")) {
                Button { vm.query.albumID = nil } label: { check(loc("album.all"), vm.query.albumID == nil) }
                ForEach(vm.albums) { a in
                    Button { vm.query.albumID = a.id } label: { check("\(a.title) (\(a.count))", vm.query.albumID == a.id) }
                }
            }
            Menu(loc("menu.sort")) {
                Button { vm.query.sort = .newest } label: { check(loc("sort.newest"), vm.query.sort == .newest) }
                Button { vm.query.sort = .oldest } label: { check(loc("sort.oldest"), vm.query.sort == .oldest) }
                Button { vm.query.sort = .size; vm.applyFilters() } label: { check(loc("sort.size"), vm.query.sort == .size) }
            }
            Menu(loc("menu.filter")) {
                Toggle("HEIC", isOn: formatBinding(.heic))
                Toggle("JPEG", isOn: formatBinding(.jpeg))
                Toggle("PNG", isOn: formatBinding(.png))
                Menu(loc("filter.minSizeMenu")) {
                    Button(loc("filter.none")) { vm.filters.minSizeMB = nil }
                    ForEach([1.0, 5.0, 10.0, 50.0, 100.0], id: \.self) { mb in
                        Button(loc("filter.minSize", mb)) { vm.filters.minSizeMB = mb }
                    }
                }
                Toggle(loc("filter.unprocessed"), isOn: Binding(get: { vm.filters.unprocessedOnly }, set: { vm.filters.unprocessedOnly = $0 }))
                if vm.filters.isActive { Button(loc("filter.reset"), role: .destructive) { vm.filters = LibraryFilters() } }
            }
            Divider()
            if vm.isMeasuring {
                Button(loc("measure.cancel")) { vm.cancelMeasure() }
            } else {
                Button(loc("measure.visible")) { vm.measure(ids: vm.visibleIDs) }
            }
        } label: {
            Label(loc("menu.options"), systemImage: vm.filters.isActive ? "ellipsis.circle.fill" : "ellipsis.circle")
        }
    }

    private func check(_ title: String, _ on: Bool) -> some View {
        HStack { Text(title); if on { Image(systemName: "checkmark") } }
    }

    private func formatBinding(_ f: FormatFilter) -> Binding<Bool> {
        Binding(get: { vm.filters.formats.contains(f) },
                set: { if $0 { vm.filters.formats.insert(f) } else { vm.filters.formats.remove(f) } })
    }
}

// MARK: - 部品

private struct SummaryFooter: View {
    @ObservedObject var vm: LibraryViewModel
    var body: some View {
        let s = vm.summary
        HStack(spacing: 6) {
            Text(s.unmeasured == 0 ? loc("summary.compact", s.total, bytesText(s.measuredBytes))
                 : loc("summary.compactPartial", s.total, bytesText(s.measuredBytes)))
                .lineLimit(1)
            ProgressView().controlSize(.mini).opacity(vm.isIndexing || vm.isMeasuring ? 1 : 0)   // 場所を常に確保
        }
        .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
        .frame(maxWidth: .infinity, minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

private struct AssetCell: View {
    let id: String
    let side: CGFloat
    let asset: MediaAsset?
    let selecting: Bool
    let selected: Bool

    var body: some View {
        ZStack {
            ThumbnailView(id: id, side: side)
            // 左下: 容量 / 右下: 動画の長さ(純正の写真アプリ風に影付きの文字のみ)
            VStack {
                Spacer(minLength: 0)
                HStack(alignment: .bottom) {
                    if let b = asset?.byteSize { Text(ByteUnit.format(b)).font(.system(size: 10, weight: .semibold)).monospacedDigit() }
                    Spacer(minLength: 0)
                    if let d = asset?.duration, asset?.kind == .video {
                        HStack(spacing: 2) { Image(systemName: "video.fill"); Text(durationText(d)).monospacedDigit() }
                            .font(.system(size: 10, weight: .semibold))
                    }
                }
                .foregroundStyle(.white).shadow(color: .black.opacity(0.7), radius: 2)
                .padding(4)
            }
            if let a = asset, !a.isProcessable {
                Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.yellow).shadow(radius: 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(4)
            }
            if selecting {
                ZStack {
                    Circle().fill(selected ? Color.accentColor : Color.black.opacity(0.18))
                    Circle().strokeBorder(.white, lineWidth: 1.5)
                    if selected { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white) }
                }
                .frame(width: 22, height: 22).shadow(color: .black.opacity(0.3), radius: 1.5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(5)
            }
        }
        .frame(width: side, height: side)
        .clipped()
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(a11y)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var a11y: String {
        guard let a = asset else { return loc("a11y.loading") }
        let kind = a.kind == .video ? loc("type.videos") : loc("type.photos")
        return "\(kind), \(bytesText(a.byteSize))" + (a.isProcessable ? "" : ", " + (a.exclusionReason?.localizedReason ?? ""))
    }
}

func durationText(_ d: TimeInterval) -> String {
    let s = Int(d.rounded()); return String(format: "%d:%02d", s / 60, s % 60)
}

private struct LimitedBanner: View {
    var body: some View {
        HStack {
            Image(systemName: "info.circle")
            Text(loc("limited.banner")).font(.footnote)
            Spacer()
            Button(loc("limited.add")) { presentLimitedPicker() }.font(.footnote.weight(.semibold))
        }
        .padding(10).background(Color.accentColor.opacity(0.12))
    }
}

struct PermissionDeniedView: View {
    let state: AuthorizationState
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.shield").font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(state == .restricted ? loc("permission.restricted") : loc("permission.denied"))
                .multilineTextAlignment(.center)
            if state == .denied { Button(loc("permission.openSettings")) { openSystemSettings() }.buttonStyle(.borderedProminent) }
        }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
