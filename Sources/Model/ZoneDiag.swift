import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// 「整库重算列表」跑了多少次、一共花了多久。
///
/// 4.455：用户报「切区之后手划几分钟不动 / 进 115 库卡几分钟」，
/// 这种描述只能靠数出「重算了多少次」来验证 —— 一次整库重算几百毫秒不稀奇，
/// 但一帧里算好几次、一秒算好几轮，加起来就是「手划不动」。
/// 这里只累加，不做任何判断；诊断报告里直接写出来。
enum ListPerf {
    private static let lock = NSLock()
    private static var n = 0
    private static var totalMS: Double = 0
    private static var lastMS: Double = 0
    private static var worstMS: Double = 0
    /// 4.457：**最慢那一次的分段**。
    ///
    /// 为什么非要有这个：用户连着五版报「切区卡几分钟、手划不动」，而我手上只有
    /// 「列表重算 N 次 · 最慢一次 Xms」这种总数 —— 知道慢，不知道慢在哪一步，
    /// 于是每版都在猜一步、改一步、出包，用户装上还是老样子。
    /// 现在把最慢那一次的每一段（分区筛选 / 画质厂牌 / 排序 / 去重·身份 / 去重·欧美…）
    /// 连毫秒一起记下来，诊断直接写出来：哪一段吃掉几分钟，一眼就看得见。
    private static var worstSegs: [(String, Double)] = []
    private static var lastSegs: [(String, Double)] = []
    /// 最慢那一次算的是哪个区（不然两万五千条里分不清是哪一格）
    private static var worstZone = ""

    static func add(_ ms: Double, segs: [(String, Double)] = [], zone: String = "") {
        lock.lock()
        n += 1
        totalMS += ms
        lastMS = ms
        if !segs.isEmpty { lastSegs = segs }
        if ms > worstMS {
            worstMS = ms
            if !segs.isEmpty { worstSegs = segs }
            worstZone = zone
        }
        lock.unlock()
    }

    static var snapshot: (count: Int, totalMS: Double, lastMS: Double, worstMS: Double) {
        lock.lock(); defer { lock.unlock() }
        return (n, totalMS, lastMS, worstMS)
    }

    /// 把一组分段按毫秒倒序拍成一行（超过 1 秒的会带「≈N秒」，不用自己数位数）。
    private static func line(_ segs: [(String, Double)], limit: Int) -> String {
        let top = segs.sorted { $0.1 > $1.1 }.prefix(limit)
        return top.map { seg -> String in
            let ms = seg.1
            if ms >= 1000 { return "\(seg.0) ≈\(String(format: "%.1f", ms / 1000))s" }
            return "\(seg.0) \(Int(ms.rounded()))ms"
        }.joined(separator: " · ")
    }

    /// 「最慢那一次」的分段（诊断里那一行就是它）。
    static var worstSegmentsLine: String {
        lock.lock(); defer { lock.unlock() }
        guard !worstSegs.isEmpty else { return "" }
        let total = worstSegs.reduce(0) { $0 + $1.1 }
        return "最慢一次 \(Int(worstMS.rounded()))ms"
            + (worstZone.isEmpty ? "" : "（\(worstZone)）")
            + " = " + line(worstSegs, limit: 6)
            + "（分段合计 \(Int(total.rounded()))ms）"
    }

    /// 最近一次的分段：现场切一下那个区，再点诊断，就是刚发生那一趟的明细。
    static var lastSegmentsLine: String {
        lock.lock(); defer { lock.unlock() }
        guard !lastSegs.isEmpty else { return "" }
        return "最近一次 \(Int(lastMS.rounded()))ms = " + line(lastSegs, limit: 6)
    }

    static func reset() {
        lock.lock()
        n = 0; totalMS = 0; lastMS = 0; worstMS = 0
        worstSegs = []; lastSegs = []; worstZone = ""
        oversizeNote = ""
        lock.unlock()
    }

    /// 4.457：上一次欧美去重里「桶太大、只做了便宜分组」的桶数与条数。
    /// 有这一行，用户看到「卡片比原来多几张」时就知道原因，我也能立刻判断
    /// 是不是该把上限调大（上限越大越准，但越慢）。
    private static var oversizeNote = ""

    static func setOversizeNote(buckets: Int, items: Int) {
        lock.lock()
        oversizeNote = buckets > 0
            ? "欧美去重：\(buckets) 个超大桶共 \(items) 条走了便宜分组（不会卡；同片两份写法差太多的可能多一张卡）"
            : ""
        lock.unlock()
    }

    static var oversizeLine: String {
        lock.lock(); defer { lock.unlock() }
        return oversizeNote
    }
}

/// 每个专区一份「问题诊断」快照。
///
/// 为什么要有这个：用户说某一区不对时，手上只有一张截图 —— 卡片上能看到的
/// 只有片名和一行灰字，判定依据（目录、标签、严格厂牌、查表结论）全在截图外，
/// 每次都要来回猜三四轮。这个报告把「这一区到底装了哪些片、每一条凭什么进区、
/// 库和位图表的版本号、几个一次性修复跑没跑」一次全写出来，
/// 点一下就能发过来，不用再拍照。
enum ZoneDiag {

    /// 报告口径版本。**报告里的判法一改就 +1**。
    ///
    /// 为什么要这个：4.431 那轮出过「用户贴的报告和包里代码不是一套」的事，
    /// 光看措辞分辨不出来（两个版本都用「现判抽样」这几个字）。有了这行，
    /// 下一份报告头写着 v3 就说明新代码真在包里，没写就是包没换上。
    /// v3：封面那栏按「欧美片无番号（正常）/ 日系没番号（真问题）」分家算。
    /// v4：加了「列表口径」一行（查表 → 隐藏 → 搜索 → 画质/厂牌 → 去重 → 列表），
    ///     列表和查表差几条先说清是哪一步掉的，只有真对不上才报「对不上」；
    ///     115 库那行带上片库总数；随包缺的番号后面带片名。
    /// v6：目录镜像区（LTXDA 合集）多一行「排序实况」—— 按什么排的、头一条的
    ///     firstSeen / addedAt 各是多少，免得「新片进没进、排没排到最前」还得靠猜。
    /// v7：磁力库有自己的一块了（条目 / 天数 / 最新一天距今几天 / 本机抓今天 /
    ///     封面三样来源 / 没番号数 / 真没图的名单）。以前这区只能报「扫了本区 0 部」，
    ///     扫的是主片单，磁力条目一条都不在里面 —— 那份报告对它等于什么都没写。
    ///     位表那行也会写出「多出来的是已删片残行」，不再一律当成没建全。
    /// v8：磁力库多一行「补空档：已追到哪天 · 中间还缺几天」。
    ///     以前只写「最新一天距今几天」，而最新一天靠一次抓帖就能变成今天 ——
    ///     中间那十来天是空的也看不出来。现在这个数只认「补到哪」，往前挪才算真补上。
    /// v9：厂牌预热那格写出「跑着 · 已算 N/M 条」还是「还没起来」，厂牌缓存那行也说明白
    ///     「还没存过」是因为阶段二还在跑；「本机抓今天」带秒数和第几帖。
    ///     以前这两格分别只有「没结论」「正在…」，看不出是在跑还是卡死。
    /// v11：卡顿看护那行多一段「列表重算 N 次 · 共 Xms · 最慢一次 Yms」。
    ///     4.455 起整库重算次数是可控的了（空区不再每帧重算、补位通知 3 秒一次），
    ///     这一行就是验证它：切完区滑一会儿，报告里这个数应该是几十，不该上千。
    /// v12：加两行「列表分段·最慢 / 列表分段·刚才」—— 切区卡的时候，报告里直接写出
    ///     是「分区筛选」「排序」还是「去重·欧美」吃了那几分钟。
    ///     前十一版都只有总数（「最慢一次 Xms」），只能证明慢、证明不了哪一步慢，
    ///     于是每版都在猜一步改一步 —— 这两行就是为了止住这个循环。
    /// v13：加一行「片种闸」—— 这一区按片名挡掉了多少条欧美片（4.465）。
    static let reportSchema = 13

