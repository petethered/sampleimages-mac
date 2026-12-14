import CaptureCore
import SwiftUI

@main
struct CaptureApp: App {
    @State private var model = AppModel()
    @State private var hud = HUDController()

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            Image(systemName: model.menuBarSymbol)
                .onChange(of: model.engine.hudMessageID) { hud.show(model.engine.hudMessage) }
        }
        .menuBarExtraStyle(.window)

        Window("Capture Settings", id: "settings") {
            SettingsView(model: model)
        }
        .windowResizability(.contentSize)
    }
}
