import Foundation

/// Compile the immutable artwork once. Only opening tags with an authored ID can change per frame.
struct InlineSVGDocument: Sendable {
    static let boundByteLimit = 96_000
    static let staticByteLimit = 4_194_304
    static let numericAttributes: Set<String> = [
        "x", "y", "x1", "x2", "y1", "y2", "cx", "cy", "r", "rx", "ry", "width", "height",
        "opacity", "fill-opacity", "stroke-opacity", "stroke-width", "stroke-dashoffset",
        "font-size", "offset", "stop-opacity"
    ]

    // Additional scalar bindings must already be numeric attributes on a filter primitive.
    static func isScalarName(_ name: String) -> Bool {
        if numericAttributes.contains(name) { return true }
        return name.utf8.count <= 64 && name.wholeMatch(of: #/[a-zA-Z][a-zA-Z0-9-]*/#) != nil
            && !name.lowercased().hasPrefix("on")
            && !["id", "href", "style", "class", "xmlns", "in", "in2", "result", "filter", "mask"].contains(name)
    }

    private struct Segment: Sendable {
        let prefix: String
        let id: String
        let name: String
        let escapedAttributes: [String: String]
        let originalTag: String
    }

    private enum Part: Sendable {
        case element(Segment)
        case animation(prefix: String, tag: String)
    }

    private let segments: [Part]
    let hasAnimation: Bool
    private let suffix: String
    let needsImageEngine: Bool

    init(_ bytes: Data, bound: Bool) throws {
        guard bytes.count <= (bound ? Self.boundByteLimit : Self.staticByteLimit),
              !bytes.contains(0), let text = String(data: bytes, encoding: .utf8),
              !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY") else {
            throw DrawingError(reason: "Unsupported SVG encoding, declaration or size")
        }
        let parser = XMLParser(data: bytes)
        let reader = Reader(bound: bound)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let parsed = parser.parse()
        guard parsed, parser.parserError == nil, reader.failure == nil, reader.depth == 0, reader.elements > 0 else {
            throw reader.failure ?? DrawingError(reason: "Malformed SVG")
        }
        hasAnimation = reader.animationCount > 0
        segments = reader.segments
        suffix = reader.literal
        needsImageEngine = reader.rich
    }

    func data(applying attributes: [String: [String: Double]], animated: Bool = false) throws -> Data {
        var text = ""
        for token in segments {
            if case .animation(let prefix, let tag) = token {
                text += prefix
                if animated { text += tag }
                continue
            }
            guard case .element(let part) = token else { continue }
            text += part.prefix
            guard let edits = attributes[part.id], !edits.isEmpty else {
                text += part.originalTag
                continue
            }
            var fields = part.escapedAttributes
            for (key, number) in edits {
                let existingScalar = part.name.hasPrefix("fe") && fields[key].flatMap(Double.init)?.isFinite == true
                guard InlineSVGDocument.isScalarName(key), number.isFinite,
                      InlineSVGDocument.numericAttributes.contains(key) || existingScalar else {
                    throw DrawingError(reason: "Invalid numeric SVG binding")
                }
                fields[key] = String(number)
            }
            text += Self.open(part.name, fields)
        }
        text += suffix
        return Data(text.utf8)
    }

