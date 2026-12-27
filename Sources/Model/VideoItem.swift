import Foundation
import CoreGraphics

/// 一部片子。字段来源是站上的 home-data.json，类型不完全统一，
/// 所以这里统一按宽松方式解析，缺字段也不至于整条丢掉。
struct VideoItem: Identifiable, Hashable {
    let id: String
    let title: String
    /// 这部片在网盘里那个文件的名字（含扩展名）。
    /// 站上的 title 是加工过的名字，跟真实文件常常对不上；拿真名去比对才不会认错片。
    /// 空 = 这一条不是从网盘文件来的，或者还没问到。
    let fileName: String
    let code: String
    let coverPath: String
    let date: String
    let tags: [String]
    let res: String
    let playPath: String
    let embedURL: String
    let source: String
    let label: String
    let duration: Int
    /// 片源页地址（missav 这类外站源换地址时要用到）
    let pageURL: String
    /// 女优（自动识别出来的，分类和筛选都靠它）
    let actress: String
    /// 一部片挂多个女优时全列出来
    let actressAll: [String]
    /// 文件体积（字节）。同一部片有 4K/1080P 两条时，同画质里留体积大的那份（码率高）。
    /// 0 = 站上没给。
    let sizeBytes: Int

    /// 站上那张原图（`site_poster`）。八个系列的封面走官网那张，
    /// 官网 CDN 抽风时用它顶上 —— 以前只在有官网图时整张换掉，一挂就是一片黑卡。
    var siteCover: String = ""

    /// 115 报回来的真实高度（像素）。0 = 不知道。
    ///
    /// 用户点出来过：「卡片写着 4K，点开片子是 1080」。原因是画质以前只看
    /// res 字符串、4K 标签、目录名 —— 115 里有些片躺在「4K」目录下、上游也打了 4K 标，
    /// 实际文件就是 1080。真高度在这儿，它说了算，谁标什么都不好使。
    var pxH: Int = 0

    /// 这部片在网盘里所在的那个目录（`Lada原档破解`、`有码破解合集`，深扫到子目录时
    /// 也可能是子目录的名字，比如 `ADN-804`）。空 = 不知道。
    ///
    /// 4.473：**判断「这条其实是日本有码原档」只能靠目录出身，靠不了片名。**
    /// 「Lada 原档破解」那个目录里，`-U` / `_LTX` / `prob4` 是真破解过的，
    /// 光秃秃一个番号的是原档（马赛克原封不动）；可片名经常被上游洗得干干净净
    /// （用户这轮的 `ADN-804` 就没有任何标记），光看片名认不出来。
    var folderPath: String = ""

    /// 这部片「加入 115 网盘」的时间（unix 秒，0 = 不知道）。
    /// 4.436：LTXDA 合集这种按目录整块镜像的区，新丢进文件夹的片要排最前面。
    /// 115 的列表接口自带这个时间，扫盘时记在 Node 上，这里带着用来排序。
    var addedAt: Int = 0

    /// 这条片第一次进本机片库的时间（unix 秒，0 = 不知道）。
    /// 4.442：115 不给「加入网盘时间」时（老接口 / 转存那批常是 0），
    /// 用它兜底排序 —— 刚进来的就排前面，别让用户以为新片没进区。
    var firstSeen: Int = 0

    /// 这条片在官网核过的系列名 / 官网场景 id（片墙索引给的）。
    /// 片子自己说得出身份，就不用再去片名里猜 —— 猜错了用户点 Vixen 会串进别家的片。
    var seriesHint: String = ""
    var vgHint: String = ""

    /// 有站内直链，可以走 libmpv 原生解码
    var isNativePlayable: Bool { !playPath.isEmpty }

    /// 画质档位：2160p/4K = 3，1080P = 2，720P = 1，认不出 = 0。
    /// res 字段偶尔是空的，所以退回片名里找一遍。
    var qualityRank: Int {
        let hay = (res + " " + title).uppercased()
        if hay.contains("4K") || hay.contains("2160") || hay.contains("UHD") { return 3 }
        if hay.contains("1080") || hay.contains("FHD") { return 2 }
        if hay.contains("720") { return 1 }
        return 0
    }

    /// 换一张封面（同一部片在 115 里可能是另一个 pickcode，站上那份才有官方海报）
    func withCoverPath(_ path: String) -> VideoItem {
        let json: [String: Any] = [
            "id": id, "title": title, "fname": fileName, "code": code, "cover": path, "date": date,
            "tags": tags, "res": res, "play": playPath, "embed": embedURL,
            "source": source, "label": label, "dur": duration, "page": pageURL,
            "actress": actress, "actressAll": actressAll, "size": sizeBytes,
            "sitecover": siteCover, "series": seriesHint, "vg": vgHint,
            "h": pxH, "added": addedAt, "folder": folderPath
        ]
        return VideoItem(json: json) ?? self
    }

    /// 把这条卡存成一份字典。收藏快照用它 —— 片墙 / 专区里那批卡不在主片库里，
    /// 只存 id 的话收藏页永远捞不到。
    var snapshot: [String: Any] {
        ["id": id, "title": title, "fname": fileName, "code": code, "cover": coverPath,
         "date": date, "tags": tags, "res": res, "play": playPath, "embed": embedURL,
         "source": source, "label": label, "dur": duration, "page": pageURL,
         "actress": actress, "actressAll": actressAll, "size": sizeBytes,
         "sitecover": siteCover, "series": seriesHint, "vg": vgHint,
         "h": pxH, "added": addedAt, "folder": folderPath]
    }

    /// 只有外站页面，只能内嵌播放
    var isEmbedOnly: Bool { playPath.isEmpty && !embedURL.isEmpty }

    /// 角标：4K / 1080P / 中字
    var resolutionBadge: String? {
        if res.uppercased().contains("4K") { return "4K" }
        if res.uppercased().contains("1080") { return "1080P" }
        return nil
    }

    var hasChineseSubtitle: Bool {
        tags.contains { $0.contains("中字") || $0.contains("中文字幕") }
    }

    // MARK: - 派生字段（每条只算一次）

    /// 一条片子上「算一次要跑正则/拼字符串」的那几样，打包缓存。
    ///
    /// 为什么：主屏每切一次区都要把整库过一遍（东京都三千多条 × 十四个区），
    /// 每条都要判 4K、判中字、算去重键 —— 这些以前每次现算，
    /// 切区那一下就是 0.5～1.6 秒的主线程卡死（模拟器实测）。
    /// 现在按「条目 id + 内容指纹」记住，主线程只做查表。
    struct Facts {
        let is4K: Bool
        let hasCN: Bool
        let identity: String
        /// 日本区两路来源的归属，切区时只看这两位，不再逐条翻标签数组。
        let isLTX: Bool
        let isJasna: Bool
    }

    private static let factsLock = NSLock()
    private static var factsCache: [String: (stamp: Int, facts: Facts)] = [:]

    /// 影响上面那几样结果的字段变了，缓存才作废（标题/文件名改了、画质字段变了）。
    var factsStamp: Int {
        var h = Hasher()
        h.combine(title)
        h.combine(fileName)
        h.combine(code)
        h.combine(res)
        h.combine(pxH)
        h.combine(playPath)
        h.combine(tags.count)
        return h.finalize()
    }

    var facts: Facts {
        let stamp = factsStamp
        Self.factsLock.lock()
        if let hit = Self.factsCache[id], hit.stamp == stamp {
            Self.factsLock.unlock()
            return hit.facts
        }
        Self.factsLock.unlock()
        let f = computeFacts()
        Self.factsLock.lock()
        // 4.424：**上限必须大于「库容量」。**
        //
        // 老上限 4 万，而用户主库 24,740 条 —— 一条一个键刚好压线，
        // 只要再算几条就把整张表清空，然后从头再算一遍。清空那一刻起，
        // 界面上每一次「点一下」都在重算两万四千条的 4K / 中字 / 身份，
        // 这就是「点几下就卡死」最典型的形状：越点越卡、放一会儿又好了。
        // 现在放到 16 万（一条几十字节，两万多条也就几兆），宁可多吃几兆内存。
        if Self.factsCache.count > 160_000 { Self.factsCache.removeAll(keepingCapacity: true) }
        Self.factsCache[id] = (stamp, f)
        Self.factsLock.unlock()
        return f
    }

    /// **只查缓存、绝不现算**的身份键。
    ///
    /// 4.452：主屏去重以前是 `it.identityKey`，也就是 `facts.identity` —— 缓存里没有就现算，
    /// 一条要「认番号 + 规范化片名」。用户报「LTXDA 区返回片单时会卡住」：
    /// 那一区 600 多条、正好低于「冷启动降级」那条 1200 的门槛，于是每条都老老实实现算，
    /// 全压在主线程上。现在主屏只查缓存，没缓存就先退回便宜钥匙（番号）。
    /// 代价只是「预热没跑完之前，同片不同版本可能暂时多几张卡」——预热一完
    /// `nvWarmDone` 会重算一次，那时全是查缓存，几十毫秒。
    var cachedIdentity: String? {
        let stamp = factsStamp
        Self.factsLock.lock(); defer { Self.factsLock.unlock() }
        if let hit = Self.factsCache[id], hit.stamp == stamp { return hit.facts.identity }
        return nil
    }

    private func computeFacts() -> Facts {
        // LTX / Jasna 的归属规则跟 VaultCategory.matches 里那两条必须一字不差：
        // 以前是每次切区都对每条片跑两遍 `tags.contains { … }` 闭包，
        // 五千条 × 十四个区，光闭包和临时数组就够主线程喝一壶。
        let hasLTXTag = tags.contains("LTX") || tags.contains("LTX4K")
        let ltx = tags.contains("LTX无码破解") || hasLTXTag || playPath.contains("/ltx/")
        var jasna = tags.contains("Jasna无码破解")
        if !jasna {
            let anyWuma = tags.contains { $0.contains("无码破解") }
            let anyWestern = tags.contains { $0.contains("欧美") }
            jasna = !ltx && !anyWestern && anyWuma
        }
        return Facts(is4K: computeIs4K(), hasCN: computeHasCN(),
                     identity: CoverStore.identityKey(code: code, title: displayTitle),
                     isLTX: ltx, isJasna: jasna)
    }

    // MARK: - 「这条属于哪些区」的位图

    /// 一条片子属于哪些专区，预先算成位图。切区 / 数数时只做一次位与。
    /// 以前是每条片子 × 每个专区的 `matches`（里面还有闭包和字符串比较）。
    private static let maskLock = NSLock()
    private static var maskCache: [String: UInt64] = [:]
    /// 这张位图表建的时候，官网总账是不是就绪的。
    ///
    /// 4.370/420：这一位必须单独记。表在总账就绪前建的那一轮里，「欧美TVB」那一位是空的；
    /// 光看 `VixenGroupCatalog.shared.ready` 事后变 true 没用 —— 表还是缺一位，
    /// 切进欧美区就会空。凡是「表不是就绪后建的」，这一格一律现算。
    private static var maskHasCatalog = false
    /// 预热跑完了没有。自检要等它，不然量到的是冷缓存。
    ///
    /// 4.372/422：语义收窄成「这一轮预热结束了」—— 被掐断也算结束。
    /// 「表建全没有」另看 `maskComplete`。混成一个的后果见那一位的注释。
    private(set) static var warmFinished = false
    /// 位图表是不是**全部**条目都进去了。
    ///
    /// 4.372/422：以前只有 `warmFinished` 一个位，而它有两个含义：
    /// ①这一轮跑完了 ②表是全的。计时探针醒来一掐（HeavyGuard），预热直接 return，
    /// ①永远 false、②其实只做了一半 —— 于是 `inZone` 每遇到表里没有的条目
    /// 就去算「14 个专区全量」，主线程上一条两百来微秒，几千条就是几秒。
    /// 现在分开：没建全就只算当前这一个区（便宜），建全了才算全量并写回。
    private(set) static var maskComplete = false
    /// 这一轮的表是**从磁盘读回来的**，还是整库重算的。
    ///
    /// 4.375/425：这一位只为了自检能自证 —— 「切区卡不卡」的修复有没有生效，
    /// 看这一行就够了，不用再去读二十行耗时数字。
    ///
    /// 4.421/473：**改成「一旦读回来过就一直算读回来」**（不再每轮预热开头归零）。
    /// 用户那台机器上片单隔几分钟就重建一次，每重建一次就起一轮预热、把这一位打回 false，
    /// 于是诊断里永远写「从磁盘读回：否」—— 哪怕表和缓存明明都是从盘上接过来的。
    /// 这个标志要回答的是「这张表有没有从盘上继承过来」，不是「此刻这一轮是不是纯读盘」。
    private(set) static var maskFromDisk = false

    /// 建表这条链上「现在到哪一步了」——诊断里原话抄出去。
    ///
    /// 12-18 那份报告只写「位图表 25093 行（没建全）」，条数一条不缺却是没建全，
    /// 到底是在跑、被顶掉、还是压根没启动，报告里一个字都看不出来。
    /// 以后这一行会写出「缺口 2/25093 一次补齐」「被新片单顶掉（算到 8019/25093）」这种话。
    private static var warmNoteRaw = ""
    static var warmNote: String {
        maskLock.lock(); defer { maskLock.unlock() }
        return warmNoteRaw
    }
    static func setWarmNote(_ s: String) {
        maskLock.lock(); warmNoteRaw = s; maskLock.unlock()
    }
    /// 建表途中往盘上存过几次（4.429）。
    ///
    /// 这一位是给「第一次开机为什么还要等」定罪用的：
    /// 存 0 次 = 一张表都没落上，下一次开机必然从第一条重算；
    /// 存过几次 = 就算被拉闸，下一次启动也是从这里接着算，不会再回到零。
    private(set) static var maskPartialSaves = 0
    /// 每条的 facts（身份 / 4K / 中字）算完没有。
    ///
    /// 跟 `warmFinished` 分开（4.328/377）：facts 不依赖官网总账，总账没就绪也能先算；
    /// 去重只要能读 facts 就能走完整版，不用跟着总账一起等。
    private(set) static var factsWarmed = false
    /// 阶段二（厂牌 / 严格厂牌 / 欧美场景解析）也跑完了没有。
    ///
    /// 4.374/424：自检量的那一轮如果撞在这段上，欧美TVB 的「去重·解析」就是冷缓存，
    /// 一条要重跑一遍日期正则 + 词表（13945 条 ≈ 700ms）。423 报告里这项
    /// 抬了缓存上限还是 736ms —— 不是上限不够，是自检开量时这段根本还没跑。
    /// 现在自检先等这一位，量到的是「预热跑完之后」的真实数字。
    private(set) static var warmAllDone = false
    /// 阶段二是不是正在跑（自检等它时用来判断「还没开始」还是「正在跑」）
    private(set) static var warmStudiosRunning = false
    /// 阶段二有没有**结论**：跑完了、或者明确放弃了，都算有结论。
    ///
    /// 4.377/427：以前自检只认 `warmAllDone`，而它只有一个地方置 true（阶段二正常收尾）。
    /// 阶段二中途一被顶掉 / 被 HeavyGuard 拉闸，`warmAllDone` 就**永远**是 false，
    /// 而位图表其实早就建全了 —— 于是每一份报告都顶着「别拿这些数字判界面快慢」。
    /// 426 报告里「阶段二没收尾 · 预热没起来」就是这个：不是预热慢，是旗子没人翻。
    private(set) static var warmStudiosSettled = false
    /// 阶段二没跑完时的原因（给报告说人话用）。
    private(set) static var warmStudiosNote = ""
    /// 阶段二已经算过的条目 id。
    ///
    /// 4.421/473：片单反复重建时，每一轮阶段二都从头再算一遍是最亏的 ——
    /// 两万多条、光「跳过日系和中文字幕片」这一遍也要几十毫秒，而真正贵的是
    /// 那批带「欧美」标 / 4K 的片（每条二三十毫秒）。记下来只补新片就够了。
    private static var studiosDoneIDs = Set<String>()
    /// 阶段一是不是正在跑。
    ///
    /// 4.374/424：自检等位图表时要用它做闸门。模拟器里主片单会被后台重建冲成空的，
    /// 那时候预热压根没起（`guard !list.isEmpty`），`maskComplete` 永远 false ——
    /// 自检就在准备阶段白等满 30 秒（云端日志：`等位图表 32511ms · 表缺 · 0 条`）。
    /// 现在只在「真有一条预热在跑」的时候等。
    private(set) static var warmInFlight = false

    /// 自检用：位图表建了多少条 / 建的时候总账就绪没有。
    /// 这两个数是「切区慢」的总开关 —— 表没建全，所有区都在逐条现算，
    /// 报告里没这一行，就只能看着各区毫秒数干猜。
    static var maskStats: (rows: Int, nonZero: Int, finished: Bool, hasCatalog: Bool, complete: Bool,
                           studiosSettled: Bool, studiosNote: String, studiosDone: Bool,
                           studiosRunning: Bool, studiosCount: Int) {
        maskLock.lock()
        let n = maskCache.count
        // 4.420：**「有几条真的带专区位」必须单独报出来。**
        //
        // 4.419 云端自检出了一份「位图表 1432/1432 条建全了、各专区却全是 0 条」的报告：
        // 行数对得上，可每一行的位是 0 —— 只看行数根本发现不了，得看这个数。
        var live = 0
        for (_, m) in maskCache where m != 0 { live += 1 }
        maskLock.unlock()
        // 4.378/428：`settled` 只说明「阶段二有结论」，不代表它跑完了 ——
        // 被 HeavyGuard 拉闸、被新一轮顶掉，都算「有结论」，但那时厂牌/欧美解析的缓存是空的。
        // 报告要区分这两件事：一个是「这一轮就这么结束了」，一个是「缓存热的」。
        return (n, live, warmFinished, maskHasCatalog, maskComplete,
                warmStudiosSettled, warmStudiosNote, warmAllDone,
                warmStudiosRunning, studiosDoneIDs.count)
    }

    /// 这条在不在某个专区。位图命中就直接给答案；没预热到（新条目）才退回真判定。
    func inZone(_ c: VaultCategory, favorites: Set<String>) -> Bool {
        if c == .favorite { return favorites.contains(id) }
        // 4.438 / 4.460：目录镜像区 + 「按标签/来源直判」那几格（jasna / ltx / missav）
        // 一律不听位表 —— 见 `isTagDirect`。位表里这位是 0 也好、表里没这行也好，
        // 判据自己说了算。
        if c.isTagDirect { return c.matches(self, favorites: favorites) }
        // 4.397：中文合集永远不进「欧美TVB」区 —— 这一条**不看位图表**。
        //
        // 4.396 只改了 matches，可老用户盘上那份位图表是 4.3xx 建的，
        // 「历年欧美TVB4K中文合集」里那几百条带着 eutvb 那一位，装上新版照样命中查表那条路
        // → 用户看到的就是「改了，还是老样子」。判定规则和缓存对不上，就必须在消费这一位时兜住。
        if c == .eutvb {
            let pre = Self.preFlag(self)
            // 「历年中文合集」永不进这一区（4.396 的口径，不看表）
            if pre.pack { return false }
            // 中文原盘不进这一区（4.408 的口径，不看表）
            if pre.cn { return false }
        }
        Self.maskLock.lock()
        let mask = Self.maskCache[id]
        Self.maskLock.unlock()
        if let mask {
            // 4.424：**表里有这一条就照表，不在调用线程现算。**
            //
            // 老写法在这里 `!maskHasCatalog` 时退回 `cheapEutvb` —— 那一步要建 facts、
            // 要问 `studio`，而 `inZone` 会被整库循环调用。哪条线程在数它，
            // 哪条线程就被按住。现在位表从第一秒起就带「便宜近似」的那一位
            // （见 `warmFacts`），这里只查表；补丁跑完再把这一位换成精确结论。
            if c == .eutvb, !Self.maskHasCatalog { Self.requestEutvbPatch() }
            return mask & c.bit != 0
        }

        // 表里没有这一条（预热还没轮到它、或者是刚并进来的新片）。
        //
        // 4.416：**主线程一律不现算。** 老写法是 `return c.matches(...)`，
        // 上面那段注释说的代价一样存在：一条就是二三十毫秒。
        // 现在交给后台补位，界面先按「暂时不在这一区 / 用便宜近似」处理；
        // 补完会发 `.nvWarmDone`，界面自己重算一遍。
        Self.noteMaskMiss()
        if c == .eutvb { return Self.cheapEutvb(self) }
        return false
    }

    /// 一次取整张表来过滤，别在循环里一条一条加锁。
    ///
    /// 4.416：整库两万四千条 × 每条的 NSLock 加解锁，本身就要几十毫秒；
    /// 快照一次（字典拷贝，两三毫秒）之后循环里只做字典查找。
    static func maskSnapshot() -> [String: UInt64] {
        maskLock.lock()
        let m = maskCache
        maskLock.unlock()
        return m
    }

    /// 带快照的 `inZone`：整库过滤用这个。
    func inZone(_ c: VaultCategory, favorites: Set<String>,
                snapshot: [String: UInt64]) -> Bool {
        if c == .favorite { return favorites.contains(id) }
        // 4.438 / 4.460：目录镜像区 + 标签/来源直判那几格，位表不参与（见 `isTagDirect`）。
        if c.isTagDirect { return c.matches(self, favorites: favorites) }
        if c == .eutvb {
            let pre = Self.preFlag(self)
            if pre.pack || pre.cn { return false }
        }
        guard let m = snapshot[id] else {
            // 表里没有这一条（新片 / 预热还没轮到）。这里也不现算：
            // 交给后台 `fillZoneInBackground` 补进表，补一批界面刷一次。
            if c == .eutvb { Self.requestEutvbPatch() }
            return false
        }
        if c == .eutvb, !Self.maskHasCatalog { Self.requestEutvbPatch() }
        return m & c.bit != 0
    }

    /// 「欧美TVB」这一位的便宜近似。
    ///
    /// 只用已经缓存好的字段（`looksJapanese` / 4K / 厂牌标签），**绝不去碰官网总账**。
    /// 用途只有一个：位图还没按总账补齐的那几十秒里，这个区不是空的。
    /// 精确结论由后台补丁写回位表，补完这个函数就不再被走到。
    /// 目录名是不是「周更落地目录」那一类（`2026欧美TVB4K合集`）—— 纯字符串判断。
    ///
    /// 4.421：`matches` 是在后台核上跑的，而 `CloudLibrary` 整个类在主线程隔离上，
    /// 从预热里直接调它会被编译器拦住（也会把主线程拖进来）。这里只做字符串判断，
    /// 口径跟 `CloudLibrary.isWeeklyFolder` 的最宽那一条一致：带 tvb、带 4k 或「合集」，
    /// 但「中文 / 中字 / 历年 / 精选」那几类合集不算。
    static func folderLooksWeekly(_ folder: String) -> Bool {
        let f = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !f.isEmpty else { return false }
        let low = f.lowercased()
        if low.contains("中文") || low.contains("中字") { return false }
        if low.contains("历年") || low.contains("精选") { return false }
        guard low.contains("tvb") else { return false }
        return low.contains("4k") || f.contains("合集")
    }

    static func cheapEutvb(_ it: VideoItem) -> Bool {
        let pre = preFlag(it)
        if pre.pack || pre.cn || pre.jp { return false }
        if it.tags.contains(VideoItem.eutvbPackTag) { return false }
        if it.tags.contains(VideoItem.kakaTag) || it.tags.contains(VideoItem.packTag) { return false }
        // 4.421：跟 `matches(.eutvb)` 保持同一套口径 —— 网盘里归到欧美的直接算。
        if it.tags.contains("115·欧美") { return true }
        let weekly = it.tags.contains(VideoItem.weeklyTag)
        if !weekly, it.surelyNot4K { return false }
        if it.studio.isEmpty { return false }
        return weekly ? true : it.is4KQuality
    }

    /// 建位图表时用的近似版：**一个字都不碰官网总账**。
    ///
    /// 4.427：4.424 为了「欧美TVB 区一开就有片」，让建表循环对每一条都调 `cheapEutvb`，
    /// 而它里面那句 `it.studio` 在冷缓存下要走 `computeStudio` —— 认厂牌、分词、
    /// 再拿片名去总账里比一场，一条二三十毫秒。1432 条就是四十多秒，
    /// 两万四千条就是十几分钟：**建表永远跑不完 → 位图表永远存不到盘上 →
    /// 下一次开机照样从头算**。用户说的「第一次开机那段等待」就是这么被锁死的。
    ///
    /// 现在这一段只看标签（纯字符串），精确结论仍由后台补丁 `requestEutvbPatch` 覆盖。
    /// 代价只有一处：补丁没跑完之前，「欧美TVB」区里少了那批「没有欧美标签、
    /// 只能靠片名认出厂牌」的片；补完就齐。比「开机卡十几分钟」划算得多。
    /// 建表专用的「这条算不算欧美片」——**只看标签，不问厂牌、不碰总账**。
    ///
    /// 4.432：`.western` 的正式判定是 `tags.contains("欧美") || !studio.isEmpty`，
    /// 不带欧美标的每条都要跑一遍 `computeStudio`；`.eu4k` 又算一遍。
    /// 建表（每块 160 条）里这两下就是实打实的耗时，而这两个区界面上已经撤了、
    /// 只喂分类计数 —— 用标签判足够，精确值留给切区时的现算。
    static func quickWesternTag(_ it: VideoItem) -> Bool {
        if it.tags.contains("欧美") || it.tags.contains("115·欧美") { return true }
        let hay = it.label + " " + it.tags.joined(separator: " ")
        if case .some = MagnetParse.studioVerdict(hay) { return true }
        return false
    }

