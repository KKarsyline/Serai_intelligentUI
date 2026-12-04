import A2UICore
import Combine
import ImageIO
import OrderedJSON
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

struct InlineInkStroke: Equatable {
    var points: [CGPoint]
    let color: String
    /// Fraction of the canvas's shorter side.
    let width: CGFloat

    init(points: [CGPoint], color: String, width: CGFloat) {
        self.points = points
        self.color = color
        self.width = width
    }

    // Each pair of normalized coordinates uses three bytes (12 bits per axis).
    var stored: OrderedJSON.JSONValue {
        var bytes = Data(capacity: points.count * 3)
        for point in points {
            let x = Int((min(1, max(0, point.x)) * 4095).rounded())
            let y = Int((min(1, max(0, point.y)) * 4095).rounded())
            bytes.append(UInt8(x >> 4))
            bytes.append(UInt8(((x & 15) << 4) | (y >> 8)))
            bytes.append(UInt8(y & 255))
        }
        return .object(["points": .string(bytes.base64EncodedString()), "color": .string(color), "width": .number(width)])
    }

    init?(_ value: OrderedJSON.JSONValue) {
        guard let obj = value.objectValue, let color = obj["color"]?.stringValue, InlineCardAppearance.color(hex: color) != nil,
              let width = obj["width"]?.doubleValue, width > 0, width <= 1,
              let packed = obj["points"]?.stringValue, packed.utf8.count <= 32_768,
              let bytes = Data(base64Encoded: packed), !bytes.isEmpty, bytes.count.isMultiple(of: 3) else { return nil }
        self.init(points: stride(from: 0, to: bytes.count, by: 3).map { index in
            let middle = Int(bytes[index + 1])
            return CGPoint(x: CGFloat(Int(bytes[index]) * 16 + (middle >> 4)) / 4095,
                           y: CGFloat((middle & 15) * 256 + Int(bytes[index + 2])) / 4095)
        }, color: color, width: width)
    }

    @MainActor
    func paint(in context: GraphicsContext, size: CGSize) {
        guard let first = points.first, let color = InlineCardAppearance.color(hex: color) else { return }
        let paint = GraphicsContext.Shading.color(color)
        let diameter = width * min(size.width, size.height)
        func scaled(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * size.width, y: p.y * size.height) }
        let start = scaled(first)
        if points.count == 1 {
            context.fill(Path(ellipseIn: CGRect(x: start.x - diameter / 2, y: start.y - diameter / 2,
                                               width: diameter, height: diameter)), with: paint)
        } else {
            var path = Path()
            path.move(to: start)
            for point in points.dropFirst() { path.addLine(to: scaled(point)) }
            context.stroke(path, with: paint, style: StrokeStyle(lineWidth: diameter, lineCap: .round, lineJoin: .round))
        }
    }
}

struct InlineCanvasArt {
    let aspect: CGFloat
    let background: Color
    let image: String?
    let strokes: [InlineInkStroke]

    init?(_ value: OrderedJSON.JSONValue?) {
        guard let fields = value?.objectValue else { return nil }
        let aspect = fields["aspectRatio"]?.doubleValue ?? 1.5
        guard aspect.isFinite, aspect > 0 else { return nil }
        self.aspect = min(8, max(0.125, aspect))
        background = fields["background"]?.stringValue.flatMap(InlineCardAppearance.color(hex:)) ?? .white
        if let source = fields["image"], source.stringValue?.isEmpty != false { return nil }
        image = fields["image"]?.stringValue
        let array = fields["strokes"]?.arrayValue ?? []
        guard fields["strokes"] == nil || fields["strokes"]?.arrayValue != nil else { return nil }
        strokes = array.compactMap(InlineInkStroke.init)
        guard strokes.count == array.count else { return nil }
    }

    @MainActor
    static func write(strokes: [OrderedJSON.JSONValue], path: String, model: DataModel) throws {
        guard model.get(path)?.objectValue != nil else { throw URLError(.cannotDecodeContentData) }
        let target = path + "/strokes"
        let value = OrderedJSON.JSONValue.array(strokes)
        let candidate = DataModel(initial: model.data)
        try candidate.setThrowing(target, value: value)
        // The backend checks compact UTF-8 JSON for the entire card, including the background art.
        guard try JSONEncoder().encode(candidate.data).count <= 32_768 else { throw URLError(.dataLengthExceedsMaximum) }
        try model.setThrowing(target, value: value)
    }
}

