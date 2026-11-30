import SwiftUI
import PhotoSlimUI

@main
struct PhotoSlimApp: App {
    var body: some Scene {
        WindowGroup {
            RootView(environment: AppEnvironment.live())
        }
    }
}
