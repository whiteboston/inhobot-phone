import SwiftUI

@main
struct InhoBotPhoneApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .environment(app.gate)
                .task { delegate.app = app }
        }
        .onChange(of: scenePhase) { _, phase in
            Task { await app.scenePhaseChanged(phase) }
        }
    }
}
