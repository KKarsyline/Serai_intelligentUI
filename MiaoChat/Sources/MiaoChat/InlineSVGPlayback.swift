import SwiftUI
import WebKit

/// Only the image animates. The page is local, has no scripts, and takes no input.
struct InlineSVGPlayback {
    let data: Data
    let onReady: (Data) -> Void

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var content: Data?
        var navigation: WKNavigation?
        var onReady: ((Data) -> Void)?

        func webView(_ webView: WKWebView, didFinish completed: WKNavigation!) {
            if completed === navigation, let content { onReady?(content) }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard let content else { return }
            self.content = nil
            load(content, into: webView)
        }

        func load(_ data: Data, into view: WKWebView) {
            guard content != data else { return }
            content = data
            let page = """
            <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
            <style>html,body,img{margin:0;width:100%;height:100%;overflow:hidden;background:transparent}img{display:block;object-fit:fill}</style>
            <img alt="" src="data:image/svg+xml;base64,\(data.base64EncodedString())">
            """
            navigation = view.loadHTMLString(page, baseURL: nil)
        }
    }

    @MainActor private func makeView(_ coordinator: Coordinator) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = coordinator
        view.underPageBackgroundColor = .clear
        #if os(iOS)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        #endif
        return view
    }

    @MainActor func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor private static func dismantle(_ view: WKWebView, _ coordinator: Coordinator) {
        coordinator.content = nil
        coordinator.onReady = nil
        view.navigationDelegate = nil
        view.stopLoading()
    }
}
#if os(iOS)
extension InlineSVGPlayback: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { makeView(context.coordinator) }
    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.onReady = onReady
        context.coordinator.load(data, into: view)
    }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { dismantle(view, coordinator) }
}
#elseif os(macOS)
extension InlineSVGPlayback: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { makeView(context.coordinator) }
    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.onReady = onReady
        context.coordinator.load(data, into: view)
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { dismantle(view, coordinator) }
}
#endif

struct InlineAnimatedDrawing: View {
    let data: Data
    let poster: CGImage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @State private var visible = true
    @State private var loaded: Data?

    var body: some View {
        let playing = visible && !reduceMotion && scene == .active
        ZStack {
            if !playing || loaded != data {
                Image(decorative: poster, scale: 1).resizable()
            }
            if playing {
                InlineSVGPlayback(data: data, onReady: { loaded = $0 })
                    .opacity(loaded == data ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: playing) { _, active in if !active { loaded = nil } }
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
    }
}
