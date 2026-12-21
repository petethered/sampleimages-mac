import CaptureCore
import CapturePlatform
import SwiftUI

/// The window that opens from the menu-bar icon (direction C): the newest capture large,
/// earlier ones as compact rows, then the footer.
struct MenuView: View {
    let model: AppModel
    @State private var query = ""
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        let results = model.engine.search(query)
        let latest = searching ? nil : results.first
        let earlier = searching ? results : Array(results.dropFirst())

        VStack(spacing: 0) {
            header
            banner

            if results.isEmpty {
                Text(searching ? "No captures match." : "Nothing captured yet. Take a screenshot or copy an image.")
                    .font(DesignTokens.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .padding(.horizontal, DesignTokens.space14)
            }

            if let latest {
                LatestCard(model: model, record: latest)
                    .id(latest.id)
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
            }

            if !earlier.isEmpty {
                if !searching {
                    Text("Earlier")
                        .font(DesignTokens.section)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, DesignTokens.space14)
                        .padding(.top, DesignTokens.space8)
                        .padding(.bottom, DesignTokens.space4)
                        .overlay(alignment: .top) { Rectangle().fill(DesignTokens.hairline).frame(height: 0.5) }
                }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(earlier) { CaptureRow(model: model, record: $0) }
                    }
                }
                // A ScrollView has no natural height in a menu-bar window: size it to its rows.
                .frame(height: min(CGFloat(earlier.count) * DesignTokens.rowHeight, DesignTokens.listMaxHeight))
            }

            footer
        }
        .frame(width: DesignTokens.menuWidth)
        // Images dropped on the open menu upload like drops on the icon.
        .overlay { MenuDropTarget { [model] pasteboard in model.ingestDrop(pasteboard) } }
        .overlay { if let record = model.confirmingDelete { DeleteConfirmation(model: model, record: record) } }
        .animation(.snappy, value: results.first?.id)
        .tint(DesignTokens.accent)
    }

    private var header: some View {
        HStack(spacing: DesignTokens.space10) {
            Text("SampleImages").font(DesignTokens.title)
            Spacer()
            // Here rather than the footer, which has no room for a fifth link.
            IconButton(symbol: "arrow.up.and.down.text.horizontal", label: scrollingHelp, background: DesignTokens.control) {
                NSApp.keyWindow?.close()
                model.startScrollingCapture()
            }
            HStack(spacing: DesignTokens.space6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
                TextField("Search text in captures", text: $query)
                    .textFieldStyle(.plain)
                    .font(DesignTokens.body)
            }
            .padding(.horizontal, DesignTokens.space8)
            .frame(width: 180, height: 24)
            .background(DesignTokens.control, in: .rect(cornerRadius: 6))
        }
        .padding(.horizontal, DesignTokens.space14)
        .padding(.top, DesignTokens.space12)
        .padding(.bottom, DesignTokens.space10)
    }

    @ViewBuilder private var banner: some View {
        if model.account == nil {
            notice("Sign in to upload: captures are queued.", action: "Sign in…") { openSettings() }
        } else if let held = model.heldMessage {
            notice("\(held). The link in your inbox finishes it.", action: nil) {}
        } else if let version = model.updater.availableVersion {
            notice("SampleImages \(version) is available.", action: "Install…") { model.updater.checkForUpdates() }
        } else if let message = model.shortcutUnavailable {
            notice(message, action: "Settings…") { openSettings() }
        }
    }

    private func notice(_ text: String, action: String?, perform: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.space8) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(DesignTokens.accent)
            Text(text).font(DesignTokens.body).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let action { Button(action, action: perform).controlSize(.small) }
        }
        .padding(.horizontal, DesignTokens.space14)
        .padding(.vertical, DesignTokens.space8)
        .background(DesignTokens.accentWash)
        .padding(.bottom, DesignTokens.space10)
    }

    private var scrollingHelp: String {
        model.settings.scrollingHotkey.map { "Scrolling capture (\($0.display))" } ?? "Scrolling capture"
    }

    private var footer: some View {
        HStack(spacing: DesignTokens.space14) {
            FooterLink("Open web app") { NSWorkspace.shared.open(model.settings.webBase) }
            FooterLink(model.settings.paused ? "Resume capture" : "Pause capture") { model.togglePause() }
            FooterLink("Settings…") { openSettings() }
            Spacer()
            FooterLink("Quit") { NSApplication.shared.terminate(nil) }
        }
        .padding(.horizontal, DesignTokens.space14)
        .padding(.vertical, DesignTokens.space10)
        .overlay(alignment: .top) { Rectangle().fill(DesignTokens.hairline).frame(height: 0.5) }
    }

    private func openSettings() {
        openWindow(id: "settings")
        NSApp.activate()
    }
}

/// "Delete this capture?" over the dimmed menu. An alert would close the menu-bar window,
/// so the confirmation lives inside it.
private struct DeleteConfirmation: View {
    let model: AppModel
    let record: CaptureRecord

    var body: some View {
        ZStack {
            Color.black.opacity(0.28)
                .contentShape(.rect)
                .onTapGesture { model.cancelDelete() }
            VStack(alignment: .leading, spacing: DesignTokens.space10) {
                Text("Delete this capture?").font(DesignTokens.settingsHeader)
                Text(record.remote == nil
                     ? "It hasn't uploaded yet, so it's only on this Mac. It can't be undone."
                     : "Its links stop working everywhere, and it can't be undone.")
                    .font(DesignTokens.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.deleteFailed {
                    Text("Couldn't reach SampleImages to delete it. Check your connection and try again.")
                        .font(DesignTokens.meta)
                        .foregroundStyle(DesignTokens.destructive)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: DesignTokens.space8) {
                    Spacer()
                    Button("Cancel") { model.cancelDelete() }
                        .keyboardShortcut(.cancelAction)
                    Button { model.confirmDelete() } label: {
                        Text(model.deleting ? "Deleting…" : "Delete")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, DesignTokens.space14)
                            .frame(minHeight: 26)
                            .background(DesignTokens.destructive, in: .rect(cornerRadius: DesignTokens.radiusControl))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(model.deleting)
                }
                .padding(.top, DesignTokens.space4)
            }
            .padding(DesignTokens.space14 + 4)
            .frame(width: DesignTokens.menuWidth - 56)
            .background(.regularMaterial, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(DesignTokens.hairline))
            .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
        }
        .transition(.opacity)
    }
}

/// A quiet text button that darkens on hover.
private struct FooterLink: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(DesignTokens.body)
            .foregroundStyle(hovering ? .primary : .secondary)
            .onHover { hovering = $0 }
    }
}