    /// 这一格按「目录标」收片时，那个标叫什么（只有日本那几格有）。
    static func westernGateTag(_ c: VaultCategory) -> String? {
        switch c {
        case .jasna, .cloudLada: return "115·Lada"
        case .ltx, .cloudLtx:    return "115·LTX"
        case .cloud4k:           return "115·4K无码"
        case .ltxLadaPack:       return VideoItem.packTag
        default:                 return nil
        }
    }

    /// 一个区最多列多少条明细。整库几万条全列出来发不动，也看不出重点。
    private static let sampleLimit = 40
    /// 「进了区但其实不该进」的那类，单独列在最前面
    private static let wrongLimit = 20

    /// 在**后台**算一份报告。
    ///
    /// 注意：这个 `enum` 本身**不是** `@MainActor` —— 重活要能在后台跑。
    /// 只有下面这个 `report` 入口标了 `@MainActor`（它要取机型、周更那句主线程状态）。
    ///
    /// 4.424：以前这个函数整个跑在主线程上：整库两万多条过一遍查表，
    /// 再抽 600 条跑 `category.matches`（「欧美TVB」那一道要对着官网总账逐场比，
    /// 一条二三十毫秒），最后还要给几十条拼明细。用户点一下「诊断」，
    /// 界面就僵在那儿几十秒 —— 和切区卡死是同一坨活。
    /// 现在重活全在 detached 任务里，主线程只负责把版本号 / 机型 / 周更那句话先取好。
    @MainActor
    static func report(category: VaultCategory,
                       items: [VideoItem],
                       favorites: Set<String>,
                       shown: Int,
                       listCount: Int,
                       stages: ListStageStats? = nil,
                       cloudCount: Int? = nil,
                       listHead: [VideoItem] = [],
                       magnet: MagnetDiagSnapshot? = nil) async -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let verBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        #if canImport(UIKit)
        let device = "\(UIDevice.current.model) · iOS \(UIDevice.current.systemVersion)"
        #else
        let device = "-"
        #endif
        let weekly = CloudLibrary.shared.weeklyScanNote
        // 4.432：「这一区一条都不显示，但库里有」还有一条常被忽略的路 —— 移除名单。
        // 界面的列表会过 `removed`，而诊断的「查表」不过。两边对不上时，
        // 先得知道是不是这批被移掉了。
        let removedIDs = CloudLibrary.shared.removed
        // 封面缓存那张表不是线程安全的（`CoverStore.cover` 会改内部集合），
        // 所以「哪几条本机已经有缓存图」在主线程先问好，后台只读这份名单。
        // 一次问最多 600 条，都是字典查找，几十毫秒；比在后台并发去改那张表安全得多。
        let snap = VideoItem.maskSnapshot()
        // 4.467：**「整库过一遍」这件事整段挪到后台。**
        //
        // 12-19 那份 4.466 报告：`点诊断：12799ms · 其中主线程卡 1032ms`，
        // 判定那行直接写「不通过（≥500ms，这版不能发）」。
        //
        // 4.466 以为 `await Task.yield()` 就是让路 —— 它不是。yield 只是把执行权
        // 交回 main actor 的执行器，**RunLoop 并没有转一圈**，卡顿探针那个闹钟
        // 照样不响；而且 `inZone` 里 Melissa / Jessi / Jasna 那几格是
        // 「整库逐条问片名」，一条几十微秒，两万五千条就是整秒。
        //
        // 现在只在这里算「这一区到底命中哪 600 条」——纯查表 / 纯字符串，不碰任何
        // 主线程状态（后台预热本来就在跑同一套），算完再回主线程问封面缓存。
        let hits: [VideoItem] = await Task.detached(priority: .utility) {
            var out: [VideoItem] = []
            out.reserveCapacity(min(600, items.count))
            for it in items {
                if out.count >= 600 { break }
                if it.inZone(category, favorites: favorites, snapshot: snap) { out.append(it) }
            }
            return out
        }.value

