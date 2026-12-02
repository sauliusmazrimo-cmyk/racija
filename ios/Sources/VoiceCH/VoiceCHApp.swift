import SwiftUI

@main
struct VoiceCHApp: App {
    @Environment(\.scenePhase) private var phase

    init() {
        Core.shared.boot()
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                Color(red: 11 / 255, green: 15 / 255, blue: 20 / 255).ignoresSafeArea()
                WebContainer()
            }
            .preferredColorScheme(.dark)
        }
        .onChange(of: phase) { p in
            Core.shared.phaseChanged(active: p == .active, background: p == .background)
        }
    }
}
