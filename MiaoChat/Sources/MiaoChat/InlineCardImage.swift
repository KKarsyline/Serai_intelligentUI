import A2UICore
import A2UISwiftUI
import BasicCatalog
import BasicCatalogSwiftUI
import ImageIO
import SwiftDraw
import SwiftUI

enum InlineCardMedia: Sendable {
    case vector(SVG)
    case bitmap(CGImage)
    case svgBitmap(CGImage, CGSize)
    case animatedSVG(data: Data, poster: CGImage, size: CGSize)

    var size: CGSize {
        switch self {
        case .vector(let svg): svg.size
        case .svgBitmap(_, let size), .animatedSVG(_, _, let size): size
        case .bitmap(let image): CGSize(width: image.width, height: image.height)
        }
    }

    static func decode(_ bytes: Data, mime: String?, suffix: String) throws -> Self {
        let prefix = String(decoding: bytes.prefix(2048), as: UTF8.self)
        if mime?.lowercased() == "image/svg+xml" || suffix == "svg" || prefix.contains("<svg") {
            guard bytes.count <= 4_194_304, let svg = SVG(data: bytes),
                  svg.size.width.isFinite, svg.size.height.isFinite, svg.size.width > 0, svg.size.height > 0
            else { throw URLError(.cannotDecodeContentData) }
            return .vector(svg)
        }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 3072]
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
        else { throw URLError(.cannotDecodeContentData) }
        return .bitmap(cg)
    }

    static func inlineData(_ raw: String) throws -> (bytes: Data, mime: String) {
        guard raw.utf8.count <= 24_000_000, let comma = raw.firstIndex(of: ",") else { throw URLError(.badURL) }
        let header = raw[raw.index(raw.startIndex, offsetBy: 5)..<comma].lowercased().split(separator: ";")
        let body = raw[raw.index(after: comma)...]
        guard let mime = header.first, mime.hasPrefix("image/") else { throw URLError(.badURL) }
        let bytes = header.contains("base64")
            ? Data(base64Encoded: String(body))
            : body.removingPercentEncoding?.data(using: .utf8)
        guard let bytes else { throw URLError(.cannotDecodeContentData) }
        return (bytes, String(mime))
    }

    @concurrent static func load(_ raw: String) async throws -> Self {
        try Task.checkCancellation()
        if raw.prefix(5).lowercased() == "data:" {
            let (bytes, mime) = try inlineData(raw)
            if mime == "image/svg+xml" { return try await InlineCardSVG.render(bytes: bytes, frame: .original) }
            return try decode(bytes, mime: mime, suffix: "")
        }
        guard let url = BasicCatalog.sanitizeMediaURL(raw), ["http","https"].contains(url.scheme?.lowercased())
        else { throw URLError(.badURL) }
        let (file,response) = try await URLSession.shared.download(from: url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 24_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
        try Task.checkCancellation()
        return try decode(Data(contentsOf: file, options: .mappedIfSafe), mime: response.mimeType,
                          suffix: url.pathExtension.lowercased())
    }
}

/// An action retains the exact decoded pixels its source view presented, even if the same URL reloads.
final class InlineDisplayedMedia: Sendable, Equatable {
    let url: String
    let media: InlineCardMedia

    init(url: String, media: InlineCardMedia) {
        self.url = url
        self.media = media
    }

    static func == (lhs: InlineDisplayedMedia, rhs: InlineDisplayedMedia) -> Bool { lhs === rhs }
}

struct InlineMediaLoadKey: Equatable {
    let url: String?
    let retry: Int
}

private enum InlineImagePhase { case loading, ready(InlineCardMedia), failed }

struct InlineCardImage: View {
    let node: Node
    @EnvironmentObject private var runtime: CardRuntime
    @Environment(\.inlineCardAppearance) private var palette
    @Environment(\.inlinePageImageFillsFrame) private var fillsFrame
    @Environment(\.inlineExporting) private var exporting
    @State private var phase: InlineImagePhase = .loading
    @State private var retry = 0
    private var url: String { node.string(for: "url") ?? "" }
    private var variant: String { node.string(for: "variant") ?? "mediumFeature" }

    var body: some View {
        if exporting, let media = runtime.displayedMedia[node.id]?.media {
            let style = palette.node(node.id)
            let layout = InlineImageLayout(variant: variant, suppliedFit: node.string(for:"fit"), style: style, natural: media.size)
            Group {
                if fillsFrame { Color.clear }
                else { Color.clear.aspectRatio(layout.size.width / layout.size.height, contentMode:.fit)
                    .frame(maxWidth:layout.maxWidth, maxHeight:layout.maxHeight) }
            }
                .overlay { InlineMediaPicture(media:media, fit:fillsFrame ? node.string(for:"fit") ?? "cover" : layout.fit, exporting:true) }
                .background(style.color("background") ?? .clear)
                .clipShape(RoundedRectangle(cornerRadius:fillsFrame && style.dimension("radius") == nil ? 0 : layout.radius,style:.continuous))
        } else { liveBody }
    }

