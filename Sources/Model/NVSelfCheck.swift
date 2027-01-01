import Foundation
import UIKit

/// 自检。
///
/// 这一层不是测「功能对不对」——那得真机上手。它测的是**能量化、能对比**的那几件事：
///
///   · 启动之后主线程有没有长时间卡住（超过 300ms 的都记一笔，带发生时间）
///   · 逐个切专区要多久、每个区到底有多少条
///   · 卡片到底能不能拿到封面地址（拿不到的占多少）
///   · 取图成功 / 失败各多少次、失败原因排前面的是哪几类
///   · 115 截帧队列排到哪儿了
///
/// 结果会写进 Documents/nv-selfcheck.json。
/// 云端那台 iPad 模拟器跑完会把这份文件取出来，所以「先在模拟器上跑一遍再发」这句话
/// 是有据可查的，不是嘴上说说。
@MainActor
final class NVSelfCheck: ObservableObject {

    static let shared = NVSelfCheck()

    @Published private(set) var running = false
    @Published private(set) var text = "还没跑过自检。"
    @Published private(set) var lastRun: Date?

    private var tourDone = false

    /// 压测会把厂牌缓存的「这次读 / 上次存」两句话改成「压测后已清空」，
    /// 报告就再也没法回答「这一版到底读没读到盘上那份」。压测之前先抄一份。
    /// 4.429：位图表那两句话也一起抄（压测收尾同样会把它改写成「压测后已清空」），
    /// 外加「这一轮建表途中存过几次」—— 那是「第一次开机为什么还要等」的唯一硬指标。
    private var diskNotesBeforeStress: (load: String, save: String,
                                       maskLoad: String, maskSave: String, maskSaves: Int)?
    /// 4.432：压测收尾会把位图表复位（`stress-*` 那批不该留在盘上），
    /// 汇总时再读 `maskStats` 就是 0 行 —— 报告于是判「位图表几乎空的」，
    /// 而压测前它明明已经 1432/1432 建全。抄一份压测前的，判定才有意义。
    private var maskBeforeStress: (rows: Int, nonZero: Int, finished: Bool, hasCatalog: Bool,
                                   complete: Bool, studiosSettled: Bool, studiosNote: String,
                                   studiosDone: Bool, studiosRunning: Bool, studiosCount: Int)?

    private init() {}

    private var stalls: [NVStallHit] { NVStallWatcher.shared.stalls }

