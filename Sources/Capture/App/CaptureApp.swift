import CaptureCore
import SwiftUI

@main
struct CaptureApp: App {
    @State private var model = AppModel.live()
    @State private var hud = HUDController()

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            MenuBarLabel(model: model, hud: hud)
        }
        .menuBarExtraStyle(.window)

        Window("SampleImages Settings", id: "settings") {
            SettingsView(model: model)
        }
        .windowResizability(.contentSize)
    }
}

/// The menu-bar icon. It's the one view alive from launch, so it installs the drop target
/// over the icon and carries the development hook `-openSettingsOnLaunch YES` (used to screenshot the settings window).
private struct MenuBarLabel: View {
    let model: AppModel
    let hud: HUDController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: model.menuBarSymbol)
            .onChange(of: model.engine.hudMessageID) { hud.show(model.engine.hudMessage) }
            .task {
                StatusItemDropTarget.install { [model] pasteboard in model.ingestDrop(pasteboard) }
                if UserDefaults.standard.bool(forKey: "openSettingsOnLaunch") { openWindow(id: "settings") }
                // Development hook for screenshots of the menu: `open -a Capture --args -openMenuOnLaunch YES`.
                if UserDefaults.standard.bool(forKey: "openMenuOnLaunch") {
                    try? await Task.sleep(for: .seconds(1))
                    StatusItemDropTarget.clickIcon()
                }
            }
    }
}
