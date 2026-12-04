#if DEBUG && os(iOS)
import SwiftUI
import UIKit

/// 调试：`--inline-card-page <name>` 把一条助手消息（文字 + 内联卡）按聊天宽度整页排好，
/// 截成 PNG 写进 App 自己的 Documents/inline-pages/<name>-<style>[-dark].png，再显示在屏幕上。
/// 可加 `--inline-card-page-dark`；样式由 固定为 final。
enum InlineCardPageLaunch {
    static var request: (name: String, dark: Bool)? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--inline-card-page"), i + 1 < args.count else { return nil }
        return (args[i + 1], args.contains("--inline-card-page-dark"))
    }

    static var styleLabel: String {
        "final"
    }

    static func fileName(name: String, dark: Bool) -> String { "\(name)-\(styleLabel)\(dark ? "-dark" : "").png" }
}

struct InlineCardPageOverlay: View {
    var body: some View {
        if let request = InlineCardPageLaunch.request {
            InlineCardPageShown(name: request.name, dark: request.dark)
        }
    }
}

private struct InlineCardPageContent: View {
    let fragments: [InlineUIFragment]
    let name: String
    @State private var sessions = InlineUISessions()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(fragments) { part in
                switch part {
                case .card(let card):
                    HostedInlineUICard(source: card)
                        .environment(\.inlineUIContext, InlineUIContext(
                            host: InlineUIHost(conversationID: "page", canSend: true, sessions: sessions, galleryPreview: true,
                                               send: { _, _, _ in false }),
                            owner: "page-\(name)", messageID: nil))
                case .text(let text, _):
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        Text((try? AttributedString(markdown: trimmed, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                             ?? AttributedString(trimmed))
                            .font(.system(size: MessageBubbleMetrics.textFontSize))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Same columns as a [AI name] message on the phone: the avatar column on the left, a little bleed on the right.
        .padding(.leading, 62).padding(.trailing, 45)
        .padding(.vertical, 24)
        .background(Color(.systemBackground))
    }
}

@MainActor
private enum InlineCardPageRenderer {
    static var started = false

    static func render(name: String, dark: Bool) async -> UIImage? {
        guard let page = InlineCardPageFixtures.page(named: name),
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return nil }
        let width = scene.screen.bounds.width
        let style: UIUserInterfaceStyle = dark ? .dark : .light
        let host = UIHostingController(rootView: InlineCardPageContent(
            fragments: InlineUIFragment.split(page.text, cards: page.cards), name: name))
        host.safeAreaRegions = []
        host.overrideUserInterfaceStyle = style
        host.view.backgroundColor = .systemBackground
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = style
        window.windowLevel = .alert + 1
        window.rootViewController = host
        window.frame = CGRect(x: 0, y: 0, width: width, height: 100)
        window.isHidden = false

        func relayout() -> CGFloat {
            let height = ceil(host.sizeThatFits(in: CGSize(width: width, height: 100_000)).height)
            window.frame = CGRect(x: 0, y: 0, width: width, height: height)
            host.view.frame = window.bounds
            host.view.setNeedsLayout(); host.view.layoutIfNeeded()
            return height
        }
        var height = relayout()
        // At least 2 s for charts and fonts, then until no image is still spinning (at most ~6 s).
        let start = Date()
        while true {
            try? await Task.sleep(for: .milliseconds(250))
            height = relayout()
            let elapsed = Date().timeIntervalSince(start)
            if elapsed >= 6 || (elapsed >= 2 && InlineCardLoadProbe.loading <= 0) { break }
        }
        try? await Task.sleep(for: .milliseconds(500))
        height = relayout()

        var scale: CGFloat = 3
        while height * scale > 15000 && scale > 1 { scale -= 1 }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { _ in
            host.view.drawHierarchy(in: CGRect(x: 0, y: 0, width: width, height: height), afterScreenUpdates: true)
        }
        window.isHidden = true
        let note = "\(name) \(InlineCardPageLaunch.styleLabel) dark=\(dark) \(width)x\(height) @\(scale)x stillLoading=\(InlineCardLoadProbe.loading)\n"
        write(note: note)
        return image
    }

    static var folder: URL {
        let dir = URL.documentsDirectory.appendingPathComponent("inline-pages", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func write(note: String) {
        let url = folder.appendingPathComponent("status.txt")
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? (old + note).write(to: url, atomically: true, encoding: .utf8)
    }
}

private struct InlineCardPageShown: View {
    let name: String
    let dark: Bool
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            if let image {
                ScrollView { Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity) }
            } else {
                ProgressView()
            }
        }
        .preferredColorScheme(dark ? .dark : .light)
        .task {
            guard !InlineCardPageRenderer.started else { return }
            InlineCardPageRenderer.started = true
            guard let rendered = await InlineCardPageRenderer.render(name: name, dark: dark) else {
                InlineCardPageRenderer.write(note: "\(name) FAILED to render\n")
                return
            }
            if let data = rendered.pngData() {
                try? data.write(to: InlineCardPageRenderer.folder.appendingPathComponent(
                    InlineCardPageLaunch.fileName(name: name, dark: dark)), options: .atomic)
            }
            image = rendered
        }
    }
}
#endif