    /// 真机带 `-nvSelfCheck` 才跑；模拟器里默认就跑（那条流水线本来就是用来验的）。
    static var autoOnLaunch: Bool {
        if ProcessInfo.processInfo.arguments.contains("-nvSelfCheck") { return true }
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    // MARK: - 主线程卡顿

    func startWatch() { NVStallWatcher.shared.start() }

    func stopWatch() {
        NVStallWatcher.shared.stop()
        // 量完了就放开后台预热（它只在「自检在量」的时候让路）
        NVSelfCheckProbe.shared.setMeasuring(false)
    }

    // MARK: - 跑一遍

    /// 依次切过每个专区，量「切过去要多久」，顺手统计每个区有多少条、多少张卡有封面地址。
    func runTour(store: AppStore, reason: String = "手动") async {
        // tourDone：启动那两处（App 层 / 主屏）都会调，跑完一次就不重复跑。
        guard !running, !tourDone else { return }
        NSLog("NVSELFCHECK runTour start (%@)", reason)
        running = true
        tourDone = false

        let began = Date()
        var prep: [(String, Int)] = []
        var zones: [[String: Any]] = []
        var lines: [String] = []
        var sampleLines: [String] = []
        /// 拿不到封面地址的前三条（带片名）：只报「9 张」没法查是哪九张
        var coverMissSamples: [String] = []
        /// 自造样本里拿不到封面的那几条（跟真缺口分开列）
        var coverMissSamplesSynthetic: [String] = []
        var geoLines: [String] = []
        var geoDict: [[String: Any]] = []
        var zoneTops: [(title: String, seg: String, ms: Double, total: Double)] = []
        var coverNilTotal = 0
        /// 上面那个数里有多少是自检自造的样本（没有官方封面，不算真缺口）
        var coverNilSynthetic = 0
        /// 开量时预热还没跑完 —— 这一轮的切区耗时含冷缓存，只能当参考
        var coldPrep = false
        /// 没备齐时的原因（人话）。空 = 备齐了，或者压根没等。
        var coldNote = ""

        // 黑匣子先起来：之后主线程不管被什么占住，它都照旧每 5 秒把「当前阶段」写进
        // Documents/nv-selfcheck-progress.json。上一轮连挂两次，就是报告只在最后写，
        // 一卡就一份都拿不到，云端只看到「应用没跑自检」。
        NVSelfCheckProbe.shared.start()
        NVSelfCheckProbe.shared.setPhase("开始")
        NVStage.reset()
        NVStage.clearTimeline()   // 4.462：时间线只在自检开跑时清，收尾那次 reset 不能清（报告在它之后生成）

        // 一开跑就先落一份（哪怕还是空的）：云端至少能确认「自检真的起来了」。
        Self.writePartial(version: Self.versionText, began: began,
                          zones: zones, lines: lines, stalls: [],
                          items: store.items.count, prep: prep)

        // 模拟器里没有 115 登录，片库是空的——空跑量不出任何东西。
        // 先把包里那份真实 115 片单灌进去（1460 多条真文件名），再灌一组索菲娅的样本，
        // 这样「切区耗时 / 卡片上显示的番号 / 去重后剩几条」都是有内容的数字。
        //
        // ⚠️ 灌数据必须放在 `startWatch()` **之前**：那几下是准备，不是用户装上去以后的感觉。
        #if targetEnvironment(simulator)
        var t0 = CFAbsoluteTimeGetCurrent()
        NVSelfCheckProbe.shared.setPhase("准备：灌样本")
        // 固定样本是脱敏纯番号名（JUQ-775.mp4 这种），新的「无破解标记=有码原档」判据
        // 会把它整区挡空、CI 断言当场红。自检期间用内存开关打开显示，不碰用户设置。
        VideoItem.showCensoredJpOriginalsOverride = true
        store.nvInjectSampleLibrary()
        let seedMS = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        prep.append(("灌样本", Int(seedMS.rounded())))
        NVSelfCheckProbe.shared.setItems(store.items.count)
        NVTrace.mark("selfcheck-prep", "灌样本 \(Int(seedMS.rounded()))ms · \(store.items.count) 条")

        // 片墙：**只读 CI 塞进 Caches 的那份真索引，不走网络。**
        // 以前这里联网拉 1.6MB / 四千多条，解析 + 重建卡片全压在这条链上；
        // 主线程一旦被占住，外面套的超时也救不回来（定时任务同样轮不上），
        // 结果就是报告永远写不出来。这条是 372 连挂两轮的直接原因。
        NVSelfCheckProbe.shared.setPhase("准备：并片墙（本地索引）")
        t0 = CFAbsoluteTimeGetCurrent()
        let fed = await XxxClub.shared.nvIngestCachedFeed()
        let feedMS = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        prep.append(("片墙索引", Int(feedMS.rounded())))
        NVTrace.mark("selfcheck-prep", "片墙索引 \(fed) 条 · \(Int(feedMS.rounded()))ms")

        // 并进片墙会触发一次主库重建（0.45 秒去抖），等它落完再按最终片单预热一遍
        NVSelfCheckProbe.shared.setPhase("准备：等主库重建")
        try? await Task.sleep(nanoseconds: 1_500_000_000)

        NVSelfCheckProbe.shared.setPhase("准备：预热")
        let finalSnap = store.items
        // 4.372/422：这里以前是 `warmFacts(finalSnap)` —— 一份**同步整份**预热，
        // 开在 .userInitiated 上。而开机时 AppStore 已经起了一条分块预热（.background），
        // 两条在同一个双核上同时跑：各自慢一倍，主线程抢不到 CPU，
        // 于是「切区 4.9 秒、单次卡顿 9.3 秒」全被记到了界面头上。
        //
        // 现在只**推**那一条（token 换新，旧的自然作废），然后等它把位图表建完。
        VideoItem.warmFactsInBackground(finalSnap)
        #endif

        // ⚠️ 预热等待：模拟器和真机**都要走这一段**（4.374/424）。
        //
        // 423 报告里最反常的一行：Jasna「分区筛选 2589ms」，而同一段代码 422 量到 83ms。
        // 差三十倍不是代码变慢，是**开量的时机撞在预热上**：真机 01:35:06 启动、
        // 01:35:22 主库重建、重建完才开始建位图表，自检 01:35:36 就开量了 ——
        // 表还没建全，`inZone` 走的是「逐条现算」那条兜底路，两万四千条就是两秒多。
        // 后面几个区表建全了，立刻回到 90ms 一带，报告里就成了「只有 Jasna 慢」。
        //
        // 以前这段只在模拟器分支里，真机根本不等 —— 423 那一整张报告的卡顿
        // 和 Jasna 那两行，有一大半量的是预热，不是界面。
        if !store.items.isEmpty {
            // ⚠️ 预热等待（4.376/426 重写）
            //
            // 425 报告里最误导的一段：准备阶段 0ms 就放行了 —— 因为查的时候
            // 预热**还没起来**（`warmInFlight=false`）。于是后面一边建表一边量，
            // 整轮量到的全是冷缓存：欧美TVB「去重·解析 913ms / 去重 1975ms」，
            // 而同一段代码在预热跑完之后只有几十毫秒。
            // 那不是界面慢，是秒表按在了错的时刻 —— 上一轮我就是照着这些数字去改代码的。
            //
            // 现在只有一个判据：**位图表建全 + 阶段二（厂牌/欧美解析）收尾**。
            // 两个条件都满足才算准备好，最多等 45 秒；等不到就在报告里明写「冷缓存」，
            // 数字照写，但标注不作数 —— 报告只有一个用处：说真话。
            NVSelfCheckProbe.shared.setPhase("准备：等预热跑完")
            let tWarm = CFAbsoluteTimeGetCurrent()
            var waited = 0
            var sawWarm = false
            var idle = 0
            var waitNote = ""
            // 4.418：等多久跟着片单条数走。
            //
            // 以前固定 45 秒。脱敏样本 1432 条在模拟器上要 46 秒左右才建完，
            // 于是**每一轮**都差那么一两秒、报告里永远写「等满 45 秒还没备齐」，
            // 而位图表其实下一秒就全了 —— 这条红字把人往「预热有 bug」上带了好几版。
            // 现在：起等 45 秒，条数多就按比例放宽（最多 120 秒）。
            let waitTicks = min(480, max(180, store.items.count / 6))
            // 4.432：**硬顶 120 秒，但在顶到之前只看「表还在不在长」。**
            //
            // 原来这一行写的是「判据是有没有在推进，不是秒表到没到」，可实现还是
            // `while waited < waitTicks` —— 到点就收，表只差几十条也照判「没备齐」。
            // 用户那台 1432 条的样本在模拟器上要 50 秒左右，基准窗口 45 秒，
            // 于是每一轮都差那几秒、每份报告都顶着一条红字，把人往「预热有 bug」上带。
            // 现在：基准窗口到了之后，只要最近 10 秒里表还在长，就继续等（最多 120 秒）；
            // 真停了才收，那时写的「表停在 N 条」才是真的停。
            let hardCap = 480
            var lastRows = 0
            var grewTicks = 0
            var stoppedAt = 0
            while waited < hardCap {
                if VideoItem.warmInFlight || VideoItem.warmStudiosRunning { sawWarm = true; idle = 0 }
                // 4.377/427：判据从 `warmAllDone` 换成 `warmStudiosSettled`。
                // 前者只有「阶段二正常跑完」才置 true；阶段二被顶掉 / 被拉闸就永远是 false，
                // 于是每一份报告都会顶着「别信这些数字」——而位图表其实早就全了。
                // 后者跑完、明确放弃都算有结论，报告这才说得准。
                if VideoItem.maskComplete && VideoItem.warmStudiosSettled { break }
                // 阶段一建全了、阶段二也不在跑、而且没人在建 —— 说明这一轮就这么结束了
                // （没起来 / 被顶掉 / 被掐断），再等下去只是空耗。留 3 秒容忍，
                // 别把「下一拍才起来的预热」当成跑完了。
                if VideoItem.maskComplete, !VideoItem.warmStudiosRunning, !VideoItem.warmInFlight {
                    idle += 1
                    // 4.419：表已经全了、阶段二又没人跑 —— 先补点一次火，别急着判红字。
                    // 几轮预热互相顶掉之后会留下这种悬空状态，`ensureStage2` 就是为它准备的。
                    if idle == 6 { VideoItem.ensureStage2(store.items) }
                    if idle >= 12 {
                        waitNote = VideoItem.warmStudiosNote.isEmpty
                            ? "阶段二没起来（阶段一结束后没人接着跑）"
                            : "阶段二中途停了：\(VideoItem.warmStudiosNote)"
                        break
                    }
                }
                // 4.418/432：表还在长，就别判「停了」——判据是「有没有在推进」，不是秒表。
                let rowsNow = VideoItem.maskStats.rows
                if rowsNow > lastRows {
                    lastRows = rowsNow
                    grewTicks = waited
                } else if waited >= waitTicks, waited - grewTicks > 40 {
                    // 基准窗口已过，而且最近 10 秒表一条没长 —— 这才是真的停了
                    stoppedAt = waited
                    break
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
                waited += 1
            }
            if stoppedAt > 0 || waited >= hardCap {
                let secs = Int(Double(stoppedAt > 0 ? stoppedAt : hardCap) * 0.25)
                let rows = VideoItem.maskStats.rows
                if rows >= store.items.count, rows > 0 {
                    waitNote = "表已建全（\(rows) 条，等了 \(secs) 秒）"
                } else if grewTicks >= waited - 8, rows > 0 {
                    waitNote = "预热还在推进（\(rows)/\(store.items.count) 条，等满 \(secs) 秒）"
                } else {
                    waitNote = "等满 \(secs) 秒还没备齐（表停在 \(rows)/\(store.items.count) 条）"
                }
            }
            let tableMS = (CFAbsoluteTimeGetCurrent() - tWarm) * 1000
            // 4.378/428：426 那次我是「永远顶着警告」，427 改成了「有结论就不警告」——
            // 两版都不对。427 里阶段二是被 HeavyGuard 拉闸停掉的，`settled` 是 true，
            // 于是报告一句冷缓存的提醒都不给，可厂牌/欧美解析一次都没跑，
            // Sophia 的封面采样还是 5584ms。冷就是冷，得照实说，只是原因要写准。
            let maskNow = VideoItem.maskStats
            coldPrep = !(maskNow.complete && maskNow.studiosDone)
            if coldPrep {
                if maskNow.studiosSettled {
                    coldNote = maskNow.studiosNote.isEmpty
                        ? "阶段二没跑完（没记下原因）"
                        : "阶段二停了：\(maskNow.studiosNote)"
                } else {
                    coldNote = waitNote.isEmpty ? "阶段二没起来" : waitNote
                }
            } else {
                coldNote = ""
            }
            prep.append(("等预热", Int(tableMS.rounded())))
            // 4.377/427：这一行以前的「阶段二没收尾」看不出是「还在跑」「没起来」还是
            // 「跑到一半被顶掉」—— 三种处理方式完全不同。现在按 settle 状态写清楚。
            let studiosText: String = VideoItem.warmStudiosSettled
                ? (VideoItem.warmStudiosNote.isEmpty ? "跑完" : "停·\(VideoItem.warmStudiosNote)")
                : "没起来"
            // 4.378/428：「预热没起来」以前只看同一次循环里有没有撞见它在跑。
            // 427 报告里阶段二明明写着「停了：系统拉闸」，尾巴还跟一句「预热没起来」——
            // 它起过、跑了一段、被掐了，这不叫没起来。只有真的连起都没起过才这么写。
            let neverWarm = !sawWarm && !VideoItem.warmStudiosSettled
            NVTrace.mark("selfcheck-prep",
                         "等预热 \(Int(tableMS.rounded()))ms · 等 \(waited * 250)ms · "
                         + "表\(VideoItem.maskComplete ? "全" : "缺") · \(VideoItem.maskStats.rows) 条 · "
                         + "阶段二\(studiosText)"
                         + (neverWarm ? " · 预热没起来" : ""))

            // 日期键（欧美区排序要用）：整库一遍几百毫秒，属于准备，不是界面耗时。
            NVSelfCheckProbe.shared.setPhase("准备：日期键")
            let tDay = CFAbsoluteTimeGetCurrent()
            store.nvWarmDayKeysNow()
            let dayMS = (CFAbsoluteTimeGetCurrent() - tDay) * 1000
            prep.append(("日期键", Int(dayMS.rounded())))
            NVTrace.mark("selfcheck-prep", "日期键 \(Int(dayMS.rounded()))ms")
        }

        NVSelfCheckProbe.shared.setPhase("开量")
        NVSelfCheckProbe.shared.setMeasuring(true)
        startWatch()
        // 4.484：帧级探针跟主线程探针一起开。主线程探针只抓 ≥300ms 的「冻住」，
        // 用户说的「划一下顿一下」它一条都记不上 —— 那一档现在由帧探针来量。
        NVFrameProbe.shared.reset()
        NVFrameProbe.shared.start()

        // 每个区进去之后等一下，让界面把这一屏真的画出来（卡顿就是这么抓到的）
        //
        // 4.484：**全区**。—— 以前这里写死 14 个区，用户说的「全区都卡」
        // 里有一半（欧美大厂 / 欧美4K / 女优五格 / 国产 / 115 那几个子区）
        // 压根没被量过，报告上当然一切正常。现在直接走 `allCases`：
        // 以后再加区也自动进自检，不用再回来改这个数组。
        let cats: [VaultCategory] = VaultCategory.allCases

        // 4.460：等下一区这 500ms 到底等了多久 —— 上一份报告里 27 秒的卡顿就挂在这个名字下，
        // 可这段代码只有一句 sleep。把「实际等了多久」单独量出来写进报告：
        // 要是实际远超 500ms，说明主线程是被别的活按住的（下面那一行自会点名）。
        var waitSpikes: [(String, Double)] = []
        for (i, cat) in cats.enumerated() {
            NVSelfCheckProbe.shared.setPhase("切区 \(cat.title)（\(i + 1)/\(cats.count)）")
            if i > 0 {
                // 4.459：这 500ms 是在等界面把上一屏画完，属于「让路」不是「切区」。
                // 以前没名字，上一区的名字一直挂着，这一段就被算进上一区里。
                NVStage.enter("自检·等下一区")
                let w0 = CFAbsoluteTimeGetCurrent()
                try? await Task.sleep(nanoseconds: 500_000_000)
                let waitedMS = (CFAbsoluteTimeGetCurrent() - w0) * 1000
                if waitedMS > 1500 {
                    waitSpikes.append((cat.title, waitedMS))
                    NVTrace.mark("selfcheck-wait",
                                 "等下一区（进 \(cat.title) 前）实际等了 \(Int(waitedMS.rounded()))ms · 本该 500ms")
                }
            }
            // 片单可能在这期间被别的加载任务刷掉（模拟器里又没有网），每轮补灌一次
            #if targetEnvironment(simulator)
            store.nvInjectSampleLibrary()
            #endif
            // 主片单被后台重建刷空的那一下：先等它回来再开量。
            // 以前不等，量到的就是「这一区 0 条」—— 报告连着几轮红在 jasna / ltx / 115 库，
            // 看着像归区坏了，其实是秒表按在了片单为空的时刻。
            var readyTicks = 0
            while store.items.isEmpty, readyTicks < 12 {
                #if targetEnvironment(simulator)
                store.nvInjectSampleLibrary()
                #endif
                try? await Task.sleep(nanoseconds: 250_000_000)
                readyTicks += 1
            }
            NVPerf.reset()
            // 卡顿探针记下来的这一刻在哪个区：报告里「2845ms@4.6s」这种
            // 光看秒数根本不知道是谁按住的，带上区名才有用。
            NVStallWatcher.shared.currentZone = cat.title
            NVFrameProbe.shared.beginZone(cat.title)
            NVStage.enter("切区 \(cat.title)")
            let t0 = CFAbsoluteTimeGetCurrent()
            store.category = cat
            var list = store.visibleList
            let buildMS = (CFAbsoluteTimeGetCurrent() - t0) * 1000

            // 4.484：**切过去之后那半秒的帧间隔，才是用户手上的「卡」。**
            // 上面那个 buildMS 只量「算列表」这一步；可用户是按下去之后一整段
            // （列表算完 → 首屏几十张卡建出来 → 封面地址各问一遍 → 首帧画上屏）
            // 全挤在这半秒里。这一段里掉帧，人就有感觉。
            try? await Task.sleep(nanoseconds: 400_000_000)
            let fstat = NVFrameProbe.shared.summary(zone: cat.title)
            NVFrameProbe.shared.endZone()

            // 几个专区是**独立页面**（磁力库 / XXXClub 片墙 / 索菲娅），
            // 不在主片单里筛 —— 上一轮报告把它们记成 0 条，等于没测。
            // 这里按各自真正用的那份数据去数。
            switch cat {
            case .sophia:
                // 主片单有可能在这一刻正被后台重建冲成空的（模拟器里三条来源都是空的）。
                // 这一格只认 115 那份，直接读库，不跟着主片单一起归零。
                let base = store.items.isEmpty ? CloudLibrary.shared.videoItems : store.items
                list = SophiaVault.pickCached(from: base)
            case .magnet:
                list = []
            case .xxxclub:
                list = []
            default:
                break
            }

            // 计数面板那一下（「切换」列表里每个区后面那个数字）也量一次
            let c0 = CFAbsoluteTimeGetCurrent()
            var total = store.count(for: cat)
            let countMS = (CFAbsoluteTimeGetCurrent() - c0) * 1000

            // 4.440：**位表还没建全时，这一格按规则直算一次。**
            //
            // 模拟器里两轮预热会互相顶掉（一份是包里那份大目录、一份是自检注入的样本），
            // 于是开量时表里只有一两百行 —— jasna / ltx 这些查表的区就成了 0 条，
            // 报告连着几轮判红，看着像归区坏了。可断言真正要守的是「分类判定没被改坏」，
            // 不是「模拟器建表快不快」。这里在位表给不出结果时按规则算一遍：
            // 有片子就说明规则对，数字照写并在报告里注明「按规则直算」。
            var ruleNote = ""
            let maskReady = VideoItem.maskComplete
            if list.isEmpty, !(cat == .magnet || cat == .xxxclub || cat == .sophia),
               !store.items.isEmpty, !maskReady {
                let byRule = store.items.filter { cat.matches($0, favorites: store.favorites) }
                if !byRule.isEmpty {
                    list = byRule
                    total = byRule.count
                    ruleNote = " · 位表没建全，这一格按规则直算 \(byRule.count) 条"
                }
            }

            // 专页那几格：条目数直接从各自的数据源取，别拿主片单的 0 冒充
            var pageNote = ""
            switch cat {
            case .magnet:
                // 4.437.4：封面这一条以前只报「几帖」，看不出「有没有可取的图」。
                // 用户报的就是「每日新片封面不显示」——站上没图的那批必须有退路，
                // 所以这里把三层分别数出来：站上图 / 原帖图 / 按番号铺的图。
                let ms = MagnetLibrary.shared.items
                let withSite = ms.filter { $0.imgN > 0 }.count
                let withPoster = ms.filter { $0.fallback.lowercased().hasPrefix("http") }.count
                let withCand = ms.filter { !$0.coverCandidates.isEmpty }.count
                let withNum = ms.filter { !$0.num.isEmpty }.count
                pageNote = "资料 \(ms.count) 帖 · 有封面候选 \(withCand)（站上 \(withSite) · 原帖 \(withPoster) · 有番号 \(withNum)）"
            case .xxxclub:
                let club = XxxClub.shared
                // 卡片数单独报：索引有 3563 条不等于墙上有 3563 张卡
                // （8 系列只收 4K、同片多版本要收成一张），用户报的「新片没进卡片」
                // 就是卡在这一环 —— 光看索引条数看不出。
                let today = VixenGroupCatalog.usTodayString()
                // 只比 date 这个纯字段，不去碰 studio（那个要问官网总账，
                // 三千多张卡在主线程上问一遍，自检本身就会卡出一次新的卡顿）
                let todayCards = club.cards.filter { $0.date == today }.count
                pageNote = "片墙 \(club.records.count) 条 → 卡片 \(club.cards.count) 张 · 官网新片排 \(club.officialNewScenes.count) 场（美国时间今天 \(club.officialTodayCount) 场，其中进卡 \(todayCards) 张）"
            case .sophia:
                // 候选 / 去重后一起报：单看去重后的数字，分不出「库里就没有」
                // 和「去重把片子并错了」这两种情况（用户报的就是后者）。
                let base = store.items.isEmpty ? CloudLibrary.shared.videoItems : store.items
                let cand = base.filter { SophiaVault.isSophia($0) && $0.source == "115" }
                // 分三层数一遍：哪一层是 0 就说明断在哪 —
                // 「库里压根没有她的片」和「有片但认不出她」是两种完全不同的病。
                let byTitle = base.filter { SophiaVault.isSophia($0) }.count
                let byTag = base.filter { $0.tags.contains("Sophia Locke") }.count
                let from115 = base.filter { $0.source == "115" }.count
                let mainItems = store.items.count
                pageNote = "候选 \(cand.count) → 去重后 \(list.count) 部（认得出她 \(byTitle) · 目录标 \(byTag) · 115 来源 \(from115) / 库 \(base.count)·主片单 \(mainItems)）"
                if cand.count != list.count {
                    var groups: [String: Int] = [:]
                    for it in cand { groups[SophiaVault.dedupKey(it), default: 0] += 1 }
                    let top = groups.sorted { $0.value > $1.value }.prefix(4)
                        .map { "\($0.value)×\($0.key.prefix(28))" }.joined(separator: " / ")
                    sampleLines.append("Sophia 去重键（条数×键）：\(top)")
                }
            case .ltxLadaPack:
                // 4.437.4：这一区用户报了两次「新片压根没进区」。以前报告只写「合集 N 条」，
                // 断在哪一层看不出来。这里分层数：
                //   库里带合集标 = 标签/归区那一步对不对
                //   位=1          = 位图表那一关对不对
                //   表里没这行     = 预热还没轮到
                let tagged = store.items.filter { $0.tags.contains(VideoItem.packTag) }
                let snap = VideoItem.maskSnapshot()
                let bit = VaultCategory.ltxLadaPack.bit
                var inMask = 0, absent = 0
                for it in tagged {
                    if let m = snap[it.id] {
                        if m & bit != 0 { inMask += 1 }
                    } else { absent += 1 }
                }
                let from115 = store.items.filter { $0.source == "115" }.count
                pageNote = "合集 \(list.count) 条（库里带合集标 \(tagged.count) · 位=1 \(inMask)"
                    + " · 表里没这行 \(absent) · 主片单 \(store.items.count) · 115 源 \(from115)"
                    + " · 判据=目录标签直判 \(VaultCategory.ltxLadaPack.isFolderMirror ? "开" : "关")，位表只作参考）"
            case .eutvbPack:
                pageNote = "合集 \(list.count) 条"
            default:
                break
            }
            if !ruleNote.isEmpty { pageNote += ruleNote }
            // 以前上面那两格把 list 强制置空，报告就写成「磁力库 0 条」「XXXClub 在线 0 条」——
            // 我照着这个 0 去查过两轮 bug，其实库里有一两千条，白费工夫。
            // 报告只有一个用处：说真话。所以这两格按各自的数据源报条数，并标出来源不同。
            let standalone = (cat == .magnet || cat == .xxxclub)
            let shownCount = standalone ? total : list.count

            // 封面地址采样 + 几何采样（4.376/426 重写）
            //
            // 425 报告里「9434ms（LTXDA 合集）卡在「列表·其它」」—— 列表那段早就跑完了
            // （它自己写着「列表 85ms」），时间全花在这里：60 张卡的封面地址要一层层
            // 往上算（按 pickcode 找 → 按番号借 → 片墙借 → 兜底），全在主线程上。
            // 而且以前**算了两遍**（一次数「有没有地址」，一次给几何用）。
            //
            // 现在：只算一遍，结果两头共用；每 4 张真让出一次；
            // 阶段名打成「自检·封面采样」—— 它再慢，报告也只会说是我在采样，
            // 不会再冒充「界面卡了 9 秒」。
            //
            // 4.377/427：426 报告里这一段还是「卡 6559ms」。两个原因，都修了：
            // ① `Task.yield()` 在主线程上只是把任务重新排队，**不保证交出一帧**，
            //    主线程照样连着按住几秒。改成 sleep 1ms，真的把 runloop 让出去。
            // ② 慢的主体不在这一层，在 `vixenScene` → `VixenGroupCatalog.match`：
            //    那条缓存 4000 条就整表清空（见那边的注释），两万四千条的库等于一直在
            //    全失效状态里跑，一次 match 要把厂牌、归一化、分词、池子过一遍。
            //    这里顺手把采样耗时写进报告，下次一眼能看出还慢不慢。
            NVSelfCheckProbe.shared.setPhase("采样 \(cat.title) 封面")
            NVStage.enter("自检·封面采样")
            let tCover = CFAbsoluteTimeGetCurrent()
            var coverMap: [String: URL] = [:]
            var nilIDs = Set<String>()
            var withURL = 0
            var nilURL = 0
            /// 自检自己造的样本（索菲娅那几部、LTXDA/中文合集复制出来的那批）拿不到封面，
            /// 不是客户端的问题 —— 那些片名在世上不存在，官方本来就没图。
            /// 以前这类和真缺口混成一个数，用户看着像「又没修好」。
            var nilSynthetic = 0
            var coverWorstMS = 0.0
            var coverWorstName = ""
            var sliceStart = CFAbsoluteTimeGetCurrent()
            for it in list.prefix(60) {
                let tOne = CFAbsoluteTimeGetCurrent()
                if let u = store.coverURL(for: it) {
                    coverMap[it.id] = u
                    withURL += 1
                } else {
                    nilURL += 1
                    nilIDs.insert(it.id)
                    let line = "\(cat.title)：\(it.code.isEmpty ? "（无番号）" : it.code) | \(it.title.prefix(46))"
                    if Self.isSyntheticSeed(it.id) {
                        // 自造的样本单独排：它们本来就没有官图，列在真缺口里只会误导
                        nilSynthetic += 1
                        if coverMissSamplesSynthetic.count < 3 { coverMissSamplesSynthetic.append(line) }
                    } else if coverMissSamples.count < 3 {
                        coverMissSamples.append(line)
                    }
                }
                let oneMS = (CFAbsoluteTimeGetCurrent() - tOne) * 1000
                if oneMS > coverWorstMS {
                    coverWorstMS = oneMS
                    coverWorstName = it.code.isEmpty ? String(it.title.prefix(24)) : it.code
                }
                // 4.379/429：让出粒度连改两轮，数字已经说明这条路是死的 ——
                //   427「每 4 张让 1ms」Sophia 5584ms；428「每张都让」5732ms，
                //   可单张最贵只有 2ms，六十张加起来才 120ms。
                // 这个耗时几乎全不是「算地址」：主 actor 上一次 sleep 再回来要等
                // 一整帧（~16ms），六十次白花一秒；剩下的都是这一屏卡片自己在
                // 读盘解码，采样器只是在旁边排队 —— 报告里那 5282ms 的卡顿
                // 根本不是这一段造成的，只是站在错的阶段名下。
                // 现在按**时间预算**让：累计占用超过 40ms 才交一次控制权。
                // 一屏六十张一般让两三次，单次占用远低于 300ms 的卡顿线，
                // 「封面地址 xxms」也终于量的是算地址本身。
                if (CFAbsoluteTimeGetCurrent() - sliceStart) * 1000 > 40 {
                    await Task.yield()
                    sliceStart = CFAbsoluteTimeGetCurrent()
                }
            }
            let coverMS = Int(((CFAbsoluteTimeGetCurrent() - tCover) * 1000).rounded())
            coverNilTotal += nilURL
            coverNilSynthetic += nilSynthetic

            // 已经问过一遍的（含「确定没有」的那些）不再重算：426 里这一层对 nil 的卡
            // 又走了一遍完整借图路径，等于 60 张算了 1.5 遍。
            //
            // 4.459：**这里以前把名字设回「切区 X」，然后就一直挂着。**
            //
            // 那个名字下的秒表 (`spotSince`) 也跟着从这一刻重新起算，于是后面这一区
            // 的收尾、下个区开头的 500ms 等待、写报告，全被记在「切区 X」名下。
            // 12-18 报告里那两条「已 27907ms / 已 30322ms」就是这么来的 ——
            // 卡顿是真卡了 30 秒，可它挂在「切区 Sophia Locke」这个名字下，
            // 而同一份报告写着「Sophia 列表 117ms」。名字骗了我好几版。
            //
            // 现在收尾一律换成自己的名字，别再借切区的。
            NVStage.enter("自检·封面几何 \(cat.title)")
            let tGeo = CFAbsoluteTimeGetCurrent()
            let geo = NVLayoutProbe.sample(category: cat, section: store.section, list: list,
                                           coverURL: { coverMap[$0.id] ?? (nilIDs.contains($0.id) ? nil : store.coverURL(for: $0)) })
            let geoMS = Int(((CFAbsoluteTimeGetCurrent() - tGeo) * 1000).rounded())
            NVStage.enter("自检·收尾 \(cat.title)")
            geoLines.append(NVLayoutProbe.line(title: cat.title, geo))
            var geoRow = NVLayoutProbe.dict(geo)
            geoRow["zone"] = cat.title
            geoDict.append(geoRow)

            // 这一区耗时里最贵的那一段：报告顶部「主因」就靠它点名
            let topSeg = NVPerf.topSegment
            let segTotal = NVPerf.totalMS
            if topSeg.ms > 0, segTotal > 0 {
                zoneTops.append((cat.title, topSeg.key, topSeg.ms, segTotal))
            }

            // 卡片上到底显示的是哪串字：有番号就是番号，没有就退回片名。
            // 「番号错了」这种事光看数字判断不了，得看它跟片名的对应关系。
            var samples: [String] = []
            var noCode = 0
            for it in list.prefix(40) {
                if it.code.isEmpty { noCode += 1 }
            }
            for it in list.prefix(10) {
                samples.append((it.code.isEmpty ? "（无番号）" : it.code) + " | " + it.title)
            }

            zones.append(["id": cat.rawValue,
                          "title": cat.title,
                          "items": shownCount,
                          "known": total,
                          "buildMs": Int(buildMS.rounded()),
                          "countMs": Int(countMS.rounded()),
                          "frames": fstat.frames,
                          "hitch50": fstat.hitch50,
                          "hitch100": fstat.hitch100,
                          "hitch250": fstat.hitch250,
                          "frameWorst": Int(fstat.worst.rounded()),
                          "coverURL": withURL,
                          "coverNil": nilURL,
                          "geoMs": geoMS,
                          "noCode": noCode,
                          "perf": NVPerf.line,
                          "topSeg": topSeg.key,
                          "topSegMs": Int(topSeg.ms.rounded()),
                          "topSegShare": segTotal > 0 ? topSeg.ms / segTotal : 0,
                          "pageNote": pageNote,
                          "sample": samples])
            // 4.462：115 库那格 0 条时，直接把「为什么空」写在行尾。
            // 12-18 连着两份报告（4.459 / 4.461）都写着「115 库：0 条」，可 115 里明明有两万多部 ——
            // 光看这个 0 分不清是「没登录」「没挂目录」还是「挂载了但这条规则把它筛掉了」。
            var zeroWhy = ""
            if cat == .cloud115, shownCount == 0 {
                let logged = Cloud115.shared.isLoggedIn
                let nodeCount = CloudLibrary.shared.nodes.count
                zeroWhy = " · 为什么空：115 \(logged ? "已登录" : "**没登录**") · 库里 \(nodeCount) 档"
                if !logged { zeroWhy += "（先在「设置 → 115 网盘」扫码登录，再扫盘）" }
                else if nodeCount == 0 { zeroWhy += "（登录了但还没扫到东西：挂载页勾目录 → 扫描本机网盘）" }
            }
            // 4.484：帧级那三个数放进每一行 —— 这是用户体感最贴的一条，
            // 以前报告里只有「列表 xxms」，看不出「算完了但画不出来」。
            let frameText = fstat.frames == 0
                ? "帧 未采到"
                : "帧 \(fstat.frames) · 顿>50ms \(fstat.hitch50) · >100ms \(fstat.hitch100) · 最长 \(Int(fstat.worst.rounded()))ms"
            if standalone {
                lines.append("\(cat.title)：\(shownCount) 条（独立页面 · 不走主片单）\(pageNote.isEmpty ? "" : " · \(pageNote)") · 列表 \(Int(buildMS.rounded()))ms · \(frameText)\(zeroWhy)")
            } else {
                let worst = coverMS > 800
                    ? " · 单张最贵 \(Int(coverWorstMS.rounded()))ms（\(coverWorstName)）"
                    : ""
                lines.append("\(cat.title)：\(shownCount) 条\(pageNote.isEmpty ? "" : "（\(pageNote)）") · 列表 \(Int(buildMS.rounded()))ms · \(frameText) · 计数 \(Int(countMS.rounded()))ms · 封面地址 \(withURL)/\(withURL + nilURL)（\(coverMS)ms · 几何 \(geoMS)ms\(worst)）\(NVPerf.line.isEmpty ? "" : " · " + NVPerf.line)\(zeroWhy)")
            }
            // 每跑完一个区就落一次盘：后面哪怕卡住 / 挂掉，至少前半截数据是能拿走的。
            // 上一版是全跑完才写，一卡就是「一份报告都没有」，什么都查不了。
            Self.writePartial(version: Self.versionText, began: began,
                              zones: zones, lines: lines, stalls: stalls,
                              items: store.items.count, prep: prep)
            if !samples.isEmpty {
                sampleLines.append("\(cat.title)（前 \(min(5, samples.count)) 张卡显示的番号）")
                for one in samples.prefix(5) { sampleLines.append("    " + one) }
            }
        }

        // 4.424：**2.4 万条压测。**
        //
        // 用户库是两万四千多条，而自检样本只有一千四百多条 —— 前面那一圈「卡顿 0 次」
        // 是在一份小库上量出来的，说明不了他那台机器。这一轮专门造一份同样大的库，
        // 把「切区 / 数数 / 筛选条 / 诊断」逐项按一遍，卡不卡看数字。
        // 判据只有一条：**期间主线程最长卡顿 < 500ms**。
        // 4.468：判据自测（判错不崩、只让片进错区，报告里必须留一行）
        NVSelfCheckProbe.shared.setPhase("判据自测")
        Self.rulesSelfCheck().forEach { lines.append($0) }

        NVStage.enter("压测·2.4万条")
        NVSelfCheckProbe.shared.setPhase("压测 2.4 万条")
        NVStallWatcher.shared.currentZone = "压测"
        // ⚠️ 探针**不要停也不要重启**：`start()` 会把已记下的卡顿清空，
        // 前面十四个区量到的那些就全丢了。这里只记下标，跑完从这一格往后取。
        let stressBefore = NVStallWatcher.shared.stalls.count
        diskNotesBeforeStress = (StudioDisk.lastLoadNote, StudioDisk.lastSaveNote,
                                 ZoneMaskDisk.lastLoadNote, ZoneMaskDisk.lastSaveNote,
                                 VideoItem.maskPartialSaves)
        let msBefore = VideoItem.maskStats
        maskBeforeStress = (msBefore.rows, msBefore.nonZero, msBefore.finished, msBefore.hasCatalog,
                            msBefore.complete, msBefore.studiosSettled, msBefore.studiosNote,
                            msBefore.studiosDone, msBefore.studiosRunning, msBefore.studiosCount)
        let stressLines = await runStress24k(store: store)
        stressLines.forEach { lines.append($0) }
        _ = stressBefore

        try? await Task.sleep(nanoseconds: 400_000_000)
        stopWatch()
        // 4.484：帧探针最后再量 400ms 才收 —— 压测那一段的掉帧也要算进总数。
        NVFrameProbe.shared.endZone()
        // 探针不停：它在 Release 里是常驻的（开机就起，给真机诊断用），
        // 这里停掉的话，用户装完这一版点「诊断这一区」就什么都看不到。
        NVStage.reset()

        // 汇总
        let img = ImageDiag.shared.summary
        let kinds = img.kinds.prefix(4).map { "\($0.0)×\($0.1)" }.joined(separator: " / ")
        let slow = stalls.sorted { $0.ms > $1.ms }.prefix(5)
        let stallText = slow.isEmpty ? "没有超过 300ms 的卡顿"
            : slow.map { hit -> String in
                var s = String(format: "%.0fms@%.1fs", hit.ms, hit.at)
                if !hit.zone.isEmpty { s += "（\(hit.zone)）" }
                if hit.stage != "-" && !hit.stage.isEmpty {
                    s += " ← \(hit.stage)"
                    if hit.heldMS > 300 {
                        s += "·已 \(Int(hit.heldMS.rounded()))ms"
                    } else if hit.ms > 2000 {
                        // 卡了两秒以上，可打点说「进这一步才几百毫秒」——
                        // 那按住的就不是列表，是列表之外的活（页面 onAppear、写盘、后台抢占）。
                        // 422 报告里「本地视频 0 条卡 7719ms ← 列表·其它」就是这种，
                        // 当时没这句话，整条被读成了列表慢。
                        s += "（这一段本身没耗时，是别的活按住的主线程）"
                    }
                } else {
                    s += " ← 无打点"
                }
                if hit.background != "-" && !hit.background.isEmpty {
                    s += " · 此时后台：\(hit.background)"
                }
                return s
            }.joined(separator: "、")

        var out = ""
        out += "夜匣自检 · \(Self.versionText)\n"
        out += "机型：\(UIDevice.current.model) · 内存 \(NVDevice.ram / 1_073_741_824)GB\(NVDevice.compact ? "（compact 档）" : "")\n"
        out += "触发：\(reason) · \(Self.dateText(began)) · 用了 \(Int(Date().timeIntervalSince(began))) 秒\n"
        // 4.375/425：这一行是给「这个修复到底生效没有」用的。
        // 读盘 = 切区全程查表；重算 = 这一次开机还在建表（第一次装、或者片单变了）。
        // 有这一行，谁都不用再从二十行耗时里反推。
        out += VideoItem.maskFromDisk
            ? "位图表：从磁盘读回（切区全程查表）\n"
            : "位图表：本轮重算（第一次装 / 片单变了）\n"
        // 4.429：**这一行是给「第一次开机为什么还要等」定案用的。**
        // 中午那两轮（4.428）：建到 480/1432 被拉闸，增量落盘要等第 512 条 ——
        // 一次都没存上，盘上空白，下一次开机又从第一条重算，然后又被掐。
        // 以后报告里「本次中途存 N 次」是 0，就说明这条闭环还没通；大于 0，就说明
        // 下一次启动一定能从这里接着算。存盘结果（成功 / 失败原话）也写在后面。
        let maskSaves = diskNotesBeforeStress?.maskSaves ?? VideoItem.maskPartialSaves
        let maskSave = diskNotesBeforeStress?.maskSave ?? ZoneMaskDisk.lastSaveNote
        let maskLoad = diskNotesBeforeStress?.maskLoad ?? ZoneMaskDisk.lastLoadNote
        out += "位图表落盘：本次中途存 \(maskSaves) 次 · 上次存 \(maskSave) · 这次读 \(maskLoad)\n"
        if !prep.isEmpty {
            out += "\n【准备阶段】" + prep.map { "\($0.0) \($0.1)ms" }.joined(separator: " · ") + "\n"
            // 4.374/424：把「等预热等了多久」说清楚。
            // 423 的报告之所以自相矛盾（Jasna 2589ms 而别的区 90ms），
            // 就是因为开量的时候表还没建全，量的是兜底路径。这一版先等完再量，
            // 等的时间写在这儿，读报告的人才知道这批数字是「预热跑完之后」的。
            if let w = prep.first(where: { $0.0 == "等预热" }), w.1 >= 3000 {
                out += "  （开机预热 \(w.1 / 1000) 秒才把位图表和厂牌缓存备齐；这之前切区走的是逐条现算的兜底路，"
                out += "下面各区的数字是备齐之后量的）\n"
            }
            // 4.376/426：等不到就直说。425 的准备阶段 0ms 就放行，整轮量的是冷缓存，
            // 报告读起来却像「欧美TVB 去重要 2 秒」—— 照着这个数字改代码等于对影子修机器。
            // 4.377/427：但上一版这句写死了「等满 45 秒」—— 426 报告里实际只等了 2.75 秒
            // （逃逸出去的），报告却说等了 45 秒，又是一句假话。现在按真实原因写。
            if coldPrep {
                out += "  ⚠️ 阶段二（厂牌/欧美解析）没跑完（\(coldNote.isEmpty ? "原因没记下来" : coldNote)）"
                out += " ——「去重 / 去重·解析」这两行是冷缓存，别拿它们判界面快慢；列表、切区照旧可参考。\n"
            }
        }
        // 报告最上面先给结论：位图表建全没有、一区的耗时花在哪段、卡在哪个阶段。
        // 用户只发报告也要能定案，就不能让读报告的人再从二十行数字里自己推。
        //
        // 4.432：**用压测前那份。** 压测收尾会把 `stress-*` 那批位图清掉、表复位，
        // 汇总时再读就是 0 行 —— 报告于是写「位图表几乎空的（0/1432）」「没建全」，
        // 而压测前它明明已经建全。三条红字里两条是这么来的。
        let liveMask = VideoItem.maskStats
        let mask = maskBeforeStress ?? liveMask
        // 4.377/427：位图表是字典（一个 id 一条），片单是数组（同一个 id 可能出现两次）。
        // 「位图表 24776 / 主片单 24781」那种差 5 条，多半不是表漏了，是片单自己重了 5 条 ——
        // 拿数组条数当分母，报告就会永远说「差几条」。这里按唯一 id 算，重复的条数单独写出来。
        let uniqueIDs = Set(store.items.map { $0.id }).count
        let dupCount = store.items.count - uniqueIDs
        let verdict = NVVerdict.lines(maskRows: mask.rows, maskNonZero: mask.nonZero,
                                      maskTotal: max(uniqueIDs, 1),
                                      warmFinished: mask.finished,
                                      maskComplete: mask.complete,
                                      catalogReady: VixenGroupCatalog.shared.ready,
                                      stalls: stalls,
                                      zoneTops: zoneTops,
                                      coverNil: coverNilTotal,
                                      coverNilSynthetic: coverNilSynthetic,
                                      coldPrep: coldPrep,
                                      coldNote: coldNote)
        out += "\n【主因判断】\n" + verdict.joined(separator: "\n") + "\n"
        out += "\n【主线程卡顿】\(stalls.count) 次 > 300ms\n  \(stallText)\n"
        if let fg = Self.foregroundNote() { out += "  \(fg)\n" }

        // 4.484：**帧级卡顿（用户真正感觉得到的那一档）**
        // 上面那行只统计 ≥300ms 的「冻住」。手感上的卡是 50~100ms 的掉帧，
        // 它在这里。每一区按「切过去之后那半秒」的帧间隔算，一屏 24 帧左右。
        let fp = NVFrameProbe.shared
        out += "\n【帧级卡顿】\(fp.line())\n"
        var worstZone = ""
        var worstZoneHitch = 0
        var worstZoneRate = 0.0
        var zonesWithHitch = 0
        for z in zones {
            guard let title = z["title"] as? String,
                  let frames = z["frames"] as? Int, frames >= 8 else { continue }
            let h50 = z["hitch50"] as? Int ?? 0
            let h100 = z["hitch100"] as? Int ?? 0
            let worst = z["frameWorst"] as? Int ?? 0
            let rate = Double(h50) / Double(frames) * 100
            if h50 > 0 { zonesWithHitch += 1 }
            if h100 > worstZoneHitch || (h100 == worstZoneHitch && rate > worstZoneRate) {
                worstZoneHitch = h100
                worstZoneRate = rate
                worstZone = title
            }
            if h50 >= 2 || h100 >= 1 {
                out += String(format: "  %@：帧 %d · 顿>50ms %d（%.0f%%）· >100ms %d · 最长 %dms\n",
                              title, frames, h50, rate, h100, worst)
            }
        }
        if worstZone.isEmpty {
            out += "  各区都没出现明显掉帧\n"
        } else {
            out += "  最顿的是 \(worstZone)（>100ms \(worstZoneHitch) 次）；有明显掉帧的区 \(zonesWithHitch)/\(zones.count) 个\n"
        }

        // 4.462：最慢那一次，把卡之前那几步按时刻列出来。
        // 「最后进入的阶段」会说谎（名字设上去以后没人换回，后面所有卡都算在它头上），
        // 一列时间线就露馅：卡了 29 秒，可前一条打点和它的间隔只有几百毫秒。
        if let worst = stalls.max(by: { $0.ms < $1.ms }), worst.ms > 1000 {
            let tl = NVStage.timelineNear(worst.at, startedAt: NVStallWatcher.shared.startedAt,
                                          before: 5, after: 2)
            if tl.count > 1 {
                out += "  最慢那次（\(Int(worst.ms.rounded()))ms@\(String(format: "%.1f", worst.at))s）前后走到哪：\n"
                for l in tl { out += "    \(l)\n" }
            }
        }
        if let sp = waitSpikes.max(by: { $0.1 < $1.1 }) {
            out += "  等下一区：最长一次实际等了 \(Int(sp.1.rounded()))ms（本该 500ms）· 进 \(sp.0) 前\n"
        }
        out += "\n【各专区】\n" + lines.map { "  " + $0 }.joined(separator: "\n") + "\n"
        if !geoLines.isEmpty {
            out += "\n【封面几何】（卡框比例 vs 缓存里图片的实际像素，不用截图）\n"
            out += geoLines.map { "  " + $0 }.joined(separator: "\n") + "\n"
        }
        out += "\n【内部状态】\n"
        out += "  位图表 \(mask.rows) 条（其中 \(mask.nonZero) 条带专区位，0 条 = 各专区全空） / 片单唯一 id \(uniqueIDs) 条"
        out += dupCount > 0 ? "（片单 \(store.items.count) 条里有 \(dupCount) 条重复 id）" : ""
        out += " · "
        out += "建表时总账\(mask.hasCatalog ? "已就绪" : "未就绪") · "
        out += "表\(mask.complete ? "建全了" : "没建全")\(mask.finished ? "" : " · 这一轮预热还没结束")\n"
        // 4.460：那三个「0 条」的区（Jasna / LTX 无码破解 / MissAV）到底断在哪一层 ——
        // 是片单里没带标，还是带了标但没进区。下一份报告一行就能分清。
        let tagLada = store.items.filter { $0.tags.contains("115·Lada") }.count
        let tagLtx = store.items.filter { $0.tags.contains("115·LTX") }.count
        let srcMsv = store.items.filter { $0.source == "missav" || $0.tags.contains("MissAV") }.count
        out += "  区标计数（直判依据）：115·Lada \(tagLada) · 115·LTX \(tagLtx) · MissAV 源 \(srcMsv)\n"
        out += "  阶段二（厂牌/欧美解析）"
        if mask.studiosDone {
            out += "已跑完（这层缓存是热的）"
        } else if mask.studiosSettled {
            out += "停了：\(mask.studiosNote.isEmpty ? "没记下原因" : mask.studiosNote)"
            out += " —— 这一层缓存是冷的，「去重 / 去重·解析」会偏慢"
        } else {
            out += mask.studiosRunning
                ? "跑着（已算 \(mask.studiosCount) 条，缓存还在变热）"
                : "没起来（这一轮的预热没走到那一步）"
        }
        out += "\n"
        out += "  官网总账\(VixenGroupCatalog.shared.ready ? "已就绪" : "未就绪（欧美TVB 走兜底匹配）")\n"
        // 4.425：厂牌 / 场景解析也落盘了。第一次开机快不快，就看这两行。
        // 4.427：用压测**之前**抄下的那份 —— 压测收尾会把这两句改写成「压测后已清空」，
        // 以前报告到这里就什么也答不上来了（4.425 的报告正是如此）。
        let diskLoad = diskNotesBeforeStress?.load ?? StudioDisk.lastLoadNote
        let diskSave = diskNotesBeforeStress?.save ?? StudioDisk.lastSaveNote
        out += "  厂牌缓存落盘：这次读 \(diskLoad) · 上次存 \(diskSave)\n"
        // 4.425：这一行是「格式到底对不对」的当场结案 —— 不依赖预热有没有跑完。
        out += "  落盘往返自检：\(StudioDisk.selfTest())\n"
        out += "\n【取图】成功 \(img.hits) · 失败 \(img.misses)\(kinds.isEmpty ? "" : " · \(kinds)")\n"
        out += "  最近一次失败：\(img.lastFail.isEmpty ? "无" : img.lastFail)\n"
        out += "\n【115 截帧】\(CloudFrameQueue.shared.statsLine)\n"
        if CloudFrameQueue.shared.lastFailNote.isEmpty == false {
            // 有一条真失败：拿它把整条路重探一遍（只探一条，十几秒内出结论）。
            // 光看「失败 25」谁也不知道该修哪一层。
            let probe = await CloudFrameQueue.shared.probeLastFailure()
            out += "  复探一张：\(probe)\n"
        }
        if !sampleLines.isEmpty {
            out += "\n【卡片上显示的字】\n" + sampleLines.joined(separator: "\n") + "\n"
        }
        if !coverMissSamples.isEmpty {
            out += "\n【拿不到封面地址的卡（真片 · 前 3 条）】\n"
            out += coverMissSamples.map { "  " + $0 }.joined(separator: "\n") + "\n"
        }
        if !coverMissSamplesSynthetic.isEmpty {
            out += "\n【拿不到封面地址的卡（自检自造样本 · 前 3 条，非缺陷）】\n"
            out += coverMissSamplesSynthetic.map { "  " + $0 }.joined(separator: "\n") + "\n"
        }
        out += "\n【片库】总 \(store.items.count) 条 · 收藏 \(store.favorites.count) · 看过 \(store.history.count)\n"
        // 留痕尾巴：卡顿到底花在哪一步，光看「几次 >300ms」看不出来。
        // 这里挑出带毫秒数 / 导入 / 建片单 / 预热的那几行，用户点「复制结果」就能发回来。
        if let tail = Self.traceTail(), !tail.isEmpty {
            out += "\n【留痕（关键步）】\n" + tail + "\n"
        }

        // 别让报告看着像「什么都查了」：有些事本来就没有数字可算，早点说清楚，
        // 用户就不用猜「这条没报是不是没问题」。
        let noSample = geoDict.allSatisfy { (($0["withImage"] as? Int) ?? 0) == 0 }
        if noSample {
            out += "\n【封面几何这一轮没样本】\n"
            out += "  磁盘里一张封面都没有 —— 先在各个专区各滑一屏，再回来跑一次；\n"
            out += "  不然只能量到「有没有封面地址」，量不到「裁掉多少 / 会不会糊」。\n"
        }
        out += "\n【这份报告能查 / 查不到】\n"
        out += "  能查：切区耗时与分段占比、卡顿卡在哪一步、各区条数与去重前后、\n"
        out += "        封面裁掉多少 / 会不会糊 / 拿不到地址的几张、取图成败与失败原因\n"
        out += "  查不到：颜色饱和度、间距排版、字号、弹窗有没有挡住按钮、四向旋转后的版面、\n"
        out += "        字幕位置 —— 这几项没有数字可算，要截图\n"

        // 4.439：磁力库「设备抓到 → 送回中转站 → 别的端合并」这一层的本机往返检查
        let mgShare = Self.magnetShareCheck()
        out += "\n【磁力库跨端共享】\n"
        out += "  条目回写再解回来一致 \(mgShare["roundTrip"] as? Int ?? 0)/1"
            + " · 脏数据挡住 \(mgShare["clean"] as? Int ?? 0)/1\n"

        // 4.451：磁力库补空档 —— 一轮只进 8 帖，缺口十来天要一轮轮往前挪，中间不能留洞
        let mgGap = Self.magnetGapCheck()
        out += "\n【磁力库补空档】\n"
        out += "  缺口一轮轮补齐 \(mgGap["done"] as? Int ?? 0)/1"
            + " · 中间没漏天 \((mgGap["holes"] as? Int ?? 9) == 0 ? 1 : 0)/1"
            + " · 用了 \(mgGap["rounds"] as? Int ?? 0) 轮\n"

        // 4.452：位表小缺口不该走分块长路。
        // 现场：25093 条的表只因片单换了一两条 id 就判「没建全」，160 条一块 + 45ms 让路
        // → 7 秒多里每切一区都在现算。这里直接量那条判定本身。
        let maskGap = Self.maskGapCheck()
        out += "\n【位表小缺口】\n"
        out += "  只差几条 → 当场补齐 \(maskGap["fast"] as? Int ?? 0)/1"
            + " · 缺口大 → 仍走分块 \(maskGap["chunked"] as? Int ?? 0)/1\n"

        // 4.446：LTXDA 合集排序 / 去重（新片排最前 · 合并后时间不丢）
        let ltxOrder = Self.ltxdaOrderCheck(store)
        out += "\n【LTXDA 排序与去重】\n"
        out += "  新片排最前 \(ltxOrder["top"] as? Int ?? 0)/1"
            + " · 去重后时间保留 \(ltxOrder["merged"] as? Int ?? 0)/1\n"

        let report: [String: Any] = [
            "version": Self.versionText,
            "device": UIDevice.current.model,
            "ramGB": Int(NVDevice.ram / 1_073_741_824),
            "compact": NVDevice.compact,
            "reason": reason,
            "startedAt": ISO8601DateFormatter().string(from: began),
            "seconds": Int(Date().timeIntervalSince(began)),
            "items": store.items.count,
            "prep": prep.map { ["step": $0.0, "ms": $0.1] },
            "stalls": stalls.map { ["ms": Int($0.ms.rounded()), "at": (($0.at * 10).rounded() / 10),
                                    "zone": $0.zone, "stage": $0.stage,
                                    "stageHeldMs": Int($0.heldMS.rounded()),
                                    "background": $0.background] as [String: Any] },
            "zones": zones,
            "verdict": verdict,
            "frameProbe": NVFrameProbe.shared.dict(),
            "geometry": geoDict,
            "mask": ["rows": mask.rows, "total": store.items.count,
                     "finished": mask.finished, "hasCatalog": mask.hasCatalog],
            "images": ["hits": img.hits,
                       "misses": img.misses,
                       "lastFail": img.lastFail,
                       "kinds": Dictionary(uniqueKeysWithValues: img.kinds.map { ($0.0, $0.1) })],
            "frames": CloudFrameQueue.shared.statsLine,
            "magnetShare": mgShare,
            "magnetGap": mgGap,
            "maskGap": maskGap,
            "ltxdaOrder": ltxOrder,
            "text": out
        ]
        Self.writeJSON(report)
        text = out
        lastRun = Date()
        running = false
        tourDone = true
        NVSelfCheckProbe.shared.stop()
        NSLog("NVSELFCHECK done · %d 秒 · 卡顿 %d 次", Int(Date().timeIntervalSince(began)), stalls.count)
        NVTrace.mark("selfcheck", "跑了 \(Int(Date().timeIntervalSince(began))) 秒 · 卡顿 \(stalls.count) 次")
    }

    // MARK: - 落盘

    static var reportFile: URL? {
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        return dir.appendingPathComponent("nv-selfcheck.json")
    }

    /// 4.439：磁力库跨端共享（设备抓 → 中转站 → 别的端合并）的往返自检。
    ///
    /// 纯本机、不联网：一条条目回写成 json 再解回来字段不丢；
    /// 没有 magnet: 的脏条目要被 `MagnetIngest.isClean` 挡在外面。
    private static func magnetShareCheck() -> [String: Any] {
        var d: [String: Any] = [
            "id": "123456", "num": "ABC-123", "name": "测试片名", "display": "测试片名",
            "studio": "LTX", "actress": "", "size": "1.2GB", "mb": 1228.0,
            "censored": "", "seed": "", "tools": "",
            "date": "2026-12-17 09:00:00", "day": "2026-12-17",
            "magnet": "magnet:?xt=urn:btih:" + String(repeating: "a", count: 40),
            "region": "jp", "imgN": 0, "fallback": "", "url": ""
        ]
        var round = 0
        if let a = MagnetItem(json: d), let b = MagnetItem(json: a.jsonDict) {
            if b.id == a.id, b.num == a.num, b.name == a.name, b.magnet == a.magnet,
               b.day == a.day, b.region == a.region, b.mb == a.mb, b.imgN == a.imgN {
                round = 1
            }
        }
        d["magnet"] = "https://example.com/not-a-magnet"
        var clean = 0
        if let bad = MagnetItem(json: d), !MagnetIngest.isClean(bad) { clean = 1 }
        return ["roundTrip": round, "clean": clean]
    }

    /// 4.446：LTXDA 合集「新片排最前 + 去重不吞时间」这两条的本机断言。
    ///
    /// 用户连着几版报的还是「新加入的片子压根没进来」，4.445 改的是排序用的字段
    /// （115 给的 `upt` 是原上传时间，合集里大半是转存来的旧时间戳）和去重合并时的时间。
    /// 这两条只有真机数据能看，所以这里拿合成样本走同一段生产代码：
    ///   ① 一条 115 时间是 2020 年、但本机这次才第一次扫到的片，必须排到最前；
    ///   ② 同番号一条老卡 + 一条今天丢进来的，并成一张卡后时间要是今天那个。
    /// 4.451：磁力库补空档的进度推进（纯算法，不碰网络）。
    ///
    /// 现场背景：站上那份 `nv-magnets.json` 停在 12-07，设备自己补；一轮只进 8 帖，
    /// 缺口十来天要好几轮才补齐。以前取的是「最新 8 帖」、进度却推到最新那天 ——
    /// 中间那几天被永久跳过，报告里还写着「已追平」。
    /// 这里造 6 天 × 3 帖 = 18 帖，一轮 8 帖，量两件事：
    ///   ① 能走到 today（不是卡在半路）
    ///   ② 任何一步的 floor 之前，没有哪条帖没被处理过（中间不留洞）
    private static func magnetGapCheck() -> [String: Any] {
        let days = (8...13).map { String(format: "2026-12-%02d", $0) }
        var posts: [(tid: String, day: String)] = []
        for d in days {
            for i in 0..<3 { posts.append((tid: "t\(d)-\(i)", day: d)) }
        }
        let today = "2026-12-14"
        var floor = "2026-12-07"
        var handled = Set<String>()
        var holes = 0
        var rounds = 0
        while floor < today && rounds < 8 {
            rounds += 1
            let pending = posts.filter { $0.day > floor }.sorted { $0.day < $1.day }
            for p in pending.prefix(8) { handled.insert(p.tid) }
            floor = MagnetLibrary.advancedFloor(floor: floor, picked: pending,
                                                handled: handled, reachedFloor: true, today: today)
            if posts.contains(where: { $0.day <= floor && !handled.contains($0.tid) }) { holes += 1 }
        }
        return ["done": floor >= today ? 1 : 0, "holes": holes, "rounds": rounds]
    }

    /// 位表「缺口很小就当场补齐」这条判定的自检。
    ///
    /// 两万五千条的库缺 2 条（片单换了一两条 id）必须走快通道；
    /// 缺 2400 条（真·刚扫进一大批）必须老老实实分块，别一口气把主线程的 CPU 抢光。
    private static func maskGapCheck() -> [String: Any] {
        let fast = VideoItem.smallGapFastPath(missing: 2, total: 25_093) ? 1 : 0
        let chunked = VideoItem.smallGapFastPath(missing: 2_400, total: 25_093) ? 0 : 1
        let small = (VideoItem.smallGapFastPath(missing: 12, total: 1_432) ? 1 : 0)
            * (VideoItem.smallGapFastPath(missing: 400, total: 1_432) ? 0 : 1)
        return ["fast": fast * small, "chunked": chunked]
    }

    private static func ltxdaOrderCheck(_ store: AppStore) -> [String: Any] {
        let now = Int(Date().timeIntervalSince1970)
        let old = 1_600_000_000
        func make(_ id: String, _ code: String, _ title: String,
                  added: Int, seen: Int) -> VideoItem? {
            VideoItem(json: ["id": id, "title": title, "fname": title + ".mp4",
                             "code": code, "added": added, "seen": seen])
        }
        var top = 0
        if let stale = make("sc-old", "AAA-001", "AAA-001", added: old, seen: 0),
           let fresh = make("sc-new", "BBB-002", "BBB-002", added: old + 86400, seen: now) {
            let ordered = store.selfCheckOrderThenDedupe([stale, fresh]).ordered
            if ordered.first?.id == "sc-new" { top = 1 }
        }
        var merged = 0
        if let oldCard = make("sc-keep", "CCC-003", "CCC-003 4K", added: old, seen: old + 1),
           let newCard = make("sc-drop", "CCC-003", "CCC-003 LTX", added: old, seen: now) {
            let ded = store.selfCheckOrderThenDedupe([oldCard, newCard]).deduped
            if ded.count == 1, ded[0].firstSeen >= now, ded[0].addedAt >= old { merged = 1 }
        }
        return ["top": top, "merged": merged]
    }

    private static func writeJSON(_ obj: [String: Any]) {
        guard let url = reportFile,
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]) else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }

