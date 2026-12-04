/*
 Adapted from weir-lite.js: https://github.com/VII-Cae/weir-smoothstreaming

 MIT License

 Copyright (c) 2026 weir contributors

 Permission is hereby granted, free of charge, to any person obtaining a copy
 of this software and associated documentation files (the "Software"), to deal
 in the Software without restriction, including without limitation the rights
 to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 copies of the Software, and to permit persons to whom the Software is
 furnished to do so, subject to the following conditions:

 The above copyright notice and this permission notice shall be included in all
 copies or substantial portions of the Software.

 THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 SOFTWARE.
 */

import Foundation

struct AssistantTextPacingConfiguration: Equatable, Sendable {
    // Weir's rate is backlog / catch-up window, clamped. Serai IntelligentUI commits complete
    // Markdown prefixes, so the driver stays near the old 34 ms coalescer's cap.
    let catchUpSeconds: Double
    let finishSeconds: Double
    let minimumCharactersPerSecond: Double
    let maximumCharactersPerSecond: Double
    let longGapSeconds: Double
    let commitInterval: Duration
    let emergencyBacklogCharacters: Int

    static let seraiDefault = AssistantTextPacingConfiguration(
        catchUpSeconds: 0.22,
        finishSeconds: 0.09,
        minimumCharactersPerSecond: 10,
        maximumCharactersPerSecond: 1_000,
        longGapSeconds: 0.35,
        commitInterval: .milliseconds(33),
        emergencyBacklogCharacters: 1_200
    )
}

struct AssistantTextPacingCore {
    enum Phase: Equatable {
        case accepting
        case finishing
        case settled
        case cancelled
    }

    private(set) var phase: Phase = .accepting
    private(set) var pendingCharacterCount = 0
    private(set) var presentationActive = true

    private let configuration: AssistantTextPacingConfiguration
    private var pendingText = ""
    private var credit = 0.0
    private var finishSecondsRemaining: Double?
    private var firstFramePending = false

    init(configuration: AssistantTextPacingConfiguration = .seraiDefault) {
        self.configuration = configuration
    }

    var needsTicks: Bool {
        presentationActive
            && pendingCharacterCount > 0
            && (phase == .accepting || phase == .finishing)
    }

    var isTerminal: Bool {
        phase == .settled || phase == .cancelled
    }

    @discardableResult
    mutating func push(_ text: String) -> Bool {
        guard phase == .accepting, !text.isEmpty else { return false }
        let wasEmpty = pendingText.isEmpty
        pendingText.append(text)
        // Appending a combining scalar can merge with the previous Character,
        // so addition is not always a correct Character count update.
        pendingCharacterCount = pendingText.count
        if wasEmpty {
            credit = 0
            firstFramePending = true
        }
        return true
    }

    mutating func beginFinishing() {
        guard phase == .accepting else { return }
        phase = .finishing
        finishSecondsRemaining = configuration.finishSeconds
        if pendingCharacterCount == 0 {
            settle()
        }
    }

    // Mirrors Weir's frame: elapsed wall time earns sub-Character credit, and a
    // long frame lands the queue instead of replaying stale animation. Serai IntelligentUI's
    // finish path uses a real deadline so history replacement has a bounded tail.
    mutating func frame(elapsedSeconds rawElapsedSeconds: Double) -> String? {
        guard needsTicks else { return nil }
        let elapsedSeconds = max(0, rawElapsedSeconds)
        if elapsedSeconds > configuration.longGapSeconds
            || pendingCharacterCount >= configuration.emergencyBacklogCharacters {
            return catchUp()
        }

        let emitCount: Int
        if phase == .finishing {
            let remaining = max(finishSecondsRemaining ?? configuration.finishSeconds, elapsedSeconds)
            let fraction = min(1, elapsedSeconds / remaining)
            emitCount = min(
                pendingCharacterCount,
                max(1, Int(ceil(Double(pendingCharacterCount) * fraction)))
            )
            finishSecondsRemaining = max(0, remaining - elapsedSeconds)
        } else {
            let rate = clamp(
                Double(pendingCharacterCount) / configuration.catchUpSeconds,
                configuration.minimumCharactersPerSecond,
                configuration.maximumCharactersPerSecond
            )
            credit += rate * elapsedSeconds
            let earnedFromCredit = Int(floor(credit))
            var earned = earnedFromCredit
            if firstFramePending {
                // Preserve the old coalescer's first-text responsiveness while
                // subsequent frames follow Weir's backlog-derived rate.
                earned = max(earned, 1)
                firstFramePending = false
            }
            emitCount = min(earned, pendingCharacterCount)
            // A synthetic first-frame Character improves time-to-first-text; it
            // must not create negative credit and make the next Character late.
            credit -= Double(min(earnedFromCredit, emitCount))
        }

        guard emitCount > 0 else { return nil }
        return emitPrefix(characterCount: emitCount)
    }

