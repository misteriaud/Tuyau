import SwiftUI

@main
struct SpokenApp: App {
    @State private var model = SpokenAppModel()

    var body: some Scene {
        WindowGroup("Spoken") {
            SpokenRootView(model: model)
                .frame(minWidth: 720, minHeight: 520)
        }
        Settings {
            SpokenSettingsView()
                .padding()
                .frame(width: 520)
        }
    }
}