    /// 给一个 await 套上上限：到点就放行，别让自检卡在某一个网络请求上。
    ///
    /// 只用于自检里那些「有最好、没有也能继续」的准备工作（片墙索引之类）。
    static func withTimeout(seconds: Double, _ work: @escaping () async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await work() }
            group.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            await group.next()
            group.cancelAll()
        }
    }

    /// 跑到一半就先写一份：让「卡住了」也能留下证据。
    private static func writePartial(version: String, began: Date,
                                     zones: [[String: Any]], lines: [String],
                                     stalls: [NVStallHit],
                                     items: Int, prep: [(String, Int)]) {
        let slow = stalls.sorted { $0.ms > $1.ms }.prefix(5)
        let stallText = slow.isEmpty ? "暂无超过 300ms 的卡顿"
            : slow.map { hit -> String in
                var s = String(format: "%.0fms@%.1fs", hit.ms, hit.at)
                if !hit.zone.isEmpty { s += "（\(hit.zone)）" }
                if hit.stage != "-" && !hit.stage.isEmpty {
                    s += " ← \(hit.stage)"
                    if hit.heldMS > 300 {
                        s += "·已 \(Int(hit.heldMS.rounded()))ms"
                    } else if hit.ms > 2000 {
                        s += "（这一段本身没耗时，是别的活按住的主线程）"
                    }
                } else {
                    s += " ← 无打点"
                }
                if hit.background != "-" && !hit.background.isEmpty {
                    s += " · 此时后台：\(hit.background)"
                }
                return s
            }.joined(separator: "、")
        var out = ""
        out += "夜匣自检 · \(version)（进行中）\n"
        out += "触发 · \(dateText(began)) · 已跑 \(Int(Date().timeIntervalSince(began))) 秒\n"
        if !prep.isEmpty {
            out += "\n【准备阶段】" + prep.map { "\($0.0) \($0.1)ms" }.joined(separator: " · ") + "\n"
            // 4.374/424：把「等预热等了多久」说清楚。
            // 423 的报告之所以自相矛盾（Jasna 2589ms 而别的区 90ms），
            // 就是因为开量的时候表还没建全，量的是兜底路径。这一版先等完再量，
            // 等的时间写在这儿，读报告的人才知道这批数字是「预热跑完之后」的。
            if let w = prep.first(where: { $0.0 == "等预热" }), w.1 >= 3000 {
                out += "  （开机预热 \(w.1 / 1000) 秒才把位图表和厂牌缓存备齐；这之前切区走的是逐条现算的兜底路，"
                out += "下面各区的数字是备齐之后量的）\n"
            }
            // 冷缓存那句在跑完的主报告里判定（这里只写准备了多久）。
        }
        out += "\n【主线程卡顿】\(stalls.count) 次 > 300ms\n  \(stallText)\n"
        if let fg = Self.foregroundNote() { out += "  \(fg)\n" }
        out += "\n【各专区】\n" + lines.map { "  " + $0 }.joined(separator: "\n") + "\n"
        out += "\n【片库】总 \(items) 条\n"
        out += "\n（这份是跑到一半先落盘的：后面那个区卡住了 / 挂了，数据只到这里）\n"
        let report: [String: Any] = [
            "version": version,
            "partial": true,
            "startedAt": ISO8601DateFormatter().string(from: began),
            "seconds": Int(Date().timeIntervalSince(began)),
            "items": items,
            "prep": prep.map { ["step": $0.0, "ms": $0.1] },
            "stalls": stalls.map { ["ms": Int($0.ms.rounded()), "at": (($0.at * 10).rounded() / 10),
                                    "zone": $0.zone, "stage": $0.stage,
                                    "stageHeldMs": Int($0.heldMS.rounded()),
                                    "background": $0.background] as [String: Any] },
            "zones": zones,
            "text": out
        ]
        writeJSON(report)
    }

    static var versionText: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v)(\(b))"
    }

    /// 4.468：片种 / 原档判据自测。
    ///
    /// 这两条判据判错**不会崩**，只会让片进错区 —— 用户就是这么发现的：
    /// 一部 Vixen 的欧美片被「送 115」进了「LTX 与 LADA 无码破解合集」。
    /// 云端自检只跑界面和耗时，这类「算法判错但程序不报错」的事一条都抓不到，
    /// 所以这里拿几条定点样本自己验一遍，对不上就直接写进报告。
    static func rulesSelfCheck() -> [String] {
        var bad: [String] = []
        let regionCases: [(String, String)] = [
            ("[中文字幕]Vixen.26.12.08.Zofia.Dao 海景别墅奢靡的海风吹起了两个平凡人的欲望[自译征用]", "west"),
            ("《顿悟》Deeper.26.09.12.Lily.Phillips.And.Melztube.1080p", "west"),
            ("Blacked 23.10.14 Bonni Gee 1080P", "west"),
            ("[自译征用] Tushy.26.01.02.Jane.Doe.4K", "west"),
            ("SSIS-724 4K60FPS", "jp"),
            ("中文字幕 人妻の浮気 ADN-732", "jp"),
            ("01人鬼情.1993.4K修复.HD国语中字", "jp"),
        ]
        for (t, want) in regionCases {
            let got = MagnetLibrary.regionForTitle(t)
            if got != want { bad.append("片种·\(want) 判成 \(got)：\(t)") }
        }
        let censoredCases: [(String, Bool)] = [
            // 有码原档：只有 `.restored` / 画质标记 / 光秃秃一个番号
            ("CAWD-538_4K.restored.mp4", true),
            ("SSIS-724-4K60FPS.restored.mp4", true),
            ("PRED-465_4K.restored.mp4", true),
            ("SSIS-001.mp4", true),
            // 真破解 / 真无码：一个都不许挡住
            ("SSIS-001-UC.mp4", false),
            ("SSIS-724-4K60FPS-U.mp4", false),
            ("IPX-3271080P_000@BVPP^WM_iris2.mp4", false),
            ("259LUXU-1054_000@BVPP^WM.mp4", false),
            ("FC2-PPV-4591021.mp4", false),
            ("1pondo_080616_355.mp4", false),
            ("www.98t.la@SSIS-001 无码破解.mp4", false),
            // 欧美片 / 认不出番号的：不当原档
            ("Vixen.26.12.08.Zofia.Dao.4k.mp4", false),
        ]
        for (n, want) in censoredCases {
            let got = VideoItem.isCensoredJpName(n)
            if got != want { bad.append("原档·应\(want ? "挡" : "留") 却\(got ? "挡了" : "放进来了")：\(n)") }
        }
        var out = ["## 片种 / 原档判据（4.468）"]
        if bad.isEmpty {
            out.append("片种 \(regionCases.count) 条、原档 \(censoredCases.count) 条，全部判对")
        } else {
            out.append("判错 \(bad.count) 条")
            for b in bad { out.append("    " + b) }
        }
        return out
    }

    /// 这条是不是自检自己灌进去的样本（不是用户盘里的真片）。
    ///
    /// 云端的模拟器没有 115 登录，片库要能测就得自己造一批：索菲娅 6 部、
    /// LTXDA/中文合集从真番号复制出来的那些、还有（没真清单时的）基础样本。
    /// 这些片子世界不存在，官方当然没有封面 —— 它们拿不到封面地址是**预期**，
    /// 混进「N 张卡拿不到封面地址」里会把真缺口淹掉。
    static func isSyntheticSeed(_ id: String) -> Bool {
        id.hasPrefix("simsophia") || id.hasPrefix("simltxda")
        || id.hasPrefix("simeutvb") || id.hasPrefix("simbase")
    }

    private static func dateText(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f.string(from: d)
    }

    /// 留痕里「跟卡顿有关」的最后几十行：建片单、预热、导入、卡顿打点都带 ms。
    private static func traceTail(limit: Int = 24) -> String? {
        guard let url = NVTrace.fileURL,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let keys = ["ms", "import", "rebuild", "warm", "stall", "launch", "feed", "seed",
                    // 4.376/426：启动那几段（init / 首帧 / 真界面 / 片墙首建）也要进来 ——
                    // 425 的 13.45 秒就是因为这几行被过滤掉了，报告里只剩一个总数。
                    "boot-"]
        let picked = text.split(separator: "\n")
            .map(String.init)
            .filter { line in keys.contains { line.lowercased().contains($0) } }
        guard !picked.isEmpty else { return nil }
        return picked.suffix(limit).map { "  " + $0 }.joined(separator: "\n")
    }

    // MARK: - 4.459：这份报告里的卡顿到底算不算数

    /// 「自检期间 App 有没有离开过前台」。
    ///
    /// 为什么非要有这一行：主线程探针是个 `Timer`，挂在主 runloop 上。
    /// App 一被切到后台 / 锁屏 / 被系统挂起，runloop 一起停，回来时那一拍的
    /// 「迟到」等于整段离开的时间 —— 它会原样记成「界面卡了 31 秒」。
    ///
    /// 12-18 那份 91 秒的报告里最狠的两条就是这么来的：
    ///   31598ms（Sophia Locke） / 29878ms（压测）
    /// 而同一份报告上明写着「列表重算：开机到现在 1 次 · 共 0ms」——
    /// 列表压根没重算过，那两个 30 秒不可能是它。
    ///
    /// 所以这份报告必须先说清：这些卡顿是在前台量的，还是把离开的时间也算进去了。
    static func foregroundNote() -> String? {
        let w = NVStallWatcher.shared
        if w.awayCount == 0 {
            return "界面前台：自检全程在前台 —— 上面这些卡顿都是界面真卡，照它改就对了"
        }
        let secs = Int(w.awaySeconds.rounded())
        return "界面前台：中途离开前台 \(w.awayCount) 次 · 共 \(secs) 秒"
            + " —— 那段时间主线程本来就不跑，已经从卡顿里剔掉，不算界面卡"
    }
}


