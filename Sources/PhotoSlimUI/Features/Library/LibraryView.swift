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
            .navigationTitle(loc("tab.library"))
            .toolbar { toolbarContent }
            .navigationDestination(item: $detailID) { id in AssetDetailView(id: id, vm: vm) }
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

    // MARK: 本体

    private var content: some View {
        VStack(spacing: 0) {
            if vm.authorization == .limited { LimitedBanner() }
            Picker(loc("library.type"), selection: Binding(get: { vm.query.type }, set: { vm.query.type = $0 })) {
                Text(loc("type.all")).tag(LibraryTypeFilter.all)
                Text(loc("type.photos")).tag(LibraryTypeFilter.photos)
                Text(loc("type.videos")).tag(LibraryTypeFilter.videos)
            }
            .pickerStyle(.segmented).padding(.horizontal).padding(.vertical, 8)
            SummaryHeader(vm: vm)
            Divider()
            if vm.visibleIDs.isEmpty {
                emptyState
            } else {
                grid
            }
        }
        .safeAreaInset(edge: .bottom) { if !vm.visibleIDs.isEmpty { actionBar } }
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

    private var grid: some View {
        GeometryReader { geo in
            let spacing: CGFloat = 2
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
            }
        }
    }

    // MARK: 下部固定アクション

    private var actionBar: some View {
        let count = vm.isSelecting ? vm.selection.count : vm.visibleIDs.count
        return VStack(spacing: 6) {
            Divider()
            Button {
                Task {
                    pendingTargets = await vm.targets(all: !vm.isSelecting)
                    showSettingsSheet = !pendingTargets.isEmpty
                }
            } label: {
                Text(vm.isSelecting ? loc("action.processSelected", count) : loc("action.processAll", count))
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(count == 0 || env.coordinator.isRunning)
            .padding(.horizontal)
            if !vm.isSelecting, vm.filters.isActive || vm.query.albumID != nil {
                Text(loc("action.scopeNote")).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.bottom, 4)
        .background(.bar)
    }

    // MARK: ツールバー

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button(vm.isSelecting ? loc("action.done") : loc("action.select")) {
                vm.isSelecting ? vm.endSelecting() : { vm.isSelecting = true }()
            }
            .disabled(!vm.authorization.canRead)
        }
        ToolbarItem(placement: .automatic) {
            if vm.isSelecting {
                Menu {
                    Button(loc("action.selectAllVisible", vm.visibleIDs.count)) { vm.selectAllVisible() }
                    Button(loc("action.clearSelection")) { vm.clearSelection() }
                } label: { Label(loc("action.selectMenu"), systemImage: "checkmark.circle") }
            } else {
                filterMenu
            }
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
            Label(loc("menu.options"), systemImage: vm.filters.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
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

private struct SummaryHeader: View {
    @ObservedObject var vm: LibraryViewModel
    var body: some View {
        let s = vm.summary
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(loc("summary.count", s.total)).font(.subheadline.weight(.semibold))
                Spacer()
                if vm.isMeasuring { ProgressView().controlSize(.small); Text("\(vm.measureProgress)").font(.caption).monospacedDigit() }
                else if vm.isIndexing { ProgressView().controlSize(.small) }
            }
            // 全件の容量が確定していない場合は「確認済み」「計測中」と明示
            Text(s.unmeasured == 0 ? loc("summary.allMeasured", bytesText(s.measuredBytes))
                 : loc("summary.partial", bytesText(s.measuredBytes), s.measured, s.unmeasured))
                .font(.caption).foregroundStyle(.secondary)
            if vm.isIndexing {
                Text(loc("summary.indexing", vm.indexedCount, vm.allIDs.count)).font(.caption2).foregroundStyle(.secondary)
            }
            if let f = vm.filterSummary { Text(loc("summary.filter", f)).font(.caption2).foregroundStyle(.tint) }
        }
        .padding(.horizontal).padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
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
        ZStack(alignment: .bottom) {
            ThumbnailView(id: id, side: side)
            HStack(spacing: 3) {
                Text(label).font(.system(size: 10, weight: .semibold)).monospacedDigit()
                Spacer(minLength: 0)
                if let d = asset?.duration, asset?.kind == .video { Text(durationText(d)).font(.system(size: 10, weight: .semibold)).monospacedDigit() }
            }
            .foregroundStyle(.white).padding(.horizontal, 4).padding(.vertical, 2)
            .frame(maxWidth: .infinity)
            .background(LinearGradientShadow())
            if let a = asset, !a.isProcessable {
                Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.yellow)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(4)
            }
            if selecting {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(selected ? Color.accentColor : .white)
                    .shadow(radius: 2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(6)
            }
        }
        .frame(width: side, height: side)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(a11y)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// 判明済みの形式・容量。未知は「—」
    private var label: String {
        guard let a = asset else { return "—" }
        let fmt: String
        if a.kind == .video { fmt = (a.container ?? "VIDEO").uppercased() }
        else { fmt = (a.photoFormat?.rawValue ?? "?").uppercased() }
        return "\(fmt) \(bytesText(a.byteSize))"
    }

    private var a11y: String {
        guard let a = asset else { return loc("a11y.loading") }
        let kind = a.kind == .video ? loc("type.videos") : loc("type.photos")
        return "\(kind), \(label)" + (a.isProcessable ? "" : ", " + (a.exclusionReason?.localizedReason ?? ""))
    }
}

private struct LinearGradientShadow: View {
    var body: some View { Color.black.opacity(0.45) }   // 装飾的グラデーションは避け単色で可読性のみ確保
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
