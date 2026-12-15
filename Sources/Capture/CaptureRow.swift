import CaptureCore
import SwiftUI

/// An earlier capture: thumbnail (copies the image), source, status, the three copy actions and Delete.
struct CaptureRow: View {
    let model: AppModel
    let record: CaptureRecord
    @State private var copied: CopyTarget?
    @State private var hovering = false

    var body: some View {
        let ready = record.status == .uploaded
        HStack(spacing: DesignTokens.space10) {
            CaptureImage(url: model.thumbURL(record), copied: copied == .image) {
                flash(.image, in: $copied) { await model.engine.copyImage(record.id) }
            }
            .frame(width: DesignTokens.rowThumb.width, height: DesignTokens.rowThumb.height)
            .clipShape(.rect(cornerRadius: DesignTokens.radiusSmall))
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.radiusSmall).strokeBorder(DesignTokens.hairline))

            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                let source = record.sourceLine
                (Text(source.app).fontWeight(.semibold) + Text(source.window.map { " \($0)" } ?? "").foregroundColor(.secondary))
                    .font(DesignTokens.body)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: DesignTokens.space4) {
                    Text(record.createdAt, format: .relative(presentation: .named)).foregroundStyle(.secondary)
                    Text("·").foregroundStyle(.tertiary)
                    if let reason = record.failureReason {
                        Text(reason).foregroundStyle(DesignTokens.problem).lineLimit(1)
                        if case .failed = record.status {
                            Button("Retry") { model.retry(record.id) }.buttonStyle(.link)
                        }
                    } else {
                        StatusText(record: record, signedIn: model.account != nil).labelStyle(.titleOnly)
                    }
                }
                .font(DesignTokens.meta)
            }
            Spacer(minLength: 0)

            HStack(spacing: 0) {
                IconButton(symbol: "sparkles", label: "Copy for AI paste", done: copied == .aiPaste) {
                    flash(.aiPaste, in: $copied) { await model.engine.copyAIPaste(record.id) }
                }
                IconButton(symbol: "link", label: "Copy URL", done: copied == .url) {
                    flash(.url, in: $copied) { await model.engine.copyURL(record.id) }
                }
                IconButton(symbol: "square.and.arrow.up", label: "Copy share URL", done: copied == .share) {
                    flash(.share, in: $copied) { await model.engine.copyShareURL(record.id) }
                }
            }
            .disabled(!ready)
            .opacity(ready ? 1 : 0.35)
            // Deleting works whatever the upload state.
            IconButton(symbol: "trash", label: "Delete", tint: DesignTokens.destructive) {
                model.askToDelete(record)
            }
        }
        .padding(.horizontal, DesignTokens.space14)
        .frame(height: DesignTokens.rowHeight)
        .background(hovering ? DesignTokens.control : .clear)
        .onHover { hovering = $0 }
    }
}
