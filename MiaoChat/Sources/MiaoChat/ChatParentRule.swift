import Foundation

/// 普通发送的 parent_message_id 规则（桌面 / 手机共用）。
///
/// 网关以客户端传的 parent 为准，只有没传才用 channel 的 active leaf。tip 一旦停在用户
/// 消息上，下一句就会挂到那条用户消息下面，把已经落库的 [AI name] 回复挤成死胡同。
/// 所以普通发送只在 tip 指向一条已知的 assistant 回复时才传 parent，其余一律传 nil。
enum ChatParentRule {
    /// Every returned page is an authoritative suffix. Earlier cached ancestors
    /// remain usable only when the first server message occurs in the cache.
    static func replacingSuffix(_ cached: [ChatMessage], with page: [ChatMessage]) -> [ChatMessage] {
        guard let first = page.first, let boundary = cached.firstIndex(where: { $0.id == first.id }) else { return page }
        return Array(cached[..<boundary]) + page
    }

    /// tip 是 assistant 才带；用户消息、空、未知角色一律 nil（让服务端用 active leaf）。
    static func normalSendParentID(tip: String?, role: String?) -> String? {
        guard let tip, !tip.isEmpty, role == "assistant" else { return nil }
        return tip
    }

    /// 在已加载历史和本地已落库的 assistant 气泡里找 tip 的角色；找不到返回 nil。
    static func role(
        of messageID: String?,
        history: [ChatMessage],
        localAssistantBackendIDs: [String]
    ) -> String? {
        guard let messageID, !messageID.isEmpty else { return nil }
        if let message = history.first(where: { $0.id == messageID }) { return message.role }
        if localAssistantBackendIDs.contains(messageID) { return "assistant" }
        return nil
    }

    static func normalSendParentID(
        tip: String?,
        history: [ChatMessage],
        localAssistantBackendIDs: [String]
    ) -> String? {
        normalSendParentID(
            tip: tip,
            role: role(of: tip, history: history, localAssistantBackendIDs: localAssistantBackendIDs)
        )
    }

    /// 历史加载后的 tip：路线末条是 assistant 才用它的 id，末条是用户消息（回复还没落库）
    /// 或其它角色就返回 nil。不回退到更早的 assistant，否则下一句会从那里分叉，把没回复的
    /// 用户消息和稍后落库的回复一起挤出 active path。
    static func tipID(fromLoaded messages: [ChatMessage]) -> String? {
        guard let last = messages.last, last.role == "assistant" else { return nil }
        return last.id
    }

    /// 收到 done 之后的 tip：有 assistant id 就用它，没有就 nil，绝不保留这一轮的用户消息 id。
    static func tipAfterDone(assistantMessageID: String?) -> String? {
        guard let assistantMessageID, !assistantMessageID.isEmpty else { return nil }
        return assistantMessageID
    }
}
