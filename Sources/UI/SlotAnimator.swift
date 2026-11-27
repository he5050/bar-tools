import AppKit
import QuartzCore

/// 自绘格子的统一动画器：按条目 id 维护位置、透明度、缩放，以及 hover / 按压这类
/// 单值过渡，全部由同一个定时器推进，host 视图每帧重绘。
///
/// - `move`：已有条目让位滑动（easeOut，永不过冲）；跨区搬移时带一条抛物线（`arc`）
/// - `enter`：新出现条目在终点位缩放淡入（spring）
/// - `leave`：消失条目保留旧位淡出缩小，任何情况下都会播放一次
///
/// 开启「减弱动态效果」时所有几何动画降为瞬时，只保留淡入淡出。
final class SlotAnimator: NSObject {
    enum Mode { case move, enter, leave }

    struct State {
        var from: NSRect
        var to: NSRect
        /// 抛物线控制点的纵向偏移：负值向上拱，正值向下鼓（flipped 坐标系）
        var arc: CGFloat
        var start: CFTimeInterval
        var duration: TimeInterval
        var mode: Mode
        var alphaFrom: CGFloat
        var alphaTo: CGFloat
        var scaleFrom: CGFloat
        var scaleTo: CGFloat
    }

    /// 单值补间（hover 强度 / 按压缩放），与几何状态共用时钟
    private struct Tween {
        var from: CGFloat
        var to: CGFloat
        var start: CFTimeInterval
        var duration: TimeInterval
        /// true 用回弹曲线（松手回位），false 用 easeOut（按下、hover）
        var overshoot: Bool

        var progress: CGFloat {
            guard duration > 0 else { return 1 }
            return min(max(CGFloat((CACurrentMediaTime() - start) / duration), 0), 1)
        }

        var finished: Bool { duration <= 0 || CACurrentMediaTime() - start >= duration }

        var value: CGFloat {
            let e = overshoot ? Motion.spring(progress) : Motion.easeOut(progress)
            return from + (to - from) * e
        }
    }

    private var states: [String: State] = [:]
    /// 每个条目的落位，供「动画状态已结束但条目被移除」时补退场
    private var lastRects: [String: NSRect] = [:]
    /// 上一轮出现过的条目 id：与动画状态分开记录，避免旧条目被误判成新条目重复淡入
    private var previousIDs: Set<String> = []
    private var hover: [String: Tween] = [:]
    private var press: (id: String, tween: Tween)?
    private var timer: Timer?
    weak var host: NSView?

    // MARK: - 布局对齐

    /// `targets` 是当前应显示格子的目标 rect；`arcs` 是需要抛物线飞行的条目（跨区搬移）。
    func sync(targets: [String: NSRect], arcs: [String: CGFloat] = [:], interactive: Bool = false) {
        let now = CACurrentMediaTime()
        let reduce = Motion.reduceMotion
        var next: [String: State] = [:]
        let targetIDs = Set(targets.keys)

        for (id, to) in targets {
            let arc = reduce ? 0 : (arcs[id] ?? 0)
            if let prev = states[id], prev.mode != .leave {
                // 沿用当前渲染位做起点，避免动画跳变
                let current = rect(for: id) ?? prev.to
                let duration: TimeInterval
                if reduce {
                    duration = 0
                } else if interactive {
                    duration = Motion.fast
                } else if arc != 0 {
                    duration = Motion.spring
                } else {
                    duration = Motion.standard
                }
                next[id] = State(from: current, to: to, arc: arc, start: now, duration: duration,
                                 mode: .move,
                                 alphaFrom: 1, alphaTo: 1, scaleFrom: 1, scaleTo: 1)
            } else if previousIDs.contains(id) {
                // 上一轮见过、动画已结束：直接落位，不重新淡入
                next[id] = State(from: to, to: to, arc: 0, start: now, duration: 0, mode: .move,
                                 alphaFrom: 1, alphaTo: 1, scaleFrom: 1, scaleTo: 1)
            } else {
                next[id] = State(from: to, to: to, arc: 0, start: now,
                                 duration: reduce ? 0 : Motion.spring, mode: .enter,
                                 alphaFrom: reduce ? 1 : 0, alphaTo: 1,
                                 scaleFrom: reduce ? 1 : Motion.enterScale, scaleTo: 1)
            }
        }

        // 本轮消失的条目：即使动画状态已清理过，也用上一轮落位补一次淡出，不再硬消失
        for id in previousIDs where targets[id] == nil {
            let current = rect(for: id) ?? states[id]?.to ?? lastRects[id]
            guard let current else { continue }
            next[id] = State(from: current, to: current.offsetBy(dx: 0, dy: -4), arc: 0, start: now,
                             duration: reduce ? 0 : Motion.fast, mode: .leave,
                             alphaFrom: alpha(for: id), alphaTo: 0,
                             scaleFrom: scale(for: id), scaleTo: 0.92)
        }

        states = next
        previousIDs = targetIDs

        var rects: [String: NSRect] = [:]
        for (id, state) in next { rects[id] = state.to }
        lastRects = rects

        advanceTimer()
    }

