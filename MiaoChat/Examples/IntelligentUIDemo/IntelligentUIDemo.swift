import Foundation
import IntelligentUI
import SwiftUI

@main
struct IntelligentUIDemo: App {
    var body: some Scene {
        WindowGroup {
            DemoView()
        }
    }
}

@MainActor
private struct DemoView: View {
    @State private var chat = ReadingChat()
    @State private var sessions = InlineUISessions(save: ReadingGateway.save)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let card = chat.card {
                    IntelligentCardView(card: card, conversationID: ReadingGateway.conversation,
                        owner: card.runId ?? card.id, messageID: chat.messageID, sessions: sessions,
                        canSend: !chat.busy, currentTip: { chat.tip }, send: chat.send)
                }
                if !chat.reply.isEmpty { Text(chat.reply).textSelection(.enabled) }
                if let error = chat.error { Text(error).foregroundStyle(.red) }
                if chat.busy { ProgressView() }
                else if chat.card == nil || chat.error != nil {
                    Button("载入「一起读」") { Task { await chat.open() } }
                }
            }
            .padding(20)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
        .task { await chat.open() }
    }
}

@MainActor @Observable
private final class ReadingChat {
    var card: InlineUICard?
    var messageID: String?
    var tip: String?
    var reply = ""
    var error: String?
    var busy = false

    func open() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            error = nil
            try await reload()
            if card == nil {
                try await stream(action: nil)
                try await reload()
            }
        } catch { self.error = error.localizedDescription }
    }

    func send(_ conversation: String, _ action: InlineUIRequestAction, _ attachments: [ComposerAttachment]) -> Bool {
        guard !busy, conversation == ReadingGateway.conversation, attachments.isEmpty else { return false }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await stream(action: action)
                try await reload()
            } catch { self.error = error.localizedDescription }
        }
        return true
    }

    private func reload() async throws {
        struct Message: Decodable {
            let id: String
            let role: String
            let content: String
            let inlineCards: [InlineUICard]
        }
        struct Page: Decodable { let items: [Message] }
        var request = ReadingGateway.request(["conversations", ReadingGateway.conversation, "messages"])
        request.url?.append(queryItems: ReadingGateway.capabilities.keys.map { URLQueryItem(name: $0, value: "1") })
        let data = try await ReadingGateway.data(for: request)
        let rows = try ReadingGateway.decoder.decode(Page.self, from: data).items
        let origin = rows.last { $0.role == "assistant" && !$0.inlineCards.isEmpty }
        messageID = origin?.id
        card = origin?.inlineCards.last
        tip = rows.last?.id
        let last = rows.last { $0.role == "assistant" }
        reply = last?.id == origin?.id ? "" : last?.content ?? ""
    }

    private func stream(action: InlineUIRequestAction?) async throws {
        struct Event: Decodable {
            let event: String
            var text: String?
            var card: InlineUICard?
            var message: String?
        }
        var request = ReadingGateway.request(["chat", "completions"])
        request.httpMethod = "POST"
        var body: [String: Any] = ReadingGateway.capabilities
        body["conversation_id"] = ReadingGateway.conversation
        body["client_request_id"] = UUID().uuidString
        if let action {
            body["ui_action"] = try JSONSerialization.jsonObject(with: ReadingGateway.encoder.encode(action))
        } else {
            body["messages"] = [["role": "user", "content": "一起读"]]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        try ReadingGateway.check(response)
        reply = ""
        var done = false
        for try await line in bytes.lines where line.hasPrefix("data:") {
            let json = Data(line.dropFirst(5).utf8)
            let event = try ReadingGateway.decoder.decode(Event.self, from: json)
            switch event.event {
            case "inline_ui": if let update = event.card { card = update }
            case "delta": reply += event.text ?? ""
            case "error": throw DemoError(event.message ?? "网关未完成本轮回复。")
            case "done": done = true
            default: break
            }
        }
        guard done else { throw DemoError("回复流在完成前断开。") }
    }
}

private struct DemoError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private enum ReadingGateway {
    static let conversation = "reading-demo"
    static let capabilities = ["inline_ui_version": 1, "inline_logic_version": 1, "inline_host_version": 1, "inline_canvas_version": 1]
    static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }
    static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        return e
    }

    static func request(_ path: [String]) -> URLRequest {
        let base = URL(string: "http://127.0.0.1:8765/api/v1")!
        var request = URLRequest(url: path.reduce(base) { $0.appendingPathComponent($1) })
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(InlineUICard.pageCatalogId, forHTTPHeaderField: "X-Serai-Inline-Catalog")
        request.setValue("2", forHTTPHeaderField: "X-Serai-Inline-Table")
        return request
    }
    static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw DemoError("网关返回 HTTP \(http.statusCode)。") }
    }
    static func data(for request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        try check(response)
        return data
    }

    static func save(_ conversation: String, _ message: String, _ cardID: String,
                     _ state: [String: JSONValue], _ base: Int, _ operation: UUID) async throws -> InlineUICard {
        struct Edit: Encodable {
            let conversationId: String
            let state: [String: JSONValue]
            let baseStateRev: Int
            let operationId: UUID
        }
        struct Conflict: Decodable {
            struct Detail: Decodable { let card: InlineUICard }
            let detail: Detail
        }
        var request = request(["chat", "messages", message, "inline-ui", cardID, "state"])
        request.httpMethod = "PATCH"
        request.httpBody = try encoder.encode(Edit(conversationId: conversation, state: state, baseStateRev: base, operationId: operation))
        let (data, response) = try await URLSession.shared.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 409 {
            throw InlineUIStateError.conflict(try decoder.decode(Conflict.self, from: data).detail.card)
        }
        try check(response)
        return try decoder.decode(InlineUICard.self, from: data)
    }
}
