import A2UICore
import Combine
import Foundation
import OrderedJSON
import SwiftDraw

/// A generated Image keeps its original artwork in its data URL. Slider and toggle values
/// supply only numbers for named SVG attributes, on the same surface as the controls.
enum InlineCardSVG {
    private final class Original {
        let media: InlineCardMedia
        init(_ media: InlineCardMedia) { self.media = media }
    }

    @MainActor private static let originals: NSCache<NSString, Original> = {
        let cache = NSCache<NSString, Original>()
        cache.countLimit = 24
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    enum Frame: Equatable, Sendable {
        case original
        case attributes([String: [String: Double]])
        case invalid
    }

    static func isInlineSVG(_ url: String) -> Bool {
        let type = "data:image/svg+xml"
        let prefix = url.prefix(type.count + 1).lowercased()
        return prefix == type + "," || prefix == type + ";"
    }

    /// Reserve the SVG's natural footprint on the first layout pass, before its pixels arrive.
    /// A clipped prefix is enough to read a normal root tag, even for a very large illustration.
    @MainActor private static let viewports: NSCache<NSString, SVGViewportReader> = {
        let cache = NSCache<NSString, SVGViewportReader>()
        cache.countLimit = 64
        return cache
    }()

    @MainActor static func viewportHint(url: String) -> CGSize? {
        guard isInlineSVG(url) else { return nil }
        let prefix = String(decoding: url.utf8.prefix(4096), as: UTF8.self)
        let key = prefix as NSString
        if let reader = viewports.object(forKey: key) { return reader.result }
        let reader = SVGViewportReader()
        viewports.setObject(reader, forKey: key)
        guard let comma = prefix.firstIndex(of: ",") else { return nil }
        let end: String.Index
        if prefix[..<comma].lowercased().split(separator: ";").contains("base64") {
            // Take whole base64 groups from the payload (all ASCII).
            let payload = prefix[prefix.index(after: comma)...]
            end = payload.index(payload.startIndex, offsetBy: payload.count / 4 * 4)
        } else {
            // Stop at a tag boundary so truncated escapes/UTF-8 after the root cannot erase the hint.
            let literal = prefix.lastIndex(of: ">").map { prefix.index(after: $0) }
            let encoded = prefix.range(of: "%3e", options: [.caseInsensitive, .backwards])?.upperBound
            end = max(literal ?? comma, encoded ?? comma)
        }
        if end > comma, let data = try? InlineCardMedia.inlineData(String(prefix[..<end])).bytes {
            reader.readRoot(data)
        }
        return reader.result
    }

    /// A synchronous snapshot for immutable artwork. Dynamic frames must always be
    /// derived from the current surface state and are deliberately excluded.
    @MainActor
    static func cachedOriginal(url: String, component: String, model: DataModel) -> InlineCardMedia? {
        guard isInlineSVG(url), url.utf8.count <= 3 * InlineSVGDocument.boundByteLimit + 256,
              let original = originals.object(forKey: url as NSString),
              frame(component: component, state: model.data) == .original else { return nil }
        return original.media
    }

    @MainActor
    static func frames(component: String, model: DataModel) -> AnyPublisher<Frame, Never> {
        model.dataPublisher.map { frame(component: component, state: $0) }.removeDuplicates().eraseToAnyPublisher()
    }

    static func frame(component: String, state: OrderedJSON.JSONValue) -> Frame {
        let nodes = state.objectValue?["seraiStyle"]?.objectValue?["nodes"]?.objectValue
        guard let field = nodes?[component]?.objectValue?["bindings"] else { return .original }
        guard let bindings = field.arrayValue, bindings.count <= 32 else { return .invalid }
        if bindings.isEmpty { return .original }
        var attributes = [String: [String: Double]]()
        for item in bindings {
            guard let binding = item.objectValue,
                  let id = binding["id"]?.stringValue, !id.isEmpty, id.utf8.count <= 128,
                  let attr = binding["attribute"]?.stringValue, InlineSVGDocument.isScalarName(attr),
                  let path = binding["path"]?.stringValue, path.hasPrefix("/"), path.utf8.count <= 512,
                  let low = binding["min"]?.doubleValue, let high = binding["max"]?.doubleValue,
                  let from = binding["from"]?.doubleValue, let to = binding["to"]?.doubleValue,
                  low.isFinite, high.isFinite, high > low, (high - low).isFinite,
                  abs(from) <= 1_000_000, abs(to) <= 1_000_000 else { return .invalid }
            let value = state[path]
            guard let number = value?.doubleValue ?? value?.boolValue.map({ $0 ? 1 : 0 }),
                  number.isFinite else { continue }
            let fraction = (min(high, max(low, number)) - low) / (high - low)
            attributes[id, default: [:]][attr] = from + fraction * (to - from)
        }
        return .attributes(attributes)
    }

    @MainActor
    static func observe(url: String, component: String, model: DataModel, draw: (InlineCardMedia?) -> Void) async {
        let (framesToDraw, continuation) = AsyncStream<Frame>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let subscription = frames(component: component, model: model).sink { continuation.yield($0) }
        defer { subscription.cancel(); continuation.finish() }
        let key = url.utf8.count <= 3 * InlineSVGDocument.boundByteLimit + 256 ? url as NSString : nil
        var prepared: (document: InlineSVGDocument, bound: Bool)?
        for await frame in framesToDraw {
            guard !Task.isCancelled else { return }
            if frame == .invalid { draw(nil); continue }
            let bound = frame != .original
            do {
                if !bound, let key, let original = originals.object(forKey: key) {
                    draw(original.media)
                    continue
                }
                if prepared?.bound != bound {
                    prepared = (try await prepare(url: url, bound: bound), bound)
                }
                guard let prepared else { continue }
                let media = try await render(document: prepared.document, frame: frame)
                try Task.checkCancellation()
                if !bound, let key {
                    let cost: CGFloat
                    switch media {
                    case .svgBitmap(let image, _), .bitmap(let image): cost = CGFloat(image.bytesPerRow * image.height)
                    case .animatedSVG(let data, let poster, _): cost = CGFloat(data.count + poster.bytesPerRow * poster.height)
                    case .vector: cost = media.size.width * media.size.height * 4
                    }
                    let total = cost + CGFloat(key.length * 2)
                    if total < CGFloat(originals.totalCostLimit) {
                        originals.setObject(Original(media), forKey: key, cost: Int(total))
                    }
                }
                draw(media)
            } catch {
                if Task.isCancelled { return }
                #if DEBUG
                print("[InlineSVG] " + component + ": " + error.localizedDescription)
                #endif
                draw(nil)
            }
        }
    }

    @concurrent private static func prepare(url: String, bound: Bool) async throws -> InlineSVGDocument {
        try Task.checkCancellation()
        if bound && url.utf8.count > 3 * InlineSVGDocument.boundByteLimit + 256 { throw URLError(.dataLengthExceedsMaximum) }
        return try InlineSVGDocument(InlineCardMedia.inlineData(url).bytes, bound: bound)
    }

    @concurrent static func render(bytes: Data, frame: Frame) async throws -> InlineCardMedia {
        try Task.checkCancellation()
        return try await render(document: InlineSVGDocument(bytes, bound: frame != .original), frame: frame)
    }

    @concurrent private static func render(document: InlineSVGDocument, frame: Frame) async throws -> InlineCardMedia {
        try Task.checkCancellation()
        let edits: [String: [String: Double]]
        switch frame {
        case .invalid: throw URLError(.cannotDecodeContentData)
        case .original: edits = [:]
        case .attributes(let values): edits = values
        }
        let data = try document.data(applying: edits)
        if document.hasAnimation {
            let live = try document.data(applying: edits, animated: true)
            guard case .svgBitmap(let poster, let size) = try await InlineSVGImageRenderer.rasterize(data) else {
                throw URLError(.cannotDecodeContentData)
            }
            return .animatedSVG(data: live, poster: poster, size: size)
        }
        if document.needsImageEngine { return try await InlineSVGImageRenderer.rasterize(data) }
        return try InlineCardMedia.decode(data, mime: "image/svg+xml", suffix: "")
    }
}

private final class SVGViewportReader: NSObject, XMLParserDelegate {
    private(set) var result: CGSize?

