import SwiftUI

@main
@MainActor
struct SleepPlanLinkApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var runtime = SleepPlanLinkRuntime()

    var body: some Scene {
        WindowGroup {
            SleepPlanLinkView(runtime: runtime)
                .onChange(of: scenePhase) { _, phase in runtime.setForeground(phase == .active) }
                .task { runtime.setForeground(scenePhase == .active) }
        }
    }
}