    private static func open(_ name: String, _ escaped: [String: String]) -> String {
        "<" + name + escaped.map { " " + $0.key + "=\"" + $0.value + "\"" }.joined() + ">"
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private struct DrawingError: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        // Known inexpensive native vectors. Other passive drawing features use the system SVG image decoder.
        static let nativeElements: Set<String> = ["svg","defs","g","rect","circle","ellipse","line","path","polygon","polyline","text","tspan","linearGradient","radialGradient","stop","pattern","clipPath","title","desc"]
        static let nativeAttributes = InlineSVGDocument.numericAttributes.union([
            "id","viewBox","preserveAspectRatio","d","points","transform","fill","stroke","fill-rule","clip-rule",
            "stroke-linecap","stroke-linejoin","stroke-miterlimit","stroke-dasharray","stop-color","color","gradientUnits",
            "gradientTransform","spreadMethod","fx","fy","fr","patternUnits","patternContentUnits","patternTransform",
            "clipPathUnits","clip-path","font-family","font-weight","font-style","text-anchor","dominant-baseline",
            "dx","dy","letter-spacing","textLength","lengthAdjust","version","shape-rendering","vector-effect"
        ])
        static let forbidden: Set<String> = ["script","foreignObject","image","feImage","a","animate","animateColor",
                                             "animateTransform","animateMotion","set","discard","handler","audio","video","iframe"]
        let bound: Bool
        var segments: [Part] = []
        var insideAnimation = false
        var animationCount = 0
        var literal = ""
        var depth = 0
        var elements = 0
        var rich = false
        var styleText: String?
        var metadataDepth: Int?
        var failure: DrawingError?

        init(bound: Bool) { self.bound = bound }

        private func reject(_ p: XMLParser, _ why: String) {
            failure = DrawingError(reason: why)
            p.abortParsing()
        }

        // CSS declarations are preserved as drawing data. Only local fragment paint references may resolve.
        private func localResources(_ value: String) -> Bool {
            guard !value.contains("\\"), !value.contains("/*"), !value.contains("@"),
                  !value.localizedCaseInsensitiveContains("://"), !value.localizedCaseInsensitiveContains("data:") else { return false }
            let remainder = value.replacing(#/(?i)url\(\s*(?:#[\w.:-]+|'#[\w.:-]+'|"#[\w.:-]+")\s*\)/#, with: "")
            return !remainder.localizedCaseInsensitiveContains("url(")
        }

        func parser(_ p: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes source: [String: String]) {
            guard !insideAnimation else { reject(p, "SVG animation must have no children"); return }
            guard styleText == nil else { reject(p, "Unexpected element inside SVG stylesheet"); return }
            depth += 1
            elements += 1
            guard depth <= (bound ? 48 : 128), elements <= (bound ? 2048 : 65_536) else {
                reject(p, "SVG structural limit exceeded"); return
            }
            if metadataDepth != nil { return }
            if depth > 1, name == "metadata" || name.contains(":") {
                metadataDepth = depth
                return
            }
            if name == "animate" || name == "animateTransform" {
                guard depth > 1, animationCount < 128, InlineSVGTiming.accepts(name, source) else {
                    reject(p, "Invalid SVG animation track"); return
                }
                let tag = InlineSVGDocument.open(name, source.mapValues(InlineSVGDocument.escape)) + "</" + name + ">"
                segments.append(.animation(prefix: literal, tag: tag))
                literal = ""
                insideAnimation = true
                animationCount += 1
                return
            }
            guard (depth != 1 || (elements == 1 && name == "svg")), !name.contains(":"),
                  !Self.forbidden.contains(name) else { reject(p, "Unsupported SVG element: " + name); return }
            rich = rich || !Self.nativeElements.contains(name)
            if name == "style" { styleText = "" }
            var fields: [String: String] = [:]
            for (key, value) in source {
                if key == "xmlns" || key == "xmlns:xlink" {
                    let expected = key == "xmlns" ? "http://www.w3.org/2000/svg" : "http://www.w3.org/1999/xlink"
                    guard value == expected else { reject(p, "Unexpected SVG namespace"); return }
                } else if key.hasPrefix("xmlns:") || (key.contains(":") && !key.hasPrefix("xml:") && !key.hasPrefix("xlink:")) {
                    // Editor-specific namespaces do not contribute to the drawing.
                    continue
                } else if key.hasPrefix("data-") || key.hasPrefix("aria-") || ["role","pointer-events"].contains(key) {
                    // Inert metadata can also be used in local stylesheet selectors.
                } else {
                    guard !key.lowercased().hasPrefix("on"), !key.contains(":") || ["xlink:href","xml:space","xml:lang"].contains(key)
                    else { reject(p, "Unsupported SVG attribute: " + key); return }
                    if key == "href" || key == "xlink:href" {
                        guard value.wholeMatch(of: #/#[\w.:-]+/#) != nil else { reject(p, "Nonlocal SVG reference"); return }
                    } else if key == "style" || value.localizedCaseInsensitiveContains("url") || value.contains("\\") || value.contains("/*") {
                        guard localResources(value) else { reject(p, "Unsupported SVG resource reference"); return }
                    }
                    rich = rich || !Self.nativeAttributes.contains(key)
                }
                fields[key] = InlineSVGDocument.escape(value)
            }
            if depth == 1 {
                fields["xmlns"] = "http://www.w3.org/2000/svg"
                fields["xmlns:xlink"] = "http://www.w3.org/1999/xlink"
                // SVG-as-image needs an intrinsic viewport for a viewBox-only drawing.
                if fields["width"] == nil, fields["height"] == nil, let box = source["viewBox"] {
                    let numbers = box.split { $0.isWhitespace || $0 == "," }.compactMap { Double($0) }
                    if numbers.count == 4, numbers[2].isFinite, numbers[3].isFinite, numbers[2] > 0, numbers[3] > 0 {
                        fields["width"] = String(numbers[2]); fields["height"] = String(numbers[3])
                    }
                }
            }
            let tag = InlineSVGDocument.open(name, fields)
            if let id = source["id"] {
                segments.append(.element(Segment(prefix: literal, id: id, name: name, escapedAttributes: fields, originalTag: tag)))
                literal = ""
            } else {
                literal += tag
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if insideAnimation { insideAnimation = false; depth -= 1; return }
            if let skipped = metadataDepth {
                if depth == skipped { metadataDepth = nil }
                depth -= 1
                return
            }
            if name == "style", let css = styleText {
                guard localResources(css) else { reject(parser, "Nonlocal SVG stylesheet resource"); return }
                literal += InlineSVGDocument.escape(css)
                styleText = nil
            }
            literal += "</" + name + ">"
            depth -= 1
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if insideAnimation {
                if !string.allSatisfy(\.isWhitespace) { reject(parser, "Unexpected SVG animation content") }
                return
            }
            guard metadataDepth == nil else { return }
            if styleText != nil { styleText?.append(string) } else { literal += InlineSVGDocument.escape(string) }
        }
        func parser(_ parser: XMLParser, foundCDATA data: Data) { self.parser(parser, foundCharacters: String(decoding: data, as: UTF8.self)) }
    }
}

/// Declarative tracks target their immediate SVG parent, on the document's shared clock.
private enum InlineSVGTiming {
    private static let timingFields: Set<String> = [
        "attributeName", "from", "to", "values", "dur", "begin", "repeatCount",
        "fill", "keyTimes", "calcMode", "keySplines", "attributeType", "additive"
    ]

    static func accepts(_ name: String, _ fields: [String: String]) -> Bool {
        let transform = name == "animateTransform"
        let allowed = transform ? timingFields.union(["type"]) : timingFields
        guard fields.keys.allSatisfy(allowed.contains),
              let attr = fields["attributeName"],
              let duration = fields["dur"].flatMap(seconds), duration > 0, duration <= 86_400,
              ["remove","freeze"].contains(fields["fill"] ?? "remove") else { return false }
        guard ["XML", "auto"].contains(fields["attributeType"] ?? "auto"),
              ["sum", "replace"].contains(fields["additive"] ?? "replace") else { return false }
        if let begin = fields["begin"], seconds(begin) == nil { return false }
        if let count = fields["repeatCount"], count != "indefinite" {
            guard let n = number(count), n > 0 else { return false }
        }

        let arities: Set<Int>
        if transform {
            guard attr == "transform" else { return false }
            switch fields["type"] {
            case "translate","scale": arities = [1, 2]
            case "rotate": arities = [1, 3]
            case "skewX","skewY": arities = [1]
            default: return false
            }
        } else {
            guard InlineSVGDocument.numericAttributes.contains(attr) || attr == "d" || attr == "points" else { return false }
            arities = [1]
        }
        let frames: [String]
        if let value = fields["values"] {
            guard fields["from"] == nil, fields["to"] == nil else { return false }
            frames = value.components(separatedBy: ";")
        } else if let from = fields["from"], let to = fields["to"] {
            frames = [from, to]
        } else { return false }
        guard (2...120).contains(frames.count) else { return false }
        if attr == "d" {
            guard let shape = pathShape(frames[0]), frames.dropFirst().allSatisfy({ pathShape($0) == shape }) else { return false }
        } else {
            var arity: Int?
            for frame in frames {
                let points = components(frame)
                let validCount = attr == "points" ? (4...1024).contains(points.count) && points.count.isMultiple(of: 2) : arities.contains(points.count)
                guard validCount, arity == nil || arity == points.count,
                      points.allSatisfy({ number(String($0)) != nil }) else { return false }
                arity = points.count
            }
        }

        let mode = fields["calcMode"] ?? "linear"
        guard ["linear","discrete","spline"].contains(mode) else { return false }
        if let raw = fields["keyTimes"] {
            let times = raw.components(separatedBy: ";").compactMap(number)
            guard times.count == frames.count, raw.components(separatedBy: ";").count == times.count,
                  times.first == 0, times.last == 1 || mode == "discrete",
                  times.allSatisfy({ (0...1).contains($0) }), times == times.sorted() else { return false }
        }
        if mode == "spline" {
            guard let splines = fields["keySplines"]?.components(separatedBy: ";"), splines.count == frames.count - 1 else { return false }
            return splines.allSatisfy { curve in
                let points = components(curve)
                return points.count == 4 && points.allSatisfy { number(String($0)).map { (0...1).contains($0) } == true }
            }
        }
        return fields["keySplines"] == nil
    }

    // Interpolated paths need matching drawing commands and coordinate lists.
    private static func pathShape(_ path: String) -> String? {
        guard path.utf8.count <= 8192 else { return nil }
        var shape = ""
        var rest = path[...]
        while !rest.isEmpty {
            if let token = rest.prefixMatch(of: #/[MmLlHhVvCcSsQqTtAaZz]/#) {
                shape.append(contentsOf: token.output)
                rest = rest[token.range.upperBound...]
            } else if let token = rest.prefixMatch(of: #/[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?/#),
                      number(String(token.output)) != nil {
                shape.append("#")
                rest = rest[token.range.upperBound...]
            } else if rest.first == "," || rest.first?.isWhitespace == true {
                rest = rest.dropFirst()
            } else { return nil }
        }
        return (shape.hasPrefix("M#") || shape.hasPrefix("m#")) ? shape : nil
    }

    private static func components(_ value: String) -> [Substring] {
        value.split { $0 == "," || $0.isWhitespace }
    }
    private static func number(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let n = Double(trimmed), n.isFinite, abs(n) <= 1_000_000,
              trimmed.utf8.allSatisfy({ (48...57).contains($0) || [43,45,46,69,101].contains($0) }) else { return nil }
        return n
    }
    private static func seconds(_ text: String) -> Double? {
        if text.hasSuffix("ms") { return number(String(text.dropLast(2))).map { $0 / 1_000 } }
        if text.hasSuffix("s") { return number(String(text.dropLast())) }
        return number(text)
    }
}