    // MARK: - 求值

    private func progress(_ s: State) -> CGFloat {
        guard s.duration > 0 else { return 1 }
        return min(max(CGFloat((CACurrentMediaTime() - s.start) / s.duration), 0), 1)
    }

    func rect(for id: String) -> NSRect? {
        guard let s = states[id] else { return nil }
        let p = progress(s)
        // 让位只走 easeOut、不过冲：过冲只属于被放下的那一个物体（入场弹簧）
        let e: CGFloat = s.mode == .move ? Motion.easeOut(p) : Motion.spring(p)
        let w = s.from.width + (s.to.width - s.from.width) * e
        let h = s.from.height + (s.to.height - s.from.height) * e

        guard s.arc != 0 else {
            return NSRect(x: s.from.minX + (s.to.minX - s.from.minX) * e,
                          y: s.from.minY + (s.to.minY - s.from.minY) * e,
                          width: w, height: h)
        }
        // 二次贝塞尔：控制点在中点沿位移方向外推，形成抛物线
        let c0 = NSPoint(x: s.from.midX, y: s.from.midY)
        let c2 = NSPoint(x: s.to.midX, y: s.to.midY)
        let c1 = NSPoint(x: (c0.x + c2.x) / 2, y: (c0.y + c2.y) / 2 + s.arc)
        let u = 1 - e
        let x = u * u * c0.x + 2 * u * e * c1.x + e * e * c2.x
        let y = u * u * c0.y + 2 * u * e * c1.y + e * e * c2.y
        return NSRect(x: x - w / 2, y: y - h / 2, width: w, height: h)
    }

    func alpha(for id: String) -> CGFloat {
        guard let s = states[id] else { return 1 }
        return s.alphaFrom + (s.alphaTo - s.alphaFrom) * Motion.easeOut(progress(s))
    }

    func scale(for id: String) -> CGFloat {
        guard let s = states[id] else { return 1 }
        return s.scaleFrom + (s.scaleTo - s.scaleFrom) * Motion.spring(progress(s))
    }

    /// 该条目是否正处于退场动画
    func isLeaving(_ id: String) -> Bool { states[id]?.mode == .leave }

    /// 退场条目：宿主在主体列表之外补画淡出快照
    func leaving() -> [(id: String, rect: NSRect, alpha: CGFloat, scale: CGFloat)] {
        states.compactMap { id, s in
            guard s.mode == .leave else { return nil }
            return (id, rect(for: id) ?? s.to, alpha(for: id), scale(for: id))
        }
    }

    // MARK: - hover / 按压

    func setHover(_ id: String?, on: Bool) {
        guard let id else { return }
        let from = hoverAlpha(for: id)
        guard from != (on ? 1 : 0) else { return }
        hover[id] = Tween(from: from, to: on ? 1 : 0, start: CACurrentMediaTime(),
                          duration: Motion.reduceMotion ? 0 : Motion.hover, overshoot: false)
        advanceTimer()
    }

    func hoverAlpha(for id: String) -> CGFloat {
        hover[id]?.value ?? 0
    }

    func setPress(_ id: String, down: Bool) {
        let from = pressScale(for: id)
        press = (id, Tween(from: from,
                           to: down ? Motion.pressScale : 1,
                           start: CACurrentMediaTime(),
                           duration: Motion.reduceMotion ? 0 : (down ? Motion.press : Motion.standard),
                           overshoot: !down))
        advanceTimer()
    }

    func pressScale(for id: String) -> CGFloat {
        guard let p = press, p.id == id else { return 1 }
        return p.tween.value
    }

    // MARK: - 时钟

    private func pruneFinished() {
        states = states.filter { progress($0.value) < 1 }
        // 淡出到 0 的 hover 不再保留；停在 1 的留着表示「仍悬停」
        for (id, tween) in hover where tween.finished && tween.to == 0 {
            hover.removeValue(forKey: id)
        }
        if let p = press, p.tween.finished {
            press = (p.id, Tween(from: p.tween.to, to: p.tween.to,
                                 start: CACurrentMediaTime(), duration: 0, overshoot: false))
        }
    }

    private var hasActiveTween: Bool {
        if hover.values.contains(where: { !$0.finished }) { return true }
        if let p = press, !p.tween.finished { return true }
        return false
    }

    private func advanceTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.host?.needsDisplay = true
            self.pruneFinished()
            if self.states.isEmpty && !self.hasActiveTween { self.stopTimer() }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    /// 强制对齐到终值（布局突变 / 拖动中不希望动画时调用）
    func snapToEnd() {
        for (id, var s) in states {
            s.from = s.to
            s.alphaFrom = s.alphaTo
            s.scaleFrom = s.scaleTo
            states[id] = s
        }
        hover.removeAll()
        press = nil
        stopTimer()
        host?.needsDisplay = true
    }

    deinit { stopTimer() }
}
