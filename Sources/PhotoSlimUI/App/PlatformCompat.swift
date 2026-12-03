import SwiftUI

// iOS専用のバー操作をmacOS(テスト用ビルド)でも通すための薄い互換層。
extension ToolbarItemPlacement {
    static var bottomBarCompat: ToolbarItemPlacement {
        #if os(iOS)
        .bottomBar
        #else
        .automatic
        #endif
    }
}

extension View {
    func tabBarHidden(_ hidden: Bool) -> some View {
        #if os(iOS)
        toolbar(hidden ? .hidden : .automatic, for: .tabBar)
        #else
        self
        #endif
    }

    /// タップで操作部(ナビゲーションバー/下部バー)を隠す
    func viewerChromeHidden(_ hidden: Bool) -> some View {
        #if os(iOS)
        toolbar(hidden ? .hidden : .automatic, for: .navigationBar)
            .toolbar(hidden ? .hidden : .automatic, for: .bottomBar)
        #else
        self
        #endif
    }
}
