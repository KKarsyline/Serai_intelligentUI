import Foundation

private extension JSONValue {
    var planString: String? { if case .string(let value) = self { value } else { nil } }
    var planObject: [String: JSONValue]? { if case .object(let value) = self { value } else { nil } }
    var planArray: [JSONValue]? { if case .array(let value) = self { value } else { nil } }
}

/// How a card's components should be drawn, decided from their structure alone.
/// The model's JSON is never changed; the plan only tells the renderer what each part is for.
struct InlineCardLayoutPlan: Equatable, Sendable {
    enum CardRole: Equatable, Sendable { case root, section, plain, poster, emphasis }
    enum RowRole: Equatable, Sendable { case choice(key: String), buttons, tiles, media, plain }
    enum ButtonRole: Equatable, Sendable { case primary, secondary, compact, quiet, choice(key: String, value: JSONValue) }

    var pageBleedInset: CGFloat = 16
    var fullBleedFrames = Set<String>()
    var topBleedFrame: String?
    var bottomBleedFrame: String?
    var headingID: String?
    var mainActionID: String?
    var cards: [String: CardRole] = [:]
    var rows: [String: RowRole] = [:]
    var buttons: [String: ButtonRole] = [:]
    /// Text id -> serai_speak button ids that read it aloud, in authored order.
    var attachments: [String: [String]] = [:]
    var attached: Set<String> = []
    var alwaysHidden: Set<String> = []
    /// Components whose following sibling gets a tight gap instead of the normal one.
    var tightAfter: Set<String> = []

    // MARK: Plan

