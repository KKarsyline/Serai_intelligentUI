// StreamKeepAlive.swift — iOS 26 BGContinuedProcessingTask（v2）：
// 发送那一刻提交保险任务，切后台时 SSE 流继续活着。提交失败/被系统掐 → 回落现状，一期方案A兜底。
// v2 要点（对抗审裁决后重写）：
// - 通配注册被系统明确禁止（DTS 799126）：每条流全新具体 ID，register 紧跟 submit 成对调用
// - 提交时机 = 切后台那一刻（willResignActive）；回前台立即销账（didBecomeActive）。
//   [user name]拍板（8/12）：人在 app 里绝不允许弹系统横幅，显示只在她不在的时候站岗。
//   代价是提交时机回到未经社区实测的窗口（对抗审 blocker3），失败即回落一期，真机日志验证。
// - 进度单调 +1 + 动态扩容，满足系统约 20-30 秒的 cadence（805554）
// - 完成/过期全部收敛到 MainActor，单一 completeNow 出口，杜绝双 setTaskCompleted
// - 流收尾后延迟 8 秒销账，给 done 之后的补拉/对账留网络窗口；宽限期内来新流则沿用任务
// macOS 编译为空。

#if os(iOS)
import UIKit
import BackgroundTasks

@available(iOS 26.0, *)
@MainActor
final class StreamKeepAlive {
    // 三个钩子是 nonisolated 的（APIClient 在自己的 Task 里同步调），取 shared 这一步
    // 也得能从任意线程走。类被 @MainActor 标了就隐式 Sendable，init 只挂通知观察者、
    // 不碰隔离状态，惰性初始化本身由 swift_once 保证。
    nonisolated static let shared = StreamKeepAlive()

    // Info.plist 里声明的是 org.example.miaochatios.stream.*，注册/提交用具体后缀
    private static let idPrefix = "org.example.miaochatios.stream."

    private var activeStreams = 0
    private var task: BGContinuedProcessingTask?
    private var pendingRequestID: String?
    private var cancelledIDs = Set<String>()   // finish 撤销输给系统投递时，adopt 里当场收掉
    private var taskCompleted = false
    private var sawFailure = false
    private var lastTick = Date.distantPast
    private var backstop: Timer?               // 慢工具静默期兜底打点
    private var graceTimer: Timer?             // 收尾宽限

