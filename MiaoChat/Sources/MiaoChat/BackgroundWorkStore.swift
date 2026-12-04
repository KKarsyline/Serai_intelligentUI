import Foundation
import Observation

enum BackgroundWorkPresentation {
    // App Server collaboration calls have their own compact HUD. Keeping their
    // raw tool cards would render the same work twice in the thinking timeline.
    static func isSubagentTool(_ name: String) -> Bool {
        let key = name.lowercased().replacingOccurrences(of: "-", with: "_")
        let compactKey = key.replacingOccurrences(of: "_", with: "")
        let officialAppServerTools: Set<String> = [
            "spawnagent", "sendinput", "resumeagent", "wait", "closeagent"
        ]
        return officialAppServerTools.contains(compactKey)
            || key.contains("subagent")
            || key.contains("collabagent")
            || key.contains("spawn_agent")
            || key.contains("wait_agent")
            || key.contains("send_message")
            || key.contains("followup_task")
            || key.contains("interrupt_agent")
            || key.contains("list_agents")
    }
}

@MainActor @Observable
final class BackgroundWorkStore {
    static let shared = BackgroundWorkStore()

    private(set) var groupsByConversation: [String: [BackgroundWorkGroup]] = [:]

    @ObservationIgnored private var monitorTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var acceptedRuns: [String: AssistantRunAcceptance] = [:]
    // 草稿 key 被提升成正式 conversation_id 时留下的转发表。视图侧和 store
    // 侧未必同一帧翻页，旧 key 仍然能取到同一批 agent 行，迁移瞬间不空帧。
    @ObservationIgnored private var conversationAliases: [String: String] = [:]

    private init() {
        #if DEBUG
        Self.assertWireContract()
        #endif
    }

    func groups(for conversationID: String?) -> [BackgroundWorkGroup] {
        guard let conversationID else { return [] }
        let key = resolvedConversationKey(conversationID)
        return Self.mergedForDisplay(groupsByConversation[key] ?? [])
            .filter(\.isVisible)
            .sorted {
                if $0.timelineDate == $1.timelineDate { return $0.id < $1.id }
                return $0.timelineDate < $1.timelineDate
            }
    }

    private func resolvedConversationKey(_ conversationID: String) -> String {
        var key = conversationID
        var hops = 0
        while let next = conversationAliases[key], next != key, hops < 4 {
            key = next
            hops += 1
        }
        return key
    }

    func needsDiscovery(conversationID: String) -> Bool {
        (groupsByConversation[conversationID] ?? []).contains {
            $0.isActive && monitorTasks[$0.id] == nil
        }
    }

    func observe(_ event: AssistantStreamEvent) {
        switch event {
        case .accepted(let accepted):
            observeAcceptance(accepted, startMonitor: false)
        case .runSnapshot(let snapshot):
            apply(snapshot)
        case .subagentState(let state):
            apply(state)
        case .messageReaction, .heartbeat, .start, .thinkingDelta, .textDelta, .inlineTextDelta, .inlineUI, .toolStarted,
             .toolFinished, .done, .rewriteUser, .interrupted, .error, .ccStatus, .systemNotice, .ignored:
            break
        }
    }

    func discoverAndResume(conversationID: String) async {
        guard conversationID.hasPrefix("conv_") else { return }
        do {
            let runs = try await APIClient.discoverActiveRuns(conversationID: conversationID)
            for snapshot in runs {
                restore(snapshot, monitorIfActive: true)
            }
        } catch {
            // Foreground discovery is a quiet recovery path. Existing chat
            // history remains authoritative if the network is still offline.
            print("[MiaoChat] active run discovery failed: \(error.localizedDescription)")
        }
    }

    func restoreConversation(conversationID: String) async {
        guard conversationID.hasPrefix("conv_") else { return }
        do {
            let runs = try await APIClient.listConversationRuns(
                conversationID: conversationID,
                activeOnly: false
            )
            for snapshot in runs {
                restore(snapshot, monitorIfActive: true)
            }
        } catch {
            print("[MiaoChat] conversation run restore failed: \(error.localizedDescription)")
        }
    }

