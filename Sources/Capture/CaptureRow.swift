import CaptureCore
import SwiftUI

/// One capture: thumbnail (click copies the image), the three copy buttons, and its status.
struct CaptureRow: View {
    let model: AppModel
    let record: CaptureRecord
    @State private var copiedFlash = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button {
                Task { await model.engine.copyImage(record.id) }
                copiedFlash = true
                Task { try? await Task.sleep(for: .seconds(1)); copiedFlash = false }
            } label: {
                thumbnail
            }
            .buttonStyle(.plain)
            .help("Copy the image")

            VStack(alignment: .leading, spacing: 4) {
                let ready = record.status == .uploaded
                Button("Copy URL") { Task { await model.engine.copyURL(record.id) } }.disabled(!ready)
                Button("Copy share URL") { Task { await model.engine.copyShareURL(record.id) } }.disabled(!ready)
                Button("Copy for AI paste") { Task { await model.engine.copyAIPaste(record.id) } }.disabled(!ready)
                statusLine
                reason
            }
            .controlSize(.small)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var thumbnail: some View {
        ZStack {
            if let image = NSImage(contentsOf: model.thumbURL(record)) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Color.secondary.opacity(0.15)
            }
            if copiedFlash {
                Text("Copied").font(.caption.bold()).padding(4).background(.thinMaterial, in: .rect(cornerRadius: 4))
            }
        }
        .frame(width: 72, height: 72)
        .clipShape(.rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
    }

    private var statusLine: some View {
        HStack(spacing: 4) {
            Text(record.meta.app ?? (record.kind == .screenshot ? "Screenshot" : "Clipboard"))
            Text("·")
            Text(record.createdAt, format: .relative(presentation: .named))
            switch record.status {
            case .queued where model.account == nil:
                Image(systemName: "pause.circle").help("Waiting for you to sign in")
            case .queued, .uploading:
                Image(systemName: "arrow.triangle.2.circlepath").help("Uploading")
            case .uploaded:
                Image(systemName: "checkmark").foregroundStyle(.green).help("Uploaded")
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Button("Retry") { model.retry(record.id) }.buttonStyle(.link)
            case .held(let message):
                Image(systemName: "pause.circle").help(message)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    /// Why an upload failed or is waiting, under the status line.
    @ViewBuilder var reason: some View {
        switch record.status {
        case .failed(let message), .held(let message):
            Text(message).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        default:
            EmptyView()
        }
    }
}
