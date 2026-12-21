import AppKit
import CaptureCore
import CapturePlatform
import SwiftUI

/// Click, then press the new shortcut. Esc cancels; a key without ⌃, ⌥ or ⌘ is ignored.
struct ShortcutRecorder: View {
    let current: KeyCombo?
    let onStart: () -> Void
    let onFinish: (KeyCombo?) -> Void
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack {
            Button(recording ? "Press the new shortcut…" : (current?.display ?? "Not set")) {
                recording ? stop(nil, cancelled: true) : start()
            }
            .frame(minWidth: 110)
            if current != nil, !recording {
                Button("Clear") { onFinish(nil) }
            }
        }
        .onDisappear { if recording { stop(nil, cancelled: true) } }
    }

    private func start() {
        recording = true
        onStart()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Esc
                stop(nil, cancelled: true)
                return nil
            }
            guard let combo = KeyCombo(event: event) else { return nil }
            stop(combo, cancelled: false)
            return nil
        }
    }

    private func stop(_ combo: KeyCombo?, cancelled: Bool) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        onFinish(cancelled ? current : combo)
    }
}