    func suspendSubscribers() {
        for task in monitorTasks.values { task.cancel() }
        monitorTasks.removeAll()
    }

    func resumeMonitoring(runID: String) {
        startMonitoring(runID: runID, refreshSnapshot: true)
    }

    private func observeAcceptance(_ accepted: AssistantRunAcceptance, startMonitor: Bool) {
        acceptedRuns[accepted.runID] = accepted
        let existing = existingGroup(runID: accepted.runID)
        var group = BackgroundWorkGroup(
            id: accepted.runID,
            conversationID: accepted.conversationID,
            status: accepted.status,
            agents: existing?.agents ?? [],
            startedAt: existing?.startedAt ?? Date(),
            updatedAt: Date(),
            completedAt: existing?.completedAt,
            lastSequence: max(existing?.lastSequence ?? -1, accepted.sequence),
            userMessageID: accepted.userMessageID ?? existing?.userMessageID,
            assistantMessageID: existing?.assistantMessageID
        )
        Self.freezeAnchors(in: &group)
        upsertGroup(group)
        if startMonitor { startMonitoring(runID: accepted.runID, refreshSnapshot: false) }
    }

    private func restore(_ snapshot: AssistantRunSnapshot, monitorIfActive: Bool) {
        apply(snapshot)
        let hasActiveAgent = snapshot.agents.contains { !$0.status.isTerminal }
        let shouldMonitor = monitorIfActive && (!snapshot.isTerminal || hasActiveAgent)
        let accepted = AssistantRunAcceptance(
            runID: snapshot.runID,
            conversationID: snapshot.conversationID,
            userMessageID: snapshot.userMessageID,
            status: snapshot.status,
            sequence: snapshot.sequence
        )
        observeAcceptance(accepted, startMonitor: shouldMonitor)
    }

