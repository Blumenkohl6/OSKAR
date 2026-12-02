import SwiftUI

@main
struct OSKARApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .onAppear { model.onLaunch() }
        }
        #if os(macOS)
        .defaultSize(width: 900, height: 700)
        .windowStyle(.hiddenTitleBar)
        #endif
    }
}
