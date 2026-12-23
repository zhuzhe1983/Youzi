import AppKit
import SwiftUI

/// A user-opened preview of the exact task-owned bytes that passed the
/// check. Never load a path, URL or replacement document from a receipt.
struct YouziHTMLPreview: Identifiable {
    let id: UUID
    let title: String
    let source: String

    @MainActor
    static func load(_ artifact: YouziArtifact, review: YouziHTMLReview,
                     product: YouziProductModel) throws -> Self {
        guard artifact.state == .active, artifact.kind == .document,
              let file = product.file(for: artifact), case .appManaged = file.location,
              review.status == .checked, let digest = review.digest else { throw CocoaError(.fileReadUnknown) }
        return try product.withFileURL(id: file.id) { url in
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize,
                  size <= 1_000_000 else { throw CocoaError(.fileReadUnknown) }
            let bytes = try Data(contentsOf: url)
            guard YouziHTMLDocument.digest(bytes) == digest,
                  let source = String(data: bytes, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
            return Self(id: artifact.id, title: artifact.title, source: source)
        }
    }
}

struct YouziHTMLPreviewSheet: View {
    let preview: YouziHTMLPreview
    @Environment(\.dismiss) private var dismiss
    @State private var controller: ArtifactPreviewController
    private var i18n: YouziI18nConfig { .shared }

    init(preview: YouziHTMLPreview) {
        self.preview = preview
        _controller = State(initialValue: ArtifactPreviewController(source: preview.source))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(preview.title).font(RapidFont.bodyEmphasis).lineLimit(1)
                Label(i18n.text(zh: "离线预览", en: "Offline preview"), systemImage: "network.slash")
                    .foregroundStyle(.secondary).font(RapidFont.caption)
                Spacer()
                Button { controller.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityIdentifier("YouziHTMLPreview.Reload")
                    .accessibilityLabel(i18n.text(zh: "重新加载", en: "Reload"))
                    .help(i18n.text(zh: "重新加载", en: "Reload"))
                Button(i18n.text(zh: "关闭", en: "Close")) { dismiss() }
                    .accessibilityIdentifier("YouziHTMLPreview.Close")
                    .keyboardShortcut(.cancelAction)
            }.padding(12)
            Divider()
            ZStack {
                WebHost(controller: controller)
                    .opacity(controller.state == .ready ? 1 : 0)
                    .allowsHitTesting(controller.state == .ready)
                    .accessibilityHidden(controller.state != .ready)
                switch controller.state {
                case .idle, .loading:
                    ProgressView().controlSize(.small)
                case .failed:
                    Text(i18n.text(zh: "无法显示预览，请重新加载。", en: "Preview unavailable. Try reloading."))
                case .ready: EmptyView()
                }
            }
        }
        .frame(minWidth: 520, idealWidth: 860, minHeight: 360, idealHeight: 580)
        .onAppear { controller.start() }
        .onDisappear { controller.teardown() }
    }

    private struct WebHost: NSViewRepresentable {
        let controller: ArtifactPreviewController
        func makeNSView(context: Context) -> NSView { controller.hostView }
        func updateNSView(_ view: NSView, context: Context) {}
    }
}
