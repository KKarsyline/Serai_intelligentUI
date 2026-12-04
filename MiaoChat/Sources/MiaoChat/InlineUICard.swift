import A2UICore
import A2UIJSON
import A2UISwiftUI
import BasicCatalogSwiftUI
import Combine
import OrderedJSON
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

public struct InlineUICard: Identifiable, Codable, Equatable, Sendable {
    public static let seraiCatalogId = "urn:serai:catalog:v1"
    public static let pageCatalogId = "urn:serai:catalog:v2"

    public var id: String
    public var segmentIndex: Int
    public var offset: Int
    public var revision: Int
    public var summary: String
    public var components: [[String: JSONValue]]
    public var state: [String: JSONValue]
    public var stateRevision: Int
    public var runId: String? = nil
    public var catalogId: String? = nil

    var rootProvidesPageInset: Bool {
        guard catalogId == Self.pageCatalogId,
              let root = components.first(where: { $0["id"] == .string("root") }),
              root["component"] == .string("Card") else { return false }
        return ["group", "poster", "emphasis"].contains(root["style"]?.cardString ?? "")
    }
}

struct InlineUIAction: Equatable, Sendable {
    var cardID: String
    var componentID: String
    var name: String
    var userMessage: String?
    var context: [String: JSONValue]
    var stateRevision: Int
    let stateAtTap: [String: JSONValue]
    var displayedMedia: InlineDisplayedMedia? = nil
}

private extension JSONValue {
    var cardString: String? { if case .string(let value) = self { value } else { nil } }
    var cardNumber: Double? { if case .number(let value) = self { value } else { nil } }
    var cardObject: [String: JSONValue]? { if case .object(let value) = self { value } else { nil } }
    var cardArray: [JSONValue]? { if case .array(let value) = self { value } else { nil } }
}

struct InlineUIRegion: Identifiable, Decodable, Equatable {
    let id: String
    let label: String
    let polygon: [[Double]]
    let color: String?
    let action: String
    let value: JSONValue?
    let bind: String?
    let local: [String: JSONValue]?

}

private struct RegionShape: Shape {
    let polygon: [[Double]]
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (index, point) in polygon.enumerated() where point.count == 2 {
            let p = CGPoint(x: rect.minX + min(1, max(0, point[0])) * rect.width,
                            y: rect.minY + min(1, max(0, point[1])) * rect.height)
            if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        return path
    }
}

private struct CardDrawing: View {
    let regions: [InlineUIRegion]
    let canSend: Bool
    let activate: (InlineUIRegion) -> Void
    var body: some View {
        ZStack {
            ForEach(regions) { region in
                let shape = RegionShape(polygon: region.polygon)
                let fill = region.color.flatMap(InlineCardAppearance.color(hex:)) ?? .accentColor
                Button { activate(region) } label: {
                    shape.fill(fill).contentShape(shape)
                }
                .buttonStyle(.plain).contentShape(shape).accessibilityLabel(region.label)
                .disabled(!canSend && region.action != "serai_state")
            }
        }
        .aspectRatio(1.5, contentMode: .fit)
    }
}

@MainActor
final class CardRuntime: ObservableObject {
    struct ShareItem: Identifiable {
        let id = UUID()
        let component: String
        let url: URL
    }
    @Published var shareItem: ShareItem?
    var exportSizes: [String:CGSize] = [:]
    @Published private(set) var exportTargets = Set<String>()
    var appearance: InlineCardAppearance { InlineCardAppearance(last?.state["seraiStyle"]) }
    var rootProvidesPageInset: Bool { last?.rootProvidesPageInset == true }
    var hasExportButtons: Bool { !exportTargets.isEmpty }
    private var sharing: Bool {
        hostState.values.contains { $0.cardObject?["phase"] == .string("sharing") }
    }
    @Published private(set) var hostError: String?
    var onExport: ((String,String) -> Void)?
    private var hostButtons = Set<String>()
    private var hostState = [String:JSONValue]()
    private lazy var speech: InlineCardSpeechController = {
        let controller = InlineCardSpeechController()
        controller.onUpdate = { [weak self] component, phase, error in
            self?.updateHost(component, phase, error)
        }
        return controller
    }()
    var speechProvider: IntelligentCardView.Speech?
    private var requestedSpeech = false
    private var pendingSpeechIsCurrent: (() -> Bool)?
    private func invalidateChangedSpeech() {
        guard requestedSpeech, speech.phase == .preparing, pendingSpeechIsCurrent?() == false else { return }
        cancelSpeech()
    }
    var displayedMedia: [String: InlineDisplayedMedia] = [:]
    private var appliedComponents: [String: [String: JSONValue]] = [:]
    @Published var surface: SurfaceViewModel?
    @Published var regions: [InlineUIRegion] = []
    @Published var canSend = false
    @Published private(set) var layout = InlineCardLayoutPlan()
    var headingID: String? { layout.headingID }
    var mainActionID: String? { layout.mainActionID }
    @Published private var disabledLocalButtons = Set<String>()
    private var sub: AnyCancellable?
    private var pendingSave: Task<Void, Never>?
    private var last: InlineUICard?
    private var drawingSub: AnyCancellable?
    private var displayedState: [String: JSONValue] {
        guard let surface, let raw = try? JSONEncoder().encode(surface.dataModel.data) else { return [:] }
        return (try? JSONDecoder().decode([String:JSONValue].self, from: raw)) ?? [:]
    }
    private var applying = false
    private var dirty = false
    private var logicSource: String? {
        guard let node = appliedComponents["serai_logic"], node["component"] == .string("Text") else { return nil }
        return node["text"]?.cardString
    }
    private var writingDerived = false
    @Published private(set) var programError: String?
    @Published private var programActions = Set<String>()

    private var userState: [String: JSONValue] {
        var state = displayedState
        if logicSource != nil { state.removeValue(forKey: "derived") }
        if !hostButtons.isEmpty { state.removeValue(forKey:"host") }
        return state
    }

    private func derive(_ state: [String: JSONValue], source: String) throws -> [String: JSONValue] {
        var inputs = state
        if !hostButtons.isEmpty { inputs["host"] = .object(hostState) }
        let evaluated = try InlineCardProgram.evaluate(source: source, state: inputs, action: nil, context: [:])
        if programActions != evaluated.actions { programActions = evaluated.actions }
        return evaluated.values
    }

    private func refreshDerived() {
        guard let source = logicSource, let surface else { return }
        do {
            let values = try derive(userState, source: source)
            let json = try OrderedJSON.JSONValue.parse(JSONEncoder().encode(values))
            if programError != nil { programError = nil }
            if surface.dataModel.get("/derived") != json {
                writingDerived = true
                defer { writingDerived = false }
                try surface.dataModel.setThrowing("/derived", value: json)
            }
        } catch {
            programActions = []
            programError = error.localizedDescription
        }
    }

    var onAction: (InlineUIAction) -> Void = { _ in }
    var onStateChange: ([String: JSONValue], Int) -> Void = { _, _ in }

    func updateHost(_ component: String, _ phase: String, _ error: String? = nil) {
        guard hostButtons.contains(component) else { return }
        if hostError != error { hostError = error }
        var fields: [String:JSONValue] = ["phase":.string(phase)]
        if let error { fields["error"] = .string(error) }
        hostState[component] = .object(fields)
        publishHost()
        refreshDerived()
    }

    private func publishHost() {
        guard !hostButtons.isEmpty, let model = surface?.dataModel,
              let json = try? OrderedJSON.JSONValue.parse(JSONEncoder().encode(hostState)),
              model.get("/host") != json else { return }
        writingDerived = true
        defer { writingDerived = false }
        model.set("/host",value:json)
    }

    func cancelSpeech() {
        pendingSpeechIsCurrent = nil
        if requestedSpeech { speech.cancel(); requestedSpeech = false }
    }

