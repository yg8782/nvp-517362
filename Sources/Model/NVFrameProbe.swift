import Foundation
import UIKit
import QuartzCore

/// 帧级卡顿探针（4.484）。
///
/// 为什么要有这一层：前面几轮量的一直是「主线程被按住多久」（`NVStallWatcher`，
/// 判据 300ms 起）。那个数只能抓到「冻住」，抓不到用户嘴里的「卡」——
/// 用户说的是：划一下、顿一下、再划一下，一屏要顿七八次。
/// 这种感觉在报告里根本不出现：每次只按住 40~90ms，一条卡顿都记不上，
/// 于是报告一路「通过」，人拿在手上还是顿。
///
/// 这里量的是**相邻两帧的间隔**：60Hz 下正常 16.7ms，掉一帧 33ms，
/// 一顿 3 帧以上就 ≥50ms。统计三档：
///   · `hitch50`：>50ms（用户能看见的顿一下）
///   · `hitch100`：>100ms（明显卡一下）
///   · `hitch250`：>250ms（像点不动）
///
/// 只在一个 CASE 上做：每次 tick 只算一个减法 + 两个整数比较，
/// 不建对象、不分配内存，探针本身不能成为卡顿源。
/// 2 秒以上的间隔（切后台 / 锁屏 / 系统挂起 runloop）不算卡顿，单列一档，
/// 免得又把「离开前台」记成「界面冻了 30 秒」。
final class NVFrameProbe: NSObject {
    static let shared = NVFrameProbe()

    struct Stat {
        var frames = 0
        var hitch50 = 0
        var hitch100 = 0
        var hitch250 = 0
        /// 最长一帧（毫秒）
        var worst = 0.0
        /// 最长那一帧发生的那一刻（相对自检开始，秒）
        var worstAt = 0.0
    }

    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var beganAt: CFTimeInterval = 0
    /// 当前正在量哪个区：tick 里直接落进这一格，省掉一次字典查找
    private(set) var zone = ""
    private var stats: [String: Stat] = [:]
    /// 不在前台的那几段（切后台 / 锁屏）——单独统计，不算卡顿
    private(set) var awayCount = 0
    private(set) var awaySeconds = 0.0
    /// 最近几条「顿在哪」：报告里带区名 + 毫秒，光看总数不知道是哪一下
    private(set) var recent: [(zone: String, ms: Double)] = []
    private(set) var running = false

    // CADisplayLink 的 target/selector 走 ObjC 那一套，类必须是 NSObject 子类
    private override init() { super.init() }

    func start() {
        guard !running else { return }
        running = true
        last = 0
        beganAt = CACurrentMediaTime()
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        // .common：滚动的时候 runloop 处在 tracking 模式，默认模式收不到回调 ——
        // 而「滚动中卡不卡」正是这一层要量的东西，绝不能漏。
        l.add(to: .main, forMode: .common)
        link = l
    }

    func stop() {
        running = false
        link?.invalidate()
        link = nil
        last = 0
    }

    /// 换区：把当前这一格收尾，从这一刻开始记到新区名下。
    func beginZone(_ name: String) {
        zone = name
    }

    func endZone() {
        zone = ""
    }

    func reset() {
        stats.removeAll(keepingCapacity: true)
        recent.removeAll(keepingCapacity: true)
        awayCount = 0
        awaySeconds = 0
        last = 0
    }

    func stat(_ zone: String) -> Stat? { stats[zone] }

    var zoneStats: [String: Stat] { stats }

    /// 全场汇总（报告顶部 / 诊断里那一行）
    func summary(zone: String? = nil) -> Stat {
        guard let z = zone else {
            var all = Stat()
            for s in stats.values {
                all.frames += s.frames
                all.hitch50 += s.hitch50
                all.hitch100 += s.hitch100
                all.hitch250 += s.hitch250
                if s.worst > all.worst { all.worst = s.worst; all.worstAt = s.worstAt }
            }
            return all
        }
        return stats[z] ?? Stat()
    }

    /// 一句话版本（诊断 / 报告里直接用）
    func line(zone z: String? = nil) -> String {
        let s = summary(zone: z)
        guard s.frames > 0 else { return "帧统计：这次没采到（探针没起来）" }
        // 60Hz 下「超 50ms 的帧占比」才是手感：一屏 3 秒 180 帧，超过 6 帧就明显顿。
        let rate = Double(s.hitch50) / Double(max(1, s.frames)) * 100
        return String(format: "帧 %d · 顿>50ms %d（%.1f%%）· >100ms %d · >250ms %d · 最长 %.0fms%s",
                      s.frames, s.hitch50, rate, s.hitch100, s.hitch250, s.worst,
                      s.worstAt > 0 ? String(format: "（%.1fs 处）", s.worstAt) : "")
    }

    func dict(zone z: String? = nil) -> [String: Any] {
        let s = summary(zone: z)
        return ["frames": s.frames,
                "hitch50": s.hitch50,
                "hitch100": s.hitch100,
                "hitch250": s.hitch250,
                "worstMS": Int(s.worst.rounded()),
                "worstAt": (s.worstAt * 10).rounded() / 10,
                "awayCount": awayCount,
                "awaySeconds": Int(awaySeconds.rounded())]
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = l.timestamp
        defer { last = now }
        guard last > 0 else { return }
        let ms = (now - last) * 1000

        // runloop 被挂起（切后台 / 锁屏 / 系统抢占）那一段不是界面卡顿 ——
        // 12-18 那份报告里那两条「30 秒卡顿」就是这么来的，别再重复一次。
        if ms > 2000 {
            awayCount += 1
            awaySeconds += ms / 1000
            return
        }

        var s = stats[zone] ?? Stat()
        s.frames += 1
        if ms > 50 {
            s.hitch50 += 1
            if recent.count >= 12 { recent.removeFirst() }
            recent.append((zone.isEmpty ? "（无区名）" : zone, ms))
        }
        if ms > 100 { s.hitch100 += 1 }
        if ms > 250 { s.hitch250 += 1 }
        if ms > s.worst {
            s.worst = ms
            s.worstAt = now - beganAt
        }
        stats[zone] = s
    }
}
