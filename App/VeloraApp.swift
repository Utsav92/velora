import SwiftUI
import VeloraUI

@main
struct VeloraApp: App {
    var body: some Scene {
        WindowGroup {
            VeloraRootView()
        }
        #if os(macOS)
        .defaultSize(width: 1440, height: 900)
        .commands { VeloraCommands() }
        #endif
    }
}