    /// 建位图表时「这一条属于哪些区」——**便宜版**，只看标签，不问厂牌 / 总账。
    ///
    /// 4.452：以前这段判定的代码直接写在预热的循环里，只有那一条路过。这一版要加
    /// 一条「缺口很小就一次算完」的快通道，两处必须用同一套判定 —— 抽出来，谁都别再改单边。
    static func cheapMask(_ it: VideoItem) -> UInt64 {
        var m: UInt64 = 0
        for c in VaultCategory.allCases where c != .favorite {
            // 4.424：`eutvb` 这一位写「便宜近似」，精确结论由后台补丁覆盖。
            if c == .eutvb {
                if Self.cheapEutvbNoCatalog(it) { m |= c.bit }
                continue
            }
            // 4.432：「是不是欧美片」也别在建表时问厂牌（见 `quickWesternTag`）。
            if c == .western {
                if Self.quickWesternTag(it) { m |= c.bit }
                continue
            }
            if c == .eu4k {
                if Self.quickWesternTag(it), it.is4KQuality { m |= c.bit }
                continue
            }
            if c.matches(it, favorites: []) { m |= c.bit }
        }
        if it.tags.contains(VideoItem.eutvbPackTag) { m &= ~VaultCategory.eutvb.bit }
        return m
    }

    static func cheapEutvbNoCatalog(_ it: VideoItem) -> Bool {
        let pre = preFlag(it)
        if pre.pack || pre.cn || pre.jp { return false }
        if it.tags.contains(VideoItem.eutvbPackTag) { return false }
        if it.tags.contains(VideoItem.kakaTag) || it.tags.contains(VideoItem.packTag) { return false }
        if it.tags.contains("115·欧美") { return true }
        let weekly = it.tags.contains(VideoItem.weeklyTag)
        if weekly { return true }
        if it.surelyNot4K { return false }
        // 标签里认得出欧美厂牌（纯字符串解析，不问总账）
        let tagHay = it.label + " " + it.tags.joined(separator: " ")
        if case .some = MagnetParse.studioVerdict(tagHay) { return it.is4KQuality }
        return false
    }

    /// 「这条片名是不是日系 / 中文原盘 / 中文合集」——缓存起来。
    ///
    /// 以前 `inZone` 对每一条都现算 `ChineseNative.quick`（整串扫一遍、还 lowercased），
    /// 一屏几百条就是几十毫秒。这几个结论跟条目内容绑死，算一次就够。
    struct PreFlag {
        let pack: Bool   // 历年中文合集
        let cn: Bool     // 中文原盘
        let jp: Bool     // 日系番号 / 假名
    }

    private static let preLock = NSLock()
    private static var preCache: [String: (stamp: Int, flag: PreFlag)] = [:]

    static func preFlag(_ it: VideoItem) -> PreFlag {
        let stamp = it.factsStamp
        preLock.lock()
        if let hit = preCache[it.id], hit.stamp == stamp {
            preLock.unlock()
            return hit.flag
        }
        preLock.unlock()
        let f = PreFlag(pack: it.tags.contains(VideoItem.eutvbPackTag),
                        cn: ChineseNative.quick(it.title, code: it.code),
                        jp: it.looksJapanese)
        preLock.lock()
        if preCache.count > 160_000 { preCache.removeAll(keepingCapacity: true) }
        preCache[it.id] = (stamp, f)
        preLock.unlock()
        return f
    }

    /// 把一条的专区位图收进缓存。
    ///
    /// 4.369/419：这里的上限原来是 20000，而主库现在两万四千多条 ——
    /// 第 20001 条一进来就把**整张表清空**，接下来的每一条 `inZone` 都退回
    /// 「逐条把 14 个专区各算一遍」（里面还有厂牌、官网总账、闭包）。
    /// 自检里 Jasna「列表 4869ms / 分区筛选 4653ms」、115 库「列表 1005ms」
    /// 就是这张表被自己清掉之后重算的代价。
    /// 现在上限放到 12 万（一条 8 字节 + 键，全库也就两三兆），
    /// 真到上限也只停止收新条目，绝不清空 —— 清空等于让全库重算一遍。
    /// 把已算好的一批位图并进表（预热过程中每 2048 条一次）。
    ///
    /// 位图表换过几轮。
    ///
    /// 4.438：**界面那份「这一区多少部」是按位表算完就缓存的，而位表是异步接回来的。**
    /// 4.430 把读盘成功那条路改成「装好表就 return」之后，就不再走建表那条会发
    /// `.nvWarmDone` 的收尾了 —— 于是片单一到先按空表数了一遍（全区 0 部），
    /// 表随后从盘上读回来，可没有人再数一遍。用户那份 LTXDA 报告
    /// 「界面 0 部 · 查表 519 部」就是这么来的：数字不是错的，是旧的。
    /// 这个计数器是给界面那边一个便宜的「表换过了，得重数」信号。
    private static var maskGen: UInt64 = 0
    static var maskGeneration: UInt64 {
        maskLock.lock(); defer { maskLock.unlock() }
        return maskGen
    }