/// 一次主线程卡顿。
///
/// 只记「卡了多久、在哪个区」不够 —— 4.369 那轮就是靠人从别的数字倒推才找出
/// 「表没建起来」这件事。`stage` 是卡住那一刻主线程**正在做的那一步**
/// （由 NVStage 在贵函数入口打点），`heldMS` 是进这一步之后已经过了多久。
struct NVStallHit {
    let ms: Double
    let at: Double
    let zone: String
    let stage: String
    let heldMS: Double
    /// 卡住那一刻后台在跑什么（4.374/424）。空 / "-" = 后台没活。
    let background: String
}

/// 主线程卡顿探针。
///
/// 一个 100ms 的定时器挂在主 runloop 的 common 模式上（滚动时也走）。
/// 它本来就该 100ms 一次，晚到多少就是主线程被占住多久 —— 超过 300ms 记一笔。
/// 单独一个类、不挂 MainActor：定时器闭包里只碰自己的字段，不碰任何 UI 状态。
final class NVStallWatcher {
    static let shared = NVStallWatcher()

    private(set) var stalls: [NVStallHit] = []
    /// 自检正在量哪个区：卡顿记下来时带上它，报告里才分得清是谁按住的
    var currentZone: String = ""
    private var timer: Timer?
    private var lastTick: CFAbsoluteTime = 0
    private(set) var startedAt: CFAbsoluteTime = 0