private struct InlineCanvasPicture: View {
    let art: InlineCanvasArt
    let base: InlineCardMedia?
    var active: InlineInkStroke?
    var exporting = false

    var body: some View {
        ZStack {
            art.background
            if let base { InlineMediaPicture(media: base, fit: "contain", exporting: exporting) }
            Canvas { context, size in
                for stroke in art.strokes { stroke.paint(in: context, size: size) }
                active?.paint(in: context, size: size)
            }
        }.clipped()
    }
}

struct InlineCardCanvas: View {
    let component: String
    let path: String
    @EnvironmentObject private var runtime: CardRuntime
    @State private var art: InlineCanvasArt?
    @State private var artSubscription: AnyCancellable?
    @State private var base: InlineCardMedia?
    @State private var baseFailed = false
    @State private var retry = 0
    @State private var active: InlineInkStroke?
    @State private var sampleSpacing: CGFloat = 1
    @State private var color: Color = .black
    @Environment(\.self) private var environment
    @State private var message: String?
    @GestureState private var dragging = false

    static func path(in text: String?) -> String? {
        let prefix = "serai:canvas:"
        guard let text, text.hasPrefix(prefix + "/"), text.count > prefix.count + 1 else { return nil }
        return String(text.dropFirst(prefix.count))
    }

    @Environment(\.inlineExporting) private var exporting

    var body: some View {
        if exporting, let art = InlineCanvasArt(runtime.surface?.dataModel.get(path)) {
            InlineCanvasPicture(art:art, base:runtime.displayedMedia[component]?.media, exporting:true)
                .aspectRatio(art.aspect, contentMode:.fit)
        } else { liveBody }
    }

    private var liveBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let art {
                Color.clear.aspectRatio(art.aspect, contentMode: .fit)
                    .overlay {
                        GeometryReader { geometry in
                            InlineCanvasPicture(art: art, base: base, active: active)
                                .contentShape(Rectangle())
                                #if os(iOS)
                                .overlay {
                                    InlineCanvasTouchView { phase, point in
                                        switch phase {
                                        case .began: beginStroke(at: point, size: geometry.size)
                                        case .changed: sample(point, size: geometry.size)
                                        case .ended: finishStroke(at: point, size: geometry.size)
                                        default: active = nil
                                        }
                                    }.accessibilityHidden(true)
                                }
                                #else
                                .highPriorityGesture(gesture(size: geometry.size))
                                #endif
                                .accessibilityLabel("画布")
                                .accessibilityIdentifier("a2ui-\(component)-ink")
                                .overlay {
                                    if art.image != nil && base == nil {
                                        if baseFailed {
                                            Button { retry += 1 } label: {
                                                Label("重新载入底图", systemImage: "arrow.clockwise")
                                            }.buttonStyle(.borderless)
                                        }
                                        else { ProgressView() }
                                    }
                                }
                        }
                    }
                    .overlay { Rectangle().strokeBorder(.secondary.opacity(0.3), lineWidth: 1).allowsHitTesting(false) }
                HStack(spacing: 14) {
                    ColorPicker("画笔颜色", selection: $color, supportsOpacity: false).labelsHidden()
                    Button { changeStrokes(adding: nil) } label: { Image(systemName: "arrow.uturn.backward") }
                        .accessibilityLabel("撤销上一笔")
                        .accessibilityIdentifier("a2ui-\(component)-undo")
                        .disabled(art.strokes.isEmpty)
                    if let message { Text(message).font(.caption) }
                }.buttonStyle(.borderless)
            } else {
                Text("画布数据不可用").font(.caption)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("a2ui-\(component)")
        .onChange(of: path, initial: true) { _, path in
            guard let model = runtime.surface?.dataModel else { return }
            art = InlineCanvasArt(model.get(path))
            artSubscription = try? model.watch(path) { art = InlineCanvasArt($0) }
        }
        .onDisappear {
            artSubscription = nil
            runtime.displayedMedia[component] = nil
        }
        .onChange(of: dragging) { _, now in if !now { active = nil } }
        .task(id: InlineMediaLoadKey(url: art?.image, retry: retry)) { [url = art?.image] in
            runtime.displayedMedia[component] = nil
            base = nil
            baseFailed = false
            guard let url else { return }
            do {
                if InlineCardSVG.isInlineSVG(url), let model = runtime.surface?.dataModel {
                    await InlineCardSVG.observe(url: url, component: component, model: model) { svg in
                        runtime.displayedMedia[component] = svg.map { InlineDisplayedMedia(url:url,media:$0) }
                        base = svg
                        baseFailed = svg == nil
                    }
                } else {
                    let media = try await InlineCardMedia.load(url)
                    try Task.checkCancellation()
                    runtime.displayedMedia[component] = .init(url: url, media: media)
                    base = media
                }
            } catch {
                if !Task.isCancelled { baseFailed = true }
            }
        }
    }