    /// 「位表换了，界面该重算」——统一从这里发，别让每条分支各写一遍。
    ///
    /// 4.438：以前只有「建表跑完」那条收尾会发 `.nvWarmDone`。读盘成功那条分支
    /// （真机上最常见的一条，24740 行 57ms 读完）直接 return，一声不吭 ——
    /// 界面的列表和分类条就永远停在第 0 秒那份空结果上。
    static func postWarmDone() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .nvWarmDone, object: nil)
        }
    }

    /// 4.375/425：以前是整库算完才一次性 `maskCache = masks`，在那之前表是空的，
    /// 用户切区每一条都要现算 —— 两万四千条就是两秒多。现在边算边写回，
    /// 最坏情况也只现算还没轮到的那些。
    private static func mergeMasks(_ add: [String: UInt64]) {
        guard !add.isEmpty else { return }
        maskLock.lock()
        for (k, v) in add { maskCache[k] = v }
        // 4.438：**这里刻意不抬版本号。** 建表是一块一块（每 160 条）写进来的，
        // 每块都抬一次的话，界面会跟着每帧重排整库（两万多条），
        // 建表那几十秒就变成「能点但一直抖」。中途那批由 `zoneFilledNote`
        // （一秒最多一次）负责刷；整表装好 / 建完 / 补丁跑完这几处才抬版本。
        maskLock.unlock()
    }

    /// 按位「或」合并。
    ///
    /// 补位（fillZoneInBackground）一定要用这一条：那边一拍快照就循环几秒，
    /// 期间建表 / 补丁可能已经给同一条写好了别的位；直接覆盖会把那些位抹掉，
    /// 抹掉的那一格下次仍然「表里有这一条、这一位是 0」，又回到新片进不了区的老路。
    private static func mergeMasksOr(_ add: [String: UInt64]) {
        guard !add.isEmpty else { return }
        maskLock.lock()
        for (k, v) in add { maskCache[k] = (maskCache[k] ?? 0) | v }
        maskLock.unlock()
    }

    private static func stashMask(_ id: String, _ m: UInt64) {
        maskLock.lock()
        if maskCache.count < 120_000 || maskCache[id] != nil { maskCache[id] = m }
        maskLock.unlock()
    }

    /// 把「按目录整块镜像」那三区的位，按标签对齐一次。
    ///
    /// 为什么还要这一层：4.438 起这三区（LTXDA 合集 / 卡卡中字 / 欧美TVB 中文合集）
    /// 在界面上已经**直接按标签判**，位表坏了也不影响出片。但位表里那一位还得跟上 ——
    /// 诊断报告里的「位=1 几条」、以及别处按位取的地方都要看它。盘上那张表里的这一位
    /// 常常是旧的（这部片当时还叫普通 LTX，按旧目录建的位），所以开机读到表就对齐一遍。
    ///
    /// 只补不清：标签有就置位。清位做不到「稳妥」——标签本身也可能是一轮没扫全的结果，
    /// 清掉会让本来该在区里的片消失，那比多一条更难受。
    static func reconcileMirrorBits(_ list: [VideoItem]) {
        guard !list.isEmpty else { return }
        let base = maskSnapshot()
        let pairs: [(VaultCategory, String)] = [
            (.ltxLadaPack, packTag), (.kakaSub, kakaTag), (.eutvbPack, eutvbPackTag)
        ]
        var add: [String: UInt64] = [:]
        for it in list {
            var bits = base[it.id] ?? 0
            var touched = false
            for (c, tag) in pairs where it.tags.contains(tag) && bits & c.bit == 0 {
                bits |= c.bit
                touched = true
            }
            if touched { add[it.id] = bits }
        }
        guard !add.isEmpty else { return }
        mergeMasksOr(add)
        maskGen &+= 1
        let ids = list.map { $0.id }
        let snap = maskSnapshot()
        let ready = maskHasCatalog
        ZoneMaskDisk.saveAsync(masks: snap, ids: ids, catalogReady: ready, verify: false)
        NVStage.background("目录镜像位对齐 \(add.count) 条")
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: zoneFilledNote, object: nil)
        }
    }

    /// 缺口小到「当场补完」就不该走分块长路。
    ///
    /// 4.452：现场（12-18 磁力库 v8）：条数 25093/25093、位也都不为 0，只因为片单换了一两条 id
    /// 就不算「整张对得上」，于是走 160 条一块、每块歇 45ms 的长路 —— 两万五千条要 7 秒多，
    /// 这期间 `maskComplete` 一直是 false，用户每切一区都在主线程现算 14 个区（就是那个卡）。
    /// 阈值取「300 条」和「整库 2%」里大的那个：两万五千条时 300 条够宽，小库也不会误判。
    static func smallGapFastPath(missing: Int, total: Int) -> Bool {
        guard total > 0, missing >= 0 else { return false }
        return missing <= max(300, total / 50)
    }

    /// 磁盘上那张表覆盖够不够全 —— 不到四分之三就别当成全表用。
    static func coverageEnough(_ have: Int, _ total: Int) -> Bool {
        guard total > 0 else { return false }
        return have * 4 >= total * 3
    }

    /// 建表途中定期落一份，下次开机可以接着算。
    ///
    /// 4.415：以前只在**整库跑完**那一刻落盘。用户两万多条跑了几十秒后按 Home、
    /// 或者被系统收掉，这一轮全白算，下次开机从零再来 —— 看起来就是「永远卡在打开」。
    /// 现在每跑一千多条存一次快照（后台写），中断了下次也能把已经算好的接着用。
    /// 4.458：把位表里「已经不在片单」的 id 裁掉。
    ///
    /// 12-18 自检日志：`warm-block · … · 内存里已 43573 行`，而库里只有两万五千条。
    /// 多出来的是扫盘换过 pickcode、磁力库换过帖子留下的老 id —— 这张表只增不减：
    /// 每一次统计、每一次落盘都带着它们走，文件越来越大，开机读回来还要多解一份。
    ///
    /// 只在**这一轮把整库跑完**之后裁（中途裁会把还没轮到的 id 当成删掉）。
    private static func trimMaskToCurrent(_ list: [VideoItem]) {
        let ids = Set(list.map { $0.id })
        var removed = 0
        maskLock.lock()
        if maskCache.count > ids.count {
            let before = maskCache.count
            maskCache = maskCache.filter { ids.contains($0.key) }
            removed = before - maskCache.count
        }
        maskLock.unlock()
        if removed > 0 {
            NVTrace.note("mask-trim · 位表裁掉 \(removed) 行已不在片单里的老 id（现 \(ids.count) 行）")
        }
    }

    private static func savePartial(_ list: [VideoItem], catalogReady: Bool) {
        let ids = list.map { $0.id }
        maskLock.lock()
        var snap: [String: UInt64] = [:]
        snap.reserveCapacity(ids.count)
        for id in ids { if let m = maskCache[id] { snap[id] = m } }
        maskLock.unlock()
        guard !snap.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            ZoneMaskDisk.save(masks: snap, ids: ids, catalogReady: catalogReady)
        }
    }

    /// 这一条属于哪些专区（位图）。缓存里有就直接给；没有就算一次全量并写回。
    /// 分类面板要的是**所有**专区的数量，一次算全量比「每个区各遍历一遍库」便宜得多。
    func zoneMask(_ favorites: Set<String>) -> UInt64 {
        // 4.397：老位图表里中文合集还带着 eutvb 位，计数面板会多算 —— 这里跟着摘掉。
        let pack = tags.contains(VideoItem.eutvbPackTag)
        Self.maskLock.lock()
        let cached = Self.maskCache[id]
        Self.maskLock.unlock()
        if let m = cached {
            // 4.424：位表里已经有「欧美TVB」这一位（阶段一写的便宜近似，
            // 或者补丁写的精确结论），这里就只查表，不再逐条建 facts 现算。
            let base = pack ? (m & ~VaultCategory.eutvb.bit) : m
            if !Self.maskHasCatalog { Self.requestEutvbPatch() }
            return base
        }

        // 表里没有这一条 —— 4.416：**主线程一律不现算**，连「十四个区全判一遍」也不行。
        //
        // 这个函数的调用方是「分类条上每个专区多少部」，它在主线程上遍历整库。
        // 以前对每条把十四个区各判一遍（里面还有官网总账比对），两万四千条就是几分钟。
        // 现在返回「便宜近似」（只有欧美TVB这一位能便宜地近似出来），精确值等后台补。
        Self.noteMaskMiss()
        return Self.cheapEutvb(self) ? VaultCategory.eutvb.bit : 0
    }

    /// 带快照的 `zoneMask`：分类条计数用这个（整库一遍，别一条一加锁）。
    func zoneMask(_ favorites: Set<String>, snapshot: [String: UInt64]) -> UInt64 {
        var m = snapshot[id] ?? 0
        if tags.contains(VideoItem.eutvbPackTag) {
            m &= ~VaultCategory.eutvb.bit
        } else if !Self.maskHasCatalog {
            // 补丁还没跑完：照表里的便宜近似给数（表里已经带着了），
            // 只在后台叫一声补精确结论 —— 不在调用线程现算。
            Self.requestEutvbPatch()
        }
        return m
    }

    // MARK: - 后台补「欧美TVB」那一位

    /// 主线程发现「这一位不可用」时叫一声，AppStore 收到就带片单去后台补。
    static let needEutvbPatchNote = Notification.Name("nv.eutvbPatchNeeded")

    private static var lastPatchAsk: CFAbsoluteTime = 0
    private static var eutvbPatchRunning = false
    private static var eutvbPatchGen: UInt64 = 0
    private static var maskMissSeen = false

    /// 有条目在位表里查不到（新片 / 预热还没轮到）——记一笔就够，别每次都通知。
    static func noteMaskMiss() {
        maskLock.lock()
        maskMissSeen = true
        maskLock.unlock()
    }

    static var hasMaskMiss: Bool {
        maskLock.lock(); defer { maskLock.unlock() }
        return maskMissSeen
    }

    /// 「欧美TVB」那一位是不是已经按官网总账补齐（4.416）
    static var maskCatalogReady: Bool {
        maskLock.lock(); defer { maskLock.unlock() }
        return maskHasCatalog
    }

    static func clearMaskMiss() {
        maskLock.lock(); maskMissSeen = false; maskLock.unlock()
    }

    /// 叫后台补「欧美TVB」那一位（节流：两秒内只叫一次）。
    static func requestEutvbPatch() {
        guard VixenGroupCatalog.shared.ready else { return }
        let now = CFAbsoluteTimeGetCurrent()
        maskLock.lock()
        let need = !maskHasCatalog && !eutvbPatchRunning && (now - lastPatchAsk > 2.0)
        if need { lastPatchAsk = now }
        maskLock.unlock()
        guard need else { return }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: needEutvbPatchNote, object: nil)
        }
    }

    // MARK: - 切区时按需补当前这一个区

    /// 用户切到某个区，而位表里还有条目没算过 —— 在**后台**把这一个区补上。
    ///
    /// 4.416：界面先显示「已经算好的那一批」，剩下的这里慢慢补进来（补一批就通知刷新一次）。
    /// 以前是主线程逐条现算，一条几百微秒到二三十毫秒，一万多条就是几分钟的僵死。
    static let zoneFilledNote = Notification.Name("nv.zoneFilled")

    private static var zoneFillRunning: Set<String> = []

    /// - Parameter force: 连「表里有这一条、但这一位没置」的也一起重判一遍。
    static func fillZoneInBackground(_ c: VaultCategory, list: [VideoItem],
                                     missing: Int, force: Bool = false) {
        guard missing > 0 || force, !list.isEmpty else { return }
        // 这三格不吃主片单（各有自己的数据源），补了也是空的
        if c == .magnet || c == .xxxclub || c == .sophia { return }
        let key = c.rawValue
        maskLock.lock()
        if zoneFillRunning.contains(key) { maskLock.unlock(); return }
        zoneFillRunning.insert(key)
        maskLock.unlock()

        DispatchQueue.global(qos: .utility).async {
            let base = maskSnapshot()
            var add: [String: UInt64] = [:]
            add.reserveCapacity(1024)
            var guardCount = 0
            var filled = 0
            var lastPost = CFAbsoluteTimeGetCurrent()
            for it in list {
                // 4.437：**「表里有这一条」不等于「这一位算对了」。**
                //
                // 老写法 `if base[it.id] != nil { continue }` 只看有没有这一行：
                // 一部片先按普通 LTX 归了区、位表里建了 LTX 那一位，后来扫盘把它归进
                // 「LTXDA 合集」（或补上了合集标），这一格的那一位始终是 0 ——
                // 表里有它，所以这里永远跳过；界面上「查表 519、列表 7 部」那种对不上
                // 有一半就是它。用户说的「新片压根没进这个区」正是这一条。
                // 现在：这一位已经是 1 的直接过；只有这一位是 0 的才重判（force 时）。
                if let bits = base[it.id] {
                    if bits & c.bit != 0 { continue }
                    if !force { continue }
                }
                guardCount += 1
                if c == .eutvb {
                    if cheapEutvb(it) { add[it.id] = (base[it.id] ?? 0) | c.bit; filled += 1 }
                } else if c.matches(it, favorites: []) {
                    add[it.id] = (base[it.id] ?? 0) | c.bit
                    filled += 1
                }
                if add.count >= 256 {
                    mergeMasksOr(add)
                    add.removeAll(keepingCapacity: true)
                    Thread.sleep(forTimeInterval: 0.008)
                    // 4.416：刷新**按时间节流**。
                    // 以前每 256 条就通知一次，界面每次都要把整库重新筛一遍（两万四千条），
                    // 补两万条就是八十次全库重算 —— 比不补还卡。一秒最多刷一次。
                    let now = CFAbsoluteTimeGetCurrent()
                    // 4.455：通知从 1 秒放到 2.5 秒 —— 每次通知都会让主线程整库重筛一遍，
                    // 补位一轮扫 6000 条、连排几轮时，界面就被这一串通知按住了。
                    if now - lastPost > 2.5 {
                        lastPost = now
                        DispatchQueue.main.async {
                            NotificationCenter.default.post(name: zoneFilledNote, object: nil)
                        }
                    }
                }
                // 一轮最多补六千条，剩下的下一轮接着来（别一口气占满后台）
                if guardCount >= 6000 { break }
            }
            mergeMasksOr(add)
            maskLock.lock()
            zoneFillRunning.remove(key)
            // 4.436：**补完就把位表版本号抬一格。**
            //
            // 用户那份 LTXDA 报告：查表 519 部、列表只有 7 部 —— 差的 512 部就是这一轮
            // 刚扫进文件夹的新片。位是补进来了，可这一路（mergeMasks）刻意不抬版本号，
            // 界面那份列表缓存只有收到 zoneFilled 通知才会重算；那条通知一秒最多一次、
            // 两秒内还会被直接丢掉 —— 丢掉一次，列表就永远停在补位前那 7 部上。
            // 抬一格版本号，`AppStore.syncMaskGeneration()` 下次取列表时会自己对上。
            if filled > 0 { maskGen &+= 1 }
            maskLock.unlock()
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: zoneFilledNote, object: nil)
            }
            // 4.437.2：一轮最多过六千条。整库两万多条时，被这一刀切掉的剩下那些
            // 以前再没有人来接着补（补完不抬 rev，界面也不会再点这里）——
            // 于是「后面那半库永远补不上」。这一轮真有进展就自己排下一轮；
            // 一轮下来一条都没补到，说明剩下的本来就都不属于这一区，停。
            if guardCount >= 6000, filled > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    fillZoneInBackground(c, list: list, missing: 1, force: true)
                }
            }
        }
    }

    private static func warmIsFull() -> Bool {
        maskLock.lock(); defer { maskLock.unlock() }
        return maskComplete
    }

    /// 在**后台**把「欧美TVB」这一位按官网总账精确补一遍，然后落盘。
    ///
    /// 这一段不能省：`patchEutvb` 以前只在「预热开始时总账就已经就绪」才跑，
    /// 可总账是异步加载的（0.4 秒起），而预热在合并片单那一刻就起了 ——
    /// 于是这个条件在真机上**几乎永远是 false**，那一格就永远走主线程现算。
    /// 现在改成：不管预热什么时候起的，总账一就绪就单独补这一位。
    static func patchEutvbInBackground(_ list: [VideoItem]) {
        guard VixenGroupCatalog.shared.ready, !list.isEmpty else { return }
        // 预热正在整表重写的时候别插进来：它的收尾是整张表覆盖，
        // 这里补好的位会被冲掉，而且「补齐」旗子已经亮了 —— 那一区就永远空着。
        // 预热收尾会发 .nvWarmDone，AppStore 收到后会再叫一次这里；万一没叫到，2 秒后自己再来。
        if warmInFlight {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                Self.patchEutvbInBackground(list)
            }
            return
        }
        maskLock.lock()
        if maskHasCatalog || eutvbPatchRunning { maskLock.unlock(); return }
        eutvbPatchRunning = true
        eutvbPatchGen &+= 1
        let gen = eutvbPatchGen
        let base = maskCache
        maskLock.unlock()

        DispatchQueue.global(qos: .utility).async {
            var add: [String: UInt64] = [:]
            add.reserveCapacity(1024)
            var i = 0
            let chunk = 160
            var lastPost = CFAbsoluteTimeGetCurrent()
            while i < list.count {
                maskLock.lock()
                let alive = (gen == eutvbPatchGen)
                maskLock.unlock()
                if !alive { break }
                let end = min(i + chunk, list.count)
                for it in list[i..<end] {
                    let pre = preFlag(it)
                    var m = base[it.id] ?? 0
                    if pre.pack || pre.cn || pre.jp {
                        m &= ~VaultCategory.eutvb.bit
                    } else if VaultCategory.eutvb.matches(it, favorites: []) {
                        m |= VaultCategory.eutvb.bit
                    } else {
                        m &= ~VaultCategory.eutvb.bit
                    }
                    add[it.id] = m
                    if add.count >= 512 {
                        mergeMasks(add)
                        add.removeAll(keepingCapacity: true)
                    }
                }
                i = end
                Thread.sleep(forTimeInterval: 0.01)
                // 补一批就让正在看的那一区把新条目铺出来（一秒最多一次）
                let now = CFAbsoluteTimeGetCurrent()
                // 4.455：同上，两秒半一次就够（欧美TVB 补位要跑两万多条）
                if now - lastPost > 2.5 {
                    lastPost = now
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: zoneFilledNote, object: nil)
                    }
                }
            }
            mergeMasks(add)

            maskLock.lock()
            let done = (gen == eutvbPatchGen)
            if done { maskHasCatalog = true; maskGen &+= 1 }
            let final = maskCache
            eutvbPatchRunning = false
            maskLock.unlock()
            guard done else { return }

            let ids = list.map { $0.id }
            DispatchQueue.global(qos: .utility).async {
                ZoneMaskDisk.save(masks: final, ids: ids, catalogReady: true)
            }
            // 精确位补好了：让界面把这一区、以及分类条上的数字重算一遍。
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .nvWarmDone, object: nil)
            }
        }
    }

    /// 后台预热：把重活提前在后台算完，主线程切区时就只剩查表。
    /// 由 `AppStore.mergeAll`（本来就在后台线程）调，界面完全感觉不到。
    ///
    /// 4.372/422：**只建位图表**。厂牌 / 严格厂牌（要对着官网总账逐场比）挪到
    /// `warmStudios` 去慢慢补 —— 它们在阶段一里，等于让「切区能不能查表」
    /// 这件事被几万次字符串+总账比对拖着。421 的「预热没跑完」就是这么来的。
    static func warmFacts(_ list: [VideoItem]) {
        // 4.429：**建表这条链要有留痕。**
        //
        // 4.429 的报告里只写着「等预热 46 秒 · 表停在 0/1432」—— 建表到底没开始、
        // 还是一开始就退了，从报告里一个字也看不出来（warm-step 一个都没打，
        // 说明连 128 条的检查点都没到）。现在开始 / 读盘 / 退出 / 完成四处都记一句，
        // 下一份报告一眼就能定案，不用再从二十行数字里反推。
        NVTrace.mark("warm-start", "建表开始 · 片单 \(list.count) 条 · 总账\(VixenGroupCatalog.shared.ready ? "已就绪" : "未就绪")")
        setWarmNote("这一轮启动 · 片单 \(list.count) 条")
        // 4.425：**建表之前先把厂牌 / 场景解析接回来。**
        //
        // 建位图表时 `.western` / `.eu4k` 都要问 `studio`，那一步要拿片名去官网总账
        // （3926 场）里比，一条二三十毫秒；冷缓存下两万多条就是几十秒
        // —— 这正是用户说的「第一次开机那段等待」。接回来以后全是查表。
        Self.installStudioDisk(timeout: 2.0)
        // 先把在跑的那条分块预热作废，再自己建。
        // 421 报告里两条预热是同时在跑的（自检这条 + 开机那条），
        // 双核被占满，主线程切区只能排队等 CPU。
        let token = nextWarmToken()
        Self.warmFinished = false
        Self.maskComplete = false
        Self.factsWarmed = false
        Self.warmAllDone = false
        // 4.370/420：这里以前是 `guard VixenGroupCatalog.shared.ready else { return }`。
        //
        // 官网总账是开机后异步读的，而自检（以及冷启动头几秒）的预热正好撞在它前面：
        // 那一下就整段返回，maskCache 一张都没写进去。之后每个区切过去都要逐条现算
        // 14 个专区 —— 自检里 Jasna「列表 4914ms / 计数 2276ms」就是这么来的。
        // 419 只把表的上限从 2 万抬到 12 万，等于给一张空表扩容，所以数字一点没动。
        //
        // 现在总账没就绪也照建：先算 13 个跟总账无关的区，
        // 「欧美TVB」那一位留空，readyNote 触发重建时再补上。
        let catalogReady = VixenGroupCatalog.shared.ready

        // 4.375/425：先看磁盘上有没有一份「片单没变」的表。
        //
        // 有就直接读回来用 —— 切区从开机第一秒就是查表，不再有「预热还没建完」那个窗口。
        // 424 的办法是让自检等预热建完再量，数字好看了，用户切区照样卡：等不等于解决。
        // 真正要消掉的是「表不在时主线程逐条现算」这条路，而表落盘是唯一能做到的办法。
        let ids = list.map { $0.id }
        var masks: [String: UInt64] = [:]
        masks.reserveCapacity(list.count)
        var reused = 0

        if let snap = ZoneMaskDisk.load(ids: ids) {
            if snap.exact {
                Self.maskLock.lock()
                Self.maskCache = snap.masks
                Self.maskHasCatalog = snap.catalogReady
                Self.maskGen &+= 1
                Self.maskLock.unlock()
                Self.maskComplete = true
                Self.warmFinished = true
                Self.maskFromDisk = true
                // 4.438：表一装好就得让界面重算一遍列表和分类条。
                // 这条 return 前面没有建表收尾，不喊这一声，界面就一直拿着
                // 「表还没读回来时算出来的那份空结果」（LTXDA 区 0 部就是这么来的）。
                Self.postWarmDone()
                // 4.438：盘上这张表里「按目录镜像」那三区（LTXDA 合集 / 卡卡 / 欧美TVB 中文合集）
                // 的位可能是按旧目录建的，这里后台按标签对齐一遍。界面不等它。
                Self.reconcileMirrorBits(list)
                // ⚠️ `factsWarmed` 这一格**不能**跟着置真：它表示「facts 全备好了」，
                // 读盘只备了位图。切区命中位图时压根不碰 facts，不置真没有任何代价；
                // 置真了反而会让别处以为 facts 能用，读到没算过的条目。
                NVStage.tick("预热·读盘 \(snap.masks.count)/\(list.count)")
                // 4.418：**这一句必须先点**（跟建表那条分支同一个道理）。
                // 读盘这条分支上，它前面一直夹着 `SophiaVault.pickCached`——
                // 整库逐条认她的名字，一千多条也要几秒。自检看到「表建全 + 阶段二没在跑」
                // 满 3 秒就判「阶段二没起来」，于是 4.418 那轮报告仍然挂着这条红字，
                // 而屏幕上是好的。现在先把阶段二点着，索菲娅那一步丢到后面去。
                warmStudios(list, token: token, catalogReady: catalogReady)
                DispatchQueue.global(qos: .utility).async {
                    _ = SophiaVault.pickCached(from: list)
                }
                return
            }
            // 片单变了（多几部 / 少几部）：旧表里对得上的原样留着，只算新来的那些。
            // 以前只要指纹一变就整库重算 —— 用户加了五部片，开机就得再卡两秒多。
            var kept: [String: UInt64] = [:]
            kept.reserveCapacity(list.count)
            for it in list {
                if let m = snap.masks[it.id] { kept[it.id] = m }
            }
            // 4.415：**只要有一部分对得上就复用**（以前要求四分之三）。
            //
            // 老注释说「半张表看着有、其实缺一半，不如整库重来干净」—— 干净是干净，
            // 代价是用户两万多条从头再算一遍，那就是「打开卡死」。
            // 复用是安全的：已有的条目跳过，缺的那些照常算，算完照样落盘。
            //
            // 4.429：门槛从「四分之一」再放宽到「有一份就用」。
            //
            // 4.428 的现场：第一次启动只来得及建 480/1432（33%），看着够复用；
            // 可只要一次启动只存下几十条、或者库大了一倍，25% 的门槛就把它判掉，
            // 于是「从零重算 → 又存不下 → 下次还是从零」的闭环还在。
            // 现在只要盘上有任何一条属于当前片单的结论就用上 —— 一条也省一条的钱，
            // 而且存盘是增量的，几次启动就能收敛到整张表。
            if !list.isEmpty, !kept.isEmpty {
                masks = kept
                reused = kept.count
                // 复用的这部分立刻进表：两个分块之间用户切区，不该再去现算它们
                Self.mergeMasks(kept)
                // 4.438：盘上这 2 万多行已经能用了，界面现在就该按它铺一次 ——
                // 用户那台机器片单 24745 条、盘上 24704 行，剩下 41 条要算几秒；
                // 不在这里喊一声，整面墙要等到全部算完才出现。
                Self.maskLock.lock()
                Self.maskGen &+= 1
                Self.maskLock.unlock()
                Self.postWarmDone()
            }
            NVStage.tick("预热·增量 复用 \(reused)/\(list.count)")
        }

        var fresh: [String: UInt64] = [:]
        var warmIdx = 0
        // 4.427：**算到哪儿就存到哪儿。**
        //
        // 以前只在整库跑完之后落盘。可用户那台机器两万多条、片单还隔几分钟重建一次，
        // 预热经常跑到一半就被下一轮顶掉 —— 于是位图表一次都没存上，
        // 下一次开机又从第一条算起，「第一次开机那段等待」就这么被锁死了。
        // 4.425 的模拟器现场：连开两次都卡在「表没建全」，盘上一张表都没有。
        let warmStart = CFAbsoluteTimeGetCurrent()
        var warmTFacts = 0.0, warmTMatch = 0.0
        var lastPartialSaved = reused
        var lastPartialAt = CFAbsoluteTimeGetCurrent()
        var partialSaves = 0
        // 4.429：**存盘粒度按条数 + 按时间双闸。**
        //
        // 4.428 的现场：1432 条建到 480 条被拉闸，而增量落盘要等第 512 条 ——
        // 一次都没存上，盘上空白，下一次开机从第一条重算，然后又被掐。
        // 这就是「第一次开机那段等待」被锁死的闭环。
        // 现在 128 条一次，且距上一次写盘超过 2 秒也补一次；真被掐断时 force 存。
        func flushPartial(force: Bool = false) {
            guard masks.count > lastPartialSaved else { return }
            let now = CFAbsoluteTimeGetCurrent()
            if !force, now - lastPartialAt < 2.0 { return }
            lastPartialSaved = masks.count
            lastPartialAt = now
            partialSaves += 1
            Self.maskPartialSaves = partialSaves
            ZoneMaskDisk.saveAsync(masks: masks, ids: ids, catalogReady: catalogReady, verify: false)
        }
        for it in list {
            // 卡在预热里要知道走到第几条了：两万多条，卡在开头和卡在末尾是两种病
            warmIdx += 1
            if warmIdx % 128 == 0 {
                let el = Int(((CFAbsoluteTimeGetCurrent() - warmStart) * 1000).rounded())
                NVStage.tick("预热·位图表 \(warmIdx)/\(list.count) · \(el)ms")
                NVTrace.mark("warm-step", "\(warmIdx)/\(list.count) · \(el)ms · "
                             + "facts \(Int(warmTFacts * 1000))ms · "
                             + "matches \(Int(warmTMatch * 1000))ms · 中途存盘 \(partialSaves) 次")
                warmTFacts = 0; warmTMatch = 0
            }
            // 4.429：**每 32 条查一次「要不要存」，而不是只在 128 的整数倍上查。**
            //
            // 上一版的坑：flushPartial 里有 2 秒节流，而它只在第 128/256/384 条被调用。
            // 一轮建到 160 条就停下时，第 128 条那次正好没到 2 秒被跳过 ——
            // 之后就再没有调用点了，一次都没存上（4.429 报告「本次中途存 0 次」就是这么来的）。
            // 现在检查点密，时间到了就存，跟条数无关。
            if warmIdx % 32 == 0 {
                if !warmIsCurrent(token) {
                    flushPartial(force: true)
                    Self.saveStudioDisk(catalogReady: catalogReady)
                    NVTrace.mark("warm-stop", "被新一轮预热顶掉 · 建到 \(warmIdx)/\(list.count) · 已存 \(partialSaves) 次")
                    return
                }
                if CFAbsoluteTimeGetCurrent() - lastPartialAt >= 1.5 { flushPartial(force: true) }
            }
            // 4.429：**拉闸就存盘走人，不硬撑。**
            //
            // 这一轮建的是「开机第一件事」的表，主线程那边已经卡过界、闸门拉下来了，
            // 继续在后台算下去只会把这一次启动的成果全丢掉（4.428 就是这样：建到 480 条、
            // 一条没存）。现在把已经算好的落盘再退，下一次启动就能从这里接着算。
            if warmIdx % 32 == 0, HeavyGuard.aborted {
                flushPartial(force: true)
                Self.saveStudioDisk(catalogReady: catalogReady)
                NVTrace.mark("warm-pause", "拉闸：建到 \(warmIdx)/\(list.count) 条，已存盘 "
                             + "(\(partialSaves) 次)，下一次启动从这里接着算")
                return
            }
            // 旧表已经算过的直接跳过（片单只多了几部的时候，这一步几乎整库都跳过）
            if reused > 0, masks[it.id] != nil { continue }
            // 4.428：建表到底贵在哪一段，别再猜了 —— 每 128 条把耗时写进留痕。
            // 4.429：**`it.studio` 那一段删掉。** 它是为了计时加进来的，可 4.427 的结论是
            // 建表一个字都不该碰官网总账：冷缓存下一条二三十毫秒，1432 条就是四十多秒,
            // 建不完就存不上，闭环就在这儿。要问总账的是阶段二，不是这儿。
            let tA = CFAbsoluteTimeGetCurrent()
            _ = it.facts
            warmTFacts += CFAbsoluteTimeGetCurrent() - tA
            let tC = CFAbsoluteTimeGetCurrent()
            var m: UInt64 = 0
            for c in VaultCategory.allCases where c != .favorite {
                // 4.424：**「欧美TVB」这一位也不能留空。**
                //
                // 4.416 起这一位整格跳过，交给后台补丁按官网总账补。问题是：
                // 补丁没跑完的这段时间里，位表里这一位是 0，而界面那边
                // （`inZone` / `zoneMask`）看到「表里有这条、位是 0」就当它不进这一区
                // —— 用户看到的就是「欧美TVB 区空的」（12-10 那两份诊断：界面 2219 部、
                // 查表 0 部）。
                // 现在这里就写「便宜近似」的那一位（标签厂牌 + 4K + 周更目录，
                // 全是字符串和字段判断，不碰官网总账）。精确结论仍由后台补丁覆盖，
                // 覆盖前后这一区都有片，不会空。
                if c == .eutvb {
                    // 4.427：这里绝不能调 `cheapEutvb`（它问 `it.studio`，冷缓存下一条二三十毫秒）。
                    // 建表是「开机第一件事」，它跑不完，位图表就永远存不到盘上。
                    if Self.cheapEutvbNoCatalog(it) { m |= c.bit }
                    continue
                }
                if c.matches(it, favorites: []) { m |= c.bit }
            }
            // 中文合集永远不占欧美TVB那一位（4.396 的口径，跟着写进位表）
            if it.tags.contains(VideoItem.eutvbPackTag) { m &= ~VaultCategory.eutvb.bit }
            warmTMatch += CFAbsoluteTimeGetCurrent() - tC
            masks[it.id] = m
            fresh[it.id] = m
            if fresh.count >= 1024 {
                Self.mergeMasks(fresh)
                fresh.removeAll(keepingCapacity: true)
            }
            // 4.416：**必须让出 CPU。**
            // 以前这段是满速死循环，两个核被它吃掉一个半，主线程画卡、响应点击只能饿着等。
            // 每 128 条睡 8 毫秒，整库多花不到两秒，换来的是界面全程能点能滑。
            if warmIdx % 128 == 0 { Thread.sleep(forTimeInterval: 0.008) }
            // 存盘由上面每 32 条的那个时间闸负责（4.429），这里不再重复触发。
        }
        Self.mergeMasks(fresh)
        Self.maskLock.lock()
        Self.maskCache = masks
        Self.maskHasCatalog = catalogReady
        Self.maskGen &+= 1
        Self.maskLock.unlock()
        Self.maskComplete = true
        Self.warmFinished = true
        Self.factsWarmed = true
        NVTrace.mark("warm-done", "建表跑完 \(list.count) 条 · 复用 \(reused) · 全程 "
                     + "\(Int(((CFAbsoluteTimeGetCurrent() - warmStart) * 1000).rounded()))ms · 中途存 \(partialSaves) 次")
        // 4.425：跟分块那条一样，阶段一收尾先把厂牌缓存存一份（阶段二还会再存一次更全的）。
        Self.saveStudioDisk(catalogReady: catalogReady)
        // 落盘：下一次开机就不必再算这一遍。放后台，编码两万多条不该占预热这条线程。
        let snapMasks = masks
        let snapIds = ids
        DispatchQueue.global(qos: .utility).async {
            ZoneMaskDisk.save(masks: snapMasks, ids: snapIds, catalogReady: catalogReady)
        }
        // 厂牌预热排在后面：它慢，但慢了只影响欧美区那一步去重，不影响切区能不能查表。
        //
        // 4.417：**这一句必须紧跟在 `maskComplete = true` 后面。**
        // 以前它前面还夹着 `SophiaVault.pickCached(list)`（整库认她的名字，一千多条也要几秒），
        // 而自检那边看到「位图表建全 + 阶段二没在跑」满 3 秒就判定「阶段二没起来」——
        // 4.417 的自检报告里正是这一条。现在先把阶段二点火，索菲娅那一步挪到它后面。
        warmStudios(list, token: token, catalogReady: catalogReady)
        // 索菲娅那一格是「独立页面」，挑片要全库逐条认她的名字（两万四千条字符串）；
        // 主线程第一次算就是自检里那 3.7 秒。预热阶段顺手把结果备好，
        // 切进去时 pickCached 的 key 一致，直接命中。
        DispatchQueue.global(qos: .utility).async {
            _ = SophiaVault.pickCached(from: list)
        }
    }

    /// 压测专用：把位图表、facts / 厂牌缓存和盘上那份表全部清干净。
    ///
    /// 4.424：自检里的 2.4 万条压测走的是**真实**那套预热，会把 `stress-*` 两万四千条
    /// 写进位图表并且落盘。下一次启动读到这张表，真正的一千多条一条都不在里面
    /// → 每个专区都显示 0 条（4.424 第一次云端自检就是这么红的）。
    /// 压测跑完必须收回现场：清缓存、删盘上那张表，临时条目不留在全局状态里。
    /// 4.460：压测开跑前拍一张「真正的表长什么样」的快照。
    ///
    /// 12-18 那份 4.459 报告：`等预热 80919ms` · `厂牌缓存落盘：这次读 盘上没有这份缓存`。
    /// 真因不在预热本身 —— 是**上一次自检收尾的压测把盘上的厂牌缓存和位表擦掉了**
    /// （`resetForStressTest` 里的 `StudioDisk.wipe()` / `ZoneMaskDisk.wipe()`），
    /// 压测完只等 4 秒重建，没跑完也没保存 → 下一次开机这两万五千条厂牌从头算，
    /// 一等就是 80 秒。现在压测前把盘上那两份记下来，压测结束原样放回去。
    struct StressBackup {
        var masks: [String: UInt64]
        var ids: [String]
        var catalogReady: Bool
        var studioRows: [String: StudioDisk.Row]
        var scenes: [String: WesternScene.Info]
        var studioCatalogReady: Bool
    }

    static func snapshotForStress(_ list: [VideoItem]) -> StressBackup {
        let m = maskSnapshot()
        maskLock.lock()
        let cat = maskHasCatalog
        maskLock.unlock()
        return StressBackup(masks: m,
                            ids: list.map { $0.id },
                            catalogReady: cat,
                            studioRows: exportStudioDisk(),
                            scenes: WesternScene.exportCache(),
                            studioCatalogReady: VixenGroupCatalog.shared.ready)
    }

    /// 压测收尾：把快照原样放回内存 + 盘上，别再让用户为一次自检多等 80 秒。
    static func restoreAfterStress(_ b: StressBackup, list: [VideoItem]) {
        guard !b.masks.isEmpty || !b.studioRows.isEmpty || !b.scenes.isEmpty else { return }
        if !b.masks.isEmpty {
            maskLock.lock()
            maskCache = b.masks
            maskHasCatalog = b.catalogReady
            maskGen &+= 1
            maskLock.unlock()
            maskComplete = true
            warmFinished = true
            factsWarmed = true
        }
        studioLock.lock()
        studioCache.removeAll(keepingCapacity: true)
        studiosDoneIDs.removeAll(keepingCapacity: true)
        for (id, r) in b.studioRows {
            studioCache[id + "|s"] = StudioEntry(stamp: 0, value: r.strict, pinned: true)
            studioCache[id + "|a"] = StudioEntry(stamp: 0, value: r.loose, pinned: true)
            studiosDoneIDs.insert(id)
        }
        studioLock.unlock()
        if !b.scenes.isEmpty { WesternScene.install(b.scenes) }
        warmStudiosSettled = true
        warmStudiosNote = ""
        warmStudiosRunning = false
        warmAllDone = true
        studioDiskLock.lock()
        studioDiskInstalled = true
        studioDiskBusy = false
        studioDiskSavedAt = 0
        studioDiskLock.unlock()
        // 盘上那两份：刚才 wipe 过（或压测时被 stress-* 覆盖过），现在把好的写回去。
        if !b.masks.isEmpty {
            let ids = list.map { $0.id }
            let masks = b.masks
            let cat = b.catalogReady
            DispatchQueue.global(qos: .utility).async {
                ZoneMaskDisk.save(masks: masks, ids: ids, catalogReady: cat)
            }
            NVTrace.mark("stress-restore", "压测收尾：位表放回 \(masks.count) 行")
        }
        // 4.462：快照里那两样是空的，就别拿去盖盘上那份好的。
        //
        // 12-18 的 4.461 报告：盘上本来躺着「厂牌 22900 行 · 场景 4360 条（970KB）」，
        // 被一次「0 行 + 2 条场景」的收尾写了回去 → 下次开机又从头算 2.5 万条，
        // 报告里就是「这次读 读到厂牌 0 行」+ 开机 80 秒。
        // StudioDisk.save 那边现在也会拦，这里再拦一道：压根不发起这次写。
        let studioWorthSaving = b.studioRows.count >= 200 || b.scenes.count >= 200
        if studioWorthSaving {
            StudioDisk.saveAsync(rows: b.studioRows, scenes: b.scenes,
                                 catalogReady: b.studioCatalogReady)
            NVTrace.mark("stress-restore", "压测收尾：厂牌缓存放回 \(b.studioRows.count) 行 · 场景 \(b.scenes.count) 条")
        } else if !b.studioRows.isEmpty || !b.scenes.isEmpty {
            NVTrace.mark("stress-restore",
                         "压测收尾：快照太小（\(b.studioRows.count) 行 / \(b.scenes.count) 条），不覆盖盘上那份")
        }
        postWarmDone()
    }

    static func resetForStressTest(keepDisk: Bool = false) {
        _ = nextWarmToken()              // 让还在跑的那一轮作废
        maskLock.lock()
        maskCache.removeAll(keepingCapacity: true)
        maskHasCatalog = false
        maskComplete = false
        maskGen &+= 1
        maskLock.unlock()
        maskFromDisk = false
        warmFinished = false
        factsWarmed = false
        warmAllDone = false
        warmStudiosSettled = false
        warmStudiosNote = ""
        studiosDoneIDs.removeAll(keepingCapacity: true)
        factsLock.lock(); factsCache.removeAll(keepingCapacity: true); factsLock.unlock()
        studioLock.lock(); studioCache.removeAll(keepingCapacity: true); studioLock.unlock()
        studioDiskLock.lock()
        studioDiskInstalled = false
        studioDiskBusy = false
        studioDiskSavedAt = 0
        studioDiskLock.unlock()
        preLock.lock(); preCache.removeAll(keepingCapacity: true); preLock.unlock()
        // 4.460：压测完会把快照原样放回去（见 `restoreAfterStress`），
        // 那就没必要先把盘上两份好的擦掉 —— 擦掉又写回，中间只要被杀一次就白丢。
        if !keepDisk {
            ZoneMaskDisk.wipe()
            // 4.425：压测那两万四千条 `stress-*` 的厂牌结论同样不能留在盘上，
            // 否则下一轮启动会读到一堆假条目、真正的片反而要重算。
            StudioDisk.wipe()
        }
        WesternScene.clearCache()
    }

    /// 表已经全了、阶段二却一个人都没在跑 —— 补点一次火（4.419）。
    ///
    /// 为什么需要：预热是「一轮顶掉一轮」的。片单连着重建几轮时，每一轮都可能在
    /// 阶段一中途被判 superseded 退出，而其中某一轮又把 `maskComplete` 收成了 true。
    /// 最后的状态就是「位图 1432/1432 建全了，阶段二没有结论、也没有人在跑」——
    /// 自检看到的就是 4.418b 报告里那句「阶段一结束后没人接着跑」，
    /// 真机上对应的则是欧美区去重一直冷缓存（`去重·解析` 每开一次都重新算）。
    static func ensureStage2(_ list: [VideoItem]) {
        guard !list.isEmpty else { return }
        maskLock.lock()
        let complete = maskComplete
        let token = warmToken
        maskLock.unlock()
        guard complete, !warmStudiosRunning, !warmStudiosSettled else { return }
        guard stage2Kicks < 3 else { return }
        stage2Kicks += 1
        NVStage.background("预热·补点阶段二 \(stage2Kicks)")
        warmStudios(list, token: token, catalogReady: VixenGroupCatalog.shared.ready)
    }

    /// 阶段二补点的次数（防止在病态循环里反复点火）。
    private static var stage2Kicks = 0

    /// 阶段二：把「厂牌 / 严格厂牌 / 欧美场景」这些去重时要用的解析结果备进缓存。
    ///
    /// 4.372/422：从 `warmFacts` 里拆出来的。它们在阶段一里每条约要几百微秒
    /// （`strictStudio` 要对着官网总账逐场比），两万四千条就是十几秒 ——
    /// 位图表早就建完了，`warmFinished` 却要等它们，报告里就永远「预热没跑完」。
    static func warmStudios(_ list: [VideoItem], token: UInt64, catalogReady: Bool) {
        Self.warmStudiosRunning = true
        // 记的 id 只为省重算，别让它无限长（片单换过几轮会长出几万个）。
        if Self.studiosDoneIDs.count > 80_000 { Self.studiosDoneIDs.removeAll(keepingCapacity: true) }
        Self.warmStudiosSettled = false
        Self.warmStudiosNote = ""
        DispatchQueue.global(qos: .background).async {
            // 4.425：阶段二自己也接一次（幂等）——
            // 自检那条路径不经 `warmFactsInBackground`，先到的那个负责把盘上的结论读回来。
            Self.installStudioDisk(timeout: 20)
            // 4.377/427：所有出口都要落一个「结论」，不然自检永远等不到那位旗子。
            var stop = ""
            /// 4.425：这一轮真的解析了多少条。为 0 说明盘上那份已经是最新的，别重写。
            var computed = 0
            defer {
                Self.warmStudiosRunning = false
                Self.warmStudiosSettled = true
                if !Self.warmAllDone {
                    Self.warmStudiosNote = stop.isEmpty ? "跑到一半断了（没写原因）" : stop
                }
                // 4.425：**被新一轮顶掉也要存。**
                // 用户那台机器片单隔几分钟就重建一次，阶段二常常跑不完就被顶掉 ——
                // 要是只在「跑完」那条路上写盘，这份缓存永远存不下去，
                // 「第一次开机那段等待」也就永远消不掉。算过多少存多少。
                if computed > 0 || StudioDisk.lastSaveNote == "还没存过" {
                    Self.saveStudioDisk(catalogReady: catalogReady, force: true)
                }
                NVStage.background("-")
            }
            let chunk = 240
            var i = 0
            var yielded = 0
            while i < list.count {
                // 这一段可以掐：掐了只影响欧美区去重那一步，不影响任何区切过去查表。
                if !Self.warmIsCurrent(token) { stop = "被新一轮预热顶掉"; return }
                // 4.378/428：这里以前只看 `HeavyGuard.aborted`——可它是**主线程**卡顿拉下的闸，
                // 而阶段二在 .background 上跑，根本不占主线程。427 报告里就是这个连坐：
                // 启动时别的活把界面按了 2 秒 → 拉闸 → 阶段二（厂牌/欧美解析）一步没跑 →
                // 之后每一张卡的封面匹配都现算（Sophia 采样 5584ms、Melissa 2422ms）。
                // 现在只有「落盘的严重降级」（lightMode，卡过 5 秒以上）才停它，
                // 偶发拉闸不连坐后台。
                if HeavyGuard.aborted, HeavyGuard.lightMode {
                    stop = "系统拉闸（HeavyGuard · 轻量模式）"
                    return
                }
                // 4.374/424：只在自检**真的开始量**之后才让路。
                //
                // 422 那版是「自检一启动就让」，而自检自己又要先等预热——两边互等，
                // 最后量到的全是冷缓存：423 报告里欧美TVB「去重·解析 736ms」
                // 加了缓存上限也没动，就是因为那会儿这条根本没跑。
                // 现在自检在准备阶段把这一位等完，开量之后它才开始让路。
                if NVSelfCheckProbe.shared.isMeasuring, yielded < 360 {
                    yielded += 1
                    Thread.sleep(forTimeInterval: 0.25)
                    continue
                }
                let end = min(i + chunk, list.count)
                for it in list[i..<end] {
                    // 4.421/473：**这一轮只算没算过的。**
                    //
                    // 片单在这台机器上隔几分钟就重建一次（扫盘分几批并进来、封面刷新也会触发），
                    // 每重建一次就起一轮阶段二。以前每一轮都从第一条重算，于是「厂牌预热」
                    // 在诊断里永远是「没结论」—— 不是因为慢，是每一轮都跑到一半被下一轮顶掉，
                    // 永远走不到收尾那一行。现在记着谁算过了，新一轮只补新片，
                    // 两万多条的重复轮次几毫秒就收尾，旗子也就能正常翻过去。
                    if Self.studiosDoneIDs.contains(it.id) { continue }
                    // 4.411：日系番号 / 中文原盘在阶段二里是纯白跑。
                    //
                    // 「欧美TVB」那道门（`VaultCategory.eutvb.matches`）里，
                    // `looksChineseNative` 和 `looksJapanese` 都排在 `strictStudio` **之前**
                    // —— 这两类片子根本走不到总账比对那一步。可阶段二以前照样给每一条
                    // 跑一遍欧美场景解析 + 严格厂牌：前端那个 1432 条的脱敏样本里
                    // 绝大部分是日系，就这么白跑满 45 秒，自检一直报「阶段二没跑完」。
                    //
                    // 跳过的代价：这两类日后切区时要现算一次 —— 但那一步本身就是
                    // 几十个字符的扫描（`looksJapanese` 是 unicode scalar 扫，
                    // `looksChineseNative` 是去噪后数汉字），比一次总账比对便宜两个数量级。
                    if it.looksJapanese || it.looksChineseNative {
                        Self.studiosDoneIDs.insert(it.id)
                        continue
                    }
                    // 4.421：**跟欧美无关的杂物不再往下解析。**
                    //
                    // 厂牌 / 官网场景解析（`strictStudio`、`WesternScene.info`）只服务两件事：
                    // 「欧美TVB」那一区的归属、以及欧美片的同一场去重。
                    // 用户库里「国产 3107 + 其它 14766」那批既不是欧美、也不是 4K，
                    // 一条也用不上这些结论 —— 却照样跑满最贵的那条链，
                    // 两个核就这么被吃干净，界面跟着卡（自检里 1432 条要 45 秒就是这么来的）。
                    // 只给「带欧美标」或「真 4K」的片子解析，其余直接跳过。
                    let western = it.tags.contains("欧美")
                    if !western, !it.is4KQuality {
                        Self.studiosDoneIDs.insert(it.id)
                        continue
                    }
                    _ = WesternScene.info(it.displayTitle)
                    computed += 1
                    // 总账没就绪时 `strictStudio` 算的是空结论，这一条不能记成「算过了」，
                    // 否则总账就绪之后也不会再补，欧美区去重就一直用冷缓存。
                    if catalogReady {
                        _ = it.studio
                        _ = it.strictStudio
                        Self.studiosDoneIDs.insert(it.id)
                    }
                }
                i = end
                NVStage.background("预热·厂牌解析 \(i)/\(list.count)")
                if i < list.count { Thread.sleep(forTimeInterval: 0.03) }
            }
            if Self.warmIsCurrent(token) {
                // 阶段二把 strictStudio 全算过一遍了，借这一刻把「欧美TVB」那一位补齐。
                // 不补的话：磁盘上那张表永远记着「建表时总账没就绪」，eutvb 区
                // 每次切过去都要逐条现算 —— 而且这个状态会跟着表一起落盘，再也补不上。
                //
                // 4.421：**总账没就绪也要补。** 这一区现在主要看「115·欧美」标签，
                // 不再依赖官网总账；以前卡在 `if catalogReady` 上，总账一直没就绪，
                // 这一位就永远不补、整区永远是 0（用户 12-10 的报告就是这样）。
                Self.patchEutvb(list, token: token)
                Self.warmAllDone = true
            } else {
                stop = "被新一轮预热顶掉"
            }
        }
    }

    /// 只补「这次规则改动作废掉的那几位」。
    ///
    /// 4.415：以前 schema 一抬，`ZoneMaskDisk.load` 直接把表删掉 → 两万多条整库重算，
    /// 真机上就是「打开直接卡死」。现在旧表照用，只把变了的位清空，由这里在后台补那一位。
    ///
    /// 一条只算一个区（不是十四个），而且那一位的判定里最便宜的先跑 ——
    /// 大部分条目在 `looksJapanese` / `is4KQuality` 这两步就被否了，根本不碰官网总账。
    static func refillDirty(_ dirty: UInt64, list: [VideoItem], token: UInt64,
                            catalogReady: Bool) {
        guard dirty != 0, !list.isEmpty else { return }
        let cats = VaultCategory.allCases.filter { $0 != .favorite && ($0.bit & dirty) != 0 }
        guard !cats.isEmpty else { return }
        DispatchQueue.global(qos: .background).async {
            var add: [String: UInt64] = [:]
            add.reserveCapacity(1024)
            var i = 0
            while i < list.count {
                if !Self.warmIsCurrent(token) { return }
                let end = min(i + 240, list.count)
                for it in list[i..<end] {
                    var m: UInt64 = 0
                    for c in cats where c.matches(it, favorites: []) { m |= c.bit }
                    Self.maskLock.lock()
                    let base = Self.maskCache[it.id] ?? 0
                    Self.maskLock.unlock()
                    add[it.id] = base | m
                }
                Self.mergeMasks(add)
                add.removeAll(keepingCapacity: true)
                i = end
                NVStage.background("预热·补位 \(i)/\(list.count)")
                if i < list.count { Thread.sleep(forTimeInterval: 0.03) }
            }
            guard Self.warmIsCurrent(token) else { return }
            let ids = list.map { $0.id }
            var out: [String: UInt64] = [:]
            out.reserveCapacity(ids.count)
            Self.maskLock.lock()
            for id in ids { if let m = Self.maskCache[id] { out[id] = m } }
            Self.maskLock.unlock()
            guard !out.isEmpty else { return }
            ZoneMaskDisk.save(masks: out, ids: ids, catalogReady: catalogReady)
            // 4.438：脏位补完，表的口径变了（这一条路上没有建表收尾），
            // 界面得按新表重排一次，否则补好的那几位在界面上永远不生效。
            Self.maskLock.lock()
            Self.maskGen &+= 1
            Self.maskLock.unlock()
            Self.postWarmDone()
        }
    }

    /// 把「欧美TVB」这一位补进位图表，然后重新落盘。
    ///
    /// 这一段要跑 `strictStudio`（对着官网总账逐场比），单个区两三秒 ——
    /// 所以它**不能**在主线程做，也不能塞回阶段一（那样切区就又要等表了）。
    /// 阶段二结尾是对的时机：这时候 strictStudio 全在缓存里，只剩位运算。
    private static func patchEutvb(_ list: [VideoItem], token: UInt64) {
        maskLock.lock()
        let base = maskCache
        maskLock.unlock()
        var add: [String: UInt64] = [:]
        add.reserveCapacity(512)
        var n = 0
        for it in list {
            n += 1
            if n % 1024 == 0, !warmIsCurrent(token) { return }
            guard VaultCategory.eutvb.matches(it, favorites: []) else { continue }
            add[it.id] = (base[it.id] ?? 0) | VaultCategory.eutvb.bit
            if add.count >= 512 {
                mergeMasks(add)
                add.removeAll(keepingCapacity: true)
            }
        }
        mergeMasks(add)

        maskLock.lock()
        maskHasCatalog = true
        maskGen &+= 1
        let final = maskCache
        maskLock.unlock()

        let ids = list.map { $0.id }
        DispatchQueue.global(qos: .utility).async {
            ZoneMaskDisk.save(masks: final, ids: ids, catalogReady: true)
        }
    }

    /// 预热代数：后一轮一起来，前一轮就作废（片单连着变的时候别让旧的盖新的）。
    private static var warmToken: UInt64 = 0

    private static func nextWarmToken() -> UInt64 {
        maskLock.lock(); defer { maskLock.unlock() }
        warmToken &+= 1
        return warmToken
    }

    private static func warmIsCurrent(_ t: UInt64) -> Bool {
        maskLock.lock(); defer { maskLock.unlock() }
        return warmToken == t
    }

    /// 每块之后歇多久 —— **4.459：跟着主线程的压力走，不再是死数。**
    ///
    /// 以前是「正常 45ms、拉闸 200ms」。可「正常」这两个字在两万五千条上是
    /// 157 块 × 45ms：后台一直有活，主线程在旁边抢同一颗核。
    ///
    /// 12-18 那份报告的现场很直白：每一条 300ms 以上的卡顿后面都跟着
    /// 「此时后台：预热·位图表 20160/24000」。位表该建，但手指优先：
    /// · 手指在快滚（网格正在造格子、一屏都在要图）→ 多歇一档
    /// · 最近 4 秒主线程真被按住过 → 再多歇一档
    /// · 系统已经拉闸 → 按老规矩 200ms
    ///
    /// 代价是首次建表慢几秒；换来的是「滑的时候不顿」。
    private static func warmGap() -> TimeInterval {
        if HeavyGuard.aborted { return 0.05 }
        // 4.479：**45ms 的让路改成 3ms。**
        //
        // 4.477 把分块改成「按时间」之后，一块只跑 24ms、后面接 45ms 睡眠；
        // 而冷缓存下一条 cheapMask 就可能吃掉二三十毫秒 —— 等于**一条一睡 45ms**。
        // 模拟器 1432 条建一次表要 123 秒（4.478 自检报告），真机两万多条就是几十分钟的
        // 满负荷 + 主线程被饿死。这里改成：让路只给 3~10ms（滚动 / 卡顿时再加），
        // 分块预算 10ms —— 后台 CPU 占比不变，但整轮时间缩回几秒到十几秒。
        var gap: TimeInterval = 0.003
        if CoverDemandGate.shared.bursting { gap = 0.012 }
        if NVStallWatcher.shared.recentStall(within: 4) { gap = max(gap, 0.02) }
        return gap
    }

    /// 预热的分块后台版：**边算边写回**，而且每块之间歇 6ms。
    ///
    /// 为什么不用上面那一口气整份的版本（4.327/376）：
    /// · 三千多条 × 14 个区，在 A10X 上要好几秒满负荷，后台跑也会把双核吃满，
    ///   主线程抢不到 CPU，手感就是「划一下卡一下」；
    /// · 整份算完才写回，意味着这几秒里主屏每张卡都在走单区兜底 —— 前后叠加更糟。
    /// 分块以后：每块 240 条，算完立刻写进缓存，主屏能查表的比例一路往上涨。
    static func warmFactsInBackground(_ list: [VideoItem]) {
        guard !list.isEmpty else {
            setWarmNote("片单是空的，这一轮没启动")
            return
        }
        let token = nextWarmToken()
        Self.warmFinished = false
        Self.maskComplete = false
        Self.factsWarmed = false
        Self.warmAllDone = false
        // 4.377/427：新一轮一起来，阶段二上一次的结论就不作数了。
        // 不重置的话，自检会拿上一轮的「跑完了」当这一轮的，量到冷缓存还以为备齐了。
        Self.warmStudiosSettled = false
        Self.warmStudiosNote = ""
        // 4.419：补点阶段二的次数也跟着新一轮归零（见 `ensureStage2`）。
        Self.stage2Kicks = 0
        // 4.329/378：降到 .background —— 这台机器两个核，主线程要留给手指。
        // 以前 .utility + 每块只歇 6ms，等于跟主线程抢一半 CPU，
        // 「能点但每次点都慢半拍」有一份是它。
        Self.warmInFlight = true
        DispatchQueue.global(qos: .background).async {
            defer { Self.warmInFlight = false }

            // 4.425：**这条要抢在建表之前。**
            // 位图表里 `.western` / `.eu4k` 两位都要问 `studio`，冷缓存下一条要跑
            // 官网总账比对（二三十毫秒）；盘上有上一轮的结论时，这一步就只剩查字典。
            // 读盘几百毫秒，在后台，界面不受影响。
            Self.installStudioDisk(timeout: 2.0)

            // 4.375/425：磁盘上有一张「片单一个字都没变」的表，就别再算一遍。
            // 读回来 maskComplete 立刻成立，切区从开机第一秒就是查表 ——
            // 这是「切区卡两秒」唯一真正的解法。让自检等它算完只是把秒表按住，用户照样卡。
            let ids = list.map { $0.id }
            // 4.415：除了指纹对得上，还要**覆盖够全**才直接采用。
            //
            // 指纹只回答「这张表是为这份片单建的」，不回答「每一条都算过了」。
            // 表可能是在建的过程中被系统收掉的半张（现在会定期落盘，见下面的 `savePartial`），
            // 半张表被当成全表用，缺的那些条目会在主线程上一条一条现算 —— 那又回到卡死。
            // 覆盖率不到四分之三就落下去走增量那条路：能复用的原样留，只算缺的。
            let loaded = ZoneMaskDisk.load(ids: ids)
            if let snap = loaded, snap.exact,
               Self.coverageEnough(snap.masks.count, list.count),
               Self.warmIsCurrent(token) {
                Self.maskLock.lock()
                Self.maskCache = snap.masks
                Self.maskHasCatalog = snap.catalogReady
                Self.maskGen &+= 1
                Self.maskLock.unlock()
                Self.maskComplete = true
                Self.warmFinished = true
                Self.maskFromDisk = true
                // 4.438：表装好了就在主线程喊一声，让界面把列表和分类条重算一遍。
                // 这条分支直接 return，不喊的话界面停在上一步算出来的空结果上
                // —— 用户报的「MissAV 界面 0 部 / 查表 1715 部」就是这个。
                Self.postWarmDone()
                Self.setWarmNote("盘上那张表整张对得上（\(snap.masks.count) 行），直接用了")
                // 4.438：读盘接回来的表里「目录镜像」那三位可能是旧的，后台对齐一遍（只补不清）。
                Self.reconcileMirrorBits(list)
                NVStage.background("预热·读盘 \(snap.masks.count)/\(list.count)")
                // 4.415：从旧 schema 迁过来的表，只缺「规则真正改了的那几位」。
                // 界面从第一秒就能用（其它十三个区一个没错），缺的那一位在后台补，
                // 别再像以前那样把整张表删掉、两万多条从头算一遍。
                if snap.dirtyBits != 0 {
                    Self.refillDirty(snap.dirtyBits, list: list, token: token,
                                     catalogReady: VixenGroupCatalog.shared.ready)
                }
                // 4.416：这张表当初是「总账没就绪」建的那一轮，欧美TVB那一位是空的。
                // 读回来就立刻安排补一次，别等用户切进那一区才发现是空的。
                if !snap.catalogReady {
                    Self.patchEutvbInBackground(list)
                }
                _ = SophiaVault.pickCached(from: list)
                Self.warmStudios(list, token: token, catalogReady: VixenGroupCatalog.shared.ready)
                return
            }

            // 总账没就绪就不再整段放弃（4.328/377）：以前这里直接 return，
            // 于是 warmFinished 永远是 false，主屏每张卡都走单区兜底、去重每次都现算身份
            // —— 整台机器一直卡着，还看不出原因。
            // 现在：facts（去重用的身份）照算，专区位图等总账就绪了再算。
            let catalogReady = VixenGroupCatalog.shared.ready
            // 4.416：**先从内存里把已经算好的接过来。**
            //
            // 用户 12-09 那两份诊断隔三分钟：库一条是 24704 条、另一条是 21958 条 ——
            // 说明片单在被反复重建（扫盘分几次并进来、封面刷新也会触动）。
            // 每次重建都会起一轮新预热，以前新一轮从零算，于是永远「没建全」，
            // 表一直缺、界面一直等，CPU 也一直满负荷。
            // 现在新一轮先把内存里已经有的位接过来，只补缺的那些 —— 几轮之后自然收敛。
            let inMem = Self.maskSnapshot()
            var already = Set<String>()
            already.reserveCapacity(list.count)
            if !inMem.isEmpty {
                // 4.458：**判据改成「表里有没有这个 id」，不再看值是不是 0。**
                //
                // 12-18 自检日志把这条链摆出来了：
                //   warm-gap · 缺口 0/25169 条，一次补齐
                //   三秒后 warm-block · 160/25170 · 本块 324ms（又从零跑一遍）
                // 两万五千条 × 2ms ≈ 一分钟 CPU 全满，2 核机器上就是「切区卡几分钟、手划不动」。
                //
                // 为什么刚补齐又整库重跑：库里有一大批条目**本来就不属于任何专区**
                // （国产短剧、无关资源、认不出厂牌的散片），它们算出来的位就是 0。
                // 4.440 那条「0 位算坏结果、必须重算」把它们永远判成「没算过」，
                // 于是每一轮预热的缺口都是那几千条 → 永远走分块长路 → 开机就满负荷。
                //
                // 现在：内存里这张表是刚算的，0 位就是真结论，认它；
                // 盘上读回来的 0 位照旧不认（那一份可能是没算完就落盘的半成品，见下一段）。
                for it in list where inMem[it.id] != nil { already.insert(it.id) }
            }
            // 4.421：**盘上那张表就算「不是整张」，也要接过来用。**
            //
            // 12-10 的诊断是决定性证据：位图表 24735 行 / 主片单 24740 条 —— 只差 5 条，
            // 可就因为 `exact` 要求「每一条都在表里」，整张表被丢掉，
            // 两万多条从头再算一遍：facts、14 个区判定全来一遍，真机上就是开机后几分钟的满负荷
            // （用户反复说的「卡顿」），而报告里只写一句「从磁盘读回：否」。
            //
            // 现在：非整张也先接过来 —— 已有的条目一律跳过，只算缺的那几条。
            // 缺的通常是刚扫进来的新片（几条），几毫秒就补完。
            if let snap = loaded, !snap.masks.isEmpty {
                Self.maskLock.lock()
                for (k, v) in snap.masks where Self.maskCache[k] == nil {
                    Self.maskCache[k] = v
                }
                Self.maskHasCatalog = snap.catalogReady
                Self.maskLock.unlock()
                // 4.440：盘上那几行 0 位的照旧重算 —— 但**要分清楚是「半成品」还是「真结论」**。
                //
                // 4.458：以前一律不认 0 位，可库里本来就有一大批条目不属于任何专区
                // （国产短剧、无关资源、认不出厂牌的散片），它们算出来就是 0。
                // 结果每一次开机都把它们当成「没算过」→ 缺口几千条 → 永远走分块长路
                // （12-18 自检日志：160 条一块、每块 300ms 以上，两万五千条 ≈ 一分钟 CPU 全满）。
                //
                // 现在按这张表自己的体质判：
                // · 覆盖了整库 3/4 以上，**而且**里面非 0 的行占到三成以上 → 这是一张建完的表，
                //   0 位就是真结论，认它；
                // · 0 位占绝大多数（4.440 那种「1432 行里 1418 行是 0」的坏表）、
                //   或者只覆盖了个零头 → 是半成品/坏表，照旧重算。
                let rowsN = max(1, snap.masks.count)
                var diskNonZero = 0
                for v in snap.masks.values where v != 0 { diskNonZero += 1 }
                let diskTrustZero = Self.coverageEnough(snap.masks.count, list.count)
                    && diskNonZero * 10 >= rowsN * 3
                if diskTrustZero {
                    for it in list where snap.masks[it.id] != nil { already.insert(it.id) }
                } else {
                    for it in list where (snap.masks[it.id] ?? 0) != 0 { already.insert(it.id) }
                }
                Self.maskFromDisk = true
                NVStage.tick("预热·读盘续算 \(already.count)/\(list.count)")
            }
            if !already.isEmpty {
                NVStage.tick("预热·内存续算 \(already.count)/\(list.count)")
            }
            // 4.452：**缺口很小就不该走那条分块长路。**
            //
            // 现场（12-18 那份磁力库 v8 报告）：`库 25093 条 · 位图表 25093 行（没建全，切区时逐条现算）`，
            // 落盘那行写着「片单变过，按 id 复用」。条数明明一样 —— 就是片单里换了一两条 id
            // （磁力库新抓两帖、旧的两条清掉），表里 25092 条规定对得上。
            // 可只要不是「一个字都不差」，就走下面的分块路：160 条一块、每块后面歇 45ms，
            // 两万五千条 = 157 块 ≈ 7 秒多。这 7 秒里 `maskComplete` 一直是 false，
            // 用户每切一区都在主线程现算 14 个区 —— 他说的「点不动、切区卡」就是这个。
            // 现在先量缺口：缺的少（≤300 条，或者不到整库 2%），当场算完这几条就收尾，
      // 表立刻算「建全」，不再让整库陪着等。
            let missing = list.filter { !already.contains($0.id) }
            if Self.smallGapFastPath(missing: missing.count, total: list.count) {
                var part: [String: UInt64] = [:]
                part.reserveCapacity(missing.count)
                for it in missing {
                    _ = it.facts
                    part[it.id] = Self.cheapMask(it)
                }
                Self.maskLock.lock()
                for (k, v) in part { Self.maskCache[k] = v }
                Self.maskHasCatalog = false
                Self.maskGen &+= 1
                Self.maskLock.unlock()
                Self.maskComplete = true
                Self.warmFinished = true
                Self.factsWarmed = true
                Self.maskFromDisk = true
                NVTrace.mark("warm-gap", "缺口 \(missing.count)/\(list.count) 条，一次补齐（不走分块长路）")
                Self.setWarmNote("缺口 \(missing.count)/\(list.count) 条，一次补齐 → 全表")
                Self.postWarmDone()
                Self.savePartial(list, catalogReady: false)
                Self.reconcileMirrorBits(list)
                NVStage.tick("预热·补缺口 \(missing.count) 条 → 全表 \(list.count)")
                _ = SophiaVault.pickCached(from: list)
                Self.warmStudios(list, token: token, catalogReady: VixenGroupCatalog.shared.ready)
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                    Self.patchEutvbInBackground(list)
                }
                return
            }
            // 4.415：整库重算这档子事，最怕的就是把两个核吃满、主线程饿死。
            // 块从 240 降到 160、每块后的让路从 20ms 提到 35ms，
            // 并且「主线程已经卡过一次」时再多让 200ms —— 慢一点没关系，别让人觉得卡死。
            // 4.477：**按时间分块**，不再按条数。
            //
            // 4.415 定的是「一块 160 条 · 每块歇 35ms」，那本账的前提是每条都一样便宜。
            // 真机留痕（warm-block）打的是另一回事：有的块一块就要 5.6 秒
            // （160 条 × 35ms，冷缓存下 `cheapMask` 里那几条片名/番号判定最贵），
            // 一整块不许让路，主线程就在那儿饿着 —— 用户说的「进去卡一分钟」正是它。
            // 现在一块最多烧 24ms（不够 24ms 也至少算一条），条数只作上限：
            // 便宜的条目一块能过几十条，贵的条目一块就一条，
            // 不管哪一段踩到慢的，最多 24ms 就让一次路。
            let chunkCap = 160
            let chunkBudget: Double = 0.010
            // 4.479：**只遍历「缺口」那批，已经有的不再一条条陪着走一遍。**
            //
            // 4.477 的循环仍然扫整个 list：即使 `already` 里已经有了（盘上那份全覆盖时
            // 几乎全是），每块也照样 `_ = it.facts` + 睡一觉 —— 两万多条空转几分钟。
            // 现在把缺口单独列出来，缺口是 0 的话上面小缺口通道已经直接收尾了。
            let todo = already.isEmpty ? list : list.filter { !already.contains($0.id) }
            var i = 0
            var lastSaveAt = CFAbsoluteTimeGetCurrent()
            var lastBlockLogAt = CFAbsoluteTimeGetCurrent()
            // 4.418：这一轮有没有被「新的片单重建」顶掉。
            //
            // 顶掉这件事本身没错，错的是**顶掉的时机**：自检和真机上都出现过
            // 「最后一块刚算完、片单正好又重建一次」——循环里的 current 检查一 false，
            // 整轮 return，`maskComplete` 没置位。可表其实已经是一个字都不缺的全表。
            // 后果有两个，正是最近几版报告里那两条红字：
            //   · 自检永远判「位图表没建全」，界面每切一次区都走逐条现算的兜底（卡）
            //   · 阶段二（厂牌）在 return 之后根本没被调用 → 「阶段一结束后没人接着跑」
            // 现在把「跑完全部条目」和「这一轮还算不算数」分开：跑完了就照常收尾。
            var superseded = false
            while i < todo.count {
                // 4.372/422：这一段**不再看 HeavyGuard.aborted**。
                //
                // 以前闸一拉就直接 return，等于「系统觉得你卡，就把正在解卡的那件事停掉」：
                // 表建到一半、warmFinished 永远 false，之后每个区切过去都在现算 14 个区。
                // 421 的 Jasna 4.9 秒、9341ms 卡顿，一半是这个死循环。
                // 现在只有「这一轮被新一轮顶掉」才退出；GC 压力靠 .background + 每块歇
                // 一口气来控制，不再整段自杀。
                if !Self.warmIsCurrent(token) { superseded = true; break }
                let blockAt = CFAbsoluteTimeGetCurrent()
                var part: [String: UInt64] = [:]
                part.reserveCapacity(chunkCap)
                var doneInBlock = 0
                while i < todo.count, doneInBlock < chunkCap {
                    let it = todo[i]
                    // facts 还是要备（去重、封面、筛选用得到，而且它比「十四个区判定」便宜得多）
                    _ = it.facts
                    // 4.452：判定抽成 `cheapMask` —— 跟上面那条「小缺口快通道」用同一套，
                    // 免得以后改单边（4.427 漏改过一次，整库建表永远跑不完）。
                    part[it.id] = Self.cheapMask(it)
                    i += 1
                    doneInBlock += 1
                    // 这一块已经烧过预算就收手，让主线程先过去。
                    if CFAbsoluteTimeGetCurrent() - blockAt >= chunkBudget { break }
                }
                let stillCurrent: Bool = {
                    Self.maskLock.lock(); defer { Self.maskLock.unlock() }
                    guard Self.warmToken == token else { return false }
                    // 4.369/419：这里以前过 20000 就 removeAll —— 主库两万四千多条，
                    // 于是预热跑到一半把整表清掉，最后只剩尾巴几千条在表里，
                    // 其余每条 inZone 都要现算 14 个专区。现在不清，只截上限。
                    if Self.maskCache.count < 120_000 {
                        for (k, v) in part { Self.maskCache[k] = v }
                    }
                    return true
                }()
                if !stillCurrent { return }
                // 4.415：定期落一份，别等整库跑完 —— 中途被收掉也能续。
                // 4.429：**每块都存**（原来攒到 640 条一次）。1432 条的库一辈子到不了 640
                // 的第 4 倍，报告里就成了「中途存 0 次」；存不下来，下一次开机必然从零重来。
                // 4.477：块的长短不再按条数算，存盘改成**按时间**（满 1.5 秒存一次），
                // 否则一趟要写几十次盘，I/O 又把主线程拽住。
                if CFAbsoluteTimeGetCurrent() - lastSaveAt >= 4.0 {
                    lastSaveAt = CFAbsoluteTimeGetCurrent()
                    // 4.416：这一轮没算「欧美TVB」那一位，落盘时一律记成「总账没就绪」，
                    // 否则下次开机读回来会被当成齐的，那一区永远空着。
                    Self.savePartial(list, catalogReady: false)
                }
                // 后台跑到哪了：卡顿探针醒来时报告里能写出「此时后台：预热·位图表 12000/24745」
                NVStage.background("预热·位图表 \(i)/\(list.count)")
                // 4.479：**每块不再写一行落盘日志。**
                //
                // 拉闸之后一块只有 10ms 左右，而 `NVTrace.mark` 是带 fsync 的写盘：
                // 每块写一次 = 一秒一百次 fsync，存储和主线程的日志读写一起堵死。
                // 而且这里还每块 `maskSnapshot()` 拷一遍两万五千行的字典来数行数。
                // 现在一秒记一行，行数直接用 i。
                if CFAbsoluteTimeGetCurrent() - lastBlockLogAt >= 1.0 {
                    lastBlockLogAt = CFAbsoluteTimeGetCurrent()
                    NVTrace.mark("warm-block", "\(i)/\(todo.count) · 本块 \(Int(((CFAbsoluteTimeGetCurrent() - blockAt) * 1000).rounded()))ms"
                                 + " · 已建 \(Self.maskGeneration) 版")
                }
                if i < todo.count {
                    let gap = Self.warmGap()
                    Thread.sleep(forTimeInterval: gap)
                    if gap > 0.045 {
                        NVTrace.mark("warm-pace", "\(i)/\(list.count) · 让路 \(Int((gap * 1000).rounded()))ms"
                                     + (CoverDemandGate.shared.bursting ? " · 手指在滚" : "")
                                     + (NVStallWatcher.shared.recentStall(within: 4) ? " · 主线程刚被按住过" : ""))
                    }
                }
            }
            // 4.418：全部条目都算过了，就按「表是全的」收尾 —— 见循环上方 `superseded` 那段。
            let finishedAll = i >= todo.count
            if superseded, !finishedAll {
                // 4.419：这一轮被新片单顶掉、表还没建全，该由新的那一轮接手。
                // 但片单连着重建几轮时（扫盘分几次并进来），每一轮都被下一轮顶掉，
                // 最后可能停在「表全了（前一轮收的尾）+ 阶段二一个人都没跑」——
                // 自检写「阶段一结束后没人接着跑」，真机上则是欧美区去重永远冷缓存。
                // 这里留一条自愈：表已经全了、阶段二又没在跑，就着这一轮把它点起来。
                Self.setWarmNote("被新片单顶掉（算到 \(i)/\(list.count)），等新一轮接着建")
                Self.ensureStage2(list)
                return
            }
            Self.setWarmNote("整库建完 \(list.count) 条")
            Self.factsWarmed = true
            // 4.416：这一轮**没有**算「欧美TVB」那一位，所以「已按总账补齐」这个旗子必须放下来，
            // 由 `patchEutvbInBackground` 补完再翻。不这么做的话，新片单进来一轮之后
            // 那一位就静默变成全 0，整区空掉 —— 用户看到的就是「这区怎么又空了」。
            Self.maskLock.lock()
            Self.maskHasCatalog = false
            Self.maskLock.unlock()
            // 4.370/420：总账没就绪也把「预热完成」放出去 —— 13 个区的位图已经齐了，
            // 只差「欧美TVB」那一位，那个由 readyNote 后的重建补。
            // 不置这一位的话，界面永远走单区兜底，看到的内容对、但每次切区都在现算。
            Self.maskComplete = true
            Self.warmFinished = true
            // 4.458：整库跑完了，顺手把不在片单里的老 id 裁掉（这张表以前只增不减）。
            Self.trimMaskToCurrent(list)
            // 4.425：阶段一收尾也存一份厂牌缓存。
            // 建位图表时 `.western` / `.eu4k` 已经把 `studio`（宽松）对整库算过一遍，
            // 这份结论现在就该落盘 —— 阶段二在模拟器上经常跑不完（片单重建把它顶掉），
            // 只挂在阶段二收尾写盘的话，用户那台机器可能永远存不上。
            Self.saveStudioDisk(catalogReady: catalogReady)
            // 索菲娅那一格是独立页面：挑片要全库逐条认她的名字，主线程第一次算
            // 就是自检里那 3.7 秒。放在 .background 上顺手备好，切进去直接命中。
            _ = SophiaVault.pickCached(from: list)
            // 落盘：下一次开机直接读回来，不必再算这两万四千条。
            //
            // 4.376/426：落盘前按**当前片单**裁一遍。
            // 425 报告里「位图表 24787 / 主片单 24781」—— 多出来的 6 条是上一轮
            // 留在内存里的老条目（片单删过/换过 id）。多几条不影响切区，
            // 但报告的数字从此永远对不上，读报告的人会以为表建歪了。
            // 表只该回答「当前这部片属于哪些区」，不在片单里的条目没有存在意义。
            let finalIds = list.map { $0.id }
            Self.maskLock.lock()
            var finalMasks = [String: UInt64](minimumCapacity: finalIds.count)
            for id in finalIds { if let m = Self.maskCache[id] { finalMasks[id] = m } }
            if finalMasks.isEmpty { finalMasks = Self.maskCache }   // 保险：宁可留着，也别写成空表
            Self.maskCache = finalMasks
            Self.maskGen &+= 1
            Self.maskLock.unlock()
            DispatchQueue.global(qos: .utility).async {
                ZoneMaskDisk.save(masks: finalMasks, ids: finalIds, catalogReady: false)
            }
            // 去重那个降级版本（AppStore.dedupeByIdentity 冷启动用便宜钥匙）
            // 靠这条信号换成完整版；此刻 identity 全在缓存里，重算只有几十毫秒。
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .nvWarmDone, object: nil)
            }
            // 4.372/422：厂牌 / 欧美场景排在这儿 —— 它慢，但慢了只影响欧美区那一步去重，
            // 不影响「切区能不能查表」。以前它挤在阶段一里，位图表早建完了却迟迟不报完成，
            // 报告里就是「位图表 24740/24745 建全了、但预热没跑完」这种自相矛盾的行。
            // 4.418：这一轮如果是「跑完了但片单刚好重建」，token 已经作废，阶段二要用
            // 当前这一轮的 token 点火 —— 否则它一进循环就被判「被顶掉」、一步不跑，
            // 报告里又变成「阶段二没起来」。新一轮已经在跑阶段二时就不重复点火。
            if Self.warmIsCurrent(token) {
                Self.warmStudios(list, token: token, catalogReady: catalogReady)
            } else if !Self.warmStudiosRunning {
                Self.warmStudios(list, token: Self.warmToken, catalogReady: catalogReady)
            }
            // 4.416：这一轮故意没算「欧美TVB」那一位（它太贵，会把主线程饿死）。
            // 收尾后立刻排上补位任务 —— 注意要等 `warmInFlight` 这个 defer 跑完再叫。
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                Self.patchEutvbInBackground(list)
            }
        }
    }

    /// 真 4K：res、标签、片名、站内路径任一说得出 4K 就算。
    /// 「欧美 4K」这类按画质分的区靠它，不能只看 res 一个字段（115 转过来的条目常常 res 是空的）。
    var is4KQuality: Bool { facts.is4K }

    /// 便宜版「一眼就不是 4K」——只读字符串和字段，**不建 facts**。
    ///
    /// 4.415：`eutvb` 的入口预筛要用它。原先那一步直接问 `is4KQuality`（走 `facts`），
    /// 而 `facts` 里有 identity / 中字那些计算；切区时两万多条在主线程上一条条建 facts，
    /// 就是好几秒的僵住。这一版先用这个更便宜的子集把「明确 1080/720/480」的挡掉，
    /// 剩下拿不准的照旧走完整判定 —— 结果不变，只是少建一堆 facts。
    var surelyNot4K: Bool {
        let hay = (title + " " + fileName).lowercased()
        if hay.contains("1080p") || hay.contains("1080i")
            || hay.contains("720p") || hay.contains("480p") { return true }
        let r = res.uppercased()
        if r.contains("1080") || r.contains("720") || r.contains("480") { return true }
        if pxH > 0, pxH < 2000 { return true }
        return false
    }

    private func computeIs4K() -> Bool {
        // 文件名 / 片名里**明明白白写着 1080** 的，一律不算 4K —— 哪怕
        // 它躺在名字带 4K 的目录下、或者上游给它打了「4K」标。
        // 用户核过专区里混着的那几条 1080，就是这么被算成 4K 的。
        let hay = (title + " " + fileName).lowercased()
        if hay.contains("1080p") || hay.contains("1080i") { return false }
        // 画质字段（站上详情页那个分类）自己写明是 1080 / 720 / 480 的，同样不算 4K。
        // 用户点出来的就是这种：片名里没写 1080p，但站上把这条归在 1080 档，
        // 上游又给它打了「4K」标 —— 以前只看片名，于是它带着 1080P 角标混进 4K 区。
        let r = res.uppercased()
        if r.contains("1080") || r.contains("720") || r.contains("480") { return false }
        // 有真实分辨率就以它为准：115 报 1080 的，标签写 4K、躺在 4K 目录里也不算。
        if pxH > 0 { return pxH >= 2000 }
        if qualityRank == 3 { return true }
        if tags.contains("4K") { return true }
        return playPath.lowercased().contains("/4k/")
    }

    /// 这部片自己带着中文字幕（中字译本 / 内嵌字幕），不是开播后去网上找的外挂字幕。
    ///
    /// 两路认：
    ///   · 115 扫盘时已经按文件名/所在目录打过「中字」标
    ///   · 片名 / 真实文件名里写着中字标记（中字、简中、繁中、内嵌字幕、chs、cht…）
    ///
    /// 只认「确实是中文字幕」的写法，纯英文字幕（sub / eng sub）不算，
    /// 词表跟 115 那边同一份（CloudLibrary.hasCNMark），不另起一套。
    var hasBuiltInCNSub: Bool { facts.hasCN }

    private func computeHasCN() -> Bool {
        if hasChineseSubtitle { return true }
        if CloudLibrary.hasCNMark(title) { return true }
        return CloudLibrary.hasCNMark(fileName)
    }

    /// 「卡卡欧美中文字幕」这一格的标签：115 里那个文件夹扫进来的每一条都挂这个
    static let kakaTag = "卡卡欧美中文字幕"

    /// 「LTX&LADA 合集」这一格的标签：115 里那个合集文件夹下的每一条都挂这个
    static let packTag = "115·LTX&LADA合集"

    /// 「欧美TVB 中文合集」这一格的标签：115 里「历年欧美TVB 4K 中文合集」那个文件夹
    /// 扫进来的每一条都挂这个。只看目录，不看片名——以后往里丢什么，专区就多什么。
    static let eutvbPackTag = "欧美TVB·中文合集"

    /// 周更落地目录（「2026欧美TVB4K合集」）扫进来的条目标签。
    /// 用户要求这一格必须进「欧美TVB」区：只要文件躺在那个目录里，就算。
    static let weeklyTag = "欧美TVB·周更"

    /// 圈定的七家欧美大厂。Slayed、Vixen Plus 已经去掉，不参与任何分组。
    static let studios = ["Blacked", "Blacked Raw", "Tushy", "Tushy Raw",
                          "Vixen", "Deeper", "Milfy", "Wifey"]

    /// 这部片属于哪家厂。识别不出来就是空。
    ///
    /// 判定分两段，顺序有讲究：
    ///   ① 先看片名 / 真文件名 / 番号 —— 这是片子自己带的身份，最可信
    ///   ② 名字里一个厂牌词都没有，再去翻标签和目录名（115 扫盘那批会打厂牌标）
    ///
    /// 以前是三路和在一起 `contains`，于是「标签里被前一次抓取写歪了 Deeper」的片
    /// 会一路带着那个错厂牌进专区（实测 `ExploitedTeens 26 11 21` 就这么被当成 Deeper）。
    var studio: String { studioLookup(allowTags: true) }

    // MARK: - 厂牌判定缓存
    //
    // studioLookup 要跑正则、还要问官网总账。主屏每切一个区就把整库过一遍，
    // 两千多条 × 每次切区，这就是「点一下切换先僵半秒」的主因之一。
    // 结果按「条目 id + 内容指纹」记住，内容真变了才重算。
    private static let studioLock = NSLock()
    private static var studioCache: [String: StudioEntry] = [:]

    /// 一条厂牌结论。
    ///
    /// 4.425：多了 `pinned`。从盘上接回来的结论是「上一轮算好的」，
    /// 它的 `stamp` 在当时那个进程里算的，换一个进程就再也对不上（Swift 的 `Hasher`
    /// 每个进程一个随机种子）—— 不给它一条豁免，读回来的东西一次都命中不了。
    /// `pinned` 的意思就是：这条不用再按指纹校验，直接用。
    /// 规则版本变了会整份作废（`StudioDisk.schema`），所以钉住是安全的。
    struct StudioEntry {
        var stamp: Int
        var value: String
        var pinned: Bool

        init(stamp: Int, value: String, pinned: Bool = false) {
            self.stamp = stamp
            self.value = value
            self.pinned = pinned
        }
    }

    /// 内容指纹：影响判定结果的那几个字段变了，缓存就作废。
    /// 官网总账「加载完了没有」也要算进去 —— 冷启动第一眼总账还没到手，
    /// 这时严格口径会先给空串，不加这个的话空串会被一直缓存着。
    private var studioStamp: Int {
        var h = Hasher()
        h.combine(title)
        h.combine(fileName)
        h.combine(code)
        h.combine(label)
        h.combine(seriesHint)
        h.combine(vgHint)
        h.combine(tags.count)
        h.combine(VixenGroupCatalog.shared.ready)
        return h.finalize()
    }

    /// 只认片名 / 真文件名 / 番号，不看标签。
    /// 「只看 8 大厂」的专区用这个：那个区的门槛必须是片子自己说得清身份，
    /// 否则一条标签写错的杂牌片就能混进来。
    var strictStudio: String { studioLookup(allowTags: false) }

    /// 这条其实是日本片吗 —— 用来挡住「115 按文件夹名打标」打进欧美演员区的错片。
    ///
    /// 现场（2026-12-01 用户截图）：115 里「Melissa Stratton」那个文件夹被丢进了几部
    /// 日本片，扫盘时按文件夹名一路打了她的演员标，于是她那一格出现
    /// 「MELISSA STRATTON」+ `sns-476「母の体を好きに使えない。」` 这种
    /// 演员、片名、封面三样对不上的卡 —— 用户说的「封面显示错误」有一批就是它。
    ///
    /// 判据只认两条，都是片子自己说得清的：
    ///   ① 片名里有假名 → 日片，没有例外；
    ///   ② 认得出合法番号（`item.code` 是 JavCode v6 算出来的，日期 / 厂牌 / 画质
    ///      那些假号已经被挡掉）→ 日片。
    /// 片名 / 真文件名里认得出这个人吗（`Melissa Stratton` / `Melissa.Stratton` / `melissastratton`）。
    ///
    /// 只给「演员名那一格」兜底用（4.462）：那几格的片名写法五花八门 ——
    /// `sweetsinner.26.02.03.melissa.stratton.stepmother.seductions`、
    /// `Blacked 26 10 05 Jessi Rae …`、`Westcoastproductions · Melissa Stratton`。
    /// 归一成「小写 + 标点当空格」以后按整词比，连写（`jessirae`）再单独比一次。
    /// 不碰 tags、不碰番号：日本番号片由调用方用 `looksJapanese` 挡住。
    func mentionsActorName(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        let want = name.lowercased()
        let wantTight = want.replacingOccurrences(of: " ", with: "")
        if wantTight.isEmpty { return false }

        // 4.483：**先用第一个词做一次不建串的粗筛。**
        //
        // 这一段在 Melissa / Jessi 两格是对**整库**两万五千条逐条跑的（`isTagDirect`
        // 不走位表）。老写法每条都要 `actorHaystack`：小写、逐 unicodeScalar 归一、
        // 两趟 replacingOccurrences、再拼一个紧凑串 —— 第一次进这两个区（缓存冷）
        // 就是 651ms / 639ms 那两笔，全压在主线程上。
        //
        // 可是「片名里认得出这个人」这件事，最终判据（loose / tight contains）成立时，
        // 她的**第一个词必然原样出现在片名或真文件名里**（大小写不论）——
        // `Melissa.Stratton`、`melissastratton`、`Melissa Stratton` 都成立。
        // 所以先拿第一个词做一次 caseInsensitive 子串扫描：命中的几十条才去建归一化串，
        // 其余两万四千多条一次分配都没有。
        //
        // ⚠️ 这不会漏判：只要 loose 或 tight 命中，第一个词就一定先在原串里出现过。
        let head = name.split(separator: " ").first.map(String.init) ?? name
        if head.isEmpty { return false }
        let rawHit = title.range(of: head, options: .caseInsensitive) != nil
            || fileName.range(of: head, options: .caseInsensitive) != nil
        guard rawHit else { return false }

        let hay = Self.actorHaystack(self)
        guard !hay.loose.isEmpty else { return false }
        if hay.loose.contains(want) { return true }
        return hay.tight.contains(wantTight)
    }

    /// 4.467：**「片名 / 真文件名归一化」是一格缓存，不是每条现造。**
    ///
    /// 12-19 那份 4.466 报告里最扎眼的一对数字：
    ///   `Melissa Stratton：137 条 · 分区筛选 666ms`
    ///   `Jessi Rae：64 条 · 分区筛选 639ms`
    /// 结果只有一百来条，却各花了六百多毫秒 —— 因为「演员名那一格」是
    /// `isTagDirect`，判据要对**整库两万五千条**逐条跑 `mentionsActorName`，
    /// 而它每次都要 `lowercased()`（整串重分配）、逐字符扫 unicodeScalars、
    /// 再 `replacingOccurrences` 两趟。一条两万五千条 × 两个区 = 五万次字符串重造。
    ///
    /// 片名和真文件名一辈子不会变，归一化结果（带空格版 + 紧凑版）存一次就够：
    /// 第二次只做两次 `contains`，一次分配都没有。
    /// 键带片名，改了片名自动失效（不靠 id 猜）。
    private struct ActorHay {
        let title: String
        let file: String
        let loose: String
        let tight: String
    }
    private static var actorHayCache: [String: ActorHay] = [:]
    private static let actorHayLock = NSLock()

    /// 小写 + 标点当空格 + 连续空格合一（`Melissa.Stratton` → `melissa stratton`）
    private static func actorHaystack(_ item: VideoItem) -> (loose: String, tight: String) {
        let t = item.title, f = item.fileName
        actorHayLock.lock()
        if let hit = actorHayCache[item.id], hit.title == t, hit.file == f {
            actorHayLock.unlock()
            return (hit.loose, hit.tight)
        }
        actorHayLock.unlock()

        var scalars = String.UnicodeScalarView()
        var lastWasSpace = true
        for raw in [t, f] where !raw.isEmpty {
            if raw.count > 400 { continue }        // 病态长串不猜
            if !lastWasSpace {
                scalars.append(" ")
                lastWasSpace = true
            }
            for ch in raw.lowercased().unicodeScalars {
                if CharacterSet.alphanumerics.contains(ch) {
                    scalars.append(ch)
                    lastWasSpace = false
                } else if !lastWasSpace {
                    scalars.append(" ")
                    lastWasSpace = true
                }
            }
        }
        let loose = String(scalars).trimmingCharacters(in: .whitespaces)
        let tight = loose.replacingOccurrences(of: " ", with: "")
        actorHayLock.lock()
        if actorHayCache.count < 60_000 {
            actorHayCache[item.id] = ActorHay(title: t, file: f, loose: loose, tight: tight)
        }
        actorHayLock.unlock()
        return (loose, tight)
    }

    /// 不看标签：标签正是出错的那一层。
    ///
    /// 4.467：加了缓存。这一段在「Jasna / LTX / MissAV / Melissa / Jessi」五个
    /// `isTagDirect` 区里是**每条都要问一次**的（`matches` 里
    /// `if item.tags.contains(...) { return !item.looksJapanese }`），
    /// 而它每次都要把 `title` 和 `displayTitle` 各扫一遍 unicodeScalars。
    /// 五格 × 两万五千条 = 十二万次整串扫描，全压在主线程上。
    /// 判据只跟「片名 / 番号」有关，存一次就不会变。
    var looksJapanese: Bool {
        Self.japaneseLock.lock()
        if let hit = Self.japaneseCache[id], hit.title == title, hit.code == code {
            Self.japaneseLock.unlock()
            return hit.value
        }
        Self.japaneseLock.unlock()

        var v = false
        for u in title.unicodeScalars where (0x3040...0x30FF).contains(u.value) { v = true; break }
        if !v {
            for u in displayTitle.unicodeScalars where (0x3040...0x30FF).contains(u.value) { v = true; break }
        }
        if !v && !code.isEmpty { v = true }
        Self.japaneseLock.lock()
        if Self.japaneseCache.count > 60_000 {
            Self.japaneseCache.removeAll(keepingCapacity: true)
        }
        Self.japaneseCache[id] = (title: title, code: code, value: v)
        Self.japaneseLock.unlock()
        return v
    }

    private static var japaneseCache: [String: (title: String, code: String, value: Bool)] = [:]
    private static let japaneseLock = NSLock()

    // MARK: - 片种闸（4.465）

    /// 片名判「这条是不是欧美片」。带缓存，切区时整库问一遍也不心疼。
    ///
    /// 为什么在**分区判据**里再挡一道（4.464 已经在建库时摘过标）：
    /// 用户的库是增量重建的，盘上那份条目还带着上一版打的「115·Lada / 115·LTX」旧标；
    /// 站上片单那一路也会往这几格里灌。判据自己问一次片名，两条来源都兜住。
    ///
    /// 只看片名 / 真文件名，**不看标签** —— 标签正是出错的那一层。
    /// 中日文片名一律 false（`WesternScene.hasCJK` 先挡），日本番号片不受影响。
    var titleSaysWestern: Bool {
        Self.westernTitleLock.lock()
        if let v = Self.westernTitleCache[id] {
            Self.westernTitleLock.unlock()
            return v
        }
        Self.westernTitleLock.unlock()
        let stem = fileName.isEmpty ? title : fileName
        var v = WesternScene.gateIsWestern(stem)
        if !v, stem != title { v = WesternScene.gateIsWestern(title) }
        Self.westernTitleLock.lock()
        if Self.westernTitleCache.count > 40_000 {
            Self.westernTitleCache.removeAll(keepingCapacity: true)
        }
        Self.westernTitleCache[id] = v
        Self.westernTitleLock.unlock()
        return v
    }

    private static var westernTitleCache: [String: Bool] = [:]
    private static let westernTitleLock = NSLock()

    // MARK: - 广告 / 占位片闸（4.476）

    /// 片名一看就是推广/广告（不是片子）的条目。
    ///
    /// 用户截图：MissAV 区里混着几张卡「封面与片子并非日本片而是广告」。
    /// 那批不是站上的片，是源站列表里夹的推广帖 / 下载器广告：标题就是一句营销话，
    /// 没有番号、没有假名、也没有片名。
    /// 只认营销词里最硬的那几个（不会出现在正经片名 / 译名里的），避免误伤。
    var looksLikeAd: Bool {
        Self.adLock.lock()
        if let hit = Self.adCache[id] {
            Self.adLock.unlock()
            return hit
        }
        Self.adLock.unlock()
        let v = computeLooksLikeAd()
        Self.adLock.lock()
        if Self.adCache.count > 80_000 { Self.adCache.removeAll(keepingCapacity: true) }
        Self.adCache[id] = v
        Self.adLock.unlock()
        return v
    }

    private static var adCache: [String: Bool] = [:]
    private static let adLock = NSLock()

    /// 4.479：广告闸以前每条每区现算（`title + fileName` 拼一遍、40 个关键词逐条 contains、
    /// 8 个域名逐条扫），而建位图表 / 切区时一条要问七八次 —— 两万五千条就是十几万次。
    /// 结果只跟片名、文件名有关，记住就行。
    private func computeLooksLikeAd() -> Bool {
        let hay = (title + " " + fileName).lowercased()
        guard !hay.isEmpty else { return false }
        let keys = ["免费观看", "免费看片", "在线看片", "看片神器", "下载app", "app下载",
                    "客户端下载", "注册送", "注册即送", "首充", "充值送", "客服qq",
                    "加微信", "加qq", "官方群", "qq群", "电报群", "永久地址", "最新地址",
                    "永久域名", "发布页", "防走失", "请牢记", "请收藏本站", "广告位",
                    "博彩", "娱乐城", "真人荷官", "棋牌", "彩票", "投注平台",
                    "成人导航", "色情导航", "美女直播", "直播app", "偷拍自拍",
                    "国产自拍", "下载地址", "点击下载", "立即下载", "注册即看"]
        for k in keys where hay.contains(k) { return true }
        // 标题本身就是一个网址 / 域名（推广帖最常见的样子）
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.hasPrefix("http://") || t.hasPrefix("https://") || t.hasPrefix("www.") { return true }
        for dom in [".com", ".net", ".cc", ".xyz", ".top", ".vip", ".club", ".la"]
        where t.count <= 42 && t.contains(dom) && !t.contains(" ") { return true }
        return false
    }

    // MARK: - 日本有码原档闸（4.468）

    /// 这一条是不是「日本有码原档」——躺在无码目录里、片子其实没破码的那种。
    ///
    /// 用户截图：Jasna 无码破解区头三张卡 `CAWD-538_4K.restored`、
    /// `SSIS-724-4K60FPS.restored`、`PRED-465_4K.restored` 打开还是有码。
    /// 「Lada 原档破解」那个目录本来就是一半一半：`-U` / `-UC`、`_LTX`、`_prob4`、
    /// `@BVPP^WM`、`iris2` 这些是真做过破解的；`.restored` / `4K60FPS` / 光秃秃一个番号的
    /// 是**原档**（只是修了分辨率，马赛克原封不动）。
    /// 以前扫盘只看目录名就整块打标，原档于是整片灌进无码区。
    ///
    /// 判据（只看文件名 / 片名，不看标签）：
    ///   · 带破解 / 无码标记 → 不是原档（-U/-UC、ltx、probN、BVPP、irisN、^WM、
    ///     uncensored / leak / 无码 / 破解 / 流出 / モザイク）
    ///   · 认得出真无码厂牌（FC2、1pondo、caribbeancom、heyzo、10musume…）→ 同上
    ///   · 其余认得出日本番号的 → 原档，挡掉
    /// 文件名里明写 `restored`（或 `4k60fps` 那种只修了分辨率没破码的标）的
    /// —— 这是日本有码原档，只在 LTX 这种「按番号命名、没有破解标也正常」的区里用它挡。
    ///
    /// 4.472：LTX 区的片子本来就只写番号（`DLDSS-504`），没有 `-UC` / `prob4` 这些尾巴，
    /// 所以不能拿 `titleSaysCensoredJp` 去挡（会把整个区清空）。只认明写 `restored` 的。
    var titleSaysRestoredJp: Bool {
        if fileName.lowercased().contains("restored") { return true }
        if title.lowercased().contains("restored") { return true }
        return false
    }

    var titleSaysCensoredJp: Bool {
        Self.censoredJpLock.lock()
        if let v = Self.censoredJpCache[id] {
            Self.censoredJpLock.unlock()
            return v
        }
        Self.censoredJpLock.unlock()
        let hay = fileName.isEmpty ? title : fileName
        var v = Self.isCensoredJpName(hay)
        if !v, hay != title { v = Self.isCensoredJpName(title) }
        Self.censoredJpLock.lock()
        if Self.censoredJpCache.count > 40_000 {
            Self.censoredJpCache.removeAll(keepingCapacity: true)
        }
        Self.censoredJpCache[id] = v
        Self.censoredJpLock.unlock()
        return v
    }

    nonisolated static func isCensoredJpName(_ raw: String) -> Bool {
        guard !raw.isEmpty else { return false }
        if hasJpCrackMark(raw) { return false }
        // 认不出日本番号的一律不当原档 —— 宁可多留，也不能把真无码挡掉
        return !JavCode.extract(from: raw).isEmpty
    }

    /// 名字里有没有「真破解过」的标记：`-U` / `-UC` / `_LTX` / `prob4` / `@BVPP^WM` /
    /// `iris2` / uncensored / leak / 无码 / 破解 / 流出 / モザイク，或者认得出真无码厂牌
    /// （FC2、1pondo、caribbeancom、heyzo…）。有 → 这条不是原档。
    nonisolated static func hasJpCrackMark(_ raw: String) -> Bool {
        guard !raw.isEmpty else { return false }
        let full = NSRange(location: 0, length: (raw as NSString).length)
        if let re = jpCrackMarkRx, re.firstMatch(in: raw, options: [], range: full) != nil { return true }
        if let re = jpUncensoredBrandRx, re.firstMatch(in: raw, options: [], range: full) != nil { return true }
        return false
    }

    /// 「原档 / 原盘 / 只修了分辨率」这一类目录。
    ///
    /// 「Lada 原档破解」这种目录是原档和破解成品混放的：`-U`、`_LTX`、`prob4` 是真破解的，
    /// 光秃秃一个番号的是原档（马赛克原封不动）。`MDON系列 4K原档合集` 这种整块都是原档。
    /// `有码破解合集` **不算**——那里整块都是破解成品，片名本来就只有番号，
    /// 拿这条一刀切会把整区清空（4.472 已经踩过一次）。
    nonisolated static func isCensoredSheetFolder(_ raw: String) -> Bool {
        let r = raw.lowercased()
        guard !r.isEmpty else { return false }
        for w in ["原档", "原盤", "原盘", "restored", "修复", "修復"] where r.contains(w) { return true }
        return false
    }

    /// 用户口径（4.473）：片名或文件名里挂着 `4k688.com` 这个水印站的，全是有码原档。
    ///
    /// 用户原话：「片子名称后是 4k688.com 的片子全是有码的」。这些片子是从那个站
    /// 整批搬下来的，马赛克原封不动，片名一般长成 `4K688.com@JUR-798`、
    /// `www.4k688.com@ADN-804`——番号干净得像新片，光看名字认不出来。
    /// 带真破解标记的（`-U` / `_LTX` / `prob4` 这类）另说，见 `hasJpCrackMark`。
    nonisolated static func hasCensoredWatermark(_ raw: String) -> Bool {
        let r = raw.lowercased()
        guard !r.isEmpty else { return false }
        return r.contains("4k688")
    }

    /// 4.473：这一条是不是「日本有码原档」——躺在无码区里，片子其实没破过码。
    ///
    /// 用户这轮的截图是一条 `ADN-804`：片名里干干净净一个番号，没有任何 `restored` 标，
    /// 光看片名怎么都认不出来；可它在 115 里就躺在「Lada 原档破解」底下，
    /// 那是个**原档和破解混放**的目录 —— 这一条就是原档。
    ///
    /// 所以判据从「看片名」换成「看目录出身 + 看有没有破解标记」：
    ///   · 片名写着 restored → 原档
    ///   · 目录名带「原档 / 原盘 / 修复」→ 名字和子目录里都没有破解标记的，是原档
    ///   · 深扫只记到子目录名（`ADN-804` 这种，父目录丢了）→ 子目录本身就是番号，
    ///     且这条来自 Lada 那一路 → 同样按原档看
    var isCensoredJpOriginal: Bool {
        let key = id + "\u{1}" + folderPath
        Self.origLock.lock()
        if let v = Self.origCache[key] {
            Self.origLock.unlock()
            return v
        }
        Self.origLock.unlock()
        let v = self.computeCensoredJpOriginal()
        Self.origLock.lock()
        if Self.origCache.count > 40_000 { Self.origCache.removeAll(keepingCapacity: true) }
        Self.origCache[key] = v
        Self.origLock.unlock()
        return v
    }

    private func computeCensoredJpOriginal() -> Bool {
        // ⓪ 片名挂着 `4k688.com` 这种水印站的 —— 用户口径：这些全是有码的。
        //    带真破解标记的除外（那是别人破了再搬上去的）。
        if (Self.hasCensoredWatermark(fileName) || Self.hasCensoredWatermark(title))
            && !Self.hasJpCrackMark(fileName + " " + title) {
            return true
        }
        // ① 明写 restored（只修了分辨率，马赛克没动）
        if titleSaysRestoredJp { return true }
        // ①' 4.474（用户连着三轮截图都是这个）：**不再靠目录出身猜，逐条按片名判。**
        //
        // 用户截图那批 `JUR-356` / `JUR-618` / `JUR-748` / `ADN-804` 就是这种：
        // 名字里光秃秃一个番号，马赛克原封不动，可它躺在「Lada 原档破解」里 ——
        // 目录名一改、或者深扫只记到子目录，靠目录那套判据就整批漏过去。
        // 现在把话说死：**名字里没有真破解标记、又认得出日本番号的，就是有码原档。**
        // 欧美片不算（Blacked / Vixen 那些本来就没有马赛克一说），
        // 真无码厂牌（FC2 / 1pondo / heyzo…）和 `-U` / `_LTX` / `prob4` / `^WM` 这些
        // 真破过的标记，都在 `hasJpCrackMark` 里放过了。
        // 只对 115 扫进来的片生效：MissAV / 全网无码 / 无码破解合集这些源本来就是无码站抓的，
        // 片名清一色只有番号，套这条会把整区挡空。
        if source == "115", !tags.contains("欧美"), !tags.contains("MissAV"),
           !titleSaysWestern, titleSaysCensoredJp { return true }
        let path = folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return false }
        let comps = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        // ② 目录名写着「原档」：带破解标记的照收，其余都是原档
        if let root = comps.first, Self.isCensoredSheetFolder(root) {
            let sub = comps.dropFirst().joined(separator: "/")
            let hay = fileName + " " + title + " " + sub
            return !Self.hasJpCrackMark(hay)
        }
        // ③ 深扫到「每部片一个文件夹」那一层：folder 只剩 `ADN-804`，父目录没记下来。
        //    只认 Lada 那一路（别的区的目录名本来就不是番号），别区一点不受影响。
        if comps.count == 1, tags.contains("115·Lada"), !JavCode.extract(from: path).isEmpty {
            return !Self.hasJpCrackMark(fileName + " " + title)
        }
        return false
    }

    /// 无码区要不要把这条藏起来（设置里可以打开「有码原档也显示」，排查用）。
    var hiddenFromUncensoredZones: Bool {
        !VideoItem.showCensoredJpOriginals && isCensoredJpOriginal
    }

    /// 4.473：无码区里也显示有码原档（默认关）。
    private static let showCensoredKey = "nv.showCensoredJpOriginal"

    /// 自检专用：模拟器里那份固定样本是脱敏过的纯番号名（`JUQ-775.mp4`），
    /// 按「没破解标记就算原档」会把整区挡空、断言当场红。自检期间用这个内存开关
    /// 打开显示，测完就清掉 —— **不写 UserDefaults**，免得把用户的设置带偏。
    static var showCensoredJpOriginalsOverride: Bool?

    static var showCensoredJpOriginals: Bool {
        get {
            if let o = showCensoredJpOriginalsOverride { return o }
            return UserDefaults.standard.bool(forKey: showCensoredKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: showCensoredKey) }
    }

    private static var origCache: [String: Bool] = [:]
    private static let origLock = NSLock()

    private static let jpCrackMarkRx: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)(?:^|[^a-z0-9])u(?:c)?(?:$|[^a-z0-9])|ltx|prob\d|bvpp|iris\d|\^wm|(?:^|[^a-z0-9])wm(?:$|[^a-z0-9])|uncensored|leak|decensor|无码|無碼|破解|流出|モザイク"#)
    private static let jpUncensoredBrandRx: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)(?:^|[^a-z0-9])(fc2ppv|fc2|fc\d{6,}|heyzo|1pondo|1pon|caribbeancom|carib|10musume|pacopacomama|paco|muramura|tokyo-?hot|mesubuta|heydouga|gachinco|shinaryen)(?:[^a-z0-9]|$)"#)
    private static var censoredJpCache: [String: Bool] = [:]
    private static let censoredJpLock = NSLock()

    /// 这条是「中文原盘 / 国产剧集」那类东西吗 —— 115 里 `01人鬼情`、`02不准吸烟`、
    /// `03变异的火种` 这种，一个汉字片名、认不出任何一家欧美厂牌。
    ///
    /// 为什么单立一条：周更落地目录（2026欧美TVB4K合集）里的片是**无条件**进
    /// 「欧美TVB」区的（那是用户指定的来源目录，不按厂牌、不按画质卡）。
    /// 老版本扫「最近接收 / 云下载」兜底时，把这些片集的 folder 记成了周更目录名，
    /// 于是它们借着这道无条件门整屏占满了「欧美TVB」（2026-12 用户截图）。
    /// 扫盘那边已经改成不伪造目录名，这里再兜一道：汉字为主、又没有厂牌的，一律不算周更新片。
    var looksChineseNative: Bool {
        // 4.408：判之前先把上传站前缀（`www.98T.la@`）、扩展名、画质/编码标记这些
        // 拉丁噪声剔掉再比汉字。老写法直接数原始片名的字母，
        // `www.98T.la@01人鬼情.1993.4K修复.HD国语中字.ts` 这种汉字 3、字母十来位，
        // 一定判成「不是中文原盘」→ 周更标照打 → 照样灌进「欧美TVB」区。
        ChineseNative.looks(title, code: code)
    }

    // MARK: - 厂牌缓存落盘（4.425）

    private static let studioDiskLock = NSLock()
    /// 已经接回（或确认盘上没有）——完成态，不是开始态。
    private static var studioDiskInstalled = false
    /// 某个线程正在读盘注入。
    private static var studioDiskBusy = false
    /// 上一次写盘的时刻：片单反复重建时阶段二会连着收尾几次，别每次都写几 MB。
    private static var studioDiskSavedAt: CFAbsoluteTime = 0

    /// 开机把盘上的厂牌 / 场景解析接回来。幂等。
    ///
    /// 这是「第一次开机那段等待」的正式解法：位图表本身早就落盘了，
    /// 可建表时最贵的两样本事——`studio` / `strictStudio` 要拿片名去官网总账里比、
    /// `WesternScene.info` 要跑日期正则和分词——一直只在内存里。
    /// 每次冷启动都得重算一遍，模拟器 32 秒起步。接回来以后这两步全是查表。
    ///
    /// 读盘放在调用方那条后台线程上（几百毫秒），主线程不参与。
    @discardableResult
    static func installStudioDisk(timeout: TimeInterval = 0) -> Int {
        // 只有一个线程读盘注入，其余线程在这里等它做完 —— 不能「看别人在装就自己先跑」：
        // 那时候缓存是空的，建表又回到一条二三十毫秒的老路上，而且两个线程同时改
        // `studiosDoneIDs` 会真的把内存写坏。
        //
        // 4.429：**加超时。**
        //
        // 4.429 的模拟器现场：两次启动都「等预热 46 秒、位图表 0/1432」——
        // 建表一条都没算出来，连 128 条的检查点都没到。查下来这条路是同步调用，
        // 而它在这儿 `while true` 死等另一个线程读完盘。只要那边慢一点（模拟器上读几 MB、
        // 真机上存储更慢），建表就整段卡在这里，界面就一直走「逐条现算」。
        // 现在最多等 `timeout` 秒：等不到就先按缓存为空往下建（慢一点也能推进），
        // 不当场把整轮预热一起拖死。
        let began = CFAbsoluteTimeGetCurrent()
        while true {
            studioDiskLock.lock()
            if studioDiskInstalled { studioDiskLock.unlock(); return 0 }
            if !studioDiskBusy { studioDiskBusy = true; studioDiskLock.unlock(); break }
            studioDiskLock.unlock()
            if timeout > 0, CFAbsoluteTimeGetCurrent() - began >= timeout {
                NVTrace.mark("studio-disk-wait", "等读盘超时 \(String(format: "%.1f", timeout))s，先按空缓存建表")
                return 0
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        defer {
            studioDiskLock.lock()
            studioDiskInstalled = true
            studioDiskBusy = false
            studioDiskLock.unlock()
        }
        guard let d = StudioDisk.load() else { return 0 }
        // 场景解析跟官网总账无关，什么时候都能用。
        WesternScene.install(d.scenes)
        // 严格厂牌只有在「写盘那一刻总账就绪」时才是精确结论。
        // 现在是：盘上那份是占位、而这台机器的总账已经就绪了 → 本轮重算，别拿占位当答案。
        let catalogNow = VixenGroupCatalog.shared.ready
        guard d.catalogReady || !catalogNow else {
            NVStage.background("预热·厂牌缓存跳过（旧结论是占位）")
            return 0
        }
        // 4.433：**厂牌识别规则改过以后，盘上那份「两条都空」的结论要重算一遍。**
        //
        // 现场：`www 98T La@vixen 25 05 02 Jessi Rae …` 这种下载站改过名的片，
        // 老规则开头认不出厂牌 → 严格/宽松两条都存成空串 → 被当结论钉在盘上，
        // 新规则再好也照不出来（pinned 不看内容指纹）。
        // 全部作废不行：那条路要重跑两万多条的官网比对（几分钟）。
        // 所以只挑「两条都空」的这批重算 —— 它们本来就没结论，重算不亏，
        // 而占大头的日系片在 `computeStudio` 第一步就被 `looksJapanese` 短路掉了。
        var rows = d.rows
        var recheck = 0
        let rulesKey = "nv.studio.rules.v"
        if UserDefaults.standard.integer(forKey: rulesKey) < Self.studioRulesVersion {
            for (id, r) in rows where r.strict.isEmpty && r.loose.isEmpty {
                rows.removeValue(forKey: id)
                recheck += 1
            }
            UserDefaults.standard.set(Self.studioRulesVersion, forKey: rulesKey)
        }
        studioLock.lock()
        for (id, r) in rows {
            studioCache[id + "|s"] = StudioEntry(stamp: 0, value: r.strict, pinned: true)
            studioCache[id + "|a"] = StudioEntry(stamp: 0, value: r.loose, pinned: true)
            // 这一条上一轮算过了，阶段二不必再跑一遍（片单没变时几乎整段跳过）。
            studiosDoneIDs.insert(id)
        }
        studioLock.unlock()
        if recheck > 0 {
            NVStage.background("预热·厂牌规则更新：盘上 \(recheck) 条空结论重算（接回 \(rows.count) 条）")
        } else {
            NVStage.background("预热·厂牌缓存已接回 \(rows.count) 条")
        }
        return rows.count
    }

    /// 厂牌识别规则版本。**认出厂牌的那套规矩一改就 +1**：
    /// 盘上「两条都空」的结论会因此重算（见 `installStudioDisk`）。
    static let studioRulesVersion = 2

    /// 给诊断报告用：缓存里现在有多少个键（一条片两个键）。
    static var studioCacheCount: Int {
        studioLock.lock(); defer { studioLock.unlock() }
        return studioCache.count
    }

    /// 把缓存导成「一条片一行」，给 `StudioDisk` 写盘用。
    static func exportStudioDisk() -> [String: StudioDisk.Row] {
        studioLock.lock()
        let snap = studioCache
        studioLock.unlock()
        var out: [String: StudioDisk.Row] = [:]
        out.reserveCapacity(snap.count / 2 + 16)
        for (k, e) in snap {
            if k.hasSuffix("|s") {
                let id = String(k.dropLast(2))
                var row = out[id] ?? StudioDisk.Row(strict: "", loose: "")
                row.strict = e.value
                out[id] = row
            } else if k.hasSuffix("|a") {
                let id = String(k.dropLast(2))
                var row = out[id] ?? StudioDisk.Row(strict: "", loose: "")
                row.loose = e.value
                out[id] = row
            }
        }
        return out
    }

    /// 阶段二收尾时存一份：厂牌结论 + 场景解析。
    ///
    /// 只在「有内容」的时候存，别拿一张空表盖掉盘上那份好的。
    static func saveStudioDisk(catalogReady: Bool, force: Bool = false) {
        // 片单在这台机器上隔几分钟重建一次，阶段二会跟着收尾好几次；
        // 每次写几 MB 没必要，30 秒内只写一次（第一次例外，必须落上）。
        // `force` 给阶段二用：它那份带严格厂牌，比阶段一那份全，晚到也得存。
        let now = CFAbsoluteTimeGetCurrent()
        studioDiskLock.lock()
        let tooSoon = studioDiskSavedAt > 0 && now - studioDiskSavedAt < 30
        if !tooSoon || force { studioDiskSavedAt = now }
        studioDiskLock.unlock()
        if tooSoon && !force { return }
        let rows = exportStudioDisk()
        let scenes = WesternScene.exportCache()
        if rows.isEmpty && scenes.isEmpty { return }
        // 4.466：厂牌一行都没有、只有场景 —— 这种快照写下去就是「读到厂牌 0 行」那份坏文件，
        // 直接不发起（见 StudioDisk.save 那段的现场）。
        if rows.isEmpty { return }
        StudioDisk.saveAsync(rows: rows, scenes: scenes, catalogReady: catalogReady)
    }

    private func studioLookup(allowTags: Bool) -> String {
        let key = id + (allowTags ? "|a" : "|s")
        let stamp = studioStamp
        Self.studioLock.lock()
        // 4.425：`pinned`（从盘上接回来的结论）不看指纹，直接用。
        if let hit = Self.studioCache[key], hit.pinned || hit.stamp == stamp {
            Self.studioLock.unlock()
            return hit.value
        }
        Self.studioLock.unlock()
        let v = computeStudio(allowTags)
        Self.studioLock.lock()
        // 4.424：**这一格是最要命的。** 一条片占两个键（`|a` 宽松、`|s` 严格），
        // 24,740 条就是 49,480 个键，而老上限只有 4 万 —— 也就是说库正常大小下
        // 这张表**永远在「写满 → 整张清空 → 全库重算」**里循环。
        // `studiosInLibrary`（筛选条）每次重绘都要把整库过一遍 `studio`，
        // 撞上刚清空的那一下，一条要重跑一遍总账比对（二三十毫秒），
        // 两万多条就是几分钟 —— 界面表现就是「点几下直接卡死」。
        //
        // 4.425：满了只清「本轮算的」，**从盘上接回来的那批留着** ——
        // 它们就是省时间的那部分，一次都不该被清掉。
        if Self.studioCache.count > 300_000 {
            Self.studioCache = Self.studioCache.filter { $0.value.pinned }
        }
        Self.studioCache[key] = StudioEntry(stamp: stamp, value: v)
        Self.studioLock.unlock()
        return v
    }

    private func computeStudio(_ allowTags: Bool) -> String {
        // ⓪ 4.406：**日系番号先短路。**
        //
        // 这一步省掉的是一整条最贵的链：`vixenScene` → `VixenGroupCatalog.match`。
        // 总账里 3926 场全是 Vixen 八个系列（欧美片），一部写着 JUQ-775 / SNOS-334
        // 的日本片**不可能**是里面的某一场 —— 可预热时每条都要拿片名去问一次：
        // 归一化、认厂牌、分词、再在池子里比一遍。
        //
        // 实测代价：云端自检里 1432 条建位图表要 45 秒还没走完（Release 版也一样），
        // 110 条的小样本 2.5 秒 —— 折算每条二三十毫秒，全花在这条白问的路上。
        // 用户那台真机两万四千条，就是这份钱乘以十七。
        //
        // 判据用 `looksJapanese`（片名有假名，或者认得出合法番号），它本身就是
        // 几十个字符的扫描，比一次总账匹配便宜两个数量级。
        // 宽松口径同样的道理：日系番号的片不是欧美片，`studio` 一律留空。
        // 这一条还顺手治了另一个老毛病：115 按**文件夹名**打标时，把日本片丢进
        // 「欧美大厂」文件夹 → 标签里有欧美厂牌 → `studio` 有值 → `isWesternContent`
        // 成立 → 那张日本片就出现在欧美区（用户截图里 sns-476 混进 Melissa 那格）。
        if looksJapanese { return "" }

        // ① 官网核过（Vixen Group 官方总账里真有这一场）：最硬，直接用它的系列名。
        //    这八个是**系列**不是厂商，一条片算不算这个系列，只有官网说得准。
        if let s = vixenScene?.series, !s.isEmpty { return s }
        // ①½ 片墙索引里服务器核过的那一栏：作者改片名也改不掉它。
        if !seriesHint.isEmpty, XxxClub.bigStudios.contains(seriesHint) { return seriesHint }
        if !allowTags {
            // ② 「欧美TVB」这种严格口径：官网总账已经加载完、却没这一场 → 不算系列片。
            //    以前这里退回「片名开头写着 Vixen 就算 Vixen」，上传的人随手一写就能混进来
            //    （用户点出来的就是这个问题：Vixen 和 Deeper 里串进别家的片）。
            //    总账还没加载完（冷启动第一眼）时，先按片名开头那段占位，加载完会重算。
            if VixenGroupCatalog.shared.ready { return "" }
            switch MagnetParse.studioLeading(title) {
            case .some(let s): return s
            case .none: break
            }
            return MagnetParse.studioLeading(fileName) ?? ""
        }
        // ③ 宽松口径（分组 / 标签那一路）保持原样：只看「是不是欧美片」，
        //    不能因为官网没收录就把整格弄空。
        switch MagnetParse.studioLeading(title) {
        case .some(let s): return s
        case .none: break
        }
        switch MagnetParse.studioLeading(fileName) {
        case .some(let s): return s
        case .none: break
        }
        let tagHay = label + " " + tags.joined(separator: " ")
        if case .some(let s) = MagnetParse.studioVerdict(tagHay) { return s }
        return ""
    }

    /// 这条片在 Vixen Group 官网上的那一场（对不上就是 nil）。
    ///
    /// 为什么本地库也要对官网：115 里那批片名是上传者自己写的，
    /// 「片名写着 Vixen，其实是别家」这种情况真实存在。用户要的是点 Vixen
    /// 只出 Vixen 系列，所以本地这片也得有官网这一场做背书。
    /// 官网竖版封面的原始比例 **320 × 362**。
    ///
    /// 用户的要求：这个厂商（Vixen Group）的片子，封面一律用官网官图，
    /// 而且**封面大小按官网的标准** —— 官网主图就是 320×362（2 倍 640×724），
    /// 所以卡片框也按这个比例摆，别拿 2:3 的框去裁它（裁掉的是官方构图的两边）。
    var officialCoverRatio: CGFloat? {
        // ① Vixen Group 八个系列：官网**横版**那张 1256×704
        //    （以前报的是竖版 320×362，卡片就按竖框裁 —— 官网的构图左右被切掉一截）
        if let s = vixenScene, !s.displayCover.isEmpty { return VGScene.wideAspect }
        // ② 日本带番号那批：封面换成 FANZA / DMM 官网那张之后，
        //    卡片框也按官网原规格 **800×538（横版）** 摆 —— 用户要的是
        //    「封面和官网一致，规格也一致」，那就不能再拿 2:3 的竖框去裁它。
        //    还没补到官图时返回 nil，走原来的 2:3 竖框（站上那张缩略图是竖的）。
        if CoverStore.shared.hasOfficialWideCover(for: self) {
            return CoverStore.officialWideAspect
        }
        return nil
    }

    var vixenScene: VGScene? {
        let cat = VixenGroupCatalog.shared
        guard cat.ready else { return nil }
        if !vgHint.isEmpty, let s = cat.scene(id: vgHint) { return s }
        if !title.isEmpty, let s = cat.match(title: title) { return s }
        if !fileName.isEmpty, fileName != title, let s = cat.match(title: fileName) { return s }
        return nil
    }

    /// 这条是不是欧美片。
    ///
    /// 七大厂的片靠 `studio` 就认出来了；115 网盘里那批（Brazzers、RickysRoom、
    /// 还有一堆按「厂牌 + 日期」命名的散片）没有番号也没有厂牌标签，
    /// 由扫网盘那一步打上「欧美」标，这里一并收进来，欧美区才装得全。
    var isWesternContent: Bool {
        // 4.429：**先看标签，再问 `studio`。**
        //
        // 以前写成 `!studio.isEmpty || tags.contains("欧美")` —— 顺序反了：`||` 从左往右算，
        // 每条片（哪怕是国产、日系）都先把 `studio` 跑一遍，才开始看那个现成的标签。
        // 而 115 扫盘时给欧美片打的那一版标，本来就已经能回答这个问题。
        // 现在带「欧美」标的直接返回，一条二三十毫秒的总账比对全省下；
        // 不带的才往下问，而日系片在 `computeStudio` 第一行就短路（`looksJapanese`）。
        tags.contains("欧美") || !studio.isEmpty
    }

    /// 分类副标题，跟网页主屏卡片下面那行一样
    var categoryText: String {
        // 自动识别出来的女优优先显示，比技术标签有用
        if !actress.isEmpty { return actress }
        if !label.isEmpty { return label }
        if let t = tags.first(where: { !$0.contains("1080") && !$0.contains("4K") && !$0.contains("中字") }) {
            return t
        }
        return ""
    }

    var durationText: String {
        guard duration > 0 else { return "" }
        let h = duration / 3600
        let m = (duration % 3600) / 60
        let s = duration % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    /// 去重用的身份：同一部片不管从站上、115 库、javdb 还是 missav 进来，这个键都一样。
    /// 认不出来的是空串，空串不参与去重（宁可不合并，也不把两部片并成一部）。
    var identityKey: String { facts.identity }

    /// 来源片单没带番号时，从片名 / 真文件名里认一个。
    ///
    /// 只在这两种「一看就可能有番号」的字符串上跑，别让两千多条日文长片名每条都去跑七八条正则：
    ///   · 里面有连字符 / 下划线 / 点，且带数字（`SSIS-503-U-LTX-4K`、`MIAB-678_ltx`）
    ///   · 里面有 FC2
    /// 认不出来的照旧空着，宁可空着也不乱认。
    /// 那几个「按 115 目录名打上去」的欧美演员名。目录归错了就会串到日本番号片上。
    static let crossActorLabels: Set<String> = ["Melissa Stratton", "Jessi Rae", "Sophia Locke",
                                                  "Angel Youngs", "Lexi Luna", "Savvy Suxx",
                                                  "Amber Moore", "Penny Barber"]

    /// 日本番号片的错标自愈（见 init 里的调用）。
    ///
    /// 只动「认得出是日本番号」的条目：欧美片本来就没有 `XXX-123` 这种番号，
    /// 所以不会误伤。清掉的是那种「按目录串过来的」演员名 + 欧美区标，
    /// 顺手补回「无码破解」，免得它从原来那一区里也消失。
    static func fixCrossLabelledTags(code: String, tags: [String], label: String)
        -> (tags: [String], label: String) {
        guard isJapaneseCode(code) else { return (tags, label) }
        let actorHit = crossActorLabels.contains(label) || tags.contains { crossActorLabels.contains($0) }
        guard actorHit else { return (tags, label) }
        var out = tags.filter {
            !crossActorLabels.contains($0) && $0 != "欧美大厂" && $0 != "欧美" && $0 != "欧美TVB"
                && $0 != "欧美4K" && $0 != "卡卡欧美中文字幕"
        }
        // 原来靠「欧美」那套标进来的，清干净以后还得留在无码破解那一区，
        // 不然这几条会在所有区里都消失（用户要的是「标签对」，不是「片子没了」）。
        if !out.contains("无码破解") { out.append("无码破解") }
        return (out, crossActorLabels.contains(label) ? "" : label)
    }

    /// `DLDSS-504` / `WANZ-265` 这种（非欧美厂牌的「字母-数字」）。
    static func isJapaneseCode(_ code: String) -> Bool {
        let up = code.uppercased().trimmingCharacters(in: .whitespaces)
        guard let dash = up.firstIndex(of: "-") else { return false }
        let head = String(up[up.startIndex..<dash])
        let tail = String(up[up.index(after: dash)...])
        guard head.count >= 2, head.count <= 6, tail.count >= 2, tail.count <= 5,
              head.allSatisfy({ $0.isLetter }), tail.allSatisfy({ $0.isNumber }) else { return false }
        let western: Set<String> = [
            "BLACKED", "BLACKEDRAW", "TUSHY", "TUSHYRAW", "VIXEN", "DEEPER", "BRAZZERS",
            "MILFY", "WIFEY", "SLAYED", "REALITYKINGS", "PASSIONHD", "ADULTIME",
            "JULESJORDAN", "EVILANGEL", "BANGBROS", "PRIVATE", "PORNHUB", "XVIDEOS",
            "ONLYFANS", "MANYVIDS", "MOFOS", "FAKEHUB", "DORCEL", "DORCELCLUB"
        ]
        return !western.contains(head)
    }

    static func guessCode(title: String, fileName: String) -> String {
        for raw in [title, fileName] where !raw.isEmpty {
            if let c = fastCode(in: raw) { return c }
        }
        return ""
    }

    /// 快速认番号：只做一遍字符扫描，**不跑正则**。
    ///
    /// 为什么不用 `JavCode.extract`：那个函数一条要跑七八条正则，115 那批（一千多条）
    /// 在后台跑一次没问题，可片墙那三千多张卡是每张都要建一条 VideoItem 的。
    /// 2026-11-26 一上来就用 extract，结果模拟器里自检 110 秒都没跑完、报告都没写出来
    /// —— 三千多张卡 × 七八条正则，把主线程按死了。
    ///
    /// 这里认的是「一眼就是番号」的写法：`SSIS-503`、`MIAB-678`、`T28-123`，
    /// 出现在片名任何位置都认（`www 98t La@juq-773` 这种水印尾巴照样认得出来）。
    /// 认不出就空着——宁可空着，也不为了多认几个把主线程搭进去。
    private static func fastCode(in raw: String) -> String? {
        // 切成 token：**ASCII** 字母 / 数字 / 连字符留着，其它（空格 . _ @ 【】、中文、日文）都当分隔。
        //
        // 4.417：这里以前写的是 `ch.isLetter`，而中文 / 日文汉字在 Swift 里也是 `isLetter` ——
        // 于是 `JUR-287朋友炫耀每周与妻子做爱3次…` 整段粘成一个 token，数字段里混进汉字，
        // 「全是数字」那道 guard 直接把它毙掉 → **番号认不出来** → 卡片没番号 →
        // 封面按番号查不到 → 一整片黑卡。
        //
        // 115 里的转存名大量是「番号紧跟日文/中文标题、中间不带空格」，这一条几乎打中所有带
        // 标题的日本片。用户那格 LTXDA 519 部里 503 部没图，前 40 条就撞见 3 条番号空，
        // 就是它。只认 ASCII 之后，汉字天然成了分隔符，`JUR-287朋友…` → token `JUR-287`。
        var tokens: [String] = []
        var cur = ""
        for ch in raw {
            let ascii = ch.unicodeScalars.allSatisfy { $0.isASCII }
            if ascii && (ch.isLetter || ch.isNumber || ch == "-") {
                cur.append(ch)
            } else if !cur.isEmpty {
                tokens.append(cur)
                cur = ""
            }
        }
        if !cur.isEmpty { tokens.append(cur) }
        guard !tokens.isEmpty else { return nil }

        for t in tokens {
            let parts = t.split(separator: "-", omittingEmptySubsequences: true).map(String.init)

            // ② 连写：`ADN00598` / `ssis001` / `ADN00147HHB`（115 里也有一大批这么写的）。
            //    以前只认带连字符的，这批番号一直是空的。
            if parts.count == 1, let m = compactCode(t) { return m }

            guard parts.count >= 2 else { continue }
            let head = parts[0]
            guard !head.isEmpty, head.count <= 8 else { continue }
            // 头有两种写法：
            //   · 字母开头：`SSIS` / `HND` / `T28`（字母里夹数字是厂牌自己的写法）
            //   · 数字开头：`1JUL-843` 这种是落盘序号挂在番号前面，把前导数字剥掉再认
            var name = head
            if name.first?.isNumber == true {
                name = String(name.drop { $0.isNumber })
            }
            guard name.count >= 2, name.count <= 6,
                  isASCIILetters(name) else { continue }
            // 数字段：`503` 正常；`3271080P`（画质被粘进番号）要切回 `327`；
            // `001UC` 这种尾巴是封装标记，不影响番号本身。
            let numRaw = parts[1]
            let digitsPrefix = String(numRaw.prefix { $0.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.decimalDigits.contains($0) } })
            let numTail = String(numRaw.dropFirst(digitsPrefix.count)).uppercased()
            guard numTail.count <= 2, numTail.allSatisfy({ "PI".contains($0) }) else { continue }
            var core = digitsPrefix
            for tag in ["2160", "1080", "720", "480"] where core.hasSuffix(tag) && core.count - tag.count >= 2 {
                core = String(core.dropLast(tag.count))
                break
            }
            guard core.count >= 2, core.count <= 5, isASCIIDigits(core) else { continue }
            let up = name.uppercased()
            if JavCode.reservedHead(up) { continue }
            return up + "-" + core
        }
        return nil
    }

    /// 连写的番号：`ADN00598` → `ADN-598`、`SSIS001` → `SSIS-001`、`ADN00147HHB` → `ADN-147`。
    /// 只认「2~6 个 ASCII 字母 + 2~5 位数字（可以再跟 ≤4 个封装尾巴）」这一种形状。
    private static func compactCode(_ tok: String) -> String? {
        var head = ""
        var digits = ""
        var tail = ""
        var stage = 0
        for ch in tok {
            if stage == 0, ch.unicodeScalars.allSatisfy({ $0.isASCII }), ch.isLetter {
                head.append(ch)
            } else if stage <= 1, ch.isNumber {
                stage = 1
                digits.append(ch)
            } else {
                stage = 2
                tail.append(ch)
            }
        }
        guard stage >= 1, head.count >= 2, head.count <= 6,
              digits.count >= 2, digits.count <= 5, tail.count <= 4,
              isASCIILetters(head), isASCIIDigits(digits) else { return nil }
        let up = head.uppercased()
        if JavCode.reservedHead(up) { return nil }
        // 前导零去掉（`ADN00598` 是 ADN-598，不是 ADN-00598）
        var core = digits
        while core.count > 1, core.hasPrefix("0") { core.removeFirst() }
        return up + "-" + core
    }

    private static func isASCIILetters(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.letters.contains($0) }
    }

    private static func isASCIIDigits(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.decimalDigits.contains($0) }
    }

    var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? code : t
    }

    /// 片名里已经带着番号时剥掉。
    /// 115 那批转存名本来就是「番号 + 片名」（`SSIS-001 長いタイトル…`），
    /// 卡片上番号已经单独显示一次，这里再去一遍才不重复。
    var titleWithoutCode: String {
        var t = displayTitle
        guard !code.isEmpty else { return t }
        let up = t.uppercased()
        let variants = [
            code,
            code.replacingOccurrences(of: "-", with: " "),
            code.replacingOccurrences(of: "-", with: ""),
            JavCode.matchKey(code),
            JavCode.matchKey(code).replacingOccurrences(of: "-", with: ""),
        ]
        for v in variants where !v.isEmpty {
            if up.hasPrefix(v.uppercased()) {
                t = String(t.dropFirst(v.count))
                break
            }
        }
        // 4.403：剩下的那一截常常是文件名里的水印/时间戳，不是片名 ——
        // 「DLDSS-504 .」「DLDSS-500 2026-05-02 19-07-05.」「CJOD-205 ltx wm」就是这么来的。
        // 这些整段都是噪音，剥干净；剥空了卡片上就只留番号，看着才像一张正经卡。
        t = Self.dropFileNoise(t)
        return t.trimmingCharacters(in: CharacterSet(charactersIn: " -_·|[]()【】.,:;"))
    }

    /// 把文件名剩下的那截噪音剥掉：日期时间、纯数字、压制组标记、扩展名。
    static func dropFileNoise(_ raw: String) -> String {
        var t = raw
        // 日期 / 时间：2026-05-02 19-07-05 / 20260502
        for re in [#"\d{4}[-_.]\d{1,2}[-_.]\d{1,2}([-_. ]\d{1,2}[-_.:]\d{1,2}([-_.:]\d{1,2})?)?"#,
                   #"\b20\d{6}\b"#,
                   #"(?i)\b(\d{3,4}p|4k|2160p|uncensored|leak(ed)?|wm|ltx|bvpp|iris|prob|restored|98t|ch|中字|无码|破解|合集)\b"#] {
            guard let re = try? NSRegularExpression(pattern: re) else { continue }
            let ns = t as NSString
            t = re.stringByReplacingMatches(in: t, range: NSRange(location: 0, length: ns.length), withTemplate: " ")
        }
        // 只剩标点 / 纯数字 / 太短 —— 当没片名
        let keep = t.filter { $0.isLetter }
        if keep.count < 2 { return "" }
        return t.replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    var coverURLString: String {
        coverPath
    }

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, !id.isEmpty else { return nil }
        self.id = id
        let rawTitle = (json["title"] as? String) ?? ""
        let rawFile = (json["fname"] as? String) ?? (json["file_name"] as? String) ?? ""
        self.title = rawTitle
        self.fileName = rawFile
        // 番号：来源给了就用来源的；没给（站上那几路片单经常不带）就从片名 / 真文件名里认。
        //
        // 2026-11-26：自检里 LTX 那一格 40 张卡有 6 张空着番号，写的是
        // `Ssis-503-u-ltx-4k`、`Miab-678 ltx`、`www 98t La@juq-773 Restored wm` 这种
        // ——名字里明明有番号，只是这一路片单没把 code 带过来。
        // 番号一空，卡片上就少一行字、封面按番号对不上、同一部片的 4K/1080 也并不到一起。
        let given = (json["code"] as? String) ?? ""
        let resolvedCode = given.isEmpty
            ? VideoItem.guessCode(title: rawTitle, fileName: rawFile)
            : given
        self.code = resolvedCode
        self.coverPath = (json["cover"] as? String) ?? ""
        self.date = (json["date"] as? String) ?? ""
        let givenTags = (json["tags"] as? [String]) ?? []
        let givenLabel = (json["label"] as? String) ?? ""
        // 标签自愈：日本番号的片被挂上欧美演员名（Melissa Stratton / Jessi Rae / Sophia Locke）。
        //
        // 这些条目都在 115 里那几个「演员名」文件夹下（LTX 破解的 DLDSS / WANZ / START 批量
        // 被塞进同一个目录），扫描按目录名打标，于是卡片上写着欧美演员、进了欧美区。
        // 认得出番号的是日本片，以番号为准：把演员名 / 欧美那套标清掉。
        let fixed = VideoItem.fixCrossLabelledTags(
            code: resolvedCode,
            tags: givenTags,
            label: givenLabel)
        self.tags = fixed.tags
        self.res = (json["res"] as? String) ?? ""
        self.playPath = (json["play"] as? String) ?? ""
        self.embedURL = (json["embed"] as? String) ?? ""
        self.source = (json["source"] as? String) ?? ""
        self.label = fixed.label
        self.duration = VideoItem.parseDuration(json["dur"])
        self.pageURL = (json["page"] as? String) ?? ""
        self.actress = (json["actress"] as? String) ?? ""
        self.actressAll = (json["actressAll"] as? [String]) ?? (((json["actress"] as? String) ?? "").isEmpty ? [] : [(json["actress"] as? String)!])
        self.sizeBytes = VideoItem.parseSize(json["size"])
        self.siteCover = (json["sitecover"] as? String) ?? ""
        self.seriesHint = (json["series"] as? String) ?? ""
        self.vgHint = (json["vg"] as? String) ?? ""
        self.pxH = VideoItem.parseSize(json["h"])
        self.folderPath = (json["folder"] as? String) ?? ""
        self.addedAt = VideoItem.parseSize(json["added"])
        self.firstSeen = VideoItem.parseSize(json["seen"])
    }

    private static func parseSize(_ raw: Any?) -> Int {
        if let n = raw as? Int { return max(0, n) }
        if let d = raw as? Double { return max(0, Int(d)) }
        if let s = raw as? String { return max(0, Int(s) ?? 0) }
        return 0
    }

    private static func parseDuration(_ raw: Any?) -> Int {
        if let n = raw as? Int { return max(0, n) }
        if let d = raw as? Double { return max(0, Int(d)) }
        if let s = raw as? String {
            let parts = s.split(separator: ":").compactMap { Int($0) }
            guard !parts.isEmpty else { return 0 }
            var total = 0
            for p in parts { total = total * 60 + p }
            return total
        }
        return 0
    }
}

