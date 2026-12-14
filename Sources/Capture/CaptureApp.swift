import CaptureCore
import SwiftUI

@main
struct CaptureApp: App {
    var body: some Scene {
        MenuBarExtra("Capture", systemImage: "camera.viewfinder") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Capture")
                    .font(.headline)
                Button("Quit Capture") { NSApplication.shared.terminate(nil) }
            }
            .padding()
            .frame(width: 380)
        }
        .menuBarExtraStyle(.window)
    }
}