    #if !os(iOS)
    private func gesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { value in
                if active == nil { beginStroke(at: value.startLocation, size: size) }
                sample(value.location, size: size)
            }
            .onEnded { finishStroke(at: $0.location, size: size) }
    }
    #endif

    private func beginStroke(at point: CGPoint, size: CGSize) {
        guard art?.image == nil || base != nil else { return }
        sampleSpacing = 1
        active = .init(points: [], color: InlineCardAppearance.hex(color, in: environment), width: 0.012)
        sample(point, size: size)
    }

    private func finishStroke(at point: CGPoint, size: CGSize) {
        sample(point, size: size, final: true)
        if let active { changeStrokes(adding: active) }
        active = nil
    }

    private func sample(_ point: CGPoint, size: CGSize, final: Bool = false) {
        guard size.width > 0, size.height > 0, active != nil else { return }
        let next = CGPoint(x: min(1, max(0, point.x / size.width)), y: min(1, max(0, point.y / size.height)))
        if let last = active?.points.last {
            let distance = hypot((next.x - last.x) * size.width, (next.y - last.y) * size.height)
            guard final ? distance > 0 : distance >= sampleSpacing else { return }
        }
        if let points = active?.points, points.count >= 1024 {
            active?.points = stride(from: 0, to: points.count, by: 2).map { points[$0] }
            sampleSpacing *= 2
        }
        active?.points.append(next)
    }

    // Commit once at finger-up. CardRuntime then coalesces saves with the other card controls.
    private func changeStrokes(adding stroke: InlineInkStroke?) {
        guard let model = runtime.surface?.dataModel else { return }
        var values = model.get(path + "/strokes")?.arrayValue ?? []
        if let stroke { values.append(stroke.stored) }
        else if !values.isEmpty { values.removeLast() }
        do {
            try InlineCanvasArt.write(strokes: values, path: path, model: model)
            message = nil
        } catch {
            message = "此笔未保存，画布空间已满"
        }
    }
}

#if os(iOS)
/// One chat owns this reference across the drawer, manual scrolling and hosted rows.
@MainActor
final class ChatInkTouch {
    weak var owner: UIView?
    weak var controlTouch: UITouch?
    var isTouchingControl: Bool {
        guard let phase = controlTouch?.phase else { return false }
        return phase == .began || phase == .moved || phase == .stationary
    }
}

extension EnvironmentValues {
    @Entry var chatInkTouch: ChatInkTouch? = nil
}

/// Claim the touch on contact so an enclosing list cannot start panning halfway
/// through an adjustment. The slider or switch still handles its own input.
struct InlineControlTouch: UIGestureRecognizerRepresentable {
    @Environment(\.chatInkTouch) private var inkTouch

    final class Observer: UIGestureRecognizer {
        weak var registry: ChatInkTouch?
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            registry?.controlTouch = touches.first
            state = .recognized
        }

        override func canPrevent(_ other: UIGestureRecognizer) -> Bool {
            guard let scroll = other.view as? UIScrollView else { return false }
            return other === scroll.panGestureRecognizer && view?.isDescendant(of: scroll) == true
        }

        override func shouldBeRequiredToFail(by other: UIGestureRecognizer) -> Bool {
            canPrevent(other)
        }
    }

    func makeUIGestureRecognizer(context: Context) -> Observer {
        let observer = Observer(target: nil, action: nil)
        observer.cancelsTouchesInView = false
        observer.registry = inkTouch
        return observer
    }
    func updateUIGestureRecognizer(_ observer: Observer, context: Context) {
        observer.registry = inkTouch
    }
}

/// A hosted chat row sits inside a UIKit collection view. Its pan must wait for a touch
/// starting on the artwork. Touches elsewhere never enter this recognizer's view.
private struct InlineCanvasTouchView: UIViewRepresentable {
    @Environment(\.chatInkTouch) private var inkTouch
    var touch: (UIGestureRecognizer.State, CGPoint) -> Void