/// 「中文原生 / 国产剧集」这一类的判定。
///
/// 115 里那批国产 TS 剧集（`01人鬼情`、`02不准吸烟`、`03变异的火种`）被上传者糊了
/// 一堆拉丁前缀和画质标记（`www.98T.la@01人鬼情.1993.4K修复.HD国语中字.ts`）。
/// 老版本直接拿原始片名的字母数和汉字数比大小，这类名字一定是字母赢 ——
/// 判成「不是中文原盘」，于是它们借着周更目录的标灌进「欧美TVB」区（2026-12 用户截图）。
///
/// 现在先把噪声剔掉再数：站点前缀、扩展名、画质/编码/来源这些技术词都不算拉丁片名。
enum ChineseNative {
    /// 技术 / 来源 / 站点噪声词：这些拉丁串不代表片名是外文
    private static let noise: Set<String> = [
        "4k", "8k", "2160p", "1080p", "720p", "480p", "uhd", "hd", "fhd", "sd", "hq",
        "hdtv", "web", "webdl", "webrip", "bluray", "bdrip", "brrip", "dvdrip", "remux",
        "x264", "x265", "h264", "h265", "hevc", "avc", "aac", "ac3", "eac3", "dts", "ddp",
        "10bit", "8bit", "hdr", "dovi", "ts", "mp4", "mkv", "avi", "mov", "m2ts", "mts",
        "www", "com", "net", "org", "group", "yts", "rarbg", "chd", "hdchina", "mp4ba",
        "chi", "chs", "cht", "big5", "uncensored", "leak", "restored",
    ]

