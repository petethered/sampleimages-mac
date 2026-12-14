import CaptureCore
import SwiftUI

/// The window that opens from the menu-bar icon: search, the recent captures, and the footer.
struct MenuView: View {
    let model: AppModel
    @State private var query = ""
    @Environment(\.openWindow) private var openWindow

    static let rowHeight: CGFloat = 97
    static let listMaxHeight: CGFloat = 440

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Capture").font(.headline)
                Spacer()
                TextField("Search…", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
            }
            .padding(12)

            banner

            Divider()
            let results = model.engine.search(query)
            if results.isEmpty {
                Text(query.isEmpty ? "Nothing captured yet. Take a screenshot or copy an image." : "No captures match.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .padding()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(results) { record in
                            CaptureRow(model: model, record: record)
                            Divider()
                        }
                    }
                }
                // A ScrollView has no natural height in a menu-bar window and collapses to zero
                // without one, so size it to its rows (up to the cap).
                .frame(height: min(CGFloat(results.count) * Self.rowHeight, Self.listMaxHeight))
            }
            Divider()
            footer
        }
        .frame(width: 380)
        .frame(maxHeight: 560)
    }

    @ViewBuilder private var banner: some View {
        if model.account == nil {
            notice("Sign in to upload: captures are queued.", action: "Sign in…") { openSettings() }
        } else if let held = model.heldMessage {
            notice("\(held). Check your inbox for the link; captures upload once it's done.", action: nil) {}
        } else if let message = model.shortcutUnavailable {
            notice(message, action: "Settings…") { openSettings() }
        }
    }

    private func notice(_ text: String, action: String?, perform: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let action { Button(action, action: perform).controlSize(.small) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.12))
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Button("Open web app") { NSWorkspace.shared.open(model.settings.webBase) }
            Button(model.settings.paused ? "Resume capture" : "Pause capture") { model.togglePause() }
            Button("Settings…") { openSettings() }
            Spacer()
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }
        .buttonStyle(.link)
        .font(.callout)
        .padding(12)
    }

    private func openSettings() {
        openWindow(id: "settings")
        NSApp.activate()
    }
}