    // MARK: - 4.459：App 不在前台的那一段，不是「界面卡顿」
    //
    // 12-18 那份 91 秒自检里有两条 30 秒级的「卡顿」：
    //   `31598ms@40.7s（Sophia Locke） ← 切区 Sophia Locke·已 27907ms`
    //   `29878ms@85.3s（压测） ← 列表·其它·已 30322ms`
    // 而同一份报告里「列表重算：开机到现在 1 次 · 共 0ms」—— 列表压根没重算过。
    //
    // 主线程探针是个 Timer，挂在主 runloop 上。**App 被切到后台、锁屏、被系统挂起，
    // runloop 一起停**，回来时第一次 tick 的「迟到」就是整段离开的时间。
    // 它被原样记成「界面卡了 31 秒」，然后我们就照这个数去改代码 —— 连着好几版
    // 都在追一个不存在的东西。
    //
    // 现在把这两件事分开：离开前台的时长单独统计，报告里单列一行；
    // 只统计**真在前台**时主线程被按住的时间。
    private(set) var awayCount = 0
    private(set) var awaySeconds: Double = 0
    private var isForeground = true
    private var awayAt: CFAbsoluteTime = 0
    private var appObservers: [NSObjectProtocol] = []

    /// 卡顿探针醒来时会问这一句：最近 `sec` 秒里主线程被按住过吗。
    /// 预热那条后台链用它决定「要不要多歇一会儿，把 CPU 让给手指」。
    private var lastStallCF: CFAbsoluteTime = 0
    private let lastStallLock = NSLock()