    /// 去噪之后的汉字 / 假名 / 拉丁字母数
    static func counts(_ raw: String) -> (han: Int, kana: Int, latin: Int) {
        var s = raw
        // 上传站前缀：`www.98T.la@`、`[98tla]@` 这类，@ 前面不是片名
        if let at = s.lastIndex(of: "@"), s.distance(from: s.startIndex, to: at) <= 32 {
            s = String(s[s.index(after: at)...])
        }
        // 扩展名
        if let dot = s.lastIndex(of: ".") {
            let ext = String(s[s.index(after: dot)...]).lowercased()
            if ["ts", "mp4", "mkv", "avi", "mov", "m2ts", "mts",
                "wmv", "rmvb", "m4v", "flv", "mpg", "mpeg"].contains(ext) {
                s = String(s[..<dot])
            }
        }
        var han = 0, kana = 0, latin = 0
        var word = ""
        func flush() {
            // 一两个字符的碎片（`T`、`la`）不算片名；`DVD`、`HDR` 这类在噪声表里
            if word.count >= 3, !noise.contains(word) { latin += word.count }
            word = ""
        }
        for ch in s.lowercased() {
            guard let sc = ch.unicodeScalars.first else { continue }
            let v = sc.value
            if (0x4E00...0x9FFF).contains(v) {
                flush(); han += 1
            } else if (0x3040...0x30FF).contains(v) || (0xAC00...0xD7AF).contains(v) {
                flush(); kana += 1
            } else if (0x61...0x7A).contains(v) {
                word.append(ch)
            } else {
                flush()
            }
        }
        flush()
        return (han, kana, latin)
    }