    nonisolated private init() {
        // 只在这两个时刻动作：她离开时上岗，她回来时消失。人在 app 里绝不露脸。
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in StreamKeepAlive.shared.appWillResignActive() }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in StreamKeepAlive.shared.appDidBecomeActive() }
        }
    }

    // === APIClient 的三个钩子，任意线程可调，内部跳 MainActor ===

    nonisolated func streamDidStart() {
        Task { @MainActor in self.begin() }
    }

    nonisolated func streamDidReceiveEvent() {
        Task { @MainActor in self.eventTick() }
    }

    nonisolated func streamDidEnd(success: Bool) {
        Task { @MainActor in self.end(success: success) }
    }

    // === 生命周期 ===

    private func begin() {
        activeStreams += 1
        if graceTimer != nil {
            // 宽限期内来了新流：沿用现有任务，别销账
            graceTimer?.invalidate()
            graceTimer = nil
            // 立刻补一点：宽限那 8 秒不打点，新 backstop 又要再等 10 秒才第一次触发，
            // 最坏能凑出 18 秒静默，叠上前一轮末尾的间隔就贴着系统 20-30 秒的停滞判定擦线。
            tick()
            startBackstop()
            return
        }
        // 不在这里提交：提交时机在 appWillResignActive——她在 app 里的时候，
        // 系统那张卡片没有任何理由出生。
    }

    // === 她离开 / 她回来 ===

    private func appWillResignActive() {
        guard activeStreams > 0, task == nil, pendingRequestID == nil else { return }
        submitFreshTask()
    }

    private func appDidBecomeActive() {
        // 人回来了：前台的连接不会被挂起，任务的使命当场结束，卡片立刻消失。
        // 她再切出去时 willResignActive 会重新开一个全新任务。
        if let id = pendingRequestID {
            cancelledIDs.insert(id)
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
            pendingRequestID = nil
        }
        if task != nil {
            completeNow(success: true)
        }
    }

    private func submitFreshTask() {
        let id = Self.idPrefix + UUID().uuidString
        // 每次全新 ID：先注册（handler 无法注销，闭包按条泄漏，字节级、可接受），紧跟提交
        let ok = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: id, using: .main) { [weak self] bgTask in
            guard let cp = bgTask as? BGContinuedProcessingTask else {
                bgTask.setTaskCompleted(success: false)
                return
            }
            MainActor.assumeIsolated { self?.adopt(cp, id: id) }
        }
        guard ok else {
            print("[StreamKeepAlive] register failed \(id)")
            return
        }
        // 标题按[user name]拍板（8/12）：就要「[AI name] 正在回复」；副标题那行废话保持删除
        let request = BGContinuedProcessingTaskRequest(
            identifier: id,
            title: "[AI name] 正在回复",
            subtitle: "")
        request.strategy = .fail   // 系统忙就算了，回落现状，不排队
        do {
            try BGTaskScheduler.shared.submit(request)
            pendingRequestID = id
            print("[StreamKeepAlive] submitted \(id)")
        } catch {
            print("[StreamKeepAlive] submit failed: \(error)")
        }
    }

    private func adopt(_ cp: BGContinuedProcessingTask, id: String) {
        if cancelledIDs.remove(id) != nil {
            // 撤销没赶上系统投递：任务已启动，当场按成功收掉
            cp.setTaskCompleted(success: true)
            return
        }
        taskCompleted = false
        cp.expirationHandler = { [weak self] in
            // 收敛回 MainActor 走唯一出口，杜绝和 finish 双完成
            Task { @MainActor in self?.completeNow(success: false, expired: true) }
        }
        cp.progress.totalUnitCount = 300
        cp.progress.completedUnitCount = 0
        task = cp
        pendingRequestID = nil
        if activeStreams == 0 {
            scheduleGraceCompletion(success: !sawFailure)
        } else {
            startBackstop()
        }
    }

    private func end(success: Bool) {
        activeStreams = max(0, activeStreams - 1)
        if !success { sawFailure = true }
        guard activeStreams == 0 else { return }
        let finalSuccess = !sawFailure
        sawFailure = false
        if task != nil {
            // 收尾别抢跑：done 之后前端还有补拉/对账要走网络（BGTask 一完成系统立刻挂起 app）
            scheduleGraceCompletion(success: finalSuccess)
        } else if let id = pendingRequestID {
            cancelledIDs.insert(id)
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
            pendingRequestID = nil
        }
    }

    private func scheduleGraceCompletion(success: Bool) {
        stopBackstop()
        graceTimer?.invalidate()
        // 8 秒 < 系统约 20-30 秒的停滞判定窗口，宽限期内不打点也安全
        graceTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.completeNow(success: success) }
        }
    }

    private func completeNow(success: Bool, expired: Bool = false) {
        stopBackstop()
        graceTimer?.invalidate()
        graceTimer = nil
        guard let t = task, !taskCompleted else {
            task = nil
            return
        }
        taskCompleted = true
        if success {
            t.progress.completedUnitCount = t.progress.totalUnitCount
        }
        t.setTaskCompleted(success: success)
        print("[StreamKeepAlive] completed success=\(success) expired=\(expired)")
        task = nil
    }

    // === 进度：单调 +1，永远有余量 ===

    private func eventTick() {
        guard task != nil, Date().timeIntervalSince(lastTick) > 1 else { return }
        lastTick = Date()
        tick()
    }

    private func tick() {
        // 系统按「completedUnitCount 有没有实际前进」判停滞，写同值等于没报
        guard let task, !taskCompleted else { return }
        let p = task.progress
        p.completedUnitCount += 1
        if p.totalUnitCount - p.completedUnitCount < 20 {
            p.totalUnitCount *= 2
        }
    }

    private func startBackstop() {
        stopBackstop()
        backstop = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func stopBackstop() {
        backstop?.invalidate()
        backstop = nil
    }
}
#endif