    static let seraiCatalog: Catalog<ComponentImplementation> = {
        // Mirrors the gateway component schema in services/serai_table.json.
        let schema = #"""
        {"type":"object","properties":{"component":{"const":"Table"},"rows":{"oneOf":[{"type":"array","items":{"type":"array","items":{"type":"string"}}},{"$ref":"common_types.json#/$defs/DataBinding"}]},"header":{"type":"array","items":{"type":"string"}}},"required":["component","rows"],"additionalProperties":false}
        """#
        let table = ComponentImplementation(name: "Table", schema: try! .init(instance: schema, remoteSchemas: A2UICommonSchema.allSchemas)) {
            InlineCardTable(node: $0)
        }
        let list = catalog.components["List"]!
        let rail = ComponentImplementation(api: list) { node in
            if node.string(for: "direction") == "horizontal" {
                return AnyView(InlineStyledContent(component: node.id, content: AnyView(InlineHorizontalList(node: node))))
            }
            return list.builder(node)
        }
        return try! catalog.derive(id: InlineUICard.seraiCatalogId, components:
            catalog.components.keys.filter { $0 != "List" }.map { .keep($0) } + [.add(table), .add(rail)])
    }()

    static let pageCatalog: Catalog<ComponentImplementation> = {
        // The gateway consumes this same document in services/serai_v2.json.
        let definitions = #"""
        {
          "extend": {
            "List": {"visible":{"oneOf":[{"type":"number"},{"type":"string"},{"$ref":"common_types.json#/$defs/DataBinding"}]},"snap":{"type":"boolean"},"direction":{"type":"string"},"align":{"type":"string"}},
            "Text": {"role":{"type":"string"},"variant":{"type":"string"}},
            "Card": {"style":{"type":"string"}},
            "Icon": {"name":{"oneOf":[{"type":"string"},{"type":"object","properties":{"svgPath":{"$ref":"common_types.json#/$defs/DynamicString"}},"required":["svgPath"],"additionalProperties":false},{"$ref":"common_types.json#/$defs/DataBinding"}]}},
            "Image": {"fit":{"type":"string"},"variant":{"type":"string"}},
            "Button": {"variant":{"type":"string"}},
            "Row": {"align":{"type":"string"},"justify":{"type":"string"}},
            "Column": {"align":{"type":"string"},"justify":{"type":"string"}},
            "Divider": {"axis":{"type":"string"}},
            "TextField": {"variant":{"type":"string"}},
            "ChoicePicker": {"variant":{"type":"string"},"displayStyle":{"type":"string"}}
          },
          "add": {
            "Frame": {"type":"object","properties":{"component":{"const":"Frame"},"child":{"$ref":"common_types.json#/$defs/Child"},"aspect":{"oneOf":[{"type":"number"},{"type":"string"},{"$ref":"common_types.json#/$defs/DataBinding"}]},"edge":{"type":"string"},"align":{"type":"string"}},"required":["component","child"],"additionalProperties":false},
            "Overlay": {"type":"object","properties":{"component":{"const":"Overlay"},"base":{"$ref":"common_types.json#/$defs/Child"},"layer":{"$ref":"common_types.json#/$defs/Child"},"align":{"type":"string"}},"required":["component","base","layer"],"additionalProperties":false},
            "Chart": {"type":"object","properties":{"component":{"const":"Chart"},"kind":{"type":"string"},"data":{"oneOf":[{"type":"array","items":{"type":"array","prefixItems":[{"type":"string"},{"type":"number"}],"minItems":2,"maxItems":2}},{"$ref":"common_types.json#/$defs/DataBinding"}]}},"required":["component","kind","data"],"additionalProperties":false}
          }
        }
        """#
        let spec = try! OrderedJSON.JSONValue.parse(Data(definitions.utf8))
        var entries: [DerivedCatalogEntry<ComponentImplementation>] = []
        for (name, original) in seraiCatalog.components {
            if let fields = spec["extend"]?[name]?.objectValue,
               var schema = original.schema.jsonValue.objectValue,
               var properties = schema["properties"]?.objectValue {
                for (field, type) in fields { properties[field] = type }
                schema["properties"] = .object(properties)
                let value = OrderedJSON.JSONValue.object(schema)
                let compiled = try! String(decoding: JSONEncoder().encode(value), as: UTF8.self)
                entries.append(.add(ComponentImplementation(name: name, schema:
                    try! .init(instance: compiled, remoteSchemas: A2UICommonSchema.allSchemas), builder: name == "Icon" ? { AnyView(InlineStyledContent(component: $0.id, content: AnyView(InlinePageIcon(node: $0)))) } : original.builder)))
            } else { entries.append(.keep(name)) }
        }
        let builders: [String: ComponentViewBuilder] = [
            "Frame": { AnyView(InlinePageFrame(node: $0)) },
            "Overlay": { AnyView(InlinePageOverlay(node: $0)) },
            "Chart": { AnyView(InlineStyledContent(component: $0.id, content: AnyView(InlinePageChart(node: $0)))) }
        ]
        for (name, builder) in builders {
            let raw = try! String(decoding: JSONEncoder().encode(spec["add"]![name]!), as: UTF8.self)
            entries.append(.add(ComponentImplementation(name: name, schema:
                try! .init(instance: raw, remoteSchemas: A2UICommonSchema.allSchemas), builder: builder)))
        }
        return try! seraiCatalog.derive(id: InlineUICard.pageCatalogId, components: entries)
    }()

    var renderCatalog: Catalog<ComponentImplementation> {
        switch last?.catalogId {
        case InlineUICard.pageCatalogId: Self.pageCatalog
        case InlineUICard.seraiCatalogId: Self.seraiCatalog
        default: Self.catalog
        }
    }

    private static let measuredBasic = measured(catalog)
    private static let measuredSerai = measured(seraiCatalog)
    private static let measuredPage = measured(pageCatalog)
    var displayCatalog: Catalog<ComponentImplementation> {
        guard hasExportButtons else { return renderCatalog }
        switch renderCatalog.id {
        case InlineUICard.pageCatalogId: return Self.measuredPage
        case InlineUICard.seraiCatalogId: return Self.measuredSerai
        default: return Self.measuredBasic
        }
    }

    private static func measured(_ catalog: Catalog<ComponentImplementation>) -> Catalog<ComponentImplementation> {
        let entries: [DerivedCatalogEntry<ComponentImplementation>] = catalog.components.values.map { original in
            .add(ComponentImplementation(api:original) { node in
                AnyView(InlineExportMeasure(id:node.id, content:original.builder(node)))
            })
        }
        return (try? catalog.derive(id:catalog.id, components:entries)) ?? catalog
    }

    static let catalog: Catalog<ComponentImplementation> = {
        let base = BasicCatalogImplementation.makeCatalog(version: .v10)
        let entries: [DerivedCatalogEntry<ComponentImplementation>] = base.components.values.map { original in
            if original.name == "Text" {
                return .add(ComponentImplementation(api: original) { node in
                    if node.string(for: "text") == "serai:drawing" {
                        return AnyView(InlineDrawingNode(component: node.id))
                    } else if node.id == "serai_logic" {
                        return AnyView(EmptyView())
                    } else if let path = InlineCardCanvas.path(in: node.string(for: "text")) {
                        return AnyView(InlineCardCanvas(component: node.id, path: path))
                    } else if let text = node.string(for: "text"), text.hasPrefix("serai:color:/seraiStyle/") {
                        return AnyView(InlineColorControl(spec: String(text.dropFirst("serai:color:".count))))
                    } else if let text = node.string(for: "text"), text.hasPrefix("serai:meter:/") {
                        return AnyView(InlineMeterNode(component: node.id, path: String(text.dropFirst("serai:meter:".count))))
                    } else {
                        return AnyView(InlineHeadingNode(node: node, ordinary: original.builder(node)))
                    }
                })
            }
            if original.name == "Image" {
                return .add(ComponentImplementation(api: original) { node in AnyView(InlineCardImage(node: node)) })
            }
            if original.name == "CheckBox" {
                return .add(ComponentImplementation(api: original) { node in
                    AnyView(InlineStyledContent(component: node.id, content: AnyView(InlineToggleNode(node: node))))
                })
            }
            if original.name == "Slider" {
                return .add(ComponentImplementation(api: original) { node in
                    AnyView(InlineSliderNode(node: node))
                })
            }
            if original.name == "Tabs" {
                return .add(ComponentImplementation(api: original) { node in
                    AnyView(InlineTabsNode(node: node, content: original.builder(node)))
                })
            }
            if original.name == "ChoicePicker" {
                return .add(ComponentImplementation(api: original) { node in
                    AnyView(InlineChoicePickerNode(node: node, original: original.builder(node)))
                })
            }
            if original.name == "Button" {
                return .add(ComponentImplementation(api: original) { node in
                    AnyView(InlineButtonNode(node: node, original: original.builder(node)))
                })
            }
            if original.name == "Card" {
                return .add(ComponentImplementation(api: original) { node in AnyView(InlineCardContainer(node: node)) })
            }
            if original.name == "Column" {
                return .add(ComponentImplementation(api: original) { node in
                    AnyView(InlineStyledContent(component: node.id, content: AnyView(InlineColumnView(node: node, original: original.builder(node)))))
                })
            }
            if original.name == "Row" {
                return .add(ComponentImplementation(api: original) { node in
                    AnyView(InlineStyledContent(component: node.id, content: AnyView(InlineRowView(node: node, original: original.builder(node)))))
                })
            }
            if original.name == "Divider" {
                return .add(ComponentImplementation(api: original) { node in
                    AnyView(InlineDividerView(node: node, original: original.builder(node)))
                })
            }
            if original.name == "Modal" {
                return .add(ComponentImplementation(api: original) { node in
                    AnyView(InlineStyledContent(component: node.id, content: original.builder(node))
                        .environment(\.inlineUsesModalButtons, true))
                })
            }
            return .add(ComponentImplementation(api: original) { node in
                AnyView(InlineStyledContent(component: node.id, content: original.builder(node)))
            })
        }
        return (try? base.derive(id: base.id, components: entries)) ?? base
    }()

    private lazy var processor: MessageProcessor = {
        let processor = MessageProcessor(catalogs: [renderCatalog])
        processor.outboundListener = { [weak self] message in
            guard case .action(let action) = message else { return }
            // MessageProcessor.forwardAction calls its listener on the main actor.
            // Read the surface in that same turn, before another gesture can change it.
            MainActor.assumeIsolated {
                guard let self, let data = try? JSONEncoder().encode(action.context),
                      let context = try? JSONDecoder().decode([String: JSONValue].self, from: data) else { return }
                self.activate(component: action.sourceComponentID, name: action.name,
                              label: action.userMessage, context: context)
            }
        }
        return processor
    }()

    func apply(_ card: InlineUICard) {
        guard card != last else { return }
        let previous = last
        let hadHost = !hostButtons.isEmpty
        let hadProgram = logicSource != nil
        last = card
        applying = true
        defer { publishHost(); refreshDerived(); invalidateChangedSpeech(); applying = false; updateButtonAvailability() }
        if surface == nil || card.revision != previous?.revision {
            try? applyComponents(card)
        }
        if surface != nil, card.revision == previous?.revision, card.state["seraiStyle"] != previous?.state["seraiStyle"] {
            identifyLayout(card.components, style: card.state["seraiStyle"])
        }
        if surface == nil {
            guard let created = processor.surfaceGroupModel.surfacesMap[card.id] else { return }
            surface = created
            drawingSub = surface?.dataModel.dataPublisher
                .map { $0.objectValue?["drawing"] }
                .removeDuplicates()
                .sink { [weak self] drawing in
                    guard let self else { return }
                    if let drawing, let raw = try? JSONEncoder().encode(drawing) {
                        self.regions = (try? JSONDecoder().decode([InlineUIRegion].self, from: raw)) ?? []
                    } else if !self.regions.isEmpty { self.regions = [] }
                }
            sub = surface?.dataModel.dataPublisher.sink { [weak self] _ in
                guard let self, !self.writingDerived else { return }
                self.updateButtonAvailability()
                if !self.applying {
                    self.refreshDerived()
                    self.invalidateChangedSpeech()
                    self.dirty = true
                    self.pendingSave?.cancel()
                    self.pendingSave = Task {
                        try? await Task.sleep(for: .milliseconds(180))
                        if !Task.isCancelled { self.flush() }
                    }
                }
            }
        } else if (hadProgram && logicSource == nil) || (hadHost && hostButtons.isEmpty) {
            var restored = dirty ? displayedState : card.state
            if hadProgram && logicSource == nil {
                programActions = []
                programError = nil
                restored["derived"] = card.state["derived"]
            }
            if hadHost && hostButtons.isEmpty {
                cancelSpeech()
                hostError = nil
                restored["host"] = card.state["host"]
            }
            try? setState(restored)
        } else if card.state != previous?.state && !dirty {
            try? setState(card.state)
        }
    }

    private func applyComponents(_ card: InlineUICard) throws {
        let next = Dictionary(card.components.compactMap { component in
            component["id"]?.cardString.map { ($0, component) }
        }, uniquingKeysWith: { _, last in last })
        if surface == nil {
            try process("createSurface", ["surfaceId": .string(card.id), "catalogId": .string(card.catalogId ?? Self.catalog.id),
                "components": .array(card.components.map(JSONValue.object)), "dataModel": .object(card.state)])
        } else {
            // The SDK merges definitions by ID. Keep authored order within the batch and use
            // the original full update for removals, missing IDs or duplicate IDs.
            let canDiff = next.count == card.components.count && appliedComponents.keys.allSatisfy { next[$0] != nil }
            let batch = canDiff ? card.components.filter { component in
                component["id"]?.cardString.flatMap { appliedComponents[$0] } != component
            } : card.components
            guard !batch.isEmpty || !canDiff else { return }
            try process("updateComponents", ["surfaceId": .string(card.id),
                "components": .array(batch.map(JSONValue.object))])
        }
        // Only an accepted batch can be the base for a later incremental update.
        let events = next.compactMapValues { node -> [String:JSONValue]? in
            guard node["component"] == .string("Button") else { return nil }
            return node["action"]?.cardObject?["event"]?.cardObject
        }
        let targets = Set<String>(events.values.compactMap { event in
            event["name"] == .string("serai_export") ? event["context"]?.cardObject?["target"]?.cardString : nil
        })
        if targets != exportTargets { exportTargets = targets }
        hostButtons = Set(events.compactMap { key, event in
            ["serai_speak","serai_export"].contains(event["name"]?.cardString) ? key : nil
        })
        hostState = hostState.filter { hostButtons.contains($0.key) }
        for key in hostButtons where hostState[key] == nil { hostState[key] = .object(["phase":.string("idle")]) }
        appliedComponents = next
        identifyLayout(card.components, style: card.state["seraiStyle"])
    }

    /// How each part of the card is drawn follows from its structure alone; the JSON is never changed.
    private func identifyLayout(_ components: [[String: JSONValue]], style: JSONValue?) {
        let plan = InlineCardLayoutPlan.make(components: components, exportTargets: exportTargets,
                                             style: InlineCardAppearance(style))
        if layout != plan { layout = plan }
    }

    func node(id: String) -> Node? {
        guard let root = surface?.rootNode else { return nil }
        var queue = [root]
        var visited = Set<ObjectIdentifier>()
        var index = 0
        while index < queue.count {
            let current = queue[index]
            index += 1
            guard visited.insert(current.identity).inserted else { continue }
            if current.id == id { return current }
            queue.append(contentsOf: current.allChildNodes)
        }
        return nil
    }

    func eventName(component id: String) -> String? {
        appliedComponents[id]?["action"]?.cardObject?["event"]?.cardObject?["name"]?.cardString
    }

    private func process(_ op: String, _ args: [String:JSONValue]) throws {
        let payload: [String:JSONValue] = ["version": .string("1.0"), op: .object(args)]
        try processor.processMessages(OrderedJSON.JSONValue.parse(JSONEncoder().encode(payload)))
    }

    private func setState(_ state: [String: JSONValue]) throws {
        guard let card = last else { return }
        try process("updateDataModel", ["surfaceId": .string(card.id), "path": .string("/"), "value": .object(state)])
    }

    func flush() {
        guard dirty, let card = last else { return }
        pendingSave?.cancel()
        dirty = false
        onStateChange(userState,card.stateRevision)
    }

    private func updateButtonAvailability() {
        let unavailable = Set((last?.components ?? []).compactMap { component -> String? in
            guard let id = component["id"]?.cardString,
                  let event = component["action"]?.cardObject?["event"]?.cardObject,
                  event["name"]?.cardString == "serai_state",
                  let minimums = event["context"]?.cardObject?["require"]?.cardObject else { return nil }
            return minimums.contains { key, value in (surface?.dataModel.get("/" + key)?.doubleValue ?? 0) < (value.cardNumber ?? 0) }
                ? id : nil
        })
        if unavailable != disabledLocalButtons { disabledLocalButtons = unavailable }
    }

    func enabled(component id: String) -> Bool {
        guard let button = last?.components.first(where: { $0["id"]?.cardString == id }),
              let event = button["action"]?.cardObject?["event"]?.cardObject else { return true }
        switch event["name"]?.cardString {
        case "serai_run":
            guard let action = event["context"]?.cardObject?["name"]?.cardString else { return false }
            return logicSource != nil && programActions.contains(action)
        case "serai_copy", "serai_speak": return true
        case "serai_export":
            guard let target = event["context"]?.cardObject?["target"]?.cardString else { return false }
            return appliedComponents[target] != nil && !sharing
        case "serai_state": break
        default: return canSend
        }
        return !disabledLocalButtons.contains(id)
    }

    func activate(component: String, name: String, label: String?, context: [String:JSONValue]) {
        guard let card = last else { return }
        if name == "serai_speak" || name == "serai_export" {
            guard let button = appliedComponents[component], button["component"] == .string("Button"),
                  let event = button["action"]?.cardObject?["event"]?.cardObject, event["name"] == .string(name) else { return }
            if name == "serai_export" {
                guard let target = context["target"]?.cardString,
                      event["context"]?.cardObject?["target"] == .string(target), !sharing else { return }
                onExport?(component,target)
            } else {
                guard let text = context["text"]?.cardString, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                      text.unicodeScalars.count <= 4000 else {
                    updateHost(component,"failed","朗读内容为空或超过 4000 个字符。")
                    return
                }
                let language = context["language"]?.cardString ?? Locale.preferredLanguages.first ?? "en-US"
                let mode: InlineCardSpeechMode
                switch context["voice"]?.cardString ?? "system" {
                case "assistant": mode = .assistant
                case "system": mode = .system(rateMultiplier: Float(context["rate"]?.cardNumber ?? 1))
                default: updateHost(component,"failed","无法使用这个声音。"); return
                }
                requestedSpeech = true
                speech.provider = speechProvider
                speech.toggle(component:component,text:text,language:language,mode:mode)
                // A late network reply must not speak for a word or character the user has left.
                let paths = (event["context"]?.cardObject ?? [:]).values.compactMap {
                    $0.cardObject?["@path"]?.cardString
                }.filter { $0.hasPrefix("/") }
                let bound = paths.map { surface?.dataModel.get($0) }
                pendingSpeechIsCurrent = { [weak self] in
                    guard let self, self.appliedComponents[component] == button else { return false }
                    return zip(paths,bound).allSatisfy { self.surface?.dataModel.get($0.0) == $0.1 }
                }
            }
            return
        }
        if name == "serai_copy" {
            guard let button = appliedComponents[component],
                  button["component"] == .string("Button"),
                  button["action"]?.cardObject?["event"]?.cardObject?["name"] == .string(name),
                  let text = context["text"]?.cardString else { return }
            #if os(iOS)
            UIPasteboard.general.string = text
            #elseif os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            #endif
            return
        }
        if name == "serai_run" {
            guard let source = logicSource, let action = context["name"]?.cardString,
                  programActions.contains(action) else { return }
            do {
                var state = userState
                let patch = try InlineCardProgram.evaluate(source: source, state: state, action: action, context: context).values
                guard patch["derived"] == nil, hostButtons.isEmpty || patch["host"] == nil else { throw InlineCardProgram.EvaluationError.invalidOutput }
                state.merge(patch) { _, new in new }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.withoutEscapingSlashes]
                guard try encoder.encode(state).count <= 32_768 else { throw InlineCardProgram.EvaluationError.invalidInput }
                state["derived"] = .object(try derive(state, source: source))
                if !hostButtons.isEmpty { state["host"] = .object(hostState) }
                applying = true
                defer { applying = false }
                try setState(state)
                invalidateChangedSpeech()
                programError = nil
                dirty = true
                flush()
            } catch { programError = error.localizedDescription }
            return
        }
        if name == "serai_state" {
            var next = displayedState
            for (key, minimum) in context["require"]?.cardObject ?? [:] {
                guard (next[key]?.cardNumber ?? 0) >= (minimum.cardNumber ?? 0) else { return }
            }
            for (key, value) in context["add"]?.cardObject ?? [:] {
                guard let delta = value.cardNumber else { return }
                var number = (next[key]?.cardNumber ?? 0) + delta
                if let bounds = context["bounds"]?.cardObject?[key]?.cardArray, bounds.count == 2,
                   let low = bounds[0].cardNumber, let high = bounds[1].cardNumber {
                    number = min(high,max(low,number))
                }
                next[key] = .number(number)
            }
            next.merge(context["set"]?.cardObject ?? [:]) { _, new in new }
            try? setState(next)
            flush()
        } else if canSend {
            let tappedState = userState
            let tappedMedia = name == "serai_submit_image" ? context["target"]?.cardString.flatMap { displayedMedia[$0] } : nil
            flush()
            onAction(.init(cardID: card.id, componentID: component, name: name,
                           userMessage: label, context: context, stateRevision: card.stateRevision, stateAtTap: tappedState,
                           displayedMedia: tappedMedia))
        }
    }
}

private struct InlineTabsNode: View {
    @Environment(\.inlineCardAppearance) private var appearance
    @Environment(\.inlineCardPalette) private var palette
    let node: Node
    let content: AnyView

    var body: some View {
        let accent = palette.node(appearance.node(node.id)).accent.color
        content.accentColor(accent).tint(accent)
    }
}

private struct InlineChoicePickerNode: View {
    @Environment(\.inlineCardAppearance) private var appearance
    @Environment(\.inlineCardPalette) private var palette
    @Environment(\.inlineCardTypeScale) private var typeScale
    @State private var filterText = ""
    let node: Node
    let original: AnyView

    private struct Option: Identifiable {
        let id: String
        let label: String
    }

    private var options: [Option]? {
        guard let entries = node.array(for: "options"), !entries.isEmpty else { return nil }
        var options: [Option] = []
        var seen: Set<String> = []
        for entry in entries {
            guard let fields = entry as? ResolvedDictionary,
                  let value = fields["value"] as? String,
                  let label = (fields["label"] as? String) ?? (fields["label"] as? DataBinding<String>)?.value,
                  seen.insert(value).inserted else { return nil }
            options.append(Option(id: value, label: label))
        }
        return options
    }

    private func toggle(_ id: String, in value: DataBinding<[String]>, multiple: Bool) {
        guard multiple else { value.set([id]); return }
        var current = value.value ?? []
        if let i = current.firstIndex(of: id) { current.remove(at: i) } else { current.append(id) }
        value.set(current)
    }

    var body: some View {
        if (appearance.node(node.id).usesMenu || node.string(for: "displayStyle") == "menu"),
           (node.string(for: "variant") ?? "mutuallyExclusive") == "mutuallyExclusive",
           node.bool(for: "filterable") != true,
           let value = node.dataBinding(for: "value") as DataBinding<[String]>?,
           case .path = value.identity, let options {
            let label = node.string(for: "label") ?? ""
            let current = options.first { $0.id == value.value?.first }?.label
            VStack(alignment: .leading, spacing: 6) {
                if !label.isEmpty {
                    Text(label).font(.subheadline).foregroundStyle(palette.secondaryInk.color)
                }
                Menu {
                    ForEach(options) { option in
                        Toggle(option.label, isOn: Binding(
                            get: { value.value?.first == option.id },
                            set: { if $0 { value.set([option.id]) } }
                        ))
                        .menuActionDismissBehavior(.enabled)
                    }
                } label: {
                    HStack {
                        Text(current ?? "请选择")
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.down").font(.caption)
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(palette.hairline.color) }
                }
                .menuIndicator(.hidden)
                .accessibilityLabel(label.isEmpty ? "选择" : label)
                .accessibilityValue(current ?? "尚未选择")
                .accessibilityIdentifier("InlineChoiceMenu_\(node.id)")
                A2UICheckMessage(node: node, identifierPrefix: "A2UIChoicePicker")
            }
            .a2uiAccessibilityElement(for: node, children: .contain)
        } else if let value = node.dataBinding(for: "value") as DataBinding<[String]>?,
                  case .path = value.identity, let options {
            // Inline pickers (the default list and chips, single or multiple choice) drawn with the card's
            // accent, ink and type. Upstream paints them with Color.accentColor, which is system blue in Serai IntelligentUI.
            let label = node.string(for: "label") ?? ""
            let multiple = (node.string(for: "variant") ?? "mutuallyExclusive") != "mutuallyExclusive"
            let chips = node.string(for: "displayStyle") == "chips"
            let filterable = node.bool(for: "filterable") == true
            let shown = filterable && !filterText.isEmpty
                ? options.filter { $0.label.localizedCaseInsensitiveContains(filterText) } : options
            let chosen = Set(value.value ?? [])
            let onAccent = palette.accent.luminance > 0.45 ? InlineRGB(hex: "1D1D1F")!.color : Color.white
            VStack(alignment: .leading, spacing: 8) {
                if !label.isEmpty {
                    Text(label).font(.subheadline).foregroundStyle(palette.secondaryInk.color)
                }
                if filterable {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(palette.secondaryInk.color)
                        TextField("搜索选项", text: $filterText).textFieldStyle(.plain)
                            .font(InlineCardType.font(15 * typeScale))
                    }
                    .padding(8)
                    .background(palette.chipFill.color, in: .rect(cornerRadius: 8))
                }
                if chips {
                    InlineFlowLayout(spacing: 8) {
                        ForEach(shown) { option in
                            let on = chosen.contains(option.id)
                            Button { toggle(option.id, in: value, multiple: multiple) } label: {
                                Text(option.label)
                                    .font(InlineCardType.font(15 * typeScale, weight: .medium))
                                    .foregroundStyle(on ? onAccent : palette.ink.color)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 34)
                                    .background(Capsule().fill(on ? palette.accent.color : palette.chipFill.color))
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(on ? .isSelected : [])
                            .accessibilityIdentifier("A2UIChoiceOption_\(option.id)")
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(shown) { option in
                            let on = chosen.contains(option.id)
                            Button { toggle(option.id, in: value, multiple: multiple) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: multiple ? (on ? "checkmark.square.fill" : "square")
                                                               : (on ? "largecircle.fill.circle" : "circle"))
                                        .font(.system(size: 18 * typeScale))
                                        .foregroundStyle(on ? palette.accent.color : palette.secondaryInk.color)
                                        .accessibilityHidden(true)
                                    Text(option.label)
                                        .font(InlineCardType.font(17 * typeScale))
                                        .foregroundStyle(palette.ink.color)
                                    Spacer()
                                }
                                .padding(.vertical, 4)
                                .frame(minHeight: 44)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(on ? .isSelected : [])
                            .accessibilityIdentifier("A2UIChoiceOption_\(option.id)")
                        }
                    }
                }
                A2UICheckMessage(node: node, identifierPrefix: "A2UIChoicePicker")
            }
            .a2uiAccessibilityElement(for: node, children: .contain)
        } else {
            original
        }
    }
}

private struct InlineDrawingNode: View {
    @EnvironmentObject var runtime: CardRuntime
    let component: String
    var body: some View {
        CardDrawing(regions: runtime.regions, canSend: runtime.canSend) { region in
            let context: [String: JSONValue]
            if region.action == "serai_state" {
                if let local = region.local { context = local }
                else if let key = region.bind { context = ["set": .object([key: region.value ?? .string(region.id)])] }
                else { return }
            } else {
                context = ["region": .string(region.id), "value": region.value ?? .null]
            }
            runtime.activate(component: component, name: region.action, label: region.label, context: context)
        }
    }
}

private struct InlineColorControl: View {
    @EnvironmentObject private var runtime: CardRuntime
    @Environment(\.self) private var environment
    @Environment(\.inlineCardTypeScale) private var typeScale
    @State private var selectedHex = ""
    let spec: String

    var body: some View {
        let fields = spec.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(fields[0])
        let label = fields.count == 2 && !fields[1].isEmpty ? String(fields[1]) : "选择颜色"
        ColorPicker(selection: Binding(get: {
            InlineCardAppearance.color(hex: selectedHex) ?? .accentColor
        }, set: { color in
            let hex = InlineCardAppearance.hex(color, in: environment)
            selectedHex = hex
            runtime.surface?.dataModel.set(path, value: .string(hex))
        })) {
            Text(label).font(InlineCardType.font(15 * typeScale))
        }
        .onReceive(runtime.surface?.dataModel.dataPublisher.map { _ in
            runtime.surface?.dataModel.get(path)?.stringValue ?? ""
        }.removeDuplicates().eraseToAnyPublisher() ?? Just("").eraseToAnyPublisher()) { selectedHex = $0 }
    }
}

private struct InlineMeterNode: View {
    @Environment(\.inlineCardAppearance) private var appearance
    @Environment(\.inlineCardPalette) private var palette
    let component: String
    @EnvironmentObject var runtime: CardRuntime
    let path: String
    @State private var percent = 0.0
    var body: some View {
        ProgressView(value: min(100,max(0,percent)), total: 100)
            .tint(palette.node(appearance.node(component)).accent.color)
            .accessibilityValue(Text("\(Int(min(100,max(0,percent))))%"))
            .onReceive(runtime.surface?.dataModel.dataPublisher.map { _ in
                runtime.surface?.dataModel.get(path)?.doubleValue ?? 0
            }.eraseToAnyPublisher() ?? Just(0.0).eraseToAnyPublisher()) { percent = $0 }
    }
}

struct InlineStyledContent: View {
    @Environment(\.inlineCardAppearance) private var appearance
    @Environment(\.inlineCardPalette) private var palette
    let component: String
    let content: AnyView

    var body: some View {
        let style = appearance.node(component)
        let p = palette.node(style)
        Group {
            if style.rgb("text") != nil { content.foregroundStyle(p.ink.color) }
            else { content }
        }
        .environment(\.inlineCardPalette, p)
        .tint(p.accent.color)
        .background(style.color("background") ?? .clear)
    }
}

/// A leading run of 1–5 '#' followed by a space marks a heading. The A2UI v1.0 `Text.variant`
/// only accepts "caption" and "body", so models write headings this way.
struct InlineHeadingMarker {
    let level: Int
    let text: String

    init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains("\n") else { return nil }
        let level = trimmed.prefix { $0 == "#" }.count
        guard (1...5).contains(level) else { return nil }
        let rest = trimmed.dropFirst(level)
        guard rest.first == " " else { return nil }
        self.level = level
        self.text = rest.trimmingCharacters(in: .whitespaces)
    }
}

private struct InlineHeadingNode: View {
    @Environment(\.inlineCardTypeScale) private var typeScale
    @Environment(\.inlineButtonLabelSize) private var buttonLabelSize
    @Environment(\.inlineButtonLabelWeight) private var buttonLabelWeight
    @Environment(\.inlineButtonLabelWraps) private var buttonLabelWraps
    @Environment(\.inlineCardAppearance) private var appearance
    @Environment(\.inlineCardPalette) private var palette
    @Environment(\.inlineExporting) private var exporting
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var runtime: CardRuntime
    let node: Node
    let ordinary: AnyView

    private static func attributed(_ raw: String) -> AttributedString {
        (try? AttributedString(markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(raw)
    }

    private static func isBlockMarkdown(_ raw: String) -> Bool {
        let lines = raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.count > 1 else { return false }
        return lines.contains { line in
            line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ")
                || line.range(of: #"^\d+[.)] "#, options: .regularExpression) != nil
                || line.range(of: #"^#{1,6} "#, options: .regularExpression) != nil
        }
    }

    var body: some View {
        let style = appearance.node(node.id)
        let p = palette.node(style)
        let role = node.string(for: "role") ?? "body"
        if let raw = node.string(for: "text") {
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !raw.hasPrefix("serai:") {
                EmptyView()
            } else if let size = buttonLabelSize {
                buttonLabel(raw: raw, size: size)
            } else if runtime.headingID == node.id {
                title(raw: raw, style: style, p: p)
            } else {
                bodyText(raw: raw, role: role, style: style, p: p)
            }
        } else { InlineStyledContent(component: node.id, content: ordinary) }
    }

    private func buttonLabel(raw: String, size: CGFloat) -> some View {
        let text = Text(Self.attributed(raw))
            .font(InlineCardType.font(size * typeScale, weight: buttonLabelWeight))
            .accessibilityIdentifier("a2ui-\(node.id)")
            .a2uiAccessibleText(raw)
            .a2uiAccessibilityElement(for: node, children: .combine)
        return Group {
            if buttonLabelWraps { text.lineLimit(2).multilineTextAlignment(.center) }
            else { text.lineLimit(1).fixedSize(horizontal: true, vertical: false) }
        }
    }

    private func title(raw: String, style: InlineCardAppearance, p: InlineCardPalette) -> some View {
        let marker = InlineHeadingMarker(raw)
        let (main, sub) = InlineCardLayoutPlan.splitTitle(marker?.text ?? raw)
        let authored = (style.fontSize ?? appearance.fontSize).map(InlineCardType.snap)
        let inferred = min(InlineCardType.titleRange.upperBound, max(InlineCardType.titleRange.lowerBound, authored ?? InlineCardType.titleDefault))
        let size = (node.string(for: "role") == "title" ? authored ?? InlineCardType.titleDefault : inferred) * typeScale
        let base = size / typeScale
        let smaller = InlineCardType.steps.last { $0 < base && $0 >= InlineCardType.titleRange.lowerBound }
        let mainText = Text(Self.attributed(main)).foregroundStyle(p.ink.color)
        let titleWeight = InlineCardType.headingWeight
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "pawprint.fill")
                .font(.system(size: 17 * typeScale, weight: .semibold))
                .foregroundStyle(p.accent.color)
                .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + size * 0.34 }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                // One line at the authored size, else one line a step smaller, else wrapped at the authored size.
                ViewThatFits(in: .horizontal) {
                    mainText.font(InlineCardType.font(size, weight: titleWeight))
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    if let smaller {
                        mainText.font(InlineCardType.font(smaller * typeScale, weight: titleWeight))
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    }
                    mainText.font(InlineCardType.font(size, weight: titleWeight))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let sub {
                    Text(Self.attributed(sub))
                        .font(InlineCardType.font(13 * typeScale))
                        .foregroundStyle(p.secondaryInk.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("a2ui-\(node.id)")
        .a2uiAccessibleText(marker?.text ?? raw)
        .a2uiAccessibilityElement(for: node, children: .combine)
    }

    @ViewBuilder private func bodyText(raw: String, role: String, style: InlineCardAppearance, p: InlineCardPalette) -> some View {
        let authored = (style.fontSize ?? appearance.fontSize).map(InlineCardType.snap)
        let variant = node.string(for: "variant") ?? "body"
        let marker = InlineHeadingMarker(raw)
        let lines = marker == nil ? InlineMarkdownLine.classify(raw) : nil
        if let lines, lines.contains(where: \.isBlock) {
            InlineStyledContent(component: node.id, content: AnyView(
                blockText(lines, raw: raw, bodySize: authored ?? InlineCardType.size(variant: variant), p: p)))
        } else if authored == nil && marker == nil && lines == nil && Self.isBlockMarkdown(raw) {
            // Code fences, tables and block quotes keep the upstream renderer (its fonts are fixed by upstream).
            InlineStyledContent(component: node.id, content: AnyView(ordinary.foregroundStyle(p.ink.color)))
        } else {
            let heading = role == "title" || marker != nil || InlineCardType.isHeading(variant: variant)
            let roleSize: CGFloat? = switch role {
            case "title": InlineCardType.titleDefault
            case "metric": 26
            case "label": InlineCardPolish.enabled ? 15 : 13
            case "note": 13
            default: nil
            }
            let points = authored ?? roleSize ?? InlineCardType.size(variant: marker.map { "h\($0.level)" } ?? variant)
            let ink = style.rgb("text") == nil && (role == "note" || variant == "caption") ? p.secondaryInk : p.ink
            let weight: Font.Weight = role == "metric" || role == "title"
                ? InlineCardType.headingWeight
                : (InlineCardPolish.enabled && role == "label" && !heading && points < 20 ? .medium : InlineCardType.weight(size: points, heading: heading))
            let text = Text(Self.attributed(marker?.text ?? raw))
                .font(InlineCardType.font(points * typeScale, weight: weight))
                .tracking(InlineCardPolish.enabled && role == "metric" ? -0.5 : 0)
                .foregroundStyle(ink.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(heading ? .isHeader : [])
                .accessibilityIdentifier("a2ui-\(node.id)")
                .a2uiAccessibleText(marker?.text ?? raw)
                .a2uiAccessibilityElement(for: node, children: .combine)
            let speakers = exporting ? [] : (runtime.layout.attachments[node.id] ?? []).compactMap { runtime.node(id: $0) }
            if speakers.isEmpty {
                InlineStyledContent(component: node.id, content: AnyView(text))
            } else if points >= 20 {
                InlineStyledContent(component: node.id, content: AnyView(
                    InlineAdaptivePair(baselineAligned: true, stackSpacing: 6) {
                        text
                        HStack(spacing: 8) { speakerButtons(speakers) }
                    }))
            } else {
                InlineStyledContent(component: node.id, content: AnyView(
                    VStack(alignment: .leading, spacing: 6) {
                        text
                        HStack(spacing: 8) { speakerButtons(speakers) }
                    }))
            }
        }
    }

    private func blockText(_ lines: [InlineMarkdownLine], raw: String, bodySize: CGFloat, p: InlineCardPalette) -> some View {
        let column = 22 * typeScale
        let items = Array(lines.enumerated()).filter { $0.element != .blank }
        func spaced(_ index: Int) -> Bool { index > 0 && lines[index - 1] == .blank }
        func line(_ text: String, size: CGFloat, weight: Font.Weight) -> some View {
            Text(Self.attributed(text)).font(InlineCardType.font(size * typeScale, weight: weight))
                .foregroundStyle(p.ink.color).fixedSize(horizontal: false, vertical: true)
        }
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(items, id: \.offset) { item in
                Group {
                    switch item.element {
                    case .bullet(let text):
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            line("•", size: bodySize, weight: .regular).frame(width: column, alignment: .trailing)
                            line(text, size: bodySize, weight: .regular)
                        }
                    case .number(let marker, let text):
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            line(marker, size: bodySize, weight: .regular).frame(width: column, alignment: .trailing)
                            line(text, size: bodySize, weight: .regular)
                        }
                    case .heading(let level, let text):
                        line(text, size: InlineCardType.size(variant: "h\(level)"), weight: InlineCardType.headingWeight)
                            .accessibilityAddTraits(.isHeader)
                    case .paragraph(let text):
                        line(text, size: bodySize, weight: .regular)
                    case .blank:
                        EmptyView()
                    }
                }
                .padding(.top, spaced(item.offset) ? 6 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("a2ui-\(node.id)")
        .a2uiAccessibleText(raw)
        .a2uiAccessibilityElement(for: node, children: .combine)
    }

    @ViewBuilder private func speakerButtons(_ buttons: [Node]) -> some View {
        ForEach(buttons, id: \.id) { ComponentNodeView(node: $0) }
    }
}

private struct InlineToggleNode: View {
    @Environment(\.inlineCardTypeScale) private var typeScale
    @Environment(\.inlineCardPalette) private var palette
    let node: Node

    var body: some View {
        let label = node.string(for: "label") ?? ""
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: A2UICheckBox(node: node).isOn) {
                Text(label).font(InlineCardType.font(15 * typeScale))
                    .foregroundStyle(node.isValid ? palette.ink.color : Color.red)
            }
            #if os(iOS)
            .toggleStyle(.switch)
            .gesture(InlineControlTouch())
            #else
            .toggleStyle(.checkbox)
            #endif
            .accessibilityIdentifier("a2ui-\(node.id)")
            .a2uiAccessibilityControl(for: node, defaultLabel: label)
            A2UICheckMessage(node: node, identifierPrefix: "A2UICheckBox")
        }
    }
}

private struct InlineSliderNode: View {
    @Environment(\.inlineCardTypeScale) private var typeScale
    @Environment(\.inlineCardAppearance) private var appearance
    @Environment(\.inlineCardPalette) private var palette
    let node: Node

    var body: some View {
        let style = appearance.node(node.id)
        let p = palette.node(style)
        let low = node.double(for: "min") ?? 0
        let high = node.double(for: "max") ?? 100
        let range = low...max(low + 0.001, high)
        let value = node.binding(for: "value", default: low)
        let number = min(range.upperBound, max(low, value.wrappedValue))
        let label = node.string(for: "label") ?? ""
        let display = number.formatted(.number.precision(.significantDigits(1...6)))
        let labelSize = (style.fontSize ?? appearance.fontSize).map(InlineCardType.snap) ?? 15
        let valueSize = (style.valueFontSize ?? appearance.valueFontSize).map(InlineCardType.snap) ?? InlineCardType.valueDefault
        VStack(alignment: .leading, spacing: 1) {
            if !label.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text(label)
                        .font(InlineCardType.font(labelSize * typeScale, weight: .medium))
                        .foregroundStyle(node.isValid ? p.ink.color : Color.red)
                    Spacer(minLength: 8)
                    Text(display)
                        .font(InlineCardType.font(valueSize * typeScale, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(p.valueInk(style).color)
                }
                .accessibilityHidden(true)
            }
            Group {
                if let step = A2UISlider(node: node).stepValue {
                    Slider(value: value, in: range, step: step)
                } else { Slider(value: value, in: range) }
            }
            .tint(p.accent.color)
            .accessibilityValue(display)
            .a2uiAccessibilityControl(for: node, defaultLabel: label)
            #if os(iOS)
            .gesture(InlineControlTouch())
            #endif
            A2UICheckMessage(node: node, identifierPrefix: "A2UISlider")
        }
        .padding(.vertical, 1)
        .background(style.color("background") ?? .clear)
    }
}

private extension EnvironmentValues {
    // The catalog owns keyboard and VoiceOver activation for modal triggers.
    @Entry var inlineUsesModalButtons = false
}

private struct InlineButtonNode: View {
    @Environment(\.inlineCardAppearance) private var appearance
    @Environment(\.inlineCardPalette) private var palette
    @Environment(\.inlineUsesModalButtons) private var usesModalButtons
    @Environment(\.isDraggingMessageList) private var isDraggingMessageList
    @Environment(\.inlineButtonFill) private var fills
    @EnvironmentObject private var runtime: CardRuntime
    @State private var chosen = false
    @State private var anyChosen = false
    let node: Node
    let original: AnyView

    var body: some View {
        Group {
            if usesModalButtons { original } else { styled }
        }
        .disabled(!runtime.enabled(component: node.id))
    }

    private func current(_ key: String) -> JSONValue? {
        guard let value = runtime.surface?.dataModel.get("/" + key),
              let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// (this chip is selected, some chip in its row is selected)
    private func selection(key: String, value: JSONValue) -> [Bool] {
        guard let now = current(key) else { return [false, false] }
        let siblings = runtime.layout.buttons.values.compactMap { role -> JSONValue? in
            if case .choice(let k, let v) = role, k == key { return v }
            return nil
        }
        return [now == value, siblings.contains(now)]
    }

    private var label: some View {
        Group {
            if let child = node.child(for: "child") { ComponentNodeView(node: child) }
        }
    }

    private func actionSymbol(_ name: String?) -> String? {
        switch name {
        case "serai_speak": "speaker.wave.2.fill"
        case "serai_copy": "doc.on.doc"
        case "serai_export": "square.and.arrow.up"
        default: nil
        }
    }

    private func labelContainsSymbol(_ symbol: String) -> Bool {
        guard let first = node.child(for: "child")?.string(for: "text")?
            .trimmingCharacters(in: .whitespacesAndNewlines).first else { return false }
        switch symbol {
        case "speaker.wave.2.fill": return "🔈🔉🔊🎙️".contains(first)
        case "doc.on.doc": return "📋📑".contains(first)
        case "square.and.arrow.up": return "📤".contains(first)
        default: return false
        }
    }

    private func button<L: View>(@ViewBuilder _ content: () -> L) -> some View {
        Button {
            // A manually scrolled button can stay under the finger all the way to lift.
            guard !isDraggingMessageList else { return }
            node.action(for: "action", userActivation: true)?()
        } label: { content() }
    }

    @ViewBuilder private var styled: some View {
        let p = palette.node(appearance.node(node.id))
        let role = runtime.layout.buttons[node.id] ?? .secondary
        let name = runtime.eventName(component: node.id)
        Group {
            switch role {
            case .primary:
                Group {
                    if InlineCardPolish.enabled {
                        button {
                            label
                                .foregroundStyle(p.buttonLabel.color)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(Capsule().fill(p.buttonFill.color))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    } else {
                        let main = runtime.mainActionID == node.id
                        button {
                            label
                                .padding(.horizontal, main ? 26 : 0)
                                .foregroundStyle(p.buttonLabel.color)
                                .frame(maxWidth: .infinity)
                                .overlay(alignment: .trailing) {
                                    if main {
                                        Image(systemName: "arrow.up.right").foregroundStyle(p.buttonLabel.color).accessibilityHidden(true)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                        .tint(p.buttonFill.color)
                    }
                }
                .environment(\.inlineButtonLabelSize, InlineCardPolish.enabled ? 16 : 15)
                .environment(\.inlineButtonLabelWeight, InlineCardPolish.enabled ? .medium : .semibold)
                .environment(\.inlineButtonLabelWraps, true)
            case .secondary:
                let secondaryButtonColor = node.string(for: "variant") == "destructive" ? Color.red : p.secondaryButtonInk.color
                let content = HStack(spacing: 6) {
                    if let symbol = actionSymbol(name), !labelContainsSymbol(symbol) {
                        Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).accessibilityHidden(true)
                    }
                    label
                }
                .foregroundStyle(secondaryButtonColor)
                Group {
                    if InlineCardPolish.enabled {
                        let dark = p.surface.luminance < 0.5
                        let borderColor = InlineRGB(hex: dark ? "48484A" : "D1D1D6")!.color
                        button {
                            content
                                .padding(.horizontal, 18)
                                .frame(maxWidth: fills ? .infinity : nil, minHeight: 44)
                                .overlay { Capsule().strokeBorder(borderColor, lineWidth: 1) }
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    } else {
                        button {
                            content
                                .frame(maxWidth: fills ? .infinity : nil)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.regular)
                        .tint(secondaryButtonColor)
                    }
                }
                .environment(\.inlineButtonLabelSize, 15)
                .environment(\.inlineButtonLabelWeight, .medium)
                .environment(\.inlineButtonLabelWraps, true)
            case .compact:
                button {
                    HStack(spacing: 4) {
                        if let symbol = actionSymbol(name), !labelContainsSymbol(symbol) {
                            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).accessibilityHidden(true)
                        }
                        label
                    }
                    .foregroundStyle(p.accent.color)
                    .frame(maxWidth: fills ? .infinity : nil)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                .tint(p.accent.color)
                .environment(\.inlineButtonLabelSize, 13)
                .environment(\.inlineButtonLabelWeight, .medium)
                .environment(\.inlineButtonLabelWraps, false)
            case .quiet:
                button {
                    HStack(spacing: 4) {
                        if name == "serai_export" {
                            Image(systemName: "square.and.arrow.up").font(.system(size: 12, weight: .semibold)).accessibilityHidden(true)
                        }
                        label
                    }
                    .foregroundStyle(p.accent.color)
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless).controlSize(.small)
                .tint(p.accent.color)
                .environment(\.inlineButtonLabelSize, 13)
                .environment(\.inlineButtonLabelWeight, .medium)
                .environment(\.inlineButtonLabelWraps, false)
                .frame(maxWidth: name == "serai_export" ? .infinity : nil, alignment: .trailing)
            case .choice(let key, let value):
                button {
                    label
                        .foregroundStyle((chosen ? p.ink : p.secondaryInk).color)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 36)
                        .background(Capsule().fill(chosen ? p.chipFill.color : Color.clear))
                        // With nothing selected yet, outline every chip so they read as choices.
                        .overlay { if !anyChosen { Capsule().strokeBorder(p.hairline.color, lineWidth: 1) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .environment(\.inlineButtonLabelSize, 15)
                .environment(\.inlineButtonLabelWeight, chosen ? .semibold : .regular)
                .environment(\.inlineButtonLabelWraps, false)
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .onAppear { let now = selection(key: key, value: value); chosen = now[0]; anyChosen = now[1] }
                .onReceive(runtime.surface?.dataModel.dataPublisher.map { _ in
                    selection(key: key, value: value)
                }.removeDuplicates().eraseToAnyPublisher() ?? Just([false, false]).eraseToAnyPublisher()) {
                    chosen = $0[0]; anyChosen = $0[1]
                }
            }
        }
        .disabled(A2UIButton(node: node).isDisabled)
        .accessibilityIdentifier("a2ui-\(node.id)")
        .a2uiAccessibilityControl(for: node)
    }
}

struct InlineUICardView: View {
    let card: InlineUICard
    let canSend: Bool
    let onAction: (InlineUIAction) -> Void
    let onStateChange: ([String: JSONValue], Int) -> Void
    var speak: IntelligentCardView.Speech?
    @StateObject private var runtime = CardRuntime()
    @Environment(\.self) private var environment
    @State private var sharedFile: CardRuntime.ShareItem?
    // Exact sizes use the reader's actual Dynamic Type setting, before the compact default is applied.
    @ScaledMetric(relativeTo: .body) private var typeReference: CGFloat = 100
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let appearance = InlineCardAppearance(card.state["seraiStyle"])
        let p = InlineCardPalette.make(appearance, environment: environment)
        Group {
            if let surface = runtime.surface {
                A2UISwiftUI.Surface(viewModel: surface, catalogs: [runtime.displayCatalog])
                    .tint(p.accent.color)
                    .foregroundStyle(p.ink.color)
                    // Compact the default text size while respecting the user’s chosen larger sizes.
                    .dynamicTypeSize(typeSize == .large ? .medium : typeSize)
                    .environment(\.inlineCardTypeScale, typeReference / 100)
                    .environment(\.inlineCardAppearance, appearance)
                    .environment(\.inlineCardPalette, p)
                    .environmentObject(runtime)
                if let error = runtime.programError ?? runtime.hostError {
                    Text(error).font(InlineCardType.font(13)).foregroundStyle(p.secondaryInk.color)
                }
            } else {
                Text(card.summary)
            }
        }
        .onAppear { configure() }
        .onChange(of: card) { _, _ in configure() }
        .onChange(of: canSend) { _, _ in configure() }
        .onDisappear { runtime.onExport = nil; runtime.cancelSpeech(); runtime.flush() }
        #if os(iOS)
        .sheet(item:$runtime.shareItem,onDismiss: { finishShare(completed:false,error:nil) }) { item in
            InlineCardShare(url:item.url) { completed,error in
                finishShare(completed:completed,error:error)
                runtime.shareItem = nil
            }
        }
        #endif
    }

    private func finishShare(completed: Bool, error: Error?) {
        guard let item = sharedFile else { return }
        sharedFile = nil
        try? FileManager.default.removeItem(at:item.url.deletingLastPathComponent())
        runtime.updateHost(item.component,error != nil ? "failed" : completed ? "finished" : "cancelled",error?.localizedDescription)
    }

    private func export(_ button: String, _ target: String) {
        do {
            var env = environment
            env.dynamicTypeSize = typeSize == .large ? .medium : typeSize
            env.inlineCardTypeScale = typeReference / 100
            let png = try InlineCardExport.png(target:target,runtime:runtime,environment:env)
            #if os(iOS)
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            let url = dir.appendingPathComponent("Serai IntelligentUI.png")
            do { try png.write(to:url,options:.atomic) } catch { try? FileManager.default.removeItem(at:dir); throw error }
            let item = CardRuntime.ShareItem(component:button,url:url)
            sharedFile = item
            runtime.shareItem = item
            runtime.updateHost(button,"sharing")
            #else
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = "Serai IntelligentUI.png"
            runtime.updateHost(button,"sharing")
            panel.begin { response in
                guard response == .OK, let url=panel.url else { runtime.updateHost(button,"cancelled"); return }
                do { try png.write(to:url,options:.atomic); runtime.updateHost(button,"finished") }
                catch { runtime.updateHost(button,"failed",error.localizedDescription) }
            }
            #endif
        } catch { runtime.updateHost(button,"failed",error.localizedDescription) }
    }

    private func configure() {
        runtime.onExport = { button,target in export(button,target) }
        if runtime.canSend != canSend { runtime.canSend = canSend }
        runtime.speechProvider = speak
        runtime.onAction = onAction
        runtime.onStateChange = onStateChange
        runtime.apply(card)
    }
}
