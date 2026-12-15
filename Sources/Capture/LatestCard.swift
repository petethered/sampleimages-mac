import CaptureCore
import SwiftUI

/// The newest capture, large: it's the one that usually goes into an SSH session.
struct LatestCard: View {
    let model: AppModel
    let record: CaptureRecord
    @State private var copied: CopyTarget?

    var body: some View {
        let ready = record.status == .uploaded
        VStack(alignment: .leading, spacing: DesignTokens.space10) {
            CaptureImage(url: model.imageURL(record), copied: copied == .image) {
                flash(.image, in: $copied) { await model.engine.copyImage(record.id) }
            }
            .frame(height: DesignTokens.heroHeight)
            .frame(maxWidth: .infinity)
            .clipShape(.rect(cornerRadius: DesignTokens.radiusCard))
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.radiusCard).strokeBorder(DesignTokens.hairline))

            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.space6) {
                let source = record.sourceLine
                Text(source.app).font(DesignTokens.bodyStrong)
                Group {
                    if let window = source.window { Text("\(window) · ") + relative } else { relative }
                }
                .font(DesignTokens.body)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                Spacer(minLength: DesignTokens.space4)
                StatusText(record: record, signedIn: model.account != nil)
                    .font(DesignTokens.bodyStrong)
                    .labelStyle(.titleAndIcon)
            }

            if let reason = record.failureReason {
                // The reason can be a long API message: it wraps inside the card, so it can't
                // widen the card past the menu (which centred and clipped everything).
                HStack(alignment: .firstTextBaseline, spacing: DesignTokens.space8) {
                    Text(reason)
                        .font(DesignTokens.meta)
                        .foregroundStyle(DesignTokens.problem)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if case .failed = record.status {
                        Button("Retry") { model.retry(record.id) }.buttonStyle(.link).font(DesignTokens.meta)
                            .fixedSize()
                    }
                }
            }

            HStack(spacing: DesignTokens.space8) {
                Button {
                    flash(.aiPaste, in: $copied) { await model.engine.copyAIPaste(record.id) }
                } label: {
                    Label(copied == .aiPaste ? "Copied" : "Copy for AI paste",
                          systemImage: copied == .aiPaste ? "checkmark" : "sparkles")
                        .contentTransition(.symbolEffect(.replace))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(DesignTokens.accent.opacity(ready ? 1 : 0.4),
                                    in: .rect(cornerRadius: DesignTokens.radiusControl))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!ready)
                .help("Copy the link with the text in the image, ready to paste to Claude")

                IconButton(symbol: "link", label: "Copy URL", done: copied == .url,
                           size: CGSize(width: 36, height: 32), background: DesignTokens.control) {
                    flash(.url, in: $copied) { await model.engine.copyURL(record.id) }
                }
                .disabled(!ready)
                IconButton(symbol: "square.and.arrow.up", label: "Copy share URL", done: copied == .share,
                           size: CGSize(width: 36, height: 32), background: DesignTokens.control) {
                    flash(.share, in: $copied) { await model.engine.copyShareURL(record.id) }
                }
                .disabled(!ready)
                IconButton(symbol: "trash", label: "Delete", size: CGSize(width: 36, height: 32),
                           background: DesignTokens.destructive.opacity(0.1), tint: DesignTokens.destructive) {
                    model.askToDelete(record)
                }
            }
        }
        .padding(.horizontal, DesignTokens.space14)
        .padding(.bottom, DesignTokens.space14)
    }

    private var relative: Text {
        Text(record.createdAt, format: .relative(presentation: .named))
    }
}