    private func startMonitoring(runID: String, refreshSnapshot: Bool) {
        guard monitorTasks[runID] == nil,
              let accepted = acceptedRuns[runID]
        else { return }
        monitorTasks[runID] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.monitorTasks[runID] = nil }
            do {
                var afterSequence = self.existingGroup(runID: runID)?.lastSequence ?? accepted.sequence
                if refreshSnapshot {
                    let snapshot = try await APIClient.getRunSnapshot(runID: runID)
                    self.apply(snapshot)
                    afterSequence = snapshot.sequence
                    if self.shouldStopMonitoring(runID: runID) { return }
                }
                for try await event in APIClient.streamRunEvents(
                    runID: runID,
                    afterSequence: afterSequence
                ) {
                    if Task.isCancelled { return }
                    self.observe(event)
                    if self.shouldStopMonitoring(runID: runID) { return }
                }
            } catch is CancellationError {
                return
            } catch {
                // The API stream already retries transport failures with
                // backoff. Reaching here means a terminal HTTP/protocol error;
                // foreground discovery will attach again when appropriate.
                print("[MiaoChat] run monitor ended: \(error.localizedDescription)")
            }
        }
    }

    private func shouldStopMonitoring(runID: String) -> Bool {
        guard let group = existingGroup(runID: runID) else { return false }
        let runTerminal = ["completed", "failed", "interrupted", "shutdown"].contains(group.status)
        return runTerminal && !group.isActive
    }

    private func apply(_ snapshot: AssistantRunSnapshot) {
        let existing = existingGroup(runID: snapshot.runID)
        // 快照的 agents 是 upsert 而非整体替换：快照里缺席的 agent（不管
        // 已经终态还是仍在跑）一律保留，状态推进只认 subagent_state。
        let agents = Self.sortedAgents(
            Self.mergeAgents(existing: existing?.agents ?? [], incoming: snapshot.agents)
        )
        let allTerminal = !agents.isEmpty && agents.allSatisfy(\.status.isTerminal)
        let completedAt = allTerminal
            ? (agents.compactMap(\.completedAt).max() ?? snapshot.updatedAt)
            : nil
        var group = BackgroundWorkGroup(
            id: snapshot.runID,
            conversationID: snapshot.conversationID,
            status: snapshot.status,
            agents: agents,
            startedAt: existing?.startedAt ?? agents.map(\.startedAt).min() ?? snapshot.updatedAt,
            updatedAt: snapshot.updatedAt,
            completedAt: completedAt,
            lastSequence: max(existing?.lastSequence ?? -1, snapshot.sequence),
            userMessageID: snapshot.userMessageID ?? existing?.userMessageID,
            assistantMessageID: snapshot.assistantMessageID ?? existing?.assistantMessageID
        )
        Self.freezeAnchors(in: &group)
        upsertGroup(group)
    }

    private func apply(_ state: AssistantSubagentState) {
        let acceptance = acceptedRuns[state.runID]
        guard let conversationID = state.conversationID
                ?? acceptance?.conversationID
                ?? existingGroup(runID: state.runID)?.conversationID
        else { return }

        var group = existingGroup(runID: state.runID) ?? BackgroundWorkGroup(
            id: state.runID,
            conversationID: conversationID,
            status: "running",
            agents: [],
            startedAt: state.agent.startedAt,
            updatedAt: state.agent.updatedAt,
            completedAt: nil,
            lastSequence: state.sequence,
            userMessageID: acceptance?.userMessageID,
            assistantMessageID: nil
        )
        // seq 不再当去重门卫：同一条 completed 允许幂等重放。覆盖与否交给
        // agent 自己的 updated_at 与终态保护判断。
        if let index = group.agents.firstIndex(where: { $0.id == state.agent.id }) {
            group.agents[index] = Self.resolveAgent(
                existing: group.agents[index],
                incoming: state.agent
            )
        } else {
            group.agents.append(state.agent)
        }
        group.agents = Self.sortedAgents(group.agents)
        group.updatedAt = max(group.updatedAt, state.agent.updatedAt)
        group.lastSequence = max(group.lastSequence, state.sequence)
        if !group.agents.isEmpty, group.agents.allSatisfy(\.status.isTerminal) {
            group.completedAt = group.agents.compactMap(\.completedAt).max() ?? group.updatedAt
        } else {
            group.completedAt = nil
        }
        Self.freezeAnchors(in: &group)
        upsertGroup(group)
    }

    // MARK: - agent 合并规则

    // 单只 agent 的取舍。终态只由后端的明确事件推进，这里不存在任何按
    // 时长/心跳间隔推断出来的终态。
    static func resolveAgent(
        existing: BackgroundWorkAgent,
        incoming: BackgroundWorkAgent
    ) -> BackgroundWorkAgent {
        // 已经终态的 agent 只接受「更新为终态 / 同态刷新」，任何非终态更新
        // 一律忽略——历史重放不会让它诈尸。
        if existing.status.isTerminal && !incoming.status.isTerminal { return existing }
        guard incoming.updatedAt >= existing.updatedAt else { return existing }
        var merged = incoming
        // live subagent_state 不带 started_at，解析时会退成「此刻」。取更早
        // 的那个，状态刷新永远不会把已经排好的行重新洗牌。
        merged.startedAt = min(existing.startedAt, incoming.startedAt)
        merged.completedAt = incoming.completedAt ?? existing.completedAt
        merged.anchorMessageID = existing.anchorMessageID ?? incoming.anchorMessageID
        return merged
    }

    static func mergeAgents(
        existing: [BackgroundWorkAgent],
        incoming: [BackgroundWorkAgent]
    ) -> [BackgroundWorkAgent] {
        var merged = existing
        for agent in incoming {
            if let index = merged.firstIndex(where: { $0.id == agent.id }) {
                merged[index] = resolveAgent(existing: merged[index], incoming: agent)
            } else {
                merged.append(agent)
            }
        }
        return merged
    }

    static func sortedAgents(_ agents: [BackgroundWorkAgent]) -> [BackgroundWorkAgent] {
        agents.sorted {
            if $0.startedAt == $1.startedAt { return $0.id < $1.id }
            return $0.startedAt < $1.startedAt
        }
    }

    // agent 走到终态那一刻，把落位锚点冻结在它最后所属 run 的消息上。
    static func freezeAnchors(in group: inout BackgroundWorkGroup) {
        guard let anchor = group.anchorMessageID else { return }
        for index in group.agents.indices
        where group.agents[index].status.isTerminal && group.agents[index].anchorMessageID == nil {
            group.agents[index].anchorMessageID = anchor
        }
    }

    // 同一只 agent 在多个 run 的 record 里出现过时只留一份：终态优先于
    // 非终态，同类取 updated_at 更新的那份。渲染前跨 run 拍平，四行只剩
    // 真实的两只。
    static func mergedForDisplay(_ groups: [BackgroundWorkGroup]) -> [BackgroundWorkGroup] {
        let ordered = groups.sorted {
            if $0.startedAt == $1.startedAt { return $0.id < $1.id }
            return $0.startedAt < $1.startedAt
        }
        var winners: [String: (groupID: String, agent: BackgroundWorkAgent)] = [:]
        for group in ordered {
            for agent in group.agents {
                guard let current = winners[agent.id] else {
                    winners[agent.id] = (group.id, agent)
                    continue
                }
                if prefersAgent(agent, over: current.agent) {
                    winners[agent.id] = (group.id, agent)
                }
            }
        }
        return ordered.compactMap { group in
            let kept = group.agents.compactMap { agent -> BackgroundWorkAgent? in
                guard let winner = winners[agent.id], winner.groupID == group.id else { return nil }
                return winner.agent
            }
            guard !kept.isEmpty else { return nil }
            return group.replacingAgents(kept)
        }
    }

    private static func prefersAgent(
        _ candidate: BackgroundWorkAgent,
        over current: BackgroundWorkAgent
    ) -> Bool {
        if candidate.status.isTerminal != current.status.isTerminal {
            return candidate.status.isTerminal
        }
        return candidate.updatedAt > current.updatedAt
    }

    private func existingGroup(runID: String) -> BackgroundWorkGroup? {
        groupsByConversation.values.lazy.flatMap { $0 }.first { $0.id == runID }
    }

    private func upsertGroup(_ group: BackgroundWorkGroup) {
        // A promoted draft can move a run from a transient key to its final
        // conversation id. Build one replacement value and publish it once;
        // SwiftUI can never observe an intermediate state where the HUD vanished.
        var replacement = groupsByConversation
        for key in Array(replacement.keys) {
            if key != group.conversationID,
               replacement[key]?.contains(where: { $0.id == group.id }) == true {
                // 同一个 run 换了 conversation key：留一条转发记录，视图那一帧
                // 还拿着旧 key 时也能取到同一批 agent 行。
                conversationAliases[key] = group.conversationID
            }
            replacement[key]?.removeAll { $0.id == group.id }
            if replacement[key]?.isEmpty == true { replacement[key] = nil }
        }
        var groups = replacement[group.conversationID] ?? []
        groups.append(group)
        replacement[group.conversationID] = groups
        groupsByConversation = replacement
    }

    #if DEBUG
    private static func assertWireContract() {
        let acceptedJSON = #"{"event":"accepted","run_id":"run_test","conversation_id":"conv_test","user_message_id":"msg_user","status":"queued","seq":0}"#
        guard case .accepted(let accepted) = APIClient.parseSSEPayload(acceptedJSON),
              accepted.runID == "run_test", accepted.sequence == 0
        else {
            assertionFailure("accepted run SSE contract changed")
            return
        }

        let snapshotJSON = #"{"event":"run_snapshot","run_id":"run_test","seq":9,"status":"background","conversation_id":"conv_test","user_message_id":"msg_user","assistant_message_id":"msg_assistant","content":"answer","thinking_content":"thought","tool_calls":[],"agents":[{"id":"agent_1","display_name":"Kant","agent_path":"/tmp/example-session-a","status":"running","started_at":"2026-08-20T07:00:00Z","updated_at":"2026-08-20T07:00:01Z"}],"updated_at":"2026-08-20T07:00:01Z"}"#
        guard case .runSnapshot(let snapshot) = APIClient.parseSSEPayload(snapshotJSON),
              snapshot.runID == "run_test",
              snapshot.status == "background",
              snapshot.agents.first?.displayName == "Kant",
              snapshot.agents.first?.status == .running
        else {
            assertionFailure("run snapshot SSE contract changed")
            return
        }

        assert(!snapshot.agents.allSatisfy(\.status.isTerminal))
        assert(snapshot.assistantMessageID == "msg_assistant")
        assert(BackgroundAgentStatus.completed.isTerminal)
        assertMergeRules()
        assert(BackgroundWorkPresentation.isSubagentTool("spawn_agent"))
        assert(BackgroundWorkPresentation.isSubagentTool("spawnAgent"))
        assert(BackgroundWorkPresentation.isSubagentTool("sendInput"))
        assert(BackgroundWorkPresentation.isSubagentTool("resumeAgent"))
        assert(BackgroundWorkPresentation.isSubagentTool("wait"))
        assert(BackgroundWorkPresentation.isSubagentTool("closeAgent"))
        assert(!BackgroundWorkPresentation.isSubagentTool("web_search"))
    }

    private static func assertMergeRules() {
        let base = Date(timeIntervalSince1970: 1_760_000_000)
        let running = BackgroundWorkAgent(
            id: "agent_1",
            displayName: "Wegener",
            agentPath: nil,
            status: .running,
            startedAt: base,
            updatedAt: base,
            completedAt: nil
        )
        var done = running
        done.status = .completed
        done.updatedAt = base.addingTimeInterval(30)
        done.completedAt = base.addingTimeInterval(30)

        // 终态不被后到的非终态覆盖，历史重放也不行。
        var replay = running
        replay.updatedAt = base.addingTimeInterval(90)
        assert(resolveAgent(existing: done, incoming: replay).status == .completed)
        // 正常推进照旧生效。
        assert(resolveAgent(existing: running, incoming: done).status == .completed)
        // 落后于现存记录的更新直接忽略。
        var stale = running
        stale.displayName = "stale"
        stale.updatedAt = base.addingTimeInterval(-10)
        assert(resolveAgent(existing: running, incoming: stale).displayName == "Wegener")

        // 跨 run 同一只 agent 只剩一行，且留下的是终态那份。
        let oldRun = BackgroundWorkGroup(
            id: "run_old",
            conversationID: "conv_test",
            status: "completed",
            agents: [running],
            startedAt: base,
            updatedAt: base,
            completedAt: nil,
            lastSequence: 0
        )
        let newRun = BackgroundWorkGroup(
            id: "run_new",
            conversationID: "conv_test",
            status: "running",
            agents: [done],
            startedAt: base.addingTimeInterval(10),
            updatedAt: base.addingTimeInterval(30),
            completedAt: nil,
            lastSequence: 1
        )
        let merged = mergedForDisplay([oldRun, newRun])
        assert(merged.flatMap(\.agents).count == 1)
        assert(merged.flatMap(\.agents).first?.status == .completed)

        // 快照缺席的 agent 不会被删掉。
        let keptOnSparseSnapshot = mergeAgents(existing: [done], incoming: [])
        assert(keptOnSparseSnapshot.count == 1)
    }
    #endif
}
