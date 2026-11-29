import Foundation

/// 自检黑匣子。
///
/// 为什么要有它：自检本身跑在 App 主线程上，只要中途有一处把主线程占住（并片墙、
/// 预热、建卡片），后面「跑完再写报告」这一步就永远轮不到，云端只能看到
/// 「应用没起来 / 没跑自检」——连卡在哪一步都不知道。2026-11-26 连挂两轮就是这么来的。
///
/// 这里单独起一条后台定时器，**不碰主线程、不碰任何 UI 状态**，每 5 秒把
/// 「当前阶段 + 心跳数 + 留痕最后几行」写进 Documents/nv-selfcheck-progress.json。
/// 主线程真被卡死时，这份文件就是唯一能拿到的现场。
final class NVSelfCheckProbe {

    static let shared = NVSelfCheckProbe()

    private let lock = NSLock()
    private var phase = "未开始"
    private var items = 0
    private var started = Date()
    private var beat = 0
    private var active = false
    /// 已经进入「开量」阶段（准备阶段不算，见 isMeasuring）
    private var measuring = false
    private var timer: DispatchSourceTimer?

    private init() {}

    // MARK: - 对外

    func start() {
        lock.lock()
        phase = "准备"
        items = 0
        started = Date()
        beat = 0
        active = true
        measuring = false
        lock.unlock()
        NVTrace.note("selfcheck-probe start")
        NSLog("NVPROBE start")

        let q = DispatchQueue(label: "nv.selfcheck.probe", qos: .utility)
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 2, repeating: 5)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        lock.lock()
        timer?.cancel()
        timer = t
        lock.unlock()
        write()
    }

    func setPhase(_ p: String) {
        let text: String
        lock.lock()
        phase = p
        let secs = Date().timeIntervalSince(started)
        text = "selfcheck-phase \(p) @\(Int(secs))s"
        lock.unlock()
        NVTrace.note(text)
        NSLog("NVPROBE phase %@", p)
        write()
    }

    func setItems(_ n: Int) {
        lock.lock()
        items = n
        lock.unlock()
    }

    func stop() {
        lock.lock()
        active = false
        measuring = false
        timer?.cancel()
        timer = nil
        lock.unlock()
    }

    /// 自检正在跑。
    ///
    /// 4.372/422：给「厂牌预热」那一段让路用。预热是 .background，自检量的是主线程
    /// 切区耗时 —— 后台那条再怎么低优先级也在抢同一个双核。自检期间它原地等着，
    /// 量出来的数字才是界面的真实耗时，不是「跟预热抢 CPU 抢输了」。
    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return active
    }

    /// 自检**已经开始量**了（准备阶段不算）。
    ///
    /// 4.374/424：让路条件从「自检在跑」收窄成「自检在量」。
    /// 原来一启动就让路，而自检自己又要先等预热跑完 —— 互等，最后量到的是冷缓存，
    /// 423 里 Jasna 2589ms、欧美TVB 去重·解析 736ms 都是这么来的。
    var isMeasuring: Bool {
        lock.lock(); defer { lock.unlock() }
        return measuring
    }

    func setMeasuring(_ v: Bool) {
        lock.lock()
        measuring = v
        lock.unlock()
    }

    // MARK: - 落盘

    private func tick() {
        lock.lock()
        beat += 1
        lock.unlock()
        write()
    }

    static var progressFile: URL? {
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        else { return nil }
        return dir.appendingPathComponent("nv-selfcheck-progress.json")
    }

    private func write() {
        lock.lock()
        let now = Date()
        let info: [String: Any] = [
            "probe": true,
            "phase": phase,
            "active": active,
            "seconds": Int(now.timeIntervalSince(started)),
            "beat": beat,
            "items": items,
            "updatedAt": ISO8601DateFormatter().string(from: now),
            "trace": NVSelfCheckProbe.traceTail()
        ]
        lock.unlock()

        guard let url = Self.progressFile else {
            NSLog("NVPROBE no Documents dir")
            return
        }
        guard let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted]) else {
            NSLog("NVPROBE encode failed")
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            NSLog("NVPROBE wrote %@ beat %d phase %@", url.path, beat, phase)
        } catch {
            NSLog("NVPROBE write failed %@", String(describing: error))
        }
    }

    /// 留痕最后几行：主线程被卡住时，这几行就是「卡在哪一步」的直接证据。
    /// 只读文件，不调任何主线程代码。
    static func traceTail(limit: Int = 14) -> [String] {
        guard let url = NVTrace.fileURL,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").suffix(limit).map(String.init)
    }
}