    static func make(components: [[String: JSONValue]], exportTargets: Set<String>,
                     style: InlineCardAppearance = InlineCardAppearance()) -> InlineCardLayoutPlan {
        var plan = InlineCardLayoutPlan()

        // Later duplicates win; authored order follows first appearance.
        var index: [String: [String: JSONValue]] = [:]
        var order: [String] = []
        for component in components {
            guard let id = component["id"]?.planString else { continue }
            if index[id] == nil { order.append(id) }
            index[id] = component
        }
        let ordered = order.compactMap { index[$0] }
        func type(_ component: [String: JSONValue]?) -> String? { component?["component"]?.planString }
        func event(_ component: [String: JSONValue]) -> [String: JSONValue]? {
            component["action"]?.planObject?["event"]?.planObject
        }
        func eventName(_ component: [String: JSONValue]) -> String? { event(component)?["name"]?.planString }

        (plan.headingID, plan.mainActionID) = identify(components: components, nodes: index, style: style)

        // Card roles.
        func childIDs(_ component: [String: JSONValue]) -> [String] {
            switch type(component) {
            case "Card", "Button", "Frame":
                return component["child"]?.planString.map { [$0] } ?? []
            case "Row", "Column", "List":
                switch component["children"] {
                case .array(let items): return items.compactMap(\.planString)
                case .object(let template): return (template["componentId"]?.planString ?? template["template"]?.planString).map { [$0] } ?? []
                default: return []
                }
            case "Overlay": return ["base", "layer"].compactMap { component[$0]?.planString }
            case "Modal":
                return ["trigger", "content"].compactMap { component[$0]?.planString }
            case "Tabs":
                return (component["tabs"]?.planArray ?? []).compactMap { $0.planObject?["child"]?.planString }
            default:
                return []
            }
        }
        var seen = Set<String>()
        var explicitTitle: String?
        // `wrapper` stays true while the path from the root passes only through the root Card and
        // containers that declare exactly one child: a Card there only wraps the root and would draw
        // a frame inside the host frame.
        func walk(_ id: String, cardDepth: Int, wrapper: Bool) {
            guard let component = index[id], seen.insert(id).inserted else { return }
            if explicitTitle == nil, type(component) == "Text", component["role"]?.planString == "title" {
                explicitTitle = id
            }
            var depth = cardDepth
            if type(component) == "Card" {
                if id == "root" { plan.cards[id] = .root }
                else {
                    plan.cards[id] = exportTargets.contains(id) ? .poster : (cardDepth == 0 && !wrapper ? .section : .plain)
                    depth += 1
                }
            }
            let single: Bool
            switch type(component) {
            case "Card": single = true
            case "Column", "Row", "List":
                if case .array(let items) = component["children"] { single = items.count == 1 } else { single = false }
            default: single = false
            }
            for child in childIDs(component) { walk(child, cardDepth: depth, wrapper: wrapper && single) }
        }
        walk("root", cardDepth: 0, wrapper: true)
        for (id, component) in index where type(component) == "Card" && exportTargets.contains(id) && id != "root" {
            plan.cards[id] = .poster
        }

        if let explicitTitle { plan.headingID = explicitTitle }
        else if let id = plan.headingID, index[id]?["role"] != nil { plan.headingID = nil }
        let root = index["root"]
        if root?["style"]?.planString == "group" { plan.pageBleedInset = 12 }
        let body = type(root) == "Card" ? root?["child"]?.planString.flatMap { index[$0] } : root
        if let body, type(body) == "Column" {
            let ids = childIDs(body).filter { $0 != "serai_logic" }
            plan.fullBleedFrames = Set(ids.filter { type(index[$0]) == "Frame" && index[$0]?["edge"]?.planString == "full" })
            plan.topBleedFrame = ids.first.flatMap { plan.fullBleedFrames.contains($0) ? $0 : nil }
            plan.bottomBleedFrame = ids.last.flatMap { plan.fullBleedFrames.contains($0) ? $0 : nil }
        }
        for id in seen where type(index[id]) == "Card" {
            if let role = CardRole(authored: index[id]?["style"]?.planString) { plan.cards[id] = role }
        }

        // Row roles.
        for component in ordered where type(component) == "Row" {
            guard let id = component["id"]?.planString else { continue }
            let declared = childIDs(component)
            let defined = declared.compactMap { index[$0] }
            var role = RowRole.plain
            if let key = choiceKey(declared: declared, defined: defined, event: event) {
                role = .choice(key: key)
            } else if !defined.isEmpty && defined.allSatisfy({ type($0) == "Button" }) {
                role = .buttons
            } else if declared.count >= 2 && !defined.isEmpty && defined.allSatisfy({ type($0) == "Card" }) {
                role = .tiles
            } else {
                let images = defined.filter { type($0) == "Image" }.count
                if images == 1 && defined.count > images { role = .media }
            }
            plan.rows[id] = role
        }

        // Button roles.
        var choiceButtons: [String: ButtonRole] = [:]
        for component in ordered where type(component) == "Row" {
            guard let id = component["id"]?.planString, case .choice(let key) = plan.rows[id] else { continue }
            for child in childIDs(component) {
                guard let button = index[child],
                      let value = event(button)?["context"]?.planObject?["set"]?.planObject?[key] else { continue }
                choiceButtons[child] = .choice(key: key, value: value)
            }
        }
        var primaryVariantTaken = false
        for component in ordered where type(component) == "Button" {
            guard let id = component["id"]?.planString else { continue }
            if let role = choiceButtons[id] { plan.buttons[id] = role; continue }
            let name = eventName(component)
            let variant = component["variant"]?.planString
            if variant == "destructive" { plan.buttons[id] = .secondary }
            else if variant == "borderless" || name == "serai_export" { plan.buttons[id] = .quiet }
            else if name == "serai_speak" || name == "serai_copy" { plan.buttons[id] = .compact }
            else if id == plan.mainActionID { plan.buttons[id] = .primary }
            else if variant == "primary" {
                if !primaryVariantTaken && plan.mainActionID == nil { plan.buttons[id] = .primary }
                else { plan.buttons[id] = .secondary }
                primaryVariantTaken = true
            } else { plan.buttons[id] = .secondary }
        }

        // Read-aloud buttons attach to the text they read.
        let texts = ordered.filter { type($0) == "Text" && $0["id"]?.planString != plan.headingID }
        for component in ordered where type(component) == "Button" && eventName(component) == "serai_speak" {
            guard let id = component["id"]?.planString else { continue }
            if case .choice = plan.buttons[id] { continue }
            guard let source = event(component)?["context"]?.planObject?["text"] else { continue }
            let target: JSONValue
            switch source {
            case .string(let literal) where !literal.isEmpty: target = source
            case .object(let object) where object["@path"]?.planString != nil: target = source
            default: continue
            }
            if let text = texts.first(where: { $0["text"] == target }), let textID = text["id"]?.planString {
                plan.attachments[textID, default: []].append(id)
                plan.attached.insert(id)
            }
        }
        plan.alwaysHidden = plan.attached

        // A button's size follows where it sits: only a read-aloud button beside its text is a small
        // chip, and an export button is quiet only when it is not in a row with other buttons.
        for component in ordered where type(component) == "Button" {
            guard let id = component["id"]?.planString, plan.buttons[id] != nil else { continue }
            if case .compact = plan.buttons[id], !plan.attached.contains(id) { plan.buttons[id] = .secondary }
        }
        for row in ordered where type(row) == "Row" {
            guard let rowID = row["id"]?.planString, plan.rows[rowID] == .buttons else { continue }
            let members = childIDs(row)
            guard members.count > 1 else { continue }
            for id in members {
                guard let button = index[id], eventName(button) == "serai_export", button["variant"]?.planString != "borderless",
                      case .quiet = plan.buttons[id] else { continue }
                plan.buttons[id] = .secondary
            }
        }
        if type(index["serai_logic"]) == "Text" { plan.alwaysHidden.insert("serai_logic") }

        // Labels sit tight against the control they name.
        let controlTypes: Set<String> = ["Slider", "CheckBox", "ChoicePicker", "TextField", "DateTimeInput"]
        func isLabel(_ component: [String: JSONValue]) -> Bool {
            guard type(component) == "Text", let text = component["text"]?.planString, text.count <= 16,
                  !text.contains(where: { "。！？.!?".contains($0) }) else { return false }
            let variant = component["variant"]?.planString
            return variant == nil || ["caption", "h4", "h5"].contains(variant)
        }
        func isControl(_ component: [String: JSONValue]) -> Bool {
            guard let kind = type(component) else { return false }
            if controlTypes.contains(kind) { return true }
            if kind == "Row", let id = component["id"]?.planString {
                switch plan.rows[id] { case .choice, .buttons: return true; default: return false }
            }
            return kind == "Text" && component["text"]?.planString?.hasPrefix("serai:meter:") == true
        }
        for column in ordered where type(column) == "Column" {
            let children = childIDs(column).filter { !plan.alwaysHidden.contains($0) }.compactMap { index[$0] }
            for (a, b) in zip(children, children.dropFirst()) {
                if isLabel(a), isControl(b), let id = a["id"]?.planString { plan.tightAfter.insert(id) }
            }
        }
        return plan
    }

