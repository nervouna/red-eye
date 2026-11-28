import RedEyeKit
import SwiftUI

@main
struct RedEyeApp: App {
    var body: some Scene {
        WindowGroup(id: RedEyeCommands.mainWindowID) {
            RedEyeRootView()
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            RedEyeCommands()
        }
    }
}