        // 封面那两张表都在主线程上（`CoverStore` / `XxxClub` 是 @MainActor），
        // 后台碰不得。这里只剩最多 600 条，但 `CoverStore.cover(for:)` 里有一句
        // 同步的 `attributesOfItem`（按文件时间判老图），一条几十微秒，600 条就是几十上百毫秒；
        // 再叠上 `it.studio`（厂牌正则），真机上这一圈能到一秒 —— 4.466 的
        // 「点诊断 1032ms，判定不通过」就是这一圈。现在给死预算：**占满 120ms 就停**，
        // 报告里写清「采样到第几条」，不装成「全量都核过」。
        var cachedCovers = Set<String>()
        var wallCovers = Set<String>()
        let coverBudget = CFAbsoluteTimeGetCurrent() + 0.12
        var coverSampled = 0
        for it in hits {
            if CFAbsoluteTimeGetCurrent() > coverBudget { break }
            coverSampled += 1
            if CoverStore.shared.cover(for: it) != nil { cachedCovers.insert(it.id) }
            if !it.looksJapanese, it.code.isEmpty, it.isWesternContent,
               XxxClub.shared.coverIfCached(title: it.title,
                                            studio: it.studio,
                                            date: it.date) != nil {
                wallCovers.insert(it.id)
            }
        }
        NVTrace.note("diag-cover · 命中 \(hits.count) 条 · 封面采样 \(coverSampled) 条（预算 120ms）")
        return await Task.detached(priority: .utility) {
            build(category: category, items: items, favorites: favorites, shown: shown,
                  listCount: listCount, removedIDs: removedIDs,
                  version: version, build: verBuild, device: device, weeklyNote: weekly,
                  cachedCovers: cachedCovers, wallCovers: wallCovers,
                  stages: stages, cloudCount: cloudCount, listHead: listHead,
                  magnet: magnet)
        }.value
    }

    /// 真正的计算（不碰主线程状态，随便在哪个线程跑）。
    ///
    /// 只吃调用方递进来的快照：片单、收藏、版本号、机型、周更那句话。
    static func build(category: VaultCategory,
                       items: [VideoItem],
                       favorites: Set<String>,
                       shown: Int,
                       listCount: Int,
                       removedIDs: Set<String>,
                       version: String,
                       build verBuild: String,
                       device: String,
                       weeklyNote: String,
                       cachedCovers: Set<String>,
                       wallCovers: Set<String>,
                       stages: ListStageStats? = nil,
                       cloudCount: Int? = nil,
                       listHead: [VideoItem] = [],
                       magnet: MagnetDiagSnapshot? = nil) -> String {
        var out: [String] = []
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        df.locale = Locale(identifier: "zh_CN")

        out.append("【NightVault 专区诊断】\(category.title)")
        // 4.432：带上「诊断 v2」。上一版出过一次「用户贴的报告和包里代码不是一套」，
        // 有这行就能立刻分清是包没换上，还是代码本身没生效，不用再靠猜措辞。
        // 4.433：升级成「报告 v3」——这一版封面那栏的判法变了（欧美/日系分家），
        // 报告头写着 v3 就说明新代码真在包里。
        out.append("版本 \(version) (\(verBuild)) · \(device) · \(df.string(from: Date())) · 报告 v\(ZoneDiag.reportSchema)"
                   + (AppBuildStamp.compiledAt.isEmpty ? "" : " · 包编于 \(AppBuildStamp.compiledAt)"))

        // 库 / 位图表这一层：切区慢、区里多片少片，都先看这几行。
        let stats = VideoItem.maskStats
        // 4.435：**位图表是按 id 存的一张字典。** 片单里同一个 pickcode 重了的话
        // （用户那台 24748 条里重了 5 条），行数最多就是去重后的 24743 ——
        // 只报「库 24748 · 表 24743」会让人以为表少建了 5 行，其实只是重了 5 个 id。
        let uniqueIDs = Set(items.map { $0.id }).count
        let dupIDs = max(0, items.count - uniqueIDs)
        out.append("库 \(items.count) 条"
                   + (dupIDs > 0 ? "（去重 id \(uniqueIDs) · 同 id \(dupIDs) 条）" : "")
                   + " · 位图表 \(stats.rows) 行"
                   + (stats.complete
                      ? (stats.rows < uniqueIDs
                         ? "（建全了，比去重 id 少 \(uniqueIDs - stats.rows) 条）"
                         : (stats.rows > uniqueIDs
                            ? "（已建全 · 多 \(stats.rows - uniqueIDs) 行是已删片的残行，不挡切区）"
                            : "（已建全）"))
                      : "（没建全，切区时逐条现算）")
                   + " · 从磁盘读回：\(VideoItem.maskFromDisk ? "是" : "否")")
        // 4.453：厂牌预热那一格以前只有「跑完 / 有结论没跑完 / 没结论」，后两种什么都说明不了 ——
        // 是还在跑、跑一半被新一轮顶掉、还是压根没起来，报告里分不出来（用户连续两份报告
        // 都写着「没结论」，而「上次存」一份是「已存 25316 行」、一份是「还没存过」）。
        // 现在把「跑着 + 已算多少条」跟「还没起来」分开写，一眼就知道该等还是该查。
        let warmText: String
        if stats.studiosDone {
            warmText = "跑完（已算 \(stats.studiosCount) 条）"
        } else if stats.studiosRunning {
            warmText = "跑着 · 已算 \(stats.studiosCount)/\(uniqueIDs) 条（后台慢慢补，不挡切区）"
        } else if stats.studiosSettled {
            warmText = "有结论没跑完（已算 \(stats.studiosCount) 条）"
        } else {
            warmText = stats.complete
                ? "还没起来（表建全了但阶段二没点火，后台会补点一次）"
                : "还没起来（表还没建全，先把表建完才轮到它）"
        }
        out.append("规则 schema \(ZoneMaskDisk.schema)"
                   + " · 目录总账：\(stats.hasCatalog ? "就绪" : "没就绪")"
                   + " · 欧美TVB位：\(VideoItem.maskCatalogReady ? "已按总账补齐" : "还没补齐（后台补着，这区先用标签近似）")"
                   + " · 厂牌预热：" + warmText
                   + (stats.studiosNote.isEmpty ? "" : "（\(stats.studiosNote)）"))
        // 4.463：**扫盘状态（「打开就卡住十分钟」的那条链）。**        //
        // 一轮扫盘 = 9 个已挂目录 × 每个最多 75 秒，串起来十分钟。它以前挂在
        // 开机 20/25 秒和每次回前台，所以每一版都「打开就卡」。
        // 现在这行直接把「这轮要不要自动扫、为什么」写出来，
        // 下一份报告不用再靠读代码猜是哪一处起的扫。
        let autoSkipReason: String
        if HeavyGuard.bootAge < 90 {
            autoSkipReason = "开机不到 90 秒，不扫"
        } else if CloudLibrary.diagNodeCount == 0 {
            autoSkipReason = "库是空的，等进「115 库」页扫"
        } else if CloudLibrary.diagLastScanAt > 0,
                  Date().timeIntervalSince1970 - CloudLibrary.diagLastScanAt < 30 * 60 {
            let mins = Int((Date().timeIntervalSince1970 - CloudLibrary.diagLastScanAt) / 60)
            autoSkipReason = "\(mins) 分钟前刚扫过（30 分钟内不重扫）"
        } else {
            autoSkipReason = "超过 30 分钟没扫，进「115 库」页会扫一轮"
        }
        out.append("扫盘：上次 \(CloudLibrary.diagLastScanText)"
                   + " · 库里 \(CloudLibrary.diagNodeCount) 条"
                   + " · 回前台 / 开机自动整盘扫：关（4.463 起）"
                   + " · 这一轮：" + autoSkipReason
                   + (CloudLibrary.diagScanning ? " · 此刻正在扫" : ""))
        // 4.463：**Melissa / Jessi 两格的封面底子。**
        //
        // 用户连着几版说这两区「封面不少都是错误或不显示」。这两格装的全是
        // 「115 里下完的欧美片」，它们自己不带封面字段，图只有两条来路：
        // 片墙借（coverIfCached）和占位。报告里少了这一行，就分不清是
        // 「压根没图可借」还是「借到了但没刷过来」—— 只能靠猜。
        if category == .melissa || category == .jessi || category == .western
            || category == .eutvb || category == .eu4k {
            var withCoverField = 0
            var noCoverField = 0
            var hasCode = 0
            for it in items where category.matches(it, favorites: favorites) {
                if it.coverPath.isEmpty { noCoverField += 1 } else { withCoverField += 1 }
                if !it.code.isEmpty { hasCode += 1 }
            }
            out.append("这一区封面底子：带封面字段 \(withCoverField) 部 · 没有封面字段 "
                       + "\(noCoverField) 部（没字段的只能去片墙借，借不到就是占位） · 认得出番号 \(hasCode) 部")
        }
        // 4.480：**这一区里被判进来的可疑条目，连番号 + 片名一起列出来。**
        //
        // 用户连着十几版都在说「区里混着欧美片 / 有码原档 / 广告片」，可报告里只有条数，
        // 一张具体的卡都没有 —— 我这边只能对着截图猜，用户那边只能再截一次图。
        // 现在直接把「谁进来了、凭什么进来的」写出来（每类最多 6 条）：
        // 下一份报告一贴，该改哪几条一目了然，不用再来一轮。
        let jpZones: Set<VaultCategory> = [.jasna, .ltx, .missav, .wumaweb,
                                           .cloudLada, .cloudLtx, .cloudOther, .ltxLadaPack]
        if jpZones.contains(category) {
            var ad: [VideoItem] = []
            var censored: [VideoItem] = []
            var western: [VideoItem] = []
            var noCode: [VideoItem] = []
            for it in items where category.matches(it, favorites: favorites) {
                if it.looksLikeAd { ad.append(it); continue }
                if it.isCensoredJpOriginal { censored.append(it); continue }
                if it.titleSaysWestern { western.append(it); continue }
                if it.code.isEmpty && !it.looksJapanese { noCode.append(it) }
            }
            func brief(_ list: [VideoItem]) -> String {
                list.prefix(6).map { it in
                    let c = it.code.isEmpty ? "（无番号）" : it.code
                    return "\(c) | \(it.title.prefix(34))"
                }.joined(separator: " ／ ")
            }
            if ad.isEmpty && censored.isEmpty && western.isEmpty && noCode.isEmpty {
                out.append("本区可疑条目：没有（广告 / 有码原档 / 欧美片 / 认不出番号，都是 0 条）")
            } else {
                out.append("本区可疑条目：广告 \(ad.count) · 有码原档 \(censored.count)"
                           + " · 片名欧美 \(western.count) · 认不出番号 \(noCode.count)")
                if !western.isEmpty { out.append("  · 片名像欧美片：" + brief(western)) }
                if !censored.isEmpty { out.append("  · 有码原档：" + brief(censored)) }
                if !ad.isEmpty { out.append("  · 广告 / 推广：" + brief(ad)) }
                if !noCode.isEmpty { out.append("  · 认不出番号：" + brief(noCode)) }
            }
        }
        // 4.454：**卡顿看护（用户报「打开就卡住 / 切区卡 / 手划失灵」）。**
        //
        // 之前几版查卡顿全靠猜：报告里只有功能数字，没有一行说「这一轮主线程被按住过没有」。
        // 批活闸（HeavyGuard）本来就在盯着主线程，只是结论只在设置里的日志里。
        // 现在把它摆到诊断头上：轻量模式开没开、这一轮有没有被掐、最近一次掐在干什么。
        // 4.484：**帧级卡顿。** 上面那行只管「被按住 ≥300ms」。用户嘴里的卡是
        // 50~100ms 的掉帧 —— 这一段是它能被看见的唯一地方（真机报告里会有）。
        let fz = NVFrameProbe.shared
        let fcur = fz.summary(zone: category.title)
        out.append("帧级卡顿（这一区）：" + fz.line(zone: category.title)
                   + (fcur.frames == 0 ? "（探针刚起来，划两下再看）" : ""))
        out.append("帧级卡顿（全程）：" + fz.line())
        let frecent = fz.recent.filter { $0.ms > 100 }.suffix(4)
        if !frecent.isEmpty {
            out.append("  顿得最明显的几下：" + frecent.map {
                String(format: "%.0fms（%@）", $0.ms, $0.zone)
            }.joined(separator: " / "))
        }
        out.append("卡顿看护：" + (HeavyGuard.lightMode
                                  ? "轻量模式开着（上次批活把界面按死过，顶栏可恢复）"
                                  : "正常（批活全开）")
                   + " · 这一轮批活" + (HeavyGuard.aborted ? "已被掐停" : "没被掐")
                   + (NVTrace.lastHeavyAbort.isEmpty ? "" : " · 最近一次：" + NVTrace.lastHeavyAbort))
        // 4.458：**启动那几段各占了多少。**
        //
        // 上一份报告只写「2s 时停在「启动」」—— 2 秒是真的，可「启动」这一段里
        // 塞着读偏好 / 免登录索引 / 本地库快照 / 115 登录态 / 片墙 / 总账 七八件，
        // 具体是哪一件按住主线程，报告里一个字都分不出来，只能靠猜。
        // 这一行按耗时从大到小排出来，下一份报告直接点名。
        let bootLine = NVTrace.bootLedgerText
        if !bootLine.isEmpty {
            out.append("启动分段（慢的在前）：" + bootLine)
        }
        // 4.455：整库重算列表的次数 / 耗时（开机到现在累计）。
        // 「切区卡、手划不动」最直接的证据就是这里：正常滚动时这个数几乎不涨，
        // 一直涨说明界面每帧都在重算整库 —— 那才是卡，不是别的。
        let lp = ListPerf.snapshot
        out.append("列表重算：开机到现在 \(lp.count) 次 · 共 \(Int(lp.totalMS.rounded()))ms"
                   + " · 最近一次 \(Int(lp.lastMS.rounded()))ms · 最慢一次 \(Int(lp.worstMS.rounded()))ms"
                   + "（滑一会儿不涨 = 界面没在重算整库）")
        // 4.457：**卡在哪一步，直接写出来。**
        //
        // 前面「最慢一次 Xms」只能证明慢，证明不了是哪一步慢。用户连着五版报
        // 「切区卡几分钟、手划不动」，每一版我都是靠读代码猜一步、改一步 ——
        // 这五行就是止住这个循环的东西：哪一段占大头，一眼就看见。
        let worstSegLine = ListPerf.worstSegmentsLine
        if !worstSegLine.isEmpty {
            out.append("列表分段·最慢：" + worstSegLine)
        }
        let lastSegLine = ListPerf.lastSegmentsLine
        if !lastSegLine.isEmpty {
            out.append("列表分段·刚才：" + lastSegLine)
        }
        // 4.457：欧美去重里那些「太大、只做便宜分组」的桶。没有这一行，
        // 「卡片比上一版多了一张」会被当成新出的 bug，其实是拿准确性换了不卡。
        let oversizeLine = ListPerf.oversizeLine
        if !oversizeLine.isEmpty {
            out.append(oversizeLine)
        }
        // 4.443：把「115 目录 → 专区」这次重建的结论摆出来。
        // 用户报「以前的设置现在都不扫描了、新片进不去专区」，
        // 这条能直接看出：目录认出来几个、新挂了几个、哪些目录认不出。
        out.append("目录映射：" + (CloudLibrary.folderMapLog.isEmpty
                                  ? "这次还没重建（扫盘 / 手动同步时会按网盘真实目录重认一遍）"
                                  : CloudLibrary.folderMapLog))
        // 4.421/473：落盘这一层以前只有「是/否」两种结果，出了事查不下去。
        // 现在把存/读各自的原话抄进报告：是没存上、存上了读不回来，还是片单变了只复用了一部分，
        // 一眼就能分出来（用户那份报告连报几版「从磁盘读回：否」，根子就在这儿）。
        out.append("位图表落盘：这次读 \(ZoneMaskDisk.lastLoadNote)"
                   + " · 上次存 \(ZoneMaskDisk.lastSaveNote)")
        // 4.425：厂牌 / 场景解析这一层也落了盘。第一次开机快不快，全看这两行。
        // 4.452：建表这条链单独一行。条数一条不缺却写「没建全」时，
        // 这一行会告诉你到底是在跑、被顶掉、还是压根没启动 —— 不用再从二十行数字里反推。
        out.append("建表实况：\(VideoItem.warmNote.isEmpty ? "还没启动" : VideoItem.warmNote)"
                   + " · \(stats.finished ? "这一轮收工了" : (VideoItem.warmInFlight ? "后台跑着" : "没在跑"))")
        // 4.453：'还没存过' 以前看着像失败，其实多数是「阶段二还在跑、退出时才存」。
        let studioSaveText = StudioDisk.lastSaveNote == "还没存过"
            ? (stats.studiosRunning
               ? "还没存过（阶段二还在跑，退出时会存一份）"
               : "还没存过（本次启动还没走到落盘那一步）")
            : StudioDisk.lastSaveNote
        out.append("厂牌缓存落盘：这次读 \(StudioDisk.lastLoadNote)"
                   + " · 上次存 \(studioSaveText)")
        out.append("厂牌缓存：钉住 \(VideoItem.studioCacheCount) 个键"
                   + " · 场景解析 \(WesternScene.cacheCount) 条")

        // 几个一次性修复的旗号：装上新版没变化，一半是这里没翻。
        let d = UserDefaults.standard
        out.append("一次性修复：周更目录纠正 v1=\(d.bool(forKey: "nv.115.weeklyLoose.v1"))"
                   + " v2=\(d.bool(forKey: "nv.115.weeklyLoose.v2"))"
                   + " · 分段清理 v1=\(d.bool(forKey: "nv.115.fragments.v1"))"
                   + " v2=\(d.bool(forKey: "nv.115.fragments.v2"))"
                   + " · 欧美去重 v2=\(d.bool(forKey: "nv.115.westMerge.v2"))")

        out.append("周更目录：\(weeklyNote.isEmpty ? "这一轮还没扫过" : weeklyNote)")

        // 4.437：**扫盘进度这一行放最前面看。**
        // 「新片进不了区」最先要确认的就是：那个目录这一轮到底扫没扫到。
        // 没扫到就没进片单，后面筛选、位表、缓存全都不用查。
        let scanLast = CloudLibrary.scanLastResult
        let pending = CloudLibrary.scanPending
        out.append("扫盘进度：\(scanLast.isEmpty ? "还没跑完过一轮" : scanLast)"
                   + (pending.isEmpty ? "" : " · 待扫 \(pending.count) 个目录"))

        // 逐条过一遍：查表结论（界面就是这么筛的）和现判结论（规则本身）分开数。
        //
        // 4.416：**现判改成抽样。**
        // 以前这里对整库每一条都跑一遍 `category.matches` —— 而「欧美TVB」那一道
        // 要拿片名去官网总账 3926 场逐场比，一条二三十毫秒，两万四千条就是几分钟。
        // 也就是说：用户点一下「诊断」，界面就僵死几分钟（和切区卡死是同一坨活）。
        // 现在全库只查表（便宜），现判最多抽样 600 条，结论照样看得懂。
        let snap = VideoItem.maskSnapshot()
        // 4.438：**抽样必须抽到「查表说进」的那一批。**
        //
        // 以前无条件抽「前 600 条」，而整库两万多条时，某一个专区的片往往排在很后面
        // —— 于是报告上写着「现判抽样 600 条里 0 条」，看着像这一区一条都没命中，
        // 其实是抽样压根没碰到它（用户连着两份报告：LTXDA 查表 519、MissAV 查表 1715，
        // 现判都是 0，原因不是判定错了，是这个数没有意义）。
        //
        // 现在分两份预算：没命中的抽样看「漏了什么」，命中的抽样看「进得对不对」。
        let big = items.count > 1500
        let plainCap = big ? 200 : items.count
        let maskCap = big ? 400 : items.count
        var plainChecked = 0, maskChecked = 0
        var liveChecked = 0
        var maskHit = 0, liveHit = 0
        var wrong: [VideoItem] = []
        var shownSamples: [VideoItem] = []
        var weekly = 0, pack = 0, cn = 0, noStudio = 0
        var noStudioList: [String] = []
        var removedInZone = 0
        // 4.483：**每两千条歇 2ms，把核让出来。**
        //
        // 12-27 那份报告里 `点诊断：30461ms · 其中主线程卡 869ms` → 判定不通过。
        // 这一段（连同上一层的 `Task.detached`）本来就已经不在主线程上跑，
        // 卡的不是它「在主线程」，是它**把一个核占满了**：这台机器两个核，
        // 诊断这一路连跑十几秒，主线程偶尔得等它一个时间片才转得动 —— 探针就记一次 869ms。
        // 每两千条松 2ms（整轮多花二十几毫秒），主线程就总有核可用。
        var tick = 0
        for it in items {
            tick += 1
            if tick % 2000 == 0 { Thread.sleep(forTimeInterval: 0.002) }
            let mask = it.inZone(category, favorites: favorites, snapshot: snap)
            if mask { maskHit += 1 }
            if mask, removedIDs.contains(it.id) { removedInZone += 1 }
            // 现判（规则本身）——贵，只抽一部分；但两个方向都要抽到
            var live = false
            var liveComputed = false
            if mask {
                if maskChecked < maskCap {
                    live = category.matches(it, favorites: favorites)
                    liveComputed = true
                    maskChecked += 1
                    liveChecked += 1
                }
            } else if plainChecked < plainCap {
                live = category.matches(it, favorites: favorites)
                liveComputed = true
                plainChecked += 1
                liveChecked += 1
            }
            if live {
                liveHit += 1
                if it.tags.contains(VideoItem.weeklyTag) { weekly += 1 }
                if it.tags.contains(VideoItem.eutvbPackTag) { pack += 1 }
                if it.looksChineseNative { cn += 1 }
                if it.strictStudio.isEmpty {
                    noStudio += 1
                    if noStudioList.count < 8 {
                        // 严格口径认不出、宽松口径却认得出 → 多半是「官网总账里没这一场」，
                        // 不是片名写错了。把两个结论一起写出来，下一份报告不用再猜。
                        let loose = it.studio
                        noStudioList.append("（无番号）" + String(it.displayTitle.prefix(46))
                                            + (loose.isEmpty ? "　宽松=—" : "　宽松=\(loose)"))
                    }
                }
            }
            if mask, liveComputed, !live, wrong.count < wrongLimit { wrong.append(it) }
            if live, shownSamples.count < sampleLimit { shownSamples.append(it) }
        }

        // 4.441：目录镜像区（LTXDA 合集 / 卡卡 / 欧美TVB 中文合集）单独写一段「补扫实况」。
        //
        // 用户连着报了几次「新丢进网盘文件夹的片子压根不进区」，可报告里只有「列表 472 / 查表 514」，
        // 看不出「这一轮到底有没有去列那个文件夹、列到几个文件、新增了几条」。
        // 现在把补扫的结论直接摆出来：网盘目录名、扫到多少个视频、新增几条、为什么没扫。
        // 一句话就能分清是「没扫」（115 没登录 / 目录名没认出来 / 列目录失败），
        // 还是「扫了但没新增」（115 那边确实没新文件，或者文件名不是视频）。
        if category.isFolderMirror {
            let key = category.rawValue
            let folder = CloudLibrary.mirrorSyncFolder[key] ?? ""
            // 4.442：同一类目录可能不止一个（「LTX与LADA无码破解合集」+「LTXDA 合集」），
            // 补扫是逐个扫的，这里把每个目录的结论都摆出来。
            let names: [String] = folder
                .split(separator: "·")
                .flatMap { String($0).components(separatedBy: "/") }
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if names.isEmpty {
                // 4.447：以前这里只会写「还没认到」，把真实原因（排队中 / 刚启动 /
                // 115 没登录 / 刚补过）全盖住了 —— 用户拿报告来问，我也只能猜。
                // 现在把补扫自己记的那句话直接摆出来。
                // 4.454：**不再硬加「网盘目录还没认到」这个前缀。**
                // 用户 4.453 报告里就是「网盘目录还没认到 · 刚启动，先让界面稳住」——
                // 明明目录是认得的（上面目录映射那行 37 个都在），错的是这句前缀，
                // 一句就把人往「目录没认出来」上带。现在只写补扫自己的结论。
                let why = CloudLibrary.mirrorSyncLog[key] ?? ""
                out.append("补扫实况："
                           + (why.isEmpty ? "这一轮还没补扫（进这一区会自动补一次）" : why))
            } else {
                for n in names {
                    let log = CloudLibrary.mirrorSyncLog[n] ?? ""
                    out.append("补扫实况：网盘目录「\(n)」 · "
                               + (log.isEmpty ? "这一轮还没补扫（进这一区会自动补一次）" : log))
                }
            }
        }
        // 4.454：合集这一格把「目录里到底列到多少条 · 库里多少条 · 对账做没做」摆出来。
        // 用户报的是「区里有不属于这个文件夹的片，点开说被删」——
        // 对账清掉几条、还是这轮压根没核，必须写在报告里，别让他自己猜。
        if category == .ltxLadaPack {
            let note = CloudLibrary.packNoteText
            if !note.isEmpty { out.append("合集自查：\(note)") }
            let rc = CloudLibrary.packReconcileLog
            let gone = CloudLibrary.goneHint
            out.append("目录对账："
                       + (rc.isEmpty ? "这轮没走到（还没扫过片库就先看了诊断）" : rc)
                       + (gone > 0
                          ? " · 115 亲口说「文件不存在」的 \(gone) 条还在库里（播放踩到 20018 时记的，"
                            + "片库页「整理」里可一键剔掉）"
                          : ""))
        }
        // 4.455：Jasna / LTX 无码破解这两格「只走 115 对应文件夹」，
        // 所以要把「这一轮核过没核过、清了几个网盘里已不在的」写出来。
        if category == .jasna || category == .ltx {
            let cat = category == .jasna ? "115·Lada" : "115·LTX"
            let rc = CloudLibrary.mirrorReconcileLog[cat] ?? ""
            out.append("目录对账（只走 115 对应文件夹）："
                       + (rc.isEmpty ? "这轮没走到（还没扫过片库就先看了诊断）" : rc))
            let gone = CloudLibrary.goneHint
            if gone > 0 {
                out.append("115 亲口说「文件不存在」的 \(gone) 条还在库里（播放踩到 20018 时记的，片库页「整理」里可一键剔掉）")
            }
        }
        // 4.465：**片种闸挡掉了多少条。**
        //
        // 用户连着几版说「Jasna / LTX / MissAV 里还有欧美片」。这一版在分区判据里
        // 按片名再挡一道（不看标签），这里把挡掉的数量摆出来 ——
        // 下一份报告里这行有数字、而「前 40 条」里没有拉丁片名，就说明真挡住了。
        if let tag = ZoneDiag.westernGateTag(category) {
            let blocked = items.filter { $0.tags.contains(tag) && $0.titleSaysWestern }.count
            out.append("片种闸：带「\(tag)」标、但片名是欧美片的 \(blocked) 条已挡在外面"
                       + "（它们归「欧美大厂 / 欧美TVB」，不再串进日本这几格）")
        } else if category == .missav {
            let blocked = items.filter {
                ($0.source == "missav" || $0.tags.contains("MissAV")) && $0.titleSaysWestern
            }.count
            out.append("片种闸：标着 missav、但片名是欧美片的 \(blocked) 条已挡在外面")
        }
        out.append("这一区：列表 \(listCount) 部 · 标题计数 \(shown) 部 · 查表 \(maskHit) 部"
                   + " · 现判抽样 \(liveChecked) 条里 \(liveHit) 条"
                   + "（其中查表说进的 \(maskChecked) 条）"
                   + " · 位表第 \(VideoItem.maskGeneration) 版"
                   + (big ? "（整库太大，现判按两头抽样）" : ""))
        // 4.435：**把「列表是怎么从查表数变成现在这个数」一步步摆出来。**
        //
        // 以前只看「列表 ≠ 查表」就判红（「这一页的筛选没按位表取数」），可列表本来就会过
        // 一层去重（同一部片 4K / 1080 并成一张卡）。115 库两万多条里并掉七百多条是正常的，
        // 报告却天天红字报警 —— 查下去什么错都没有。现在各步掉多少条直接写出来，
        // 只有「对不上、又说不清是哪一步」的才报警。
        let st = stages.flatMap {
            ($0.sectionRaw == "home" && $0.categoryRaw == category.rawValue) ? $0 : nil
        }
        let notHome = (stages != nil && stages!.sectionRaw != "home")
        if let st {
            let hiddenAway = st.mask - st.afterHidden
            let queryAway = st.afterHidden - st.afterQuery
            let qualAway = st.afterQuery - st.afterQuality
            let dedupeAway = st.afterQuality - st.afterDedupe
            out.append("列表口径：查表 \(st.mask) → 隐藏 -\(hiddenAway) → 搜索 -\(queryAway)"
                       + (st.query.isEmpty ? "" : "（「\(st.query)」）")
                       + " → 画质/厂牌 -\(qualAway)"
                       + (st.qualityRaw == "all" ? "" : "（\(st.qualityRaw)）")
                       + " → 去重 -\(dedupeAway) → 列表 \(st.final)")
        }
        // 4.446：「LTXDA 合集」新片到底排没排到最前，光看「前 40 条」还得猜是哪条新、
        // 凭什么算新。这里把排序键直接摆出来：按「本机首次扫到时间」排，
        // 有多少条有这个时间、头一条的两个时间各是多少。
        if category == .ltxLadaPack {
            let withSeen = items.filter { $0.firstSeen > 0 }.count
            let ts: (Int) -> String = { v in
                guard v > 0 else { return "—" }
                let f = DateFormatter()
                f.dateFormat = "MM-dd HH:mm"
                f.locale = Locale(identifier: "zh_CN")
                return f.string(from: Date(timeIntervalSince1970: TimeInterval(v)))
            }
            out.append("排序实况：按「本机首次扫到时间」新→旧（有 firstSeen \(withSeen)/\(items.count) 条，"
                       + "其余用 115 给的加入时间兜底）")
            if let head = listHead.first {
                out.append("  列表头一条「\(String(head.title.prefix(30)))」 firstSeen=\(ts(head.firstSeen))"
                           + " addedAt=\(ts(head.addedAt))")
            } else {
                out.append("  列表头一条：空（这一页还没铺出卡）")
            }
        }
        // 三个数不一样，就是三种不同的病，别让人再去猜：
        //   列表 ≠ 查表 → 先看是去重 / 隐藏 / 搜索 / 画质正常筛掉的，还是真没按位表取数
        //   标题 ≠ 查表 → 只是那个计数还没算完（不挡看片）
        var mismatchNotes: [String] = []
        var mismatchReal = false
        // 4.436：磁力库 / XXXClub 片墙 / 索菲娅这三格**吃自己的数据源**，
        // 压根不查位图表（查表恒 0 —— 报告里本来也写着「查表 0 正常」）。
        // 可「标题计数」那格数的是它们自己的清单（磁力库 2223 部），
        // 拿 2223 和查表 0 一比就报「对不上」，纯属误报。这三格不比。
        let ownSourceZone = (category == .magnet || category == .xxxclub || category == .sophia)
        if shown != maskHit && !ownSourceZone {
            mismatchNotes.append("标题那格是分类条的计数，它和列表不是一条路（4.432 起取不到会当场数，不该再差）")
            mismatchReal = true
        }
        if listCount != maskHit && !ownSourceZone {
            if notHome {
                mismatchNotes.append("当前不在「片库」分区（\(stages?.sectionRaw ?? "?")），列表是那一页自己的，和专区查表不可比")
            } else if let st, st.final == listCount, st.mask == maskHit {
                mismatchNotes.append("列表与查表差 \(abs(maskHit - listCount)) 条 = 去重 \(st.afterQuality - st.afterDedupe)"
                                     + " + 隐藏 \(st.mask - st.afterHidden)"
                                     + " + 搜索 \(st.afterHidden - st.afterQuery)"
                                     + " + 画质/厂牌 \(st.afterQuery - st.afterQuality)"
                                     + " —— 正常（去重是同一部片多版本并成一张卡），不是筛选出错")
            } else if let st, st.final == listCount, st.mask != maskHit {
                mismatchNotes.append("列表是按位表 \(st.mask) 条那版算的，这一趟查表是 \(maskHit) 条"
                                     + "（差 \(abs(maskHit - st.mask)) 条，是算完之后位表又补过的；切一下区重算就一致，不算筛选出错）")
            } else {
                mismatchNotes.append("列表和查表对不上：这一页的筛选没按位表取数")
                mismatchReal = true
            }
        }
        if !mismatchNotes.isEmpty {
            out.append((mismatchReal ? "对不上： " : "对账：") + mismatchNotes.joined(separator: "；")
                       + (mismatchReal ? "。把这一行发我就能定位。" : ""))
        }
        if category == .cloud115 {
            out.append("115 片库：\(cloudCount ?? 0) 部（这一页按文件夹浏览，不按专区位筛；"
                       + "上面「列表」是主页那一套的筛选结果）")
        }
        if ownSourceZone {
            // 这三格的部数在它自己的清单里（磁力库 / 片墙 / 索菲娅），
            // 标题那格的数就是它，跟位表无关 —— 写出来省得再对着「查表 0」猜。
            out.append("自有数据源：\(shown) 部（这一区不按位表筛，"
                       + "上面「列表」是主页那一套的筛选结果，不是这一页铺的卡）")
        }

        // 磁力库这一格吃自己的清单（`MagnetLibrary.items`），主片单里一条都不属于它 ——
        // 所以以前那份报告对它只能写出「封面（日系）…… 扫了本区 0 部」，
        // 扫的是主片单，一条磁力条目都不在里面，等于这一页什么问题都看不出来。
        // 这版把磁力库自己的三样数摆出来：站上原图 / 只能靠帖子图床 / 两样都没有。
        if category == .magnet, let m = magnet {
            out.append("磁力库：\(m.total) 部 · \(m.dayCount) 天"
                       + "（最新 \(m.latestDay.isEmpty ? "—" : m.latestDay) · 那天 \(m.latestCount) 部"
                       + (m.daysBehind > 0 ? " · 距今 \(m.daysBehind) 天" : "") + "）"
                       + " · \(m.lastUpdate)")
            if m.daysBehind >= 2 {
                out.append("最新一天不是今天：站上那份是机房抓的、那家站对机房回验证页，"
                           + "它就停在 \(m.latestDay)。设备本机抓的当天帖会并进来（看下一行）。")
            }
            out.append("本机抓今天：\(m.crawlNote.isEmpty ? "这轮还没跑（点「更新」会跑一轮）" : m.crawlNote)")
            // 4.452：以前只写「还缺 N 天」，看不出是哪几天，也看不出这一版到底补齐了没有。
            // 现在把日期直接列出来；一版比一版短就说明在往前挪，原地不动才是真卡住。
            out.append("补空档：已追到 \(m.backfillFloor.isEmpty ? "—" : m.backfillFloor)"
                       + (m.gapDays > 0
                          ? " · 中间还缺 \(m.gapDays) 天"
                            + (m.gapDayList.isEmpty ? "" : "（\(m.gapDayList.joined(separator: "、"))"
                                                          + (m.gapDays > m.gapDayList.count ? " 等" : "") + "）")
                            + " · 一轮按 55 秒预算连着补，多进几次会补齐"
                          : " · 中间没有洞"))
            out.append("封面来源：站上原图 \(m.sitePic) 部 · 只能靠帖子图床 \(m.fallbackOnly) 部"
                       + " · 两样都没有 \(m.noPic) 部（会显示占位）"
                       + "（取图版本 \(m.imageRev)）")
            out.append("番号：没有番号 \(m.noCode) 部 —— 这类只能靠站上 / 帖子那张图，按番号找官图走不了")
            if !m.noPicList.isEmpty {
                out.append("—— 磁力库里真的没有图的（会显示占位）——")
                out.append(m.noPicList.joined(separator: " "))
            }
        }
        // 列表会过移除名单，诊断的「查表」不过 —— 差出来的那批就在这儿。
        if !removedIDs.isEmpty || removedInZone > 0 {
            out.append("移除名单：全库 \(removedIDs.count) 条"
                       + (removedInZone > 0 ? " · 其中本区 \(removedInZone) 条（这批界面上不会出现，是「对账 / 清理」移出去的；点恢复能回来）"
                                            : " · 本区没有被移出的"))
        }
        // 「该是 0」「认不出厂牌」这两句只在按规则筛的区里才成立；
        // 「LTXDA 合集」「115 库」这种是**按目录整块镜像**的区，里面本来什么片都有 ——
        // 写「中文原盘 4（该是 0）」「认不出厂牌 519」只会让人以为出了大问题，
        // 用户就是照着这两行反复问「这区怎么还是这样」。
        let zoneByFolder = (category == .ltxLadaPack || category == .cloud115
                            || category == .eutvbPack || category == .kakaSub)
        let cnNote = zoneByFolder ? "（这区按目录收，不按它筛，正常）" : "（该是 0）"
        let studioNote = zoneByFolder ? "（按目录收，认不出厂牌正常）" : ""
        out.append("命中构成：周更标 \(weekly) · 中文合集标 \(pack) · 中文原盘 \(cn)\(cnNote) · 认不出厂牌 \(noStudio)\(studioNote)")
        // 认不出厂牌 = 借不到片墙/官网那张官图的直接原因。只报个数没法查，
        // 所以把前几条片名一起写出来（括号里是宽松口径的结果，能分出三种病：
        // 片名确实没写厂牌 / 官网总账里没这一场 / 下载站把片名改坏了）。
        if !noStudioList.isEmpty, !zoneByFolder {
            out.append("—— 认不出厂牌这几条（严格口径）——")
            out.append(noStudioList.joined(separator: " "))
        }

        // 封面这一层：用户报「黑卡 / 封面待出」时，截图里只有片名，
        // 是「番号根本没认出来」「随包的离线图里没有」还是「地址算不出来」，三样要分开。
        // 4.417：以前只统计「有番号、但随包没有」这一种 —— 而**番号认不出来**那批
        // （`JUR-287朋友炫耀…` 这种番号紧跟中文标题的）根本不进统计，于是报告写着
        // 「随包缺 204」，实际黑卡 503，差的那三百条就是认不出番号的，看不出、也没法补。
        var noCode: [String] = []
        var noBundle: [String] = []
        var noURL: [String] = []
        var bundleHit = 0
        var scanned = 0
        // 4.433：**欧美片没有番号，这是它的正常状态，不该记成「番号没认出来」。**
        //
        // 现场（Jessi Rae 区诊断）：51 部全是欧美片，报告写「番号没认出来 51 部 · 黑卡主因」，
        // 用户一看就以为整区没封面。实际上那 51 部里 50 部有图（本机缓存 / 片墙那张），
        // 真正没有的只有 1 张。这一栏按「番号的思路」去量欧美区，量出来的数字全是噪音。
        // 现在分开算：
        //   · 日系没番号  → 真问题（查不到封面），保留原来的统计和名单；
        //   · 欧美没番号  → 正常，改为统计「有图 / 真没有」，图源按界面真实链路算：
        //                   本机缓存 → 随包 → 条目自带 → XXXClub 片墙那张官图。
        var westernNo: [String] = []
        var westernWithCover = 0
        var westernNoURL: [String] = []
        // 4.416：这里以前也是 `category.matches`（整库再跑一遍最贵的那一道）。
        // 现在只按查表结果取本区的片，扫 600 条封面对账。
        for it in items where it.inZone(category, favorites: favorites, snapshot: snap) {
            if scanned >= 600 { break }
            scanned += 1
            let label = it.code.isEmpty
                ? "（无番号）" + String(it.displayTitle.prefix(40))
                : it.code
            // 4.421/473：**这一栏以前在说谎。**
            //
            // 它只问 `CoverStore.cover`（联网缓存那张表），而屏幕上真正铺的图
            // 有很大一部分是**随包离线封面**（`CoverBundle`）—— 那条路根本不经过这里。
            // 于是用户每一份报告都是「本机一张都没取到 504 部」，人以为整区全黑，
            // 我们照着这句话去补图、去改取图链，全是在追一个不存在的缺口。
            // 现在按**界面真正用的顺序**判：本机缓存的官图 → 随包离线图 → 条目自带图。
            let bundled = CoverBundle.url(for: it) != nil
            if bundled { bundleHit += 1 }
            let cached = cachedCovers.contains(it.id)
            let own = !it.coverPath.isEmpty
            if it.code.isEmpty {
                if it.looksJapanese {
                    // 日系却没番号：真认不出来，封面也就没法按番号去查
                    noCode.append(label)
                    if !bundled, !cached, !own { noURL.append(label) }
                } else {
                    // 欧美片：没番号是常态。图来自片墙那张官图 / 本机缓存 / 条目自带。
                    let wall = wallCovers.contains(it.id)
                    westernNo.append(label)
                    if bundled || cached || own || wall { westernWithCover += 1 }
                    else { westernNoURL.append(label) }
                }
            } else {
                if !bundled {
                    // 4.435：光给番号没法补图（刚才 ARRIVE-2160 就查不到是谁），把片名一起带上
                    noBundle.append(label + "（" + String(it.displayTitle.prefix(36)) + "）")
                }
                if !bundled, !cached, !own { noURL.append(label) }
            }
        }
        if !westernNo.isEmpty, category != .magnet {
            out.append("封面（欧美片）：无番号 \(westernNo.count) 部 —— 欧美片本来就没番号，正常"
                       + " · 有图 \(westernWithCover) 部（本机缓存 / 片墙官图 / 随包 / 条目自带）"
                       + " · 真没有（会显示占位）\(westernNoURL.count) 部"
                       + "（扫了本区 \(scanned) 部）")
        }
        // 4.434：本机库里存过的「NOW PRINTING」假封面，这次升级清掉了多少张。
        // 不清的话它们优先级最高，压着随包真图，用户看到的还是整片灰板。
        let stubPurged = UserDefaults.standard.integer(forKey: "cover.stubPurged")
        if stubPurged > 0 {
            out.append("封面：已清掉本机库里的「NOW PRINTING」占位图 \(stubPurged) 张（这些格会重新取真图）")
        }
        if category != .magnet, !noCode.isEmpty || !noBundle.isEmpty || !noURL.isEmpty || westernNo.isEmpty {
            out.append("封面（日系）：番号没认出来 \(noCode.count) 部 · 随包有图 \(bundleHit) 部"
                       + " · 随包缺 \(noBundle.count) 部 · 两样都没有（会显示占位）\(noURL.count) 部"
                       + "（扫了本区 \(scanned) 部）")
        }
        if !westernNoURL.isEmpty, category != .magnet {
            out.append("—— 欧美片里真没图的（会显示占位；片墙 / 官网都对不上）——")
            out.append(westernNoURL.prefix(60).joined(separator: " "))
        }
        if !noCode.isEmpty, category != .magnet {
            out.append("—— 番号没认出来（没番号就查不到封面，黑卡主因）——")
            out.append(noCode.joined(separator: " "))
        }
        if !noBundle.isEmpty, category != .magnet {
            out.append("—— 随包缺（要补进离线包）——")
            out.append(noBundle.joined(separator: " "))
        }
        if !noURL.isEmpty, category != .magnet {
            out.append("—— 随包和本机缓存都没有（黑卡就是这批）——")
            out.append(noURL.prefix(200).joined(separator: " "))
        }

        if !wrong.isEmpty {
            out.append("")
            out.append("—— 查表说进、现判说不进（界面上那批错片就在这儿）——")
            for it in wrong { out.append(detail(it, category: category, favorites: favorites)) }
        }

        if shownSamples.isEmpty {
            out.append("")
            // 磁力库 / XXXClub / 索菲娅这三格不吃主库的位图表，查表 0 是正常的；
            // 写成「一条都没命中」会让人以为这一区漏片了。
            let ownSource = (category == .magnet || category == .xxxclub || category == .sophia)
            out.append(ownSource
                       ? "—— 这一区吃自己的数据源，不查位图表（查表 0 正常）——"
                       : "—— 这一区一条都没命中 ——")
        } else {
            out.append("")
            out.append("—— 前 \(shownSamples.count) 条 ——")
            for it in shownSamples { out.append(detail(it, category: category, favorites: favorites)) }
        }

        out.append("")
        out.append("（整份报告只含片名 / 目录 / 标签这类片单信息，不含账号、密钥、播放地址）")
        return out.joined(separator: "\n")
    }

    private static func detail(_ it: VideoItem,
                               category: VaultCategory,
                               favorites: Set<String>) -> String {
        var flags: [String] = []
        if it.tags.contains(VideoItem.weeklyTag) { flags.append("周更标") }
        if it.tags.contains(VideoItem.eutvbPackTag) { flags.append("中文合集标") }
        if it.looksChineseNative { flags.append("中文原盘") }
        if it.looksJapanese { flags.append("日本片") }
        if it.is4KQuality { flags.append("4K") }
        let live = category.matches(it, favorites: favorites)
        let mask = it.inZone(category, favorites: favorites)
        // 一行一行拼：整段写成一个 + 长表达式时，编译器类型推断会直接超时
        // （云端 build 报的就是这行 "unable to type-check this expression in reasonable time"）
        let codeText = it.code.isEmpty ? "—" : it.code
        let studioText = it.strictStudio.isEmpty ? "—" : it.strictStudio
        let tagText = it.tags.joined(separator: ", ")
        let flagText = flags.joined(separator: ", ")
        let liveText = live ? "进" : "不进"
        let maskText = mask ? "进" : "不进"
        var lines: [String] = []
        lines.append(it.title)
        // VideoItem 上没有 folder / cat 字段（那两样在 CloudLibrary.Node 上），
        // 这里给出来的是这条片自己的身份：真实文件名、番号、严格厂牌、画质
        lines.append("    文件=「\(it.fileName)」 番号=\(codeText) 严格厂牌=\(studioText) 画质=\(it.res.isEmpty ? "—" : it.res)")
        lines.append("    标=[\(tagText)] 特征=[\(flagText)]")
        lines.append("    现判=\(liveText) 查表=\(maskText)")
        return lines.joined(separator: "\n")
    }
}
