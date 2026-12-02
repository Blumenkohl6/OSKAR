import SwiftUI

@main
struct OSKARApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .onAppear { model.onLaunch() }
                .onChange(of: scenePhase) { _, phase in if phase == .active { model.didBecomeActive() } }
                #if os(iOS) && canImport(SpotifyiOS)
                .onOpenURL { SpotifyRemote.shared.handle($0) }
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 900, height: 700)
        .windowStyle(.hiddenTitleBar)
        #endif
    }
}