    // Weir's _catchUp(): land what has arrived while keeping the stream open.
    mutating func catchUp() -> String? {
        guard phase != .cancelled, phase != .settled else { return nil }
        credit = 0
        firstFramePending = false
        guard pendingCharacterCount > 0 else {
            settleIfFinished()
            return nil
        }
        return emitPrefix(characterCount: pendingCharacterCount)
    }

    mutating func setPresentationActive(_ active: Bool) -> String? {
        presentationActive = active
        return active ? nil : catchUp()
    }

    mutating func resetAfterAuthoritativeSnapshot() {
        guard phase == .accepting else { return }
        pendingText.removeAll(keepingCapacity: true)
        pendingCharacterCount = 0
        credit = 0
        firstFramePending = false
    }

    mutating func cancel(dropPending: Bool) -> String? {
        guard !isTerminal else { return nil }
        let output = dropPending ? nil : catchUp()
        if dropPending {
            pendingText.removeAll(keepingCapacity: false)
            pendingCharacterCount = 0
        }
        credit = 0
        firstFramePending = false
        finishSecondsRemaining = nil
        phase = .cancelled
        return output
    }

    private mutating func emitPrefix(characterCount: Int) -> String {
        let end = pendingText.index(
            pendingText.startIndex,
            offsetBy: characterCount,
            limitedBy: pendingText.endIndex
        ) ?? pendingText.endIndex
        let output = String(pendingText[..<end])
        pendingText.removeSubrange(..<end)
        // Derive this after mutation: a trailing grapheme can have changed shape
        // when the incoming stream appended combining scalars or ZWJ components.
        pendingCharacterCount = pendingText.count
        if pendingCharacterCount == 0 {
            credit = 0
            firstFramePending = false
            settleIfFinished()
        }
        return output
    }

    private mutating func settleIfFinished() {
        if phase == .finishing, pendingCharacterCount == 0 {
            settle()
        }
    }

    private mutating func settle() {
        phase = .settled
        finishSecondsRemaining = nil
        credit = 0
        firstFramePending = false
    }

    private func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(max(value, lower), upper)
    }
}

@MainActor
final class AssistantTextPacer {
    enum CancelPolicy: Sendable {
        case commitPending
        case discardPending
    }

    private let configuration: AssistantTextPacingConfiguration
    private let commitHandler: (String) -> Void
    private var core: AssistantTextPacingCore
    private var driverTask: Task<Void, Never>?
    private var lastTick: ContinuousClock.Instant?
    private var finishWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        configuration: AssistantTextPacingConfiguration = .seraiDefault,
        commitHandler: @escaping (String) -> Void
    ) {
        self.configuration = configuration
        self.commitHandler = commitHandler
        core = AssistantTextPacingCore(configuration: configuration)
    }

    func push(_ text: String) {
        guard core.push(text) else { return }
        if core.presentationActive {
            kick()
        } else {
            commit(core.catchUp())
        }
    }

    // Semantic boundary: land the current answer tail, then keep accepting the
    // next answer segment. This is Weir's _catchUp(), exposed for Serai IntelligentUI's tools.
    func flushVisible() {
        commit(core.catchUp())
        stopDriverIfIdle()
        resumeFinishWaitersIfNeeded()
    }

    func catchUp() {
        flushVisible()
    }

    func finish() async {
        if core.isTerminal { return }
        core.beginFinishing()
        if !core.presentationActive {
            commit(core.catchUp())
        }
        resumeFinishWaitersIfNeeded()
        if core.isTerminal { return }
        kick()

        await withCheckedContinuation { continuation in
            finishWaiters.append(continuation)
        }
    }

    func resetAfterAuthoritativeSnapshot() {
        core.resetAfterAuthoritativeSnapshot()
        stopDriverIfIdle()
    }

    func cancel(_ policy: CancelPolicy) {
        let output = core.cancel(dropPending: policy == .discardPending)
        commit(output)
        driverTask?.cancel()
        driverTask = nil
        lastTick = nil
        resumeFinishWaitersIfNeeded(force: true)
    }

    func setPresentationActive(_ active: Bool) {
        commit(core.setPresentationActive(active))
        if active {
            kick()
        } else {
            driverTask?.cancel()
            driverTask = nil
            lastTick = nil
            resumeFinishWaitersIfNeeded()
        }
    }

    private func kick() {
        guard driverTask == nil, core.needsTicks else { return }
        lastTick = .now
        let interval = configuration.commitInterval
        driverTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
                guard let self else { return }
                if !self.tick() { return }
            }
        }
    }

    @discardableResult
    private func tick() -> Bool {
        let now = ContinuousClock.now
        let elapsed = lastTick.map { durationSeconds($0.duration(to: now)) } ?? 0
        lastTick = now
        commit(core.frame(elapsedSeconds: elapsed))
        resumeFinishWaitersIfNeeded()
        if core.needsTicks {
            return true
        }
        driverTask = nil
        lastTick = nil
        return false
    }

    private func stopDriverIfIdle() {
        guard !core.needsTicks else { return }
        driverTask?.cancel()
        driverTask = nil
        lastTick = nil
    }

    private func commit(_ text: String?) {
        guard let text, !text.isEmpty else { return }
        commitHandler(text)
    }

    private func resumeFinishWaitersIfNeeded(force: Bool = false) {
        guard force || core.isTerminal else { return }
        let waiters = finishWaiters
        finishWaiters.removeAll(keepingCapacity: false)
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func durationSeconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000
    }
}