    func readRoot(_ bytes: Data) {
        // This is only a layout hint; the full drawing is still checked by InlineSVGDocument.
        guard !bytes.contains(0), bytes.range(of: Data("<!DOCTYPE".utf8)) == nil,
              bytes.range(of: Data("<!ENTITY".utf8)) == nil else { return }
        let parser = XMLParser(data: bytes)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = self
        _ = parser.parse()
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes fields: [String: String]) {
        defer { parser.abortParsing() }
        guard name == "svg", namespaceURI == nil || namespaceURI == "http://www.w3.org/2000/svg" else { return }
        func length(_ raw: String?) -> Double? {
            guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            if value.hasSuffix("px") { value.removeLast(2) }
            guard let number = Double(value), number.isFinite, (0.000001...1_000_000).contains(number) else { return nil }
            return number
        }
        let width = length(fields["width"]), height = length(fields["height"])
        if let width, let height { result = CGSize(width: width, height: height); return }
        let box = fields["viewBox"]?.split { $0.isWhitespace || $0 == "," }
        guard let box, box.count == 4, let w = length(String(box[2])), let h = length(String(box[3])) else { return }
        guard fields["width"] == nil || width != nil, fields["height"] == nil || height != nil else { return }
        let newW = width ?? height.map { $0 * (w / h) } ?? w
        let newH = height ?? width.map { $0 * (h / w) } ?? h
        if newW.isFinite && newH.isFinite { result = CGSize(width: newW, height: newH) }
    }
}
