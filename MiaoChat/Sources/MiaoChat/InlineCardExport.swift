import A2UICore
import A2UISwiftUI
import SwiftUI
import UniformTypeIdentifiers
import ImageIO
#if os(iOS)
import UIKit
#else
import AppKit
#endif

extension EnvironmentValues {
    @Entry var inlineExporting = false
}

enum InlineCardExportError: LocalizedError {
    case unavailable, mediaLoading, tooLarge, renderFailed
    var errorDescription: String? {
        switch self {
        case .unavailable: "要导出的内容还没有显示。"
        case .mediaLoading: "图片还在载入，请稍后再导出。"
        case .tooLarge: "这块内容太大，请选择较小的区域。"
        case .renderFailed: "这次没能生成图片，请重试。"
        }
    }
}

// Record the size assigned by the surrounding row or column, including for a leaf node.
struct InlineExportMeasure: View {
    @EnvironmentObject var runtime: CardRuntime
    let id: String
    let content: AnyView
    var body: some View {
        if runtime.exportTargets.contains(id) {
            content.onGeometryChange(for: CGSize.self) { $0.size } action: { runtime.exportSizes[id] = $0 }
                .onDisappear { runtime.exportSizes[id] = nil }
        } else { content }
    }
}

@MainActor
enum InlineCardExport {
    static func png(target: String, runtime: CardRuntime, environment: EnvironmentValues) throws -> Data {
        guard let surface = runtime.surface, let root = surface.rootNode,
              let size = runtime.exportSizes[target],
              size.width > 0, size.height > 0 else { throw InlineCardExportError.unavailable }
        var queue = [root]
        var visited = Set<ObjectIdentifier>()
        var selected: Node?
        while let node = queue.popLast() {
            guard visited.insert(node.identity).inserted else { continue }
            if node.id == target {
                // A template may instantiate one authored ID in several rows. The
                // containing list has a unique ID and can be exported as a whole.
                guard selected == nil else { throw InlineCardExportError.unavailable }
                selected = node
            }
            queue.append(contentsOf: node.allChildNodes)
        }
        guard let selected else { throw InlineCardExportError.unavailable }
        var expandsRail = false
        var includesBleed = false
        queue = [selected]
        visited.removeAll()
        while let node = queue.popLast() {
            guard visited.insert(node.identity).inserted else { continue }
            if runtime.renderCatalog.id != CardRuntime.catalog.id && node.type == "List" && node.string(for: "direction") == "horizontal" {
                expandsRail = true
            }
            if runtime.layout.fullBleedFrames.contains(node.id) { includesBleed = true }
            let url: String?
            if node.type == "Image" { url = node.string(for:"url") }
            else if let path = InlineCardCanvas.path(in: node.string(for:"text")) {
                url = InlineCanvasArt(surface.dataModel.get(path))?.image
            } else { url = nil }
            if let url, runtime.displayedMedia[node.id]?.url != url { throw InlineCardExportError.mediaLoading }
            queue.append(contentsOf: node.allChildNodes)
        }

        // Surface supplies the catalog environment to nested ComponentNodeViews. Replace
        // just its root builder for this render so siblings never enter the exported image.
        let base = runtime.renderCatalog
        guard let original = base.components[root.type] else { throw InlineCardExportError.unavailable }
        let replacement = ComponentImplementation(api: original) { node in
            if node.id == root.id && selected.id != root.id { return AnyView(ComponentNodeView(node:selected)) }
            return original.builder(node)
        }
        let entries: [DerivedCatalogEntry<ComponentImplementation>] = base.components.keys.map {
            $0 == root.type ? .add(replacement) : .keep($0)
        }
        let catalog = try base.derive(id:base.id, components:entries)
        let appearance = runtime.appearance
        let palette = InlineCardPalette.make(appearance, environment: environment)
        // A poster draws its own fill; anything else exports on the card surface.
        let background = runtime.layout.cards[target] == .poster
            ? palette.cardFill(for: appearance.node(target)) : palette.surface
        let paddedRoot = selected.id == root.id && runtime.rootProvidesPageInset
        let pageInset: CGFloat = includesBleed && selected.type != "Frame" && !paddedRoot ? runtime.layout.pageBleedInset : 0
        let exportWidth = size.width + (includesBleed && !paddedRoot ? 2 * runtime.layout.pageBleedInset : 0)
        let view = A2UISwiftUI.Surface(viewModel:surface, catalog:catalog)
            .environmentObject(runtime)
            .environment(\.inlineExporting, true)
            .environment(\.inlineCardAppearance, appearance)
            .environment(\.inlineCardPalette, palette)
            .tint(palette.accent.color)
            .foregroundStyle(palette.ink.color)
            .environment(\.inlinePageHostInset, pageInset > 0 || paddedRoot)
            .padding(pageInset)
            .frame(width: exportWidth)
            .fixedSize(horizontal: false, vertical: expandsRail || includesBleed)
            .background(background.color)
            .environment(\.self, environment)

        let exportHeight: CGFloat
        if expandsRail || includesBleed {
            #if os(iOS)
            let measure = UIHostingController(rootView: view)
            measure.safeAreaRegions = []
            exportHeight = measure.sizeThatFits(in: CGSize(width: exportWidth, height: .greatestFiniteMagnitude)).height
            #else
            exportHeight = NSHostingView(rootView: view).fittingSize.height
            #endif
        } else { exportHeight = size.height }
        let outputSize = CGSize(width: exportWidth, height: exportHeight)
        let scale = min(3, 4096 / max(outputSize.width, outputSize.height))
        guard outputSize.width.isFinite, outputSize.height.isFinite, exportHeight > 0, scale >= 0.5 else { throw InlineCardExportError.tooLarge }
        // Whole pixels at this scale: a fractional point size leaves a partly transparent last row.
        let renderSize = CGSize(width: (outputSize.width * scale).rounded(.up) / scale, height: (outputSize.height * scale).rounded(.up) / scale)
        let canvas = view.frame(width: renderSize.width, height: renderSize.height).background(background.color)
        #if os(iOS)
        let host = UIHostingController(rootView: canvas)
        host.safeAreaRegions = []
        host.view.bounds = CGRect(origin:.zero,size:renderSize)
        host.view.backgroundColor = .clear
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        var success = false
        let data = UIGraphicsImageRenderer(size:renderSize,format:format).pngData { _ in
            success = host.view.drawHierarchy(in:host.view.bounds,afterScreenUpdates:true)
        }
        guard success else { throw InlineCardExportError.renderFailed }
        return data
        #else
        let host = NSHostingView(rootView:canvas)
        host.frame = NSRect(origin:.zero,size:renderSize)
        host.layoutSubtreeIfNeeded()
        guard let image = host.bitmapImageRepForCachingDisplay(in:host.bounds) else { throw InlineCardExportError.renderFailed }
        host.cacheDisplay(in:host.bounds,to:image)
        guard let data = image.representation(using:.png,properties:[:]) else { throw InlineCardExportError.renderFailed }
        return data
        #endif
    }
}

#if os(iOS)
struct InlineCardShare: UIViewControllerRepresentable {
    let url: URL
    let done: (Bool, Error?) -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems:[url],applicationActivities:nil)
        controller.completionWithItemsHandler = { _,completed,_,error in done(completed,error) }
        return controller
    }
    func updateUIViewController(_ uiViewController:UIActivityViewController, context:Context) {}
}
#endif