// MARK: - Thinking delta coalescing

// Pure ordered buffer for thinking text. Only consecutive chunks for the same
// (assistantID, nodeID) are merged, so arrival order across nodes is preserved
// and the concatenation per node is exactly the concatenation of its chunks.
struct ThinkingDeltaBuffer: Equatable {
    struct Entry: Equatable {
        let assistantID: UUID
        let nodeID: String
        var text: String
    }

    private(set) var entries: [Entry] = []

    var isEmpty: Bool { entries.isEmpty }

    mutating func append(assistantID: UUID, nodeID: String, chunk: String) {
        guard !chunk.isEmpty else { return }
        if let last = entries.indices.last,
           entries[last].assistantID == assistantID,
           entries[last].nodeID == nodeID {
            entries[last].text += chunk
        } else {
            entries.append(Entry(assistantID: assistantID, nodeID: nodeID, text: chunk))
        }
    }

    mutating func drain() -> [Entry] {
        let drained = entries
        entries.removeAll(keepingCapacity: true)
        return drained
    }

    mutating func removeAll() {
        entries.removeAll(keepingCapacity: true)
    }
}

// Throttles thinking text appends. The first push after idle is delivered
// immediately and opens a window; pushes inside the window are buffered and
// delivered together when the window closes (the window re-opens while text
// keeps arriving). flush() delivers synchronously and must be called before
// anything reads or finalizes thought text; discard() drops pending text.
@MainActor
final class ThinkingDeltaCoalescer {
    private let window: Duration
    private let handler: (UUID, String, String) -> Void
    private var buffer = ThinkingDeltaBuffer()
    private var timerTask: Task<Void, Never>?
    private var generation = 0
    private var presentationActive = true

    init(
        window: Duration = .milliseconds(80),
        handler: @escaping (UUID, String, String) -> Void
    ) {
        self.window = window
        self.handler = handler
    }

    var hasPending: Bool { !buffer.isEmpty }

    func push(assistantID: UUID, nodeID: String, chunk: String) {
        guard !chunk.isEmpty else { return }
        buffer.append(assistantID: assistantID, nodeID: nodeID, chunk: chunk)
        guard presentationActive else {
            flush()
            return
        }
        // A window is open exactly while timerTask is non-nil; the buffer is
        // empty whenever no window is open, so this delivers only `chunk`.
        if timerTask == nil {
            deliver()
            armWindow()
        }
    }

    func flush() {
        cancelTimer()
        deliver()
    }

    func discard() {
        cancelTimer()
        buffer.removeAll()
    }

    // Like AssistantTextPacer: while the scene is inactive text lands at once.
    func setPresentationActive(_ active: Bool) {
        presentationActive = active
        if !active { flush() }
    }

    private func armWindow() {
        generation &+= 1
        let ticket = generation
        let window = window
        timerTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: window) } catch { return }
            self?.windowElapsed(ticket)
        }
    }

    private func windowElapsed(_ ticket: Int) {
        guard ticket == generation else { return }
        timerTask = nil
        guard !buffer.isEmpty else { return }
        deliver()
        armWindow()
    }

    private func cancelTimer() {
        timerTask?.cancel()
        timerTask = nil
        generation &+= 1
    }

    private func deliver() {
        for entry in buffer.drain() {
            handler(entry.assistantID, entry.nodeID, entry.text)
        }
    }
}