    func recentStall(within sec: Double) -> Bool {
        lastStallLock.lock(); defer { lastStallLock.unlock() }
        return lastStallCF > 0 && CFAbsoluteTimeGetCurrent() - lastStallCF <= sec
    }

    private func noteStallAt(_ t: CFAbsoluteTime) {
        lastStallLock.lock()
        lastStallCF = t
        lastStallLock.unlock()
    }

    private func watchAppState() {
        guard appObservers.isEmpty else { return }
        let c = NotificationCenter.default
        // 队列给 .main：这两个通知本来就在主线程发，别在别的线程上改状态。
        appObservers.append(c.addObserver(forName: UIApplication.willResignActiveNotification,
                                          object: nil, queue: .main) { [weak self] _ in
            guard let self, self.isForeground else { return }
            self.isForeground = false
            self.awayAt = CFAbsoluteTimeGetCurrent()
        })
        appObservers.append(c.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                          object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.isForeground else { return }
            let now = CFAbsoluteTimeGetCurrent()
            if self.awayAt > 0 {
                self.awaySeconds += now - self.awayAt
                self.awayCount += 1
            }
            self.awayAt = 0
            self.isForeground = true
            // **关键**：把秒表就地按到「现在」。不重置的话，回来那一拍的「迟到」
            // 正好等于离开的那几分钟，又会被记成一次巨型卡顿。
            self.lastTick = now
        })
    }

    func start() {
        timer?.invalidate()
        stalls.removeAll()
        startedAt = CFAbsoluteTimeGetCurrent()
        lastTick = startedAt
        awayCount = 0
        awaySeconds = 0
        awayAt = 0
        isForeground = (UIApplication.shared.applicationState != .background)
        watchAppState()
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = CFAbsoluteTimeGetCurrent()
            let late = (now - self.lastTick - 0.1) * 1000
            // 不在前台、或者刚回来那一拍：整段离开时间不算界面卡顿。
            if late > 300, self.isForeground {
                self.noteStallAt(now)
                let spot = NVStage.current()
                let bg = NVStage.backgroundNow()
                let dec = ImageStore.decodeBusy
                // 4.379/429：卡住那一刻正在解几张封面。
                // 428 那一笔 5282ms 全记在「自检·封面采样」名下，可采样本身只算了 120ms，
                // 真正的花销如果是这一屏在读盘解码，这个数会直接把话说明白。
                let note: String
                if dec <= 0 { note = bg }
                else if bg == "-" || bg.isEmpty { note = "封面解码中 \(dec)" }
                else { note = bg + " · 封面解码中 \(dec)" }
                self.stalls.append(NVStallHit(ms: late,
                                              at: now - self.startedAt,
                                              zone: self.currentZone,
                                              stage: spot.name,
                                              heldMS: spot.heldMS,
                                              background: note))
            }
            self.lastTick = now
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }
}