    final class Surface: UIView {
        weak var inkTouch: ChatInkTouch?
        var touch: ((UIGestureRecognizer.State, CGPoint) -> Void)?
        private lazy var ink = UILongPressGestureRecognizer(target: self, action: #selector(handleInk))

        override init(frame: CGRect) {
            super.init(frame: frame)
            ink.minimumPressDuration = 0
            ink.allowableMovement = .greatestFiniteMagnitude
            ink.delaysTouchesBegan = false
            addGestureRecognizer(ink)
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else {
                releaseInkTouch()
                return
            }
            var parent = superview
            while let view = parent {
                if let scroll = view as? UIScrollView { scroll.panGestureRecognizer.require(toFail: ink) }
                parent = view.superview
            }
        }

        private func releaseInkTouch() {
            if inkTouch?.owner === self { inkTouch?.owner = nil }
        }

        @objc private func handleInk() {
            switch ink.state {
            case .began: inkTouch?.owner = self
            case .ended, .cancelled, .failed: releaseInkTouch()
            default: break
            }
            touch?(ink.state, ink.location(in: self))
        }
    }

    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) {
        view.inkTouch = inkTouch
        view.touch = touch
    }
}
#endif

@MainActor
enum InlineCardSnapshot {
    static func png(card: InlineUICard, target: String, state: [String: JSONValue],
                    displayedMedia: InlineDisplayedMedia? = nil) async throws -> Data {
        // Resolve this exact revision and tap state, including Image bindings and catalog defaults.
        var captured = card
        captured.state = state
        let runtime = CardRuntime()
        runtime.apply(captured)
        guard let surface = runtime.surface, let root = surface.rootNode else { throw URLError(.cannotDecodeContentData) }
        var todo = [root]
        var visited = Set<String>()
        while let node = todo.popLast() {
            guard visited.insert(node.id).inserted else { continue }
            guard node.id == target else { todo.append(contentsOf: node.allChildNodes); continue }

            if node.type == "Text", let path = InlineCardCanvas.path(in: node.string(for: "text")),
               let art = InlineCanvasArt(surface.dataModel.get(path)) {
                let base: InlineCardMedia?
                if let url = art.image { base = try await media(url, component: target, model: surface.dataModel, displayed: displayedMedia) }
                else { base = nil }
                let size = CGSize(width: 1024 * min(1, art.aspect), height: 1024 / max(1, art.aspect))
                return try encode(InlineCanvasPicture(art: art, base: base, exporting: true), size: size)
            }
            if node.type == "Image", let url = node.string(for: "url") {
                let image = try await media(url, component: target, model: surface.dataModel, displayed: displayedMedia)
                let style = InlineCardAppearance(state["seraiStyle"]).node(target)
                let layout = InlineImageLayout(variant: node.string(for: "variant") ?? "mediumFeature",
                                              suppliedFit: node.string(for: "fit"), style: style, natural: image.size)
                return try encode(InlineMediaPicture(media: image, fit: layout.fit, exporting: true)
                    .background(style.color("background") ?? .clear)
                    .clipShape(RoundedRectangle(cornerRadius: layout.radius, style: .continuous)), size: layout.size)
            }
            break
        }
        throw URLError(.resourceUnavailable)
    }

    private static func media(_ url: String, component: String, model: DataModel,
                              displayed: InlineDisplayedMedia?) async throws -> InlineCardMedia {
        if InlineCardSVG.isInlineSVG(url) {
            let frame = InlineCardSVG.frame(component: component, state: model.data)
            if case .attributes = frame, url.utf8.count > 3 * InlineSVGDocument.boundByteLimit + 256 { throw URLError(.dataLengthExceedsMaximum) }
            return try await InlineCardSVG.render(bytes: InlineCardMedia.inlineData(url).bytes, frame: frame)
        }
        guard let displayed, displayed.url == url else { throw SnapshotError.imageNotReady }
        return displayed.media
    }

    private enum SnapshotError: LocalizedError {
        case imageNotReady
        var errorDescription: String? { "请等图片显示后再发送。" }
    }

    private static func encode(_ picture: some View, size: CGSize) throws -> Data {
        try Task.checkCancellation()
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            throw URLError(.cannotDecodeContentData)
        }
        let renderer = ImageRenderer(content: picture.frame(width: size.width, height: size.height))
        renderer.scale = 1024 / max(size.width, size.height)
        guard let image = renderer.cgImage else { throw URLError(.cannotDecodeContentData) }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw URLError(.cannotCreateFile)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw URLError(.cannotCreateFile) }
        return data as Data
    }
}
