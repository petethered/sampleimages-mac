import CaptureCore

extension CaptureRecord {
    /// "App" or "App · “Window”", for the one-line source.
    var sourceLine: (app: String, window: String?) {
        var app = meta.app ?? (kind == .screenshot ? "Screenshot" : "Clipboard")
        if source == .remote { app += " · other device" }
        return (app, meta.window.flatMap { $0.isEmpty ? nil : "“\($0)”" })
    }

    var failureReason: String? {
        switch status {
        case .failed(let m), .held(let m): m
        default: nil
        }
    }
}