#if targetEnvironment(simulator)
/// 自检样本的「最后一次非空快照」。
///
/// 为什么要留这一份：模拟器里没有 115 登录，主片单是灌进去的样本；后台有一次重建
/// 会把片单落地成 0 条，于是自检切到某个区时读到 0 部 — 报告就成了「jasna/ltx/115 库 0 条」，
/// 连着几轮都是这个红字，跟归区逻辑一点关系都没有。现在灌的时候顺手存一份，
/// 主片单被刷空时用这份补回去，自检量的才是真的界面。
enum NVSampleCache {
    static var items: [VideoItem] = []
}
#endif

#if targetEnvironment(simulator)
extension AppStore {
    /// 只给模拟器自检用：把包里那份真实 115 片单灌进 115 库，再走**真实**那条
    /// 「扫盘 → 打标 → 归类 → 去重」的路建成主片单。
    ///
    /// 上一轮这里是直接拼 `[VideoItem]`、标签手写，等于绕过了全部真逻辑：
    /// 专区数、封面命中、番号全都不代表用户装上的样子。现在改成写 115 节点。
    func nvInjectSampleLibrary() {
        // 两个都可能被别处冲掉：模拟器里没有 115 登录，后台有一次重建把 sources
        // 收成空，就会把片单落成 0 条（371 报告里「总 0」就是这么来的）。
        // 这里按「源」和「结果」各查一遍，缺哪个补哪个。
        if CloudLibrary.shared.nodes.isEmpty { CloudLibrary.shared.nvSeedFromBundle() }
        let src = CloudLibrary.shared.videoItems
        if !src.isEmpty { NVSampleCache.items = src }
        guard items.isEmpty else { return }
        // 片单被后台重建刷空的那一刻，`videoItems` 也是空的 —— 这时用上一份非空快照补回去，
        // 别把「0 条」当成真实结果灌进来（那正是自检里那几个 0 的来源）。
        let use = src.isEmpty ? NVSampleCache.items : src
        guard !use.isEmpty else { return }
        items = use
        NVTrace.mark("selfcheck-sample", "灌了 \(items.count) 条")

        // 真机上这份「认厂牌 / 判 4K / 算去重键」的重活是在 mergeAll（后台）预热的，
        // 自检这里也照同一个节奏跑一遍，否则量出来的切区耗时会把
        // 后台本来该干的活算到主线程头上，越量越难看。
        // 4.372/422：跟自检主体一样，只推**同一条**分块预热，不再另起一份同步的。
        let snapshot = items
        VideoItem.warmFactsInBackground(snapshot)
    }
}
#endif


/// 分段计时：只给自检看，平时一行都不打印。
/// 富余的地方在于它能把「切一个区 1.5 秒」拆成「筛 200ms / 排序 300ms / 去重 900ms」，
/// 不用再猜是哪一步贵。
enum NVPerf {
    private static let lock = NSLock()
    private static var acc: [String: Double] = [:]
    private static var cnt: [String: Int] = [:]

    static func add(_ k: String, _ ms: Double) {
        lock.lock()
        acc[k, default: 0] += ms
        cnt[k, default: 0] += 1
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        acc.removeAll()
        cnt.removeAll()
        lock.unlock()
    }

    static var line: String {
        lock.lock()
        defer { lock.unlock() }
        let top = acc.sorted { $0.value > $1.value }.prefix(6)
        if top.isEmpty { return "" }
        return top.map { "\($0.key) \(Int($0.value.rounded()))ms×\(cnt[$0.key] ?? 0)" }
                  .joined(separator: " · ")
    }

