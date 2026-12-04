import CoreGraphics
import Foundation
import ImageIO
import WebKit

/// One offscreen image decoder for the chat. The authored SVG is only ever an image URL.
@MainActor
final class InlineSVGImageRenderer: NSObject, WKNavigationDelegate {
    private static let shared = InlineSVGImageRenderer()
    private var webView: WKWebView?
    private var ready = false

    private struct Request {
        let data: Data
        let continuation: CheckedContinuation<InlineCardMedia, Error>
        let timer: Task<Void, Never>
    }
    private var requests: [UUID: Request] = [:]

    private static let shell = """
    <!doctype html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy"
    content="default-src 'none'; img-src data:; base-uri 'none'; form-action 'none'">
    """
    private static let draw = """
    const image = new Image();
    await new Promise((ok, fail) => {
        image.onload = ok;
        image.onerror = () => fail(new Error("SVG image decoding failed"));
        image.src = source;
    });
    const w = image.naturalWidth, h = image.naturalHeight;
    if (!(w > 0 && h > 0)) throw new Error("Missing SVG viewport");
    const scale = Math.min(2, 2048 / Math.max(w, h));
    const canvas = document.createElement("canvas");
    canvas.width = Math.max(1, Math.round(w * scale));
    canvas.height = Math.max(1, Math.round(h * scale));
    canvas.getContext("2d").drawImage(image, 0, 0, canvas.width, canvas.height);
    return {width:w, height:h, png:canvas.toDataURL("image/png").split(",")[1]};
    """

    static func rasterize(_ data: Data) async throws -> InlineCardMedia {
        try await shared.request(data)
    }

    private func request(_ data: Data) async throws -> InlineCardMedia {
        try Task.checkCancellation()
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let timer = Task {
                    do { try await Task.sleep(for: .seconds(10)) } catch { return }
                    if requests[id] != nil { reset(URLError(.timedOut)) }
                }
                requests[id] = Request(data: data, continuation: continuation, timer: timer)
                if let webView {
                    if ready { draw(id, in: webView) }
                } else {
                    let config = WKWebViewConfiguration()
                    config.websiteDataStore = .nonPersistent()
                    config.defaultWebpagePreferences.allowsContentJavaScript = false
                    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
                    webView = view
                    view.navigationDelegate = self
                    view.loadHTMLString(Self.shell, baseURL: nil)
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(id, .failure(CancellationError())) }
        }
    }

    private func draw(_ id: UUID, in view: WKWebView) {
        guard let request = requests[id] else { return }
        let source = "data:image/svg+xml;base64," + request.data.base64EncodedString()
        view.callAsyncJavaScript(Self.draw, arguments: ["source": source], in: nil, in: .defaultClient) { [weak self] result in
            guard let self, self.requests[id] != nil else { return }
            do {
                guard let object = try result.get() as? [String: Any],
                      let width = object["width"] as? CGFloat, let height = object["height"] as? CGFloat,
                      let png = object["png"] as? String, let data = Data(base64Encoded: png) else {
                    throw URLError(.cannotDecodeContentData)
                }
                Task {
                    do {
                        let bitmap = try await Self.decodePNG(data)
                        self.finish(id, .success(.svgBitmap(bitmap, CGSize(width: width, height: height))))
                    } catch { self.finish(id, .failure(error)) }
                }
            } catch { self.finish(id, .failure(error)) }
        }
    }

    @concurrent private static func decodePNG(_ data: Data) async throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
            throw URLError(.cannotDecodeContentData)
        }
        return image
    }

    private func finish(_ id: UUID, _ result: Result<InlineCardMedia, Error>) {
        guard let request = requests.removeValue(forKey: id) else { return }
        request.timer.cancel()
        request.continuation.resume(with: result)
    }
    private func reset(_ error: Error) {
        webView?.navigationDelegate = nil
        webView = nil
        ready = false
        for id in Array(requests.keys) { finish(id, .failure(error)) }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard self.webView === webView else { return }
        ready = true
        for id in requests.keys { draw(id, in: webView) }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { reset(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { reset(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { reset(URLError(.cannotLoadFromNetwork)) }
}
