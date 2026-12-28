import SwiftUI

@main
struct MicrofeedApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = AppModel()
    var body: some Scene {
        WindowGroup {
            RootView().environment(model).tint(Brand.tint).task { await model.boot() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await model.syncAfterSharing() } }
                }
        }
    }
}