    /// 这一区最贵的那一段 + 它占这一区总耗时的几成。
    /// 「Jasna 列表 4914ms」这种数字看不出该修哪，得知道里面 4699ms 是「分区筛选」。
    static var topSegment: (key: String, ms: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard let m = acc.max(by: { $0.value < $1.value }) else { return ("", 0) }
        return (m.key, m.value)
    }

    static var totalMS: Double {
        lock.lock()
        defer { lock.unlock() }
        return acc.values.reduce(0, +)
    }
}

// MARK: - 2.4 万条压测（4.424）

/// 为什么单开一层：自检样本只有一千四百多条，而用户库是两万四千多条。
/// 在小库上「卡顿 0 次」说明不了什么 —— 用户报的每一次卡死都是在大库上。
///
/// 这一段造一份**同样规模、同样配比**的库（日系 60% / 国产 25% / 欧美 15%，
/// 标签和真实扫盘那一套一致），然后把界面上最常按的几下逐个按一遍：
/// 切区、分类条数数、筛选条重绘、点「诊断」。
/// 判据只有一条：**这段期间主线程最长一次卡顿 < 500ms**。
/// 超了就说明还有整库级的活压在主线程上，不能出包。
@MainActor
extension NVSelfCheck {
    func runStress24k(store: AppStore) async -> [String] {
        let backup = store.items
        // 4.460：压测前把盘上那两份缓存（位表 + 厂牌）拍一张快照 —— 压测收尾会把它们
        // 清掉，上一版就是「清掉 → 只等 4 秒重跑 → 没跑完也没存上」，用户下次开机
        // 厂牌缓存没了、25134 条从头算，报告里写着「等预热 80919ms」。
        let stateBackup = VideoItem.snapshotForStress(backup)
        // 4.467：从现在起解析过的片名都记一笔，收尾只摘这些（真片名一条都不动）
        WesternScene.beginStress()
        var list: [VideoItem] = []
        list.reserveCapacity(24_000)
        for n in 0..<24_000 {
            let bucket = n % 100
            var j: [String: Any] = [:]
            j["id"] = "stress-\(n)"
            j["date"] = "2026-12-\(String(format: "%02d", (n % 9) + 1))"
            j["source"] = n % 3 == 0 ? "115" : "site"
            if bucket < 60 {
                // 日系带番号（LTX 那批）：真机上占大头，也是「日系不进欧美区」那条的入口
                let code = String(format: "JUQ-%03d", n % 900 + 100)
                j["code"] = code
                j["title"] = "\(code) テスト\(n)"
                j["fname"] = "\(code).mp4"
                j["tags"] = ["无码破解", "LTX无码破解", "115·LTX"]
                j["res"] = n % 4 == 0 ? "4K" : "1080P"
            } else if bucket < 85 {
                // 国产剧集：没有番号、汉字为主
                j["code"] = ""
                j["title"] = String(format: "%02d人鬼情第%d集", n % 30 + 1, n % 20 + 1)
                j["fname"] = "www.98T.la@\(j["title"] as! String).ts"
                j["tags"] = ["国产", "115·无码破解"]
                j["res"] = "1080P"
            } else {
                // 欧美：厂牌 + 日期 + 演员名，带 115 欧美标
                let name = "Blacked.24.01.\(String(format: "%02d", n % 28 + 1)).Jane Doe \(n)"
                j["code"] = ""
                j["title"] = name
                j["fname"] = name + ".4K.mp4"
                j["tags"] = ["欧美", "115·欧美", "4K"]
                j["res"] = "4K"
            }
            j["cover"] = ""
            j["play"] = ""
            j["embed"] = ""
            j["label"] = ""
            j["dur"] = 0
            j["page"] = ""
            j["actress"] = bucket < 60 ? "テスト女優\(n % 200)" : "Jane Doe"
            j["actressAll"] = [String]()
            j["size"] = 0
            if let it = VideoItem(json: j) { list.append(it) }
        }

        var out: [String] = []
        guard list.count > 20_000 else {
            out.append("压测：样本没造出来（\(list.count) 条），跳过")
            return out
        }

        var t = CFAbsoluteTimeGetCurrent()
        store.items = list
        let injectMS = (CFAbsoluteTimeGetCurrent() - t) * 1000
        // 预热照真机那条路走（后台分块），这里不催它。
        VideoItem.warmFactsInBackground(list)
        // 等它把位图表建完 —— 真机上用户也会等这一下
        var waited = 0
        while !VideoItem.maskStats.complete, waited < 40 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            waited += 1
        }
        let maskRows = VideoItem.maskStats.rows
        let maskDone = VideoItem.maskStats.complete

        /// 每一个动作量两个数：这一段本身花了多久、期间主线程最长卡了多久。
        func probe(_ name: String, _ body: () -> Void) -> (name: String, ms: Double, stall: Double) {
            let before = NVStallWatcher.shared.stalls.count
            let t0 = CFAbsoluteTimeGetCurrent()
            body()
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            let hits = NVStallWatcher.shared.stalls.dropFirst(before)
            return (name, ms, hits.map { $0.ms }.max() ?? 0)
        }

        var rows: [(name: String, ms: Double, stall: Double)] = []
        rows.append(probe("灌片单") { store.items = list })
        // 4.484：**全区、且在真实规模上。**
        // 以前这里只按 5 个区（欧美TVB / Jasna / 115 库 / 卡卡 / MissAV），
        // 用户说的「全区都卡」里剩下的二十几个区在 2.4 万条上压根没被试过。
        // 现在走 allCases：每个区在整库规模下切一次，同时量「墙钟 / 主线程卡 / 掉帧」。
        var frameRows: [(name: String, stat: NVFrameProbe.Stat)] = []
        NVFrameProbe.shared.beginZone("压测")
        for cat in VaultCategory.allCases {
            NVFrameProbe.shared.beginZone("压测·\(cat.title)")
            rows.append(probe("切区·\(cat.title)") {
                store.category = cat
                _ = store.visibleList
            })
            // 切过去之后让界面真画一屏：掉帧只在这一段里看得出来
            try? await Task.sleep(nanoseconds: 200_000_000)
            frameRows.append((name: cat.title,
                              stat: NVFrameProbe.shared.summary(zone: "压测·\(cat.title)")))
            NVFrameProbe.shared.endZone()
        }
        rows.append(probe("分类条计数") {
            for c in VaultCategory.allCases { _ = store.count(for: c) }
        })
        rows.append(probe("筛选条") {
            _ = store.studiosInLibrary
            _ = store.actressesInLibrary
            _ = store.hasItemsInCategory
        })

        // 分类计数是后台算的：等它算完再报一次「读的时候花多久」
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        rows.append(probe("分类条计数（算好后再读）") {
            for c in VaultCategory.allCases { _ = store.count(for: c) }
        })

        let d0 = CFAbsoluteTimeGetCurrent()
        let beforeD = NVStallWatcher.shared.stalls.count
        _ = await ZoneDiag.report(category: .eutvb, items: store.items,
                                  favorites: store.favorites, shown: store.count(for: .eutvb),
                                  listCount: store.visibleList.count)
        let diagMS = (CFAbsoluteTimeGetCurrent() - d0) * 1000
        let diagStall = NVStallWatcher.shared.stalls.dropFirst(beforeD).map { $0.ms }.max() ?? 0
        rows.append(("点诊断", diagMS, diagStall))

        let worst = rows.map { max($0.ms, $0.stall) }.max() ?? 0
        // 4.483：**判据只看用户真会做的动作**（切区 / 数分类条 / 筛选条 / 点诊断）。
        //
        // 「灌片单」那一步是压测自己把整库两万四千条换掉 —— 等于把「开机重建那一下」
        // 搬进压测里来量。真机上它发生在启动（另一道门槛），不该拿来判「这版能不能发」；
        // 混在一起判，报告上写的就不是「用户点一下卡多久」，而是「压测自己有多重」。
        // 它仍然照常量、照常写出来，只是标成「不计入判定」。
        let judged = rows.filter { $0.name != "灌片单" }
        let worstStall = judged.map { $0.stall }.max() ?? 0
        let injectStall = rows.first(where: { $0.name == "灌片单" })?.stall ?? 0
        out.append("")
        out.append("【2.4 万条压测】\(list.count) 条 · 位图表 \(maskRows) 行"
                   + (maskDone ? "（建全）" : "（没建全，等了 \(waited * 250)ms）")
                   + " · 灌片单 \(Int(injectMS.rounded()))ms")
        for r in rows {
            var stallNote = r.stall > 300 ? " · 其中主线程卡 \(Int(r.stall.rounded()))ms" : ""
            if r.name == "灌片单" { stallNote += "（整库替换，等于开机那一下，不计入判定）" }
            out.append("    \(r.name)：\(Int(r.ms.rounded()))ms\(stallNote)")
        }
        if injectStall > 300 {
            out.append("    灌片单那次主线程卡 \(Int(injectStall.rounded()))ms：不计入判定，"
                       + "但它对应真机开机重建，另有门槛，报告里照旧留数")
        }
        out.append(worstStall < 500
                   ? "    判定：通过（主线程最长一次卡顿 \(Int(worstStall.rounded()))ms < 500ms）"
                   : "    判定：**不通过**（主线程最长一次卡顿 \(Int(worstStall.rounded()))ms ≥ 500ms，这版不能发）")

        // 4.484：**帧级判定。** 主线程只要没被按住 300ms，上面那条永远「通过」——
        // 可用户手上是「划一下顿一下」。这里按 50~100ms 的掉帧判：
        // 一个区在整库规模下切过去，掉帧 >100ms 超过 1 次就算这个区「能感觉到卡」。
        let frZones = frameRows.filter { $0.stat.frames >= 6 }
        let frWorst100 = frZones.map { $0.stat.hitch100 }.max() ?? 0
        let frBadZones = frZones.filter { $0.stat.hitch100 > 1 }
        if let fw = frZones.max(by: { $0.stat.worst < $1.stat.worst }) {
            out.append("    帧级：全区 \(frZones.count) 个 · 明显掉帧（>100ms）的区 \(frBadZones.count) 个"
                       + " · 最顿 \(fw.name)（帧 \(fw.stat.frames) · >50ms \(fw.stat.hitch50)"
                       + " · >100ms \(fw.stat.hitch100) · 最长 \(Int(fw.stat.worst.rounded()))ms）")
            for z in frBadZones.sorted(by: { $0.stat.hitch100 > $1.stat.hitch100 }).prefix(8) {
                out.append("      \(z.name)：帧 \(z.stat.frames) · >50ms \(z.stat.hitch50)"
                           + " · >100ms \(z.stat.hitch100) · 最长 \(Int(z.stat.worst.rounded()))ms")
            }
        }
        out.append(frWorst100 <= 1
                   ? "    帧级判定：通过（任一分区 >100ms 掉帧最多 \(frWorst100) 次）"
                   : "    帧级判定：**不通过**（有分区 >100ms 掉帧 \(frWorst100) 次，手感上就是「卡」）")
        out.append((worstStall < 500 && frWorst100 <= 1)
                   ? "    总判定：通过"
                   : "    总判定：**不通过**")
        _ = worst

        // 收回现场：压测灌进去的两万四千条不能留在全局状态里（位图表、facts、厂牌缓存、
        // 盘上那张表）。不收回的话，下一次启动读到的就是一张 `stress-*` 的表，
        // 真实片单一律查不到 → 每个专区 0 条（4.424 第一次云端自检就是这么红的）。
        // 4.460：`keepDisk: true` —— 盘上那两份好的不擦；压测期间被 stress-* 顶掉的
        // 那一份，下面 `restoreAfterStress` 会把快照原样写回去。
        VideoItem.resetForStressTest(keepDisk: true)
        if !backup.isEmpty {
            store.items = backup
            store.category = .magnet
            // 4.460：不再靠「等 4 秒重新预热」（4 秒根本建不完 2.5 万条，表还落不下盘，
            // 下一次开机又整库重算）。直接把压测前那张表 + 厂牌缓存放回内存和盘上。
            VideoItem.restoreAfterStress(stateBackup, list: backup)
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return out
    }
}