    /// 便宜版（渲染查表那条路上用）：汉字占主体、没有假名、没有番号。
    /// 不走厂牌匹配 —— 那一步要问官网总账，一屏几百条挨个问扛不住。
    static func quick(_ title: String, code: String) -> Bool {
        guard code.isEmpty else { return false }        // 认得出番号 = 日系，不是国产原盘
        let c = counts(title)
        return c.kana == 0 && c.han >= 2 && c.han > c.latin
    }

    /// 完整版：再排除认得出欧美厂牌的（`Blacked 中文字幕` 这种是欧美片，别误伤）
    static func looks(_ title: String, code: String) -> Bool {
        guard quick(title, code: code) else { return false }
        return WesternStudio.brandOnly(title) == nil
    }
}

/// 分类。匹配规则贴着站上真实数据来，不瞎猜。
enum VaultCategory: String, CaseIterable, Identifiable {
    case latest
    /// 磁力库：独立一页（片单库每天抓的那批「无码高清」帖子），
    /// 排在主页第一格，进来的默认就是它，不再走「最新上架」那一大片。
    case magnet
    case western
    case star
    case jasna
    case lada
    case ltx
    case lada4k
    case ltx4k
    case missav
    case wumaweb
    case cloudLada
    case cloudLtx
    case cloud4k
    case cloudOther
    case domestic
    case cloud115
    case eu4k
    /// 115 里「电报卡卡欧美中文字幕视频」那个文件夹的资源，单独一格
    case kakaSub
    /// 115 里「LTX与LADA无码破解合集」那个文件夹的资源，单独一格
    case ltxLadaPack
    case eutvb
    /// 115 里「历年欧美TVB 4K 中文合集」那个文件夹的资源，单独一格
    case eutvbPack
    /// XXXClub：磁力站的 4K 片墙，点一下走 115 离线，下完直接播
    case xxxclub
    case melissa
    case jessi
    /// Sophia Locke 专题：一对一长片，全部 1080P 起，4K 优先。
    /// 条目不在片单里，在 `SophiaSpecial` 那份内置表里，走独立页面渲染。
    case sophia
    case milfy
    /// **4.481：照 ZakaTV 成人A片区那批女优区补进来的五个。**
    ///
    /// 判据跟 Melissa / Jessi 一模一样：115 扫盘按目录名打的标签优先，
    /// 标签没打上就按片名/真文件名认人（`mentionsActorName`），日本番号片照旧挡住。
    case angelYoungs
    case lexiLuna
    case savvySuxx
    case amberMoore
    case pennyBarber
    case local
    case favorite