    /// A choice row: two or more declared children, and every child that has arrived is a serai_state
    /// button that sets the same single key.
    private static func choiceKey(declared: [String], defined: [[String: JSONValue]],
                                  event: ([String: JSONValue]) -> [String: JSONValue]?) -> String? {
        guard declared.count >= 2, !defined.isEmpty else { return nil }
        var shared: String?
        for component in defined {
            guard component["component"]?.planString == "Button",
                  let event = event(component), event["name"]?.planString == "serai_state",
                  let context = event["context"]?.planObject, context["add"] == nil,
                  let set = context["set"]?.planObject, set.count == 1, let key = set.keys.first,
                  shared == nil || shared == key else { return nil }
            shared = key
        }
        return shared
    }

    /// The title is chosen from the leading run of Text children of the main column. Small text
    /// (13pt or less, or a caption) is never the title; font size alone never moves the title to a
    /// later text; a Markdown heading beats a plain first candidate. A single conversation button is
    /// the main action.
    private static func identify(components: [[String: JSONValue]],
                                 nodes: [String: [String: JSONValue]],
                                 style: InlineCardAppearance) -> (heading: String?, main: String?) {
        var node = nodes["root"]
        var column: [String: JSONValue]?
        var visited = Set<String>()
        while let current = node, let id = current["id"]?.planString, visited.insert(id).inserted {
            let type = current["component"]?.planString
            if type == "Card" { node = current["child"]?.planString.flatMap { nodes[$0] } }
            else if type == "Column" {
                column = current
                node = current["children"]?.planArray?.first?.planString.flatMap { nodes[$0] }
            } else { break }
        }
        func marker(_ text: String) -> (level: Int, text: String)? {
            let level = text.prefix { $0 == "#" }.count
            guard (1...5).contains(level), text.dropFirst(level).first == " " else { return nil }
            return (level, text.dropFirst(level).trimmingCharacters(in: .whitespaces))
        }
        func candidate(_ text: [String: JSONValue]) -> (id: String, level: Int?)? {
            guard let id = text["id"]?.planString else { return nil }
            let variant = text["variant"]?.planString
            if variant == "caption" { return nil }
            let size = style.node(id).fontSize ?? style.fontSize
            if let size, size <= 13 { return nil }
            guard variant == nil || ["h1", "h2"].contains(variant) else { return nil }
            guard let raw = text["text"]?.planString else { return variant == nil ? nil : (id, nil) }
            let heading = marker(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            let body = heading?.text ?? raw
            let short = visited.count > 1 && variant == nil && !body.isEmpty && body.count <= 32
                && !body.contains(where: { "。！？.!?*[]\n".contains($0) }) && !raw.hasPrefix("serai:")
            return short || variant != nil ? (id, heading?.level) : nil
        }
        var heading: String?
        if let column {
            var run: [[String: JSONValue]] = []
            for child in column["children"]?.planArray?.compactMap(\.planString) ?? [] {
                if child == "serai_logic" { continue }
                guard let component = nodes[child], component["component"]?.planString == "Text", run.count < 4 else { break }
                run.append(component)
            }
            let candidates = run.compactMap(candidate)
            if let first = candidates.first {
                heading = first.id
                if first.level == nil,
                   let best = candidates.filter({ $0.level != nil }).min(by: { $0.level! < $1.level! }) { heading = best.id }
            }
        } else if let node, node["component"]?.planString == "Text", ["h1", "h2"].contains(node["variant"]?.planString) {
            heading = node["id"]?.planString
        }
        let conversationButtons = components.filter {
            guard let name = $0["action"]?.planObject?["event"]?.planObject?["name"]?.planString else { return false }
            return $0["component"]?.planString == "Button"
                && !["serai_state", "serai_run", "serai_copy", "serai_speak", "serai_export"].contains(name)
        }
        let main = conversationButtons.count == 1 ? conversationButtons[0]["id"]?.planString : nil
        return (heading, main)
    }

    // MARK: Title

    /// Splits "Title · subtitle" style headings at the first separator found, in priority order.
    static func splitTitle(_ title: String) -> (title: String, subtitle: String?) {
        for separator in [" · ", "｜", " | "] {
            guard let range = title.range(of: separator) else { continue }
            let head = title[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let tail = title[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            return head.isEmpty || tail.isEmpty ? (title, nil) : (head, tail)
        }
        return (title, nil)
    }
}

extension InlineCardLayoutPlan.CardRole {
    init?(authored: String?) {
        switch authored {
        case "plain": self = .plain
        case "group": self = .section
        case "poster": self = .poster
        case "emphasis": self = .emphasis
        default: return nil
        }
    }
}
