import Foundation
import CQuickJS

struct InlineCardProgram {
    enum EvaluationError: LocalizedError {
        case invalidInput, engine(String), invalidOutput
        var errorDescription: String? {
            switch self {
            case .invalidInput: return "卡片输入无效或超过计算上限。"
            case .invalidOutput: return "卡片计算结果无效。"
            case .engine(let reason): return reason.contains("timed out") ? "卡片计算超时。" : "卡片规则无效或超出资源上限。"
            }
        }
    }
    private struct Output: Decodable {
        let values: [String: JSONValue]
        let actions: Set<String>
    }


    static func evaluate(source: String, state: [String: JSONValue], action: String?, context: [String: JSONValue]) throws -> (values: [String: JSONValue], actions: Set<String>) {
        let encoder = JSONEncoder()
        guard source.utf8.count <= 65_536, !source.utf8.contains(0),
              action.map({ !$0.isEmpty && !$0.utf8.contains(0) }) ?? true else { throw EvaluationError.invalidInput }
        let stateData = try encoder.encode(JSONValue.object(state))
        let contextData = try encoder.encode(JSONValue.object(context))
        guard let stateText = String(data: stateData, encoding: .utf8), let contextText = String(data: contextData, encoding: .utf8) else { throw EvaluationError.invalidInput }
        var outputLength = 0
        var errorPointer: UnsafeMutablePointer<CChar>?
        let result = source.withCString { src in
            stateText.withCString { st in
                (action ?? "").withCString { act in
                    contextText.withCString { ctx in cs_evaluate(src, st, act, ctx, &outputLength, &errorPointer) }
                }
            }
        }
        guard let result else {
            let message = errorPointer.map { String(cString: $0) } ?? "QuickJS evaluation failed"
            if let errorPointer { cs_free(errorPointer) }
            throw EvaluationError.engine(message)
        }
        defer { cs_free(result) }
        let decoded = try JSONDecoder().decode(Output.self, from: Data(bytes: result, count: outputLength))
        return (decoded.values, decoded.actions)
    }
}