    var id: String { rawValue }

    /// 「按目录整块镜像」的区：判据只有一个标签（扫网盘时按文件夹名打的那个）。
    ///
    /// 4.438：这几个区**不再问位表**。
    ///
    /// 用户前后报了三次「115 里合集文件夹新丢进去的片，压根不进 LTXDA 区」。查下来
    /// 每一条链子其实都通，唯独位表那一关靠不住：
    ///   · 老表是这部片还叫普通 LTX 那会儿建的位，后来目录归进合集会补位 —— 但补位要
    ///     「片库版本变 → 进区重判」那条路走到，用户不进那个区就永远没人补；
    ///   · 读盘接回来的表里这一位是 0，界面又「表里有这一行就照表」（`inZone`），
    ///     于是查表说 519、列表只有 7 部。
    /// 可这几个区的判定本身是 `tags.contains(一个字符串)` —— 两万多条扫一遍也就几毫秒，
    /// 比查表还便宜，根本没有缓存它的必要。位表在这一层纯属多一道会坏的门。
    ///
    /// 现在：标签是判据，位表只是「诊断和别处要用这一位」时的副本。
    var isFolderMirror: Bool {
        switch self {
        case .ltxLadaPack, .kakaSub, .eutvbPack: return true
        default: return false
        }
    }

    /// 4.460：**按标签 / 来源直判、不走位表**的那几格。
    ///
    /// 12-18 那份 4.459 自检报告里：`Jasna 无码破解 0 条 · LTX 无码破解 0 条 ·
    /// MissAV 无码破解 0 条`，可同一份报告写着 `位图表 25172 条（25172 条带专区位）`、
    /// `115 来源 22900`、`片单 25170` —— 片在库里、表也建全了，就是这三个区空着。
    ///
    /// 根子还是位表「按 id 复用」：开机头几秒片单先从本地缓存铺上屏（那一刻 115 库
    /// 还没并进来、站上 MissAV 那批带 `MissAV` 标签的还没合并），这一轮算出来的
    /// 那三格位就是 0；4.458.1 改成「表里有的 id 一律认、0 位也是结论」，于是
    /// 后面片单补齐了也不会重判 —— 0 位就这么钉死了。
    ///
    /// 这三格的判据本来就只有一句 `tags.contains(...)` / `source == "missav"`，
    /// 两万多条扫一遍几毫秒，比查表还便宜。跟 `isFolderMirror` 一样，判据自己说了算，
    /// 位表只留给诊断看。
    var isTagDirect: Bool {
        if isFolderMirror { return true }
        switch self {
        // 4.462：Melissa / Jessi 两格并进来。判据本来就只有一句「标签 + 不是日本番号」，
        // 25k 条走一遍是几毫秒；走位表反而会被旧位卡死 ——
        // 12-18 那份 4.461 报告里 Melissa 从 132 条掉成 0 条，同库里的片其实都在
        // （Jasna 区第一张卡就是 `sweetsinner.26.02.03.melissa.stratton.stepmother.seductions`），
        // 只是扫盘那一轮没把「Melissa Stratton」这个目录标打上，位表那一行就永远是 0。
        case .jasna, .ltx, .missav, .melissa, .jessi: return true
        // 4.481：新补的五位女优区也走「标签 + 片名认人」，不走位表
        case .angelYoungs, .lexiLuna, .savvySuxx, .amberMoore, .pennyBarber: return true
        default: return false
        }
    }