    @ViewBuilder private var liveBody: some View {
        let style = palette.node(node.id)
        let visiblePhase: InlineImagePhase = {
            if case .loading = phase, let model = runtime.surface?.dataModel,
               let media = InlineCardSVG.cachedOriginal(url: url, component: node.id, model: model) {
                return .ready(media)
            }
            return phase
        }()
        let natural: CGSize? = {
            if case .ready(let media) = visiblePhase { return media.size }
            return InlineCardSVG.viewportHint(url: url)
        }()
        let layout = InlineImageLayout(variant: variant, suppliedFit: node.string(for: "fit"), style: style, natural: natural)
        Group {
            if fillsFrame {
                Color.clear.overlay { picture(visiblePhase, fit: node.string(for: "fit") ?? "cover") }
            } else if variant == "header" && layout.width == nil {
                Color.clear.frame(maxWidth: .infinity).frame(height: layout.height).overlay { picture(visiblePhase, fit: layout.fit) }
            } else {
                Color.clear.aspectRatio(layout.size.width / layout.size.height, contentMode: .fit)
                    .frame(maxWidth: layout.maxWidth, maxHeight: layout.maxHeight)
                    .overlay { picture(visiblePhase, fit: layout.fit) }
            }
        }
        .background(style.color("background") ?? .clear)
        .clipShape(RoundedRectangle(cornerRadius: fillsFrame && style.dimension("radius") == nil ? 0 : layout.radius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(node.explicitAccessibilityAttributes?.label ?? node.string(for: "description") ?? "Image")
        .accessibilityIdentifier("a2ui-\(node.id)")
        .onDisappear { runtime.displayedMedia[node.id] = nil }
        .task(id: InlineMediaLoadKey(url: url, retry: retry)) { [url] in
            runtime.displayedMedia[node.id] = nil
            phase = .loading
            do {
                if InlineCardSVG.isInlineSVG(url), let model = runtime.surface?.dataModel {
                    await InlineCardSVG.observe(url: url, component: node.id, model: model) { image in
                        runtime.displayedMedia[node.id] = image.map { InlineDisplayedMedia(url:url,media:$0) }
                        phase = image.map { .ready($0) } ?? .failed
                    }
                    return
                }
                let loaded = try await InlineCardMedia.load(url)
                try Task.checkCancellation()
                runtime.displayedMedia[node.id] = .init(url: url, media: loaded)
                phase = .ready(loaded)
            } catch {
                if !Task.isCancelled { phase = .failed }
            }
        }
    }

    @ViewBuilder private func picture(_ phase: InlineImagePhase, fit: String) -> some View {
        switch phase {
        case .loading:
            ProgressView().controlSize(.small)
        case .failed:
            Button { retry += 1 } label: { Label("重新载入图片", systemImage: "arrow.clockwise").font(.caption) }
                .buttonStyle(.borderless)
        case .ready(let media):
            InlineMediaPicture(media: media, fit: fit)
        }
    }
}

struct InlineImageLayout {
    let width: CGFloat?
    let height: CGFloat?
    let size: CGSize
    let maxWidth: CGFloat
    let maxHeight: CGFloat?
    let radius: CGFloat
    let fit: String

    init(variant: String, suppliedFit: String?, style: InlineCardAppearance, natural: CGSize?) {
        let fixed: CGFloat? = variant == "avatar" ? 40.0 : variant == "icon" ? 24.0 : nil
        let width = style.dimension("width") ?? (fixed != nil ? style.dimension("height") : nil) ?? fixed
        let height = style.dimension("height") ?? (fixed != nil ? width : nil) ?? (variant == "header" ? 200 : nil)
        let aspect = natural.map { $0.width / $0.height } ?? 1
        let w = width ?? height.map { $0 * aspect } ?? natural?.width ?? 100
        let h = height ?? w / aspect
        let small = variant == "smallFeature"
        let maxWidth = width ?? (small ? min(100, w) : (height == nil ? w : .infinity))
        let maxHeight = height ?? (small ? 100 : (variant == "largeFeature" ? 400 : nil))
        let radius = style.dimension("radius").map(InlineCardRadius.snap)
            ?? (variant == "avatar" ? min(w,h)/2 : variant == "icon" ? 0 : InlineCardRadius.image)
        self.fit = suppliedFit ?? (variant == "avatar" || variant == "header" ? "cover" : "fill")
        self.radius = radius
        self.width = width
        self.height = height
        self.size = CGSize(width: w, height: h)
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
    }
}

struct InlineMediaPicture: View {
    let media: InlineCardMedia
    let fit: String
    var exporting = false

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let source = media.size
            let x = size.width / source.width
            let y = size.height / source.height
            let scale: CGFloat = switch fit {
            case "cover": max(x, y)
            case "none": 1
            case "scaleDown": min(1, min(x, y))
            default: min(x, y)
            }
            let drawn = fit == "fill" ? size : CGSize(width: source.width * scale, height: source.height * scale)
            Group {
                switch media {
                case .vector(let svg):
                    if exporting {
                        // SVGView fills filter caches after its first on-screen frame. An export gets one draw.
                        Canvas(colorMode: .linear) { context, bounds in
                            context.draw(svg, in: CGRect(origin: .zero, size: bounds))
                        }
                    } else {
                        SVGView(svg: svg).resizable()
                    }
                case .animatedSVG(let data, let poster, _):
                    if exporting {
                        Image(decorative: poster, scale: 1).resizable()
                    } else {
                        InlineAnimatedDrawing(data: data, poster: poster)
                    }
                case .bitmap(let bitmap), .svgBitmap(let bitmap, _): Image(decorative: bitmap, scale: 1).resizable()
                }
            }
            .frame(width: drawn.width, height: drawn.height)
            .position(x: size.width / 2, y: size.height / 2)
        }
    }
}