    /// 这一格在「条目属于哪些区」那张位图里占的位。
    /// 一次切区要把整库过一遍，逐条跟十几个 case 比 `contains` 太贵；
    /// 先在后台把归属算成一张位图，主线程就只剩一次位与。
    var bit: UInt64 { VaultCategory.bitOf[self] ?? 0 }
    static let bitOf: [VaultCategory: UInt64] = {
        var out: [VaultCategory: UInt64] = [:]
        for (i, c) in VaultCategory.allCases.enumerated() { out[c] = 1 << UInt64(i) }
        return out
    }()

    var title: String {
        switch self {
        case .latest:      return "最新上架"
        case .magnet:      return "磁力库"
        case .western:     return "欧美大厂"
        case .star:        return "知名女优"
        case .jasna:       return "Jasna 无码破解"
        case .lada:        return "Lada 破解"
        case .ltx:         return "LTX 无码破解"
        case .lada4k:      return "Lada 4K 原档"
        case .ltx4k:       return "LTX 4K 原档"
        case .missav:      return "MissAV 无码破解"
        case .wumaweb:       return "全网无码"
        case .cloudLada:   return "115·Lada"
        case .cloudLtx:    return "115·LTX"
        case .cloud4k:     return "115·4K无码"
        case .cloudOther:  return "115·无码破解"
        case .domestic:    return "国产"
        case .cloud115:    return "115 库"
        case .eu4k:        return "欧美 4K"
        case .kakaSub:     return "卡卡欧美中文字幕"
        case .ltxLadaPack: return "LTXDA 合集"
        case .eutvb:       return "欧美TVB"
        case .eutvbPack:   return "欧美TVB 中文合集"
        case .xxxclub:     return "XXXClub 在线"
        case .melissa:     return "Melissa Stratton"
        case .jessi:       return "Jessi Rae"
        case .sophia:      return "Sophia Locke"
        case .milfy:       return "MILFY"
        case .angelYoungs: return "Angel Youngs"
        case .lexiLuna:    return "Lexi Luna"
        case .savvySuxx:   return "Savvy Suxx"
        case .amberMoore:  return "Amber Moore"
        case .pennyBarber: return "Penny Barber"
        case .local:       return "本地视频"
        case .favorite:    return "我的收藏"
        }
    }

    var icon: String {
        switch self {
        case .latest:      return "sparkles"
        case .magnet:      return "link"
        case .western:     return "globe.americas"
        case .star:        return "star.circle.fill"
        case .jasna:       return "flame.fill"
        case .lada:        return "flame"
        case .ltx:         return "bolt"
        case .lada4k:      return "4k.tv"
        case .ltx4k:       return "4k.tv"
        case .missav:      return "film.stack"
        case .wumaweb:       return "globe.asia.australia"
        case .cloudLada:   return "cloud"
        case .cloudLtx:    return "cloud.bolt"
        case .cloud4k:     return "cloud.fill"
        case .cloudOther:  return "cloud.fill"
        case .domestic:    return "flag"
        case .cloud115:    return "icloud"
        case .eu4k:        return "4k.tv"
        case .kakaSub:     return "captions.bubble"
        case .ltxLadaPack: return "square.stack.3d.up"
        case .eutvb:       return "tv"
        case .eutvbPack:   return "play.tv"
        case .xxxclub:     return "bolt.horizontal"
        case .melissa:     return "sparkles.rectangle.stack"
        case .jessi:       return "flame.fill"
        case .sophia:      return "heart.circle.fill"
        case .milfy:       return "crown.fill"
        case .angelYoungs: return "sparkles.rectangle.stack"
        case .lexiLuna:    return "sparkles"
        case .savvySuxx:   return "star.circle"
        case .amberMoore:  return "sparkle"
        case .pennyBarber: return "heart.fill"
        case .local:       return "folder.badge.plus"
        case .favorite:    return "heart.fill"
        }
    }

    /// 收藏要看外部状态，单独处理
    func matches(_ item: VideoItem, favorites: Set<String>) -> Bool {
        switch self {
        case .latest:
            return true
        case .magnet:
            // 磁力库不在片单里，条目另有一份数据（MagnetLibrary），
            // 走独立视图渲染，所以这格按片单筛永远是 0，别去碰 items。
            return false
        case .western:
            // 七大厂 + 115 网盘里扫出来的欧美片（Brazzers / RickysRoom / 按日期命名那批）
            //
            // 4.465：日本那几格挡住的那批欧美片，得有个地方落脚 ——
            // 否则「Jasna 里没有它了」会变成「整个客户端找不到它」。
            // 所以这里也认片名（不看标签），被片种闸摘掉标的照样能在这格翻到。
            return item.isWesternContent || item.titleSaysWestern
        case .star:
            // 站上预先筛过的那批：人气白人女优 + 熟女，黑人和大码的已经剔掉了
            return item.tags.contains("知名女优")
        case .jasna:
            // 4.455（用户口径）：**这两区只走 115 网盘对应文件夹这一条线路。**
            //
            // 用户原话：「Jasna 区、LTX 无码破解区出现不属于这个区的片子，
            // 还出现已经删掉的片子，有的都不能播了 —— 这两个区的片子就只走 115 网盘
            // 对应文件夹这一条线路。」
            //
            // 以前这里按站上打的标判（`facts.isJasna`），于是站上片单那一路也进来：
            // 它跟 115 里那个文件夹不是同一份数据 —— 站上有、盘里没有的片点开就是「文件不存在」，
            // 盘里删掉的条目也不会因为站上还有就从这区消失。
            // 现在只认扫盘时按目录打的标（`115·Lada` = jasna / lada 那几个目录），
            // 一条片进这区的前提只有一个：它确实躺在那个网盘文件夹里。
            // 4.472：**只挡明写 `restored` 的原档**，不按「没破解标就算原档」一刀切 ——
            // Lada 原档目录里破解过的那批有些也只写番号，一刀切会把整个区清空
            // （模拟器固定样本就是这种名字，自检当场红）。判据里 `isCensoredJpName`
            // 留在自检里，线上筛选只认实打实的 restored 标。
            // 4.473：**光挡 restored 不够。** 用户这轮的 `ADN-804` 片名干干净净一个番号，
            // 在 115 里躺在「Lada 原档破解」这个原档/破解混放的目录下 —— 它是有码原档，
            // 却凭「片名里没有 restored」一路进了这一区。现在按目录出身判（见
            // `isCensoredJpOriginal`）：目录是原档类、名字和子目录里又没有破解标记的，
            // 一律不进无码区。设置里可以打开「有码原档也显示」排查用。
            return item.tags.contains("115·Lada") && !item.titleSaysWestern
                && !item.hiddenFromUncensoredZones && !item.looksLikeAd
        case .lada:
            return (item.tags.contains("Lada") || item.playPath.contains("/lada"))
                && !item.titleSaysCensoredJp && !item.hiddenFromUncensoredZones
        case .ltx:
            // 同上：LTX 无码破解区只认扫盘按目录打的 `115·LTX`（名字带 ltx / 有码破解的目录）。
            // 4.472：这一区按番号命名（`DLDSS-504`），不能用「没破解标就算原档」那条
            // （会把整区清空）；只挡明写 restored 的。
            return item.tags.contains("115·LTX") && !item.titleSaysWestern
                && !item.hiddenFromUncensoredZones && !item.looksLikeAd
        case .lada4k:
            return item.tags.contains("Lada4K") && !item.titleSaysCensoredJp
                && !item.hiddenFromUncensoredZones
        case .ltx4k:
            return item.tags.contains("LTX4K") && !item.titleSaysCensoredJp
                && !item.hiddenFromUncensoredZones
        case .missav:
            // 4.463：**这一格只收日本片。**
            //
            // 用户连着几版说「missav 区也是老毛病」。数据源头那边偶尔会把欧美片
            // 也标成 missav（片单里 source / 标签是上游给的，出错就在那一层），
            // 所以这里按片名再挡一道：纯拉丁片名 + 认得出欧美厂牌 = 欧美片，不进这格。
            // 日本片这边不受影响 —— 中文译名、日文假名、有番号的都照收。
            guard item.source == "missav" || item.tags.contains("MissAV") else { return false }
            // 4.465：判据换成带缓存的那一个（`titleSaysWestern`），
            // 真文件名也一起看 —— 站上 title 是加工过的，判不准的常常是真名露了馅。
            return !item.titleSaysWestern && !item.hiddenFromUncensoredZones && !item.looksLikeAd
        case .wumaweb:
            // 全网无码专区：javmix モザイク除去 / javtiful Uncensored 这些公开专区抓来的
            return (item.source == "wumaweb" || item.tags.contains("全网无码"))
                && !item.hiddenFromUncensoredZones && !item.looksLikeAd
        case .cloudLada:
            return item.tags.contains("115·Lada") && !item.titleSaysWestern
                && !item.hiddenFromUncensoredZones && !item.looksLikeAd
        case .cloudLtx:
            return item.tags.contains("115·LTX") && !item.titleSaysWestern
                && !item.hiddenFromUncensoredZones && !item.looksLikeAd
        case .cloud4k:
            return item.tags.contains("115·4K无码") && !item.titleSaysWestern
                && !item.hiddenFromUncensoredZones && !item.looksLikeAd
        case .cloudOther:
            return item.tags.contains("115·无码破解") && !item.hiddenFromUncensoredZones
                && !item.looksLikeAd
        case .domestic:
            return item.tags.contains("国产")
        case .cloud115:
            return item.source == "115"
        case .eu4k:
            // 欧美 4K：欧美片里所有真 4K。
            // 以前只认老库迁移时补的「欧美4K」标签，站上那 800 多部 4K 全被挡在外面，
            // 这一格基本是空的；现在直接按画质判。
            return item.isWesternContent && item.is4KQuality
        case .kakaSub:
            // 卡卡欧美中文字幕：收的是 115 里「电报卡卡欧美中文字幕视频」那个文件夹的资源。
            // 扫网盘时按目录名给每一条打标，这里只认这个标——别区的片不会混进来。
            return item.tags.contains(VideoItem.kakaTag)
        case .ltxLadaPack:
            // LTX&LADA 合集：115 里那个合集文件夹的镜像。
            // 扫网盘时整块目录给了这个标，这里只认它——别的区的片不会混进来。
            // 4.465：合集里那批欧美片也别再串进来（它们有「欧美大厂 / 欧美TVB」那一格）。
            guard item.tags.contains(VideoItem.packTag) else { return false }
            if item.titleSaysWestern { return false }
            if item.looksLikeAd { return false }
            // 4.472：合集里明写 restored 的有码原档别再混进来（这一区很多片名就是番号，
            // 只认 restored，不按「没破解标」一刀切）。
            if item.hiddenFromUncensoredZones { return false }
            // 既没有日文假名、也认不出番号的一律不要 —— 合集目录里混着广告片 /
            // 占位片（用户截图：有的卡根本不是日本片而是广告）。真日本片至少有番号或假名。
            // 中文名的无码片说明也留着（带番号的照收）。
            if !item.looksJapanese && item.code.isEmpty { return false }
            return true
        case .eutvb:
            // 欧美TVB = 8 大厂的新片专区，只放 4K。
            //
            // 以前这格是「标签里有 欧美TVB / MILFY 就收」，于是 115 扫进来的普通欧美片、
            // 别家厂牌、1080 的、甚至没厂牌的散片全挤在这儿，翻起来跟「欧美大厂」那格没区别。
            // 现在只认两件事：片名自己说得清是哪一家 + 是 4K。
            //   · 厂牌用的是 item.strictStudio（只看片名 / 真文件名 / 番号，不看标签）——
            //     标签那一路上游只要写错一次，杂牌片就会一路混进这个专区（实测
            //     `ExploitedTeens 26 11 21 Jojo` 被标成 Deeper 混了进来）。
            //   · 4K 用的是 is4KQuality（res 字段 + 4K 标签 + 4K 播放路径，三路认）
            // Slayed / Vixen Plus 照旧不算，别人家的厂牌名也算不出来。
            // 周更落地目录（2026欧美TVB4K合集）里的片：这是用户指定的来源目录，
            // 只要躺在里面、而且是 4K，就进这一区（不因为官网总账没收录而漏掉）。
            // 周更落地目录（2026欧美TVB4K合集）里的片：这是用户指定的来源目录，
            // 只要躺在里面就进这一区。
            //
            // 以前这里还要过一道「必须探到 4K」：目录里那些片 115 没报分辨率、
            // 片名也没写 2160p 的，就被判成「不是 4K」直接不进区 ——
            // 用户看到的就是「周更目录里的片一条都没多出来，跟老版本一样」。
            // 115 里「历年欧美TVB 4K 中文合集」那个文件夹的片有自己一格，
            // 不再同时挤进这儿（同一部片两处出现，翻起来会以为重复入库了）。
            //
            // 4.436：这一道必须放在「周更目录」那一道**前面**。老版本先判周更再看这里，
            // 而「历年欧美TVB 4K 中文合集」这个名字里同时带 tvb 和 4k，
            // 被 isWeeklyFolder 的宽判当成周更落地目录，整块中文合集的片都打了周更标；
            // 结果这一区的第一格就是中文合集 —— 用户看到的就是「欧美TVB 区里全是中文合集的片，
            // 真正的 8 厂新片反倒被顶下去」。
            if item.tags.contains(VideoItem.eutvbPackTag) { return false }
            // 4.408：中文原盘（国产剧集）不论身上带什么标，都不进这一区。
            // 老版本只挡了带周更标的那些，可库里那批条目的标是跟着目录名来的 ——
            // 目录名一旦被记错，这道门就形同虚设。这里按片名本身判，绕不过去。
            if item.looksChineseNative { return false }
            // 4.421：卡卡中字那格、LTX&LADA 合集那格都有自己的区，别往这儿串。
            if item.tags.contains(VideoItem.kakaTag) { return false }
            if item.tags.contains(VideoItem.packTag) { return false }
            // 目录名本身已经写明是 4K 合集，这一道就不再当门用。
            //
            // 4.437：**但不是无条件的。** 老版本扫「最近接收 / 云下载」兜底时，
            // 把那批国产 TS 剧集（`01人鬼情` / `02不准吸烟`）的 folder 记成了周更目录名，
            // 于是它们凭着这一行 `return true` 一路进区 —— 用户截图那一整屏中文剧集就是它。
            // 扫盘那边已经不再伪造目录名；这里补一道：汉字为主又认不出厂牌的，不算周更新片。
            //
            // 4.415：**先走最便宜的几道预筛，再谈厂牌。**
            //
            // 4.414 那版一装上去就「打开直接卡死」，根子不在这一区判错，而在
            // 分区表的 schema 抬了号 → 两万四千条整库重算，而每条都要走一遍这里：
            // `strictStudio` 要对着官网总账（3926 场）逐场比，一条二三十毫秒，
            // 两万多条就是好几分钟的满负荷 —— A10X 只有两个核，主线程直接饿死。
            //
            // 这几道全是不碰总账的字符串/字段判断，能先把「根本不可能进这一区」的
            // 绝大多数条目挡在外面：日系番号、中文原盘、非 4K 且不在周更目录的。
            // 判定结果和原来**完全一致**（原来那两道 guard 本来也要求 4K / 非日系），
            // 只是把最贵的总账比对留给了真有可能是 8 厂新片的那几百条。
            if item.looksJapanese { return false }
            // 4.421：**115 网盘里归到「欧美」的那批，就是这个区的正主。**
            //
            // 12-10 两份诊断摆在一起看：网盘里「欧美 1984 部」，这一区 0 部；
            // 同一份报告里还写着「目录总账：没就绪」「欧美TVB位：还没补齐」。
            // 也就是说旧口径的两道门同时失效了：
            //   ① `strictStudio` 要拿片名去官网总账（3926 场）里比，总账没就绪 → 一律算空；
            //   ② 就算总账就绪，115 里那批片多数没报分辨率 → 过不了「必须 4K」。
            // 结果就是「用户自己的欧美库一部都进不来，这区永远空的」。
            //
            // 现在：网盘里已经归到 115·欧美 的片直接算这一区的；
            // 站上片单来的那些（没有 115 标）仍旧按厂牌 + 4K 收，免得杂片涌进来。
            if item.tags.contains("115·欧美") { return true }
            let isWeekly = item.tags.contains(VideoItem.weeklyTag)
            if !isWeekly, item.surelyNot4K { return false }
            // 站上来源：仍要说出自己是 8 家之一（4.413）。
            // 总账没就绪时 strictStudio 一定是空，这里退回标签厂牌，别让整区跟着总账一起空。
            let brand = item.strictStudio.isEmpty ? item.studio : item.strictStudio
            guard !brand.isEmpty else { return false }
            return isWeekly || item.is4KQuality
        case .eutvbPack:
            // 115 里「历年欧美TVB 4K 中文合集」那个文件夹：整块镜像成一格。
            // 只认扫盘时按目录打的那个标 —— 以后往文件夹里丢什么，这一格就多什么，
            // 不看片名、不按厂牌猜，别的区的片也不会混进来。
            return item.tags.contains(VideoItem.eutvbPackTag)
        case .xxxclub:
            // 这一区不吃商品库：片全在 XxxClub 自己的片墙里，主屏用专门页面渲染。
            // 这里返回 false 是为了别让 store 那边的筛选把它当普通区算一遍。
            return false
        case .melissa:            // 115 网盘里她的全部资源：4K 与 1080 都收。
            // 同一部片多版本在库里由 reconcile 归并成一条（中字 > 画质 > 体积），
            // 所以这里不再按 1080 挡，否则只有 1080 的新作会整条看不见。
            //
            // 2026-12-01：再加一道「这条本身得说得清是她那一类片」。
            // 她的标是 115 扫盘按文件夹名打的，文件夹里混进日本片就会一路混进这一格，
            // 屏幕上出现演员 / 片名 / 封面三样对不上的卡（用户截图那张 sns-476）。
            //
            // 4.462：**标签打不上时按片名认。**
            // 12-18 报告：这一格 132 → 0 条，而库里 `Melissa Stratton` 的片一张不少
            // （`sweetsinner.…melissa.stratton.stepmother.seductions` 就摆在 Jasna 区第一张）。
            // 标签只在「扫盘扫到了那个目录」时才有，目录没挂 / 这轮没扫到 → 整格空。
            // 片名里写着她名字的，本来就该进这一格。日本番号片照旧挡住（`looksJapanese`）。
            if item.tags.contains("Melissa Stratton") { return !item.looksJapanese }
            return !item.looksJapanese && item.mentionsActorName("Melissa Stratton")
        case .jessi:
            if item.tags.contains("Jessi Rae") { return !item.looksJapanese }
            return !item.looksJapanese && item.mentionsActorName("Jessi Rae")
        case .sophia:
            // 跟磁力库 / XXXClub 一样：条目不在片单里，这一格有专门页面渲染。
            // 这里返回 false，别让 store 把整库片当她的片筛一遍。
            return false
        case .milfy:
            return item.tags.contains("MILFY") || item.label.uppercased() == "MILFY"
        case .angelYoungs:
            // 照 Melissa / Jessi 那套：目录标签优先，标签没打上就按片名认人，
            // 日本番号片一律挡住（目录归错时不会把日片串进来）。
            if item.tags.contains("Angel Youngs") { return !item.looksJapanese }
            return !item.looksJapanese && item.mentionsActorName("Angel Youngs")
        case .lexiLuna:
            // 照 Melissa / Jessi 那套：目录标签优先，标签没打上就按片名认人，
            // 日本番号片一律挡住（目录归错时不会把日片串进来）。
            if item.tags.contains("Lexi Luna") { return !item.looksJapanese }
            return !item.looksJapanese && item.mentionsActorName("Lexi Luna")
        case .savvySuxx:
            // 照 Melissa / Jessi 那套：目录标签优先，标签没打上就按片名认人，
            // 日本番号片一律挡住（目录归错时不会把日片串进来）。
            if item.tags.contains("Savvy Suxx") { return !item.looksJapanese }
            return !item.looksJapanese && item.mentionsActorName("Savvy Suxx")
        case .amberMoore:
            // 照 Melissa / Jessi 那套：目录标签优先，标签没打上就按片名认人，
            // 日本番号片一律挡住（目录归错时不会把日片串进来）。
            if item.tags.contains("Amber Moore") { return !item.looksJapanese }
            return !item.looksJapanese && item.mentionsActorName("Amber Moore")
        case .pennyBarber:
            // 照 Melissa / Jessi 那套：目录标签优先，标签没打上就按片名认人，
            // 日本番号片一律挡住（目录归错时不会把日片串进来）。
            if item.tags.contains("Penny Barber") { return !item.looksJapanese }
            return !item.looksJapanese && item.mentionsActorName("Penny Barber")
        case .local:
            return item.source == "local"
        case .favorite:
            return favorites.contains(item.id)
        }
    }
}

/// 分区顶上那两个排序键（照 ZakaTV 成人A片区的做法搬过来）
///
/// 以前每个区排什么序是写死的：MissAV 按发行日期、LTXDA 合集按加入时间、
/// 其余按片库原顺序。用户想换一种看就得等改版。现在顶栏摆两个键，手指点一下就换，
/// 纯本地重排，不重新联网。
enum ZoneOrder: String, CaseIterable, Identifiable {
    /// 没点过 —— 沿用这个区原本的默认顺序（各区的老规矩不变）
    case auto
    /// 最近更新：按「本机第一次扫到它 / 加入网盘」的时间，新 → 旧
    case recent
    /// 发行日期：按片子本身的发售日，新 → 旧
    case release

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "默认"
        case .recent: return "最近更新"
        case .release: return "发行日期"
        }
    }
}

/// 主屏筛选条里的画质
enum QualityFilter: String, CaseIterable, Identifiable {
    case all
    case uhd
    case fhd

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部画质"
        case .uhd: return "4K"
        case .fhd: return "1080P"
        }
    }

    func matches(_ item: VideoItem) -> Bool {
        switch self {
        case .all: return true
        case .uhd:
            // 4.483：`uppercased()` 每条都新建一次字符串，两万五千条点一下就几百毫秒。
            // 大小写不敏感的子串扫描不分配（跟原来的语义一致：4K / 4k / UHD 都算）。
            return item.res.range(of: "4k", options: .caseInsensitive) != nil
                || item.playPath.contains("/4k/")
        case .fhd:
            // 4.483：老写法把 `res + title + tags.joined` 拼成一个大串再 `lowercased()` ——
            // 一条一次整串重分配，整库就是几百毫秒，而且筛选条一点就全跑一遍。
            // 现在逐个字段直接扫，不拼、不转大小写。
            if item.res.range(of: "1080", options: .caseInsensitive) != nil { return true }
            if item.res.range(of: "fhd", options: .caseInsensitive) != nil { return true }
            if item.title.range(of: "1080", options: .caseInsensitive) != nil { return true }
            if item.title.range(of: "fhd", options: .caseInsensitive) != nil { return true }
            for t in item.tags {
                if t.range(of: "1080", options: .caseInsensitive) != nil { return true }
                if t.range(of: "fhd", options: .caseInsensitive) != nil { return true }
            }
            return false
        }
    }
}

/// 观看记录
struct WatchRecord: Codable, Hashable {
    var position: Double
    var duration: Double
    var updated: Date

    var progress: Double {
        guard duration > 0.5 else { return 0 }
        return min(1, max(0, position / duration))
    }
}

// MARK: - 本地视频

extension VideoItem {
    /// `yyyy-MM-dd` 那一个日期串。
    ///
    /// 以前每条本地片都现造一个 DateFormatter —— 一千条就是一千个，
    /// 建一个就得几百微秒，全砸在启动那几秒上。现在共用一个，加把锁就够。
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static let dayLock = NSLock()

    static func dayString(_ d: Date) -> String {
        dayLock.lock()
        defer { dayLock.unlock() }
        return dayFormatter.string(from: d)
    }

    /// 本地文件（Files 导入 / Filza 拷进来的）转成片单条目
    init?(local url: URL, thumb: String? = nil) {
        let base = url.deletingPathExtension().lastPathComponent
        guard !base.isEmpty else { return nil }

        let hay = base.lowercased()
        var res = ""
        if hay.contains("2160") || hay.contains("4k") || hay.contains("uhd") {
            res = "4K"
        } else if hay.contains("1080") || hay.contains("fhd") {
            res = "1080P"
        } else if hay.contains("720") {
            res = "720P"
        }

        var title = base.replacingOccurrences(of: "_", with: " ")
                      .replacingOccurrences(of: ".", with: " ")
        title = title.replacingOccurrences(of: "  ", with: " ")
        if title.count > 90 { title = String(title.prefix(90)) + "…" }

        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let mdate = (attrs?[.modificationDate] as? Date) ?? Date()

        var tags = ["本地"]
        if !res.isEmpty { tags.append(res) }

        self.id = "local:" + LocalLibrary.stableKey(url.path)
        self.title = title
        self.fileName = url.lastPathComponent
        self.code = ""
        self.coverPath = thumb ?? ""
        self.date = Self.dayString(mdate)
        self.tags = tags
        self.res = res
        self.playPath = url.path
        self.embedURL = ""
        self.source = "local"
        self.label = "本地"
        self.duration = 0
        self.pageURL = ""
        self.actress = ""
        self.actressAll = []
        self.sizeBytes = (attrs?[.size] as? Int) ?? 0
    }
}
