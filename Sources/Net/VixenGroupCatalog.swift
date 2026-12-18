import Foundation

/// Vixen Group 官方总账。
///
/// 为什么要有这一层：用户点出来一个根本性的问题 ——
/// `Vixen / Deeper / Tushy / Tushy Raw / Blacked / Blacked Raw / Milfy / Wifey`
/// **不是八家厂商，是一家 Vixen Group 旗下的八个系列**。
/// 以前靠片名开头那段文字认「这一条属于哪一家」，只要上传的人把系列名写歪了、
/// 或者拿别家的片改了个名字，就会混进这个系列的片区里。
/// 「站上写着 Vixen」这件事本身不是证据。
///
/// 现在改成：拿官网（vixengroup 旗下八个系列站）的真实片单当底账。
/// 一条片只有对得上官网某一场**真实场景**（系列 + 发片日期 + 演员/片名），
/// 才算这个系列的人；封面也换成官网那张，日期用官网的发片日期。
/// 对不上的不进片区 —— 宁可少一部，也不让别家的片挂在这个系列下面。
///
/// 数据在服务器上抓（`nv-vixengroup.json`），客户端只读 + 落盘缓存，断网用上次那份。
struct VGScene: Decodable {
    let id: String
    let series: String
    let date: String       // yyyy-MM-dd（官网的发片日期）
    let title: String
    let models: [String]
    /// 官网**竖版**主图（640×724）
    let cover: String
    /// 官网**横版**那张（1256×704）—— 就是官网列表卡片上用的那张。
    /// 用户要的「封面和官网一致、规格也一致、都是横版」指的就是它。
    /// 老总账里没有这个字段，解不出来就退回竖版，不至于整片没图。
    let wide: String
    /// 官网自己标的「还没发」——预排的场次会提前几天出现在片单里。
    /// 用户原话:「Milfy 是 26 号发不是今天」。预排的不许当「今天的新片」摆出来。
    let up: Bool

    enum CodingKeys: String, CodingKey { case id, series, date, title, models, cover, wide, up }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        series = (try? c.decode(String.self, forKey: .series)) ?? ""
        date = (try? c.decode(String.self, forKey: .date)) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        models = (try? c.decode([String].self, forKey: .models)) ?? []
        cover = (try? c.decode(String.self, forKey: .cover)) ?? ""
        wide = (try? c.decode(String.self, forKey: .wide)) ?? ""
        up = (try? c.decode(Bool.self, forKey: .up)) ?? false
    }

    /// 要显示的那张：有官网横版就用横版，没有退回竖版。
    var displayCover: String { wide.isEmpty ? cover : wide }

    /// 官网横版原图的规格（1256 × 704）。卡片框、详情页都按这个比例摆，
    /// 这样官网那张图整张铺进去、一个像素都不裁。
    static let wideAspect: CGFloat = 1256.0 / 704.0

    /// 官网**竖版**主图的规格（640 × 724）。欧美那张卡片本来就是竖的，
    /// 拿竖版原图直接铺，不裁不变形。
    static let portraitAspect: CGFloat = 640.0 / 724.0
}

final class VixenGroupCatalog {

    static let shared = VixenGroupCatalog()

    /// 这八个是**系列**，不是厂商。整组只有一个厂商：Vixen Group。
    static let seriesNames = ["Blacked", "Blacked Raw", "Tushy", "Tushy Raw",
                              "Vixen", "Deeper", "Milfy", "Wifey"]

    /// 官网的日期按美国时间算。
    /// 北京这边 25 号早上，洛杉矶还在 24 号傍晚——拿北京日期去卡「今天发没发」，
    /// 就会把官网预排的下一场当成今天的新片。
    static func usTodayString() -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? TimeZone(secondsFromGMT: -8 * 3600)!
        let c = cal.dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    static let readyNote = Notification.Name("nv.vixenCatalogReady")

    /// 官网那一份（缓存优先，进页面就能用）
    private(set) var ready = false
    private(set) var sceneCount = 0
    private(set) var updated = ""
    /// 官网**已经发布**的最新一场的日期（yyyy-MM-dd，美国时间口径）。
    ///
    /// 这一项是给顶栏用的：以前顶栏显示的是「片墙索引里 8 系列最新到哪天」，
    /// 索引天生滞后一两天，用户看到的就是「官网天天更新，客户端永远停在 11-24」。
    /// 现在官网日期和墙上日期分开写，一眼能看出是「站上还没搬」还是「客户端没更新」。
    private(set) var newestReleasedDay = ""
    /// 这份数据打哪来：「内置」/「联网更新」
    private(set) var source = ""

    private struct Entry {
        let scene: VGScene
        let nt: String            // 片名规范化（只留字母数字）
        let tokens: Set<String>   // 片名里长度 > 3 的词
        let models: [String]      // 演员名规范化
        /// 4.378/428：发片日期的日序号（只用来算「差多少天」）。
        /// ② 步（退回整个系列找）以前对每个候选都无条件打分，两万四千条的库、
        /// 一部 2023 年的老片会被拿去跟 2026 年那场比，既慢又容易串。
        let ord: Int
    }

    private var entries: [Entry] = []
    private var bySeries: [String: [Entry]] = [:]
    private var bySeriesDate: [String: [Entry]] = [:]
    /// 系列 → 片名里的词 → 这个系列里带这个词的场次下标。
    ///
    /// 2026-11-26 加的。`compute` 的第 ② 步（片名里的日期对不上官网时，退回整个系列找）
    /// 以前是把整个系列几百上千场**逐场打分**：Blacked 823 场、Tushy 681 场，
    /// 一场一场跑 `nt.contains(演员名)` + 词表比较，一条片就是 5 毫秒。
    /// 自检里「欧美TVB 区 去重 2448ms」就是这一坨 —— 那一格四百多条片，每条都要认厂牌。
    /// 现在先按词把候选缩到「跟这条片撞得上几个词的」，再打分（几十条而不是上千条）。
    private var bySeriesToken: [String: [String: [Int]]] = [:]
    private var byID: [String: VGScene] = [:]
    private var cache: [String: VGScene?] = [:]
    private let lock = NSLock()
    private var loading = false

    private init() {
        // 1.3MB / 3910 场的 JSON 解析 + 建索引要 400ms 左右。
        // 以前全压在 init 里，而 `shared` 是主线程第一次认厂牌时碰到的 ——
        // 模拟器实测：启动 0.5 秒那一下主线程被按了 400ms，就是它。
        // 现在解析挪到后台，界面先出来；装好了发 readyNote，
        // 主屏 / 片墙本来就在听这条通知，会自己重算一遍。
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.bootstrap()
        }
    }

    private func bootstrap() {
        // ① 包里自带那份（`Resources/vixen-group.json`）—— 永远都在。
        //    用户的要求：官网的数据、封面、发片日期全部写进客户端，
        //    这样以后忘了跑脚本、或者服务器那份地址换了，客户端照样认得这八个系列。
        if let url = Bundle.main.url(forResource: "vixen-group", withExtension: "json"),
           let d = try? Data(contentsOf: url),
           let env = try? JSONDecoder().decode(Envelope.self, from: d),
           !env.scenes.isEmpty {
            install(env.scenes, updated: env.updated ?? "", source: "内置")
        }
        // ② 本机缓存要是比内置的新（以前联网更新过），就用缓存那份
        if let (scenes, upd) = Self.loadCache(), upd > updated {
            install(scenes, updated: upd, source: "联网更新")
        }
        guard ready else { return }
        NotificationCenter.default.post(name: Self.readyNote, object: nil)
    }

    // MARK: - 落盘

    private static var cacheFile: URL? {
        guard let dir = FileManager.default.urls(for: .cachesDirectory,
                                                 in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("nv-vixengroup.json")
    }

    private struct Envelope: Decodable {
        let group: String?
        let updated: String?
        let scenes: [VGScene]

        init(from decoder: Decoder) throws {
            // 服务器给的是 {"group":…,"scenes":[…]}；裸数组也认
            if let arr = try? decoder.singleValueContainer().decode([VGScene].self) {
                scenes = arr; group = nil; updated = nil
                return
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            scenes = (try? c.decode([VGScene].self, forKey: .scenes)) ?? []
            group = try? c.decode(String.self, forKey: .group)
            updated = try? c.decode(String.self, forKey: .updated)
        }

        enum CodingKeys: String, CodingKey { case group, updated, scenes }
    }

    private static func loadCache() -> ([VGScene], String)? {
        guard let f = cacheFile, let d = try? Data(contentsOf: f),
              let env = try? JSONDecoder().decode(Envelope.self, from: d),
              !env.scenes.isEmpty else { return nil }
        return (env.scenes, env.updated ?? "")
    }

    // MARK: - 取数

    /// 上一次**真去服务器要过**最新那份的时刻（网络成功、解析成功才算）。
    private static let fetchedKey = "nv.vg.fetchedAt"
    static var lastFetchedAt: Date {
        let t = UserDefaults.standard.double(forKey: fetchedKey)
        return t > 0 ? Date(timeIntervalSince1970: t) : Date(timeIntervalSince1970: 0)
    }
    private static func markFetched() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: fetchedKey)
    }

    /// 自动刷新间隔。官网每个系列一周发几场，客户端隔 4 小时对一次账足够；
    /// 用户真要立刻看最新，区头那颗按钮就是 force。
    static let autoRefreshInterval: TimeInterval = 4 * 3600

    /// 开机 / 进「欧美TVB」区时调这一句：距上次成功拉取超过阈值就自己去要最新那份。
    ///
    /// 以前只有 `loadIfNeeded(force:)`，而启动时那条链是
    /// `bootstrap()`（先用包里/缓存那份 → ready 置真）→ `loadIfNeeded()`（`ready && !force` 直接返回）。
    /// 结果就是**装完第一次之后就再也没联网过**：服务器天天更新，客户端永远吃缓存那份。
    /// 用户截图里「日期停在 11 月 26 号，手动刷新也不更新」就是这么来的。
    func autoRefreshIfStale() async {
        if Date().timeIntervalSince(Self.lastFetchedAt) < Self.autoRefreshInterval { return }
        await loadIfNeeded(force: true)
    }

    /// 手上这份片单离今天差多少天（按官网的美国时间口径）。
    /// 区头拿它决定要不要亮「需要更新」。
    var daysBehind: Int {
        let newest = newestReleasedDay.isEmpty ? updated : newestReleasedDay
        guard newest.count == 10 else { return 0 }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "America/Los_Angeles")
        guard let d = f.date(from: newest), let today = f.date(from: Self.usTodayString()) else { return 0 }
        return max(0, Int(today.timeIntervalSince(d) / 86400))
    }

    /// 进 App 调一次。有缓存先用着，再去服务器要最新那份。
    func loadIfNeeded(force: Bool = false) async {
        if ready && !force { return }
        lock.lock()
        if loading { lock.unlock(); return }
        loading = true
        lock.unlock()
        defer { lock.lock(); loading = false; lock.unlock() }

        let raw = SiteConfig.base("vixen.catalog")
        guard !raw.isEmpty else { return }
        // 4.388：官网片单在服务器上是约每周重抓一次的那份文件，
        // CDN 那边对同名 .json 会按自己的 TTL 缓存（最长的见过挂 12 小时）。
        // 客户端这边明明是「刚去要过一次」，拿回来的还是昨天那份 ——
        // 用户看到的就是「日期停在 11 月 26 号，怎么刷都不动」。
        // 现在每一次真去要，都带一个秒级时间戳，让 CDN 和 URLSession 都当新文件处理。
        let stamp = String(Int(Date().timeIntervalSince1970))
        let bust = raw + (raw.contains("?") ? "&" : "?") + "d=" + stamp
        guard let u = URL(string: bust) else { return }
        var req = URLRequest(url: u, timeoutInterval: 40)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode ?? 0 == 200, data.count > 1000 else { return }
            let env = try JSONDecoder().decode(Envelope.self, from: data)
            guard !env.scenes.isEmpty else { return }
            // 真拿到了（哪怕服务器那份跟手上一样新）—— 记下这一刻，
            // 自动刷新据此算「下一次什么时候该去问」。
            Self.markFetched()
            if let f = Self.cacheFile { try? data.write(to: f, options: .atomic) }
            // 服务器那份不比手上新就别覆盖（内置那份日期相同也算一样）
            guard (env.updated ?? "") >= self.updated || self.sceneCount == 0 else { return }
            install(env.scenes, updated: env.updated ?? "", source: "联网更新")
            NotificationCenter.default.post(name: Self.readyNote, object: nil)
        } catch {
            // 网络不通就用缓存那份，别把已经有的一屏清空
        }
    }

    private func install(_ scenes: [VGScene], updated: String, source: String) {
        var list: [Entry] = []
        list.reserveCapacity(scenes.count)
        var bs: [String: [Entry]] = [:]
        var bsd: [String: [Entry]] = [:]
        var bst: [String: [String: [Int]]] = [:]
        var ids: [String: VGScene] = [:]
        for s in scenes where !s.id.isEmpty && !s.series.isEmpty {
            let e = Entry(scene: s,
                          nt: Self.norm(s.title),
                          tokens: Set(s.title.lowercased()
                                        .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                                        .map(String.init)
                                        .filter { $0.count > 3 }),
                          models: s.models.map(Self.norm).filter { $0.count >= 4 },
                          ord: Self.dayOrdinal(s.date))
            // 4.334/383：这里必须是「系列内下标」，不是全局 list 下标。
            // 372 那版写成了 `list.count`（全局），而 compute 里拿 tokenIndex 的下标去索引
            // `bySeries[series]`（系列内数组）——Blacked 823 场、Tushy 681 场，
            // 全局下标最高到 3087，一进 compute 就是数组越界，Swift 直接 trap。
            // 377 之后「进去就卡死/闪退」的真病根就是这一行。
            // 4.470：索引键**一律小写**。
            //
            // 服务器那份 `vixen-group.json` 里 `series` 是小写（`deeper` / `blackedraw`），
            // 而客户端认片名时返回的是显示名（`Deeper` / `Blacked Raw`）——
            // 两边大小写不一样，`bySeries["Deeper"]` 永远查不到东西。
            // 于是：八大系列的官图一张都借不到（Jessi Rae / Melissa 那几格全是截帧）、
            // 「今天官网发了什么」永远是 0、「下一场」永远是 nil。
            // 用户连着几版报的「封面不对/不显示」，有一大半是这一个字。
            // 现在统一在这里折成小写建索引，查询侧再折一次，两边都不挑写法。
            let sk = s.series.lowercased()
            let at = bs[sk]?.count ?? 0
            list.append(e)
            bs[sk, default: []].append(e)
            bsd[sk + "|" + s.date, default: []].append(e)
            // 每场按片名里的词建倒排：同一个词在这个系列里出现在哪几场
            var seen: Set<String> = []
            for t in e.tokens where t.count >= 4 && !seen.contains(t) {
                seen.insert(t)
                bst[sk, default: [:]][t, default: []].append(at)
            }
            ids[s.id] = s
        }
        lock.lock()
        entries = list
        bySeries = bs
        bySeriesDate = bsd
        bySeriesToken = bst
        byID = ids
        cache.removeAll(keepingCapacity: true)
        sceneCount = list.count
        self.updated = updated
        self.source = source
        ready = !list.isEmpty
        // 最新「已经发出来」的那一天。预排的（还没到日期）不算 —— 官网会提前几天
        // 把下一场挂上去，拿它当「最新」就等于天天显示明天。
        let today = Self.usTodayString()
        var newest = ""
        for e in list where !e.scene.date.isEmpty && e.scene.date <= today {
            if e.scene.date > newest { newest = e.scene.date }
        }
        newestReleasedDay = newest
        lock.unlock()
    }

    /// 给设置页「关于」看的一句话：多少场、哪来的、更新到哪天
    var summary: String {
        guard sceneCount > 0 else { return "还没加载" }
        let src = source.isEmpty ? "内置" : source
        return "\(sceneCount) 场 · \(src) · \(updated)"
    }

    /// 按 id 取官方场景（有的记录只存了 id）
    /// 某一系列里、发片日期落在 [from, through] 这几天的场次，新的在前。
    ///
    /// 片墙顶上那条「官网新片」用它：按日期开窗，而不是拿「墙上最新到哪天」当基准。
    /// 用户点出来的问题就是基准法算不动 —— 索引滞后两天，官网今天发的那场就永远差一截，
    /// 结果是「今天官网新片客户端上根本没更新」。
    func scenes(series: String, from: String, through: String, limit: Int = 6) -> [VGScene] {
        guard !from.isEmpty, !through.isEmpty, from <= through else { return [] }
        lock.lock()
        let list = bySeries[series.lowercased()] ?? []
        lock.unlock()
        var out = list.map(\.scene).filter {
            !$0.cover.isEmpty && $0.date >= from && $0.date <= through
        }
        out.sort { $0.date > $1.date }
        // 一家最多几条就够摆一屏，别把这一排变成官网目录
        return Array(out.prefix(limit))
    }

    /// 某系列里严格晚于 `date` 的最近一场（官网预排的那一场就是它）。
    func nextScene(series: String, after date: String) -> VGScene? {
        lock.lock()
        let list = bySeries[series.lowercased()] ?? []
        lock.unlock()
        return list.map(\.scene).filter { $0.date > date }.sorted { $0.date < $1.date }.first
    }

    func scene(id: String) -> VGScene? {
        lock.lock(); defer { lock.unlock() }
        return byID[id]
    }

    // MARK: - 把一条片对到官网场景

    /// 拿片名（或文件名）对官网。对不上就是 nil —— 对不上不代表这片的系列写错了，
    /// 只代表「官网上没有这一场」，那种片不进系列片区。
    func match(title raw: String) -> VGScene? {
        let key = raw
        if !key.isEmpty {
            lock.lock()
            if let cached = cache[key] { lock.unlock(); return cached }
            lock.unlock()
        }
        let hit = compute(raw)
        if !key.isEmpty {
            lock.lock()
            // 4.377/427：这里以前是 `> 4000` 就 `removeAll`。
            //
            // 库里有 24781 条片，`vixenScene` 每次都要拿片名（有时还有文件名）来这里对一次，
            // 阶段二预热又会把整库刷一遍 —— 四千条的上限十几秒就填满，然后整表清空，
            // 下一张卡再从零算。**这条缓存等于一直在全失效状态里跑**。
            //
            // 426 报告里「Sophia Locke 卡 6559ms，卡在自检·封面采样」就是这个：
            // 采样 60 张卡 × 每张两次 match，每次都在重新 compute（认厂牌 + 归一化 +
            // 分词 + 遍历该系列那一池场景）。60 张就是六秒多。
            //
            // 现在两个改法：
            // · 上限按库的大小给足（两万四千条 × 片名/文件名两种键，留到 8 万）；
            // · 真要淘汰也只淘汰一半，不再一次清空 —— 清空之后每一张卡都要重算，
            //   那是界面卡顿，不是内存问题。
            if cache.count > 80_000 {
                // 先拷一份键再删 —— 直接拿 `cache.keys` 一边遍历一边 removeValue 会崩。
                let dropN = cache.count / 2
                let victims = Array(cache.keys.prefix(dropN))
                for k in victims { cache.removeValue(forKey: k) }
            }
            cache[key] = hit
            lock.unlock()
        }
        return hit
    }

    private func compute(_ raw: String) -> VGScene? {
        guard !raw.isEmpty else { return nil }
        // 4.433：先把片名开头的上传站水印切掉（`www 98T La@vixen 25 05 02 …`）。
        // 不切的话厂牌那一段永远认不出，官网这一场也就永远对不上 ——
        // 欧美演员区里那批下载站改过名的片，封面就是这么丢的。
        let clean = MagnetParse.dropUploadHead(raw)
        var foundSeries = Self.series(in: clean)
        if foundSeries == nil {
            // 片名开头没写厂牌（被字幕组改写过、或者厂牌写在中间）：
            // 整串再认一次。后面第②步的门槛（撞演员名 + 两个片名词 + 领先 3 分）
            // 会兜住误认，不会因为这里放宽就把别家的片挂进来。
            if let v = MagnetParse.studioVerdict(clean), !v.isEmpty { foundSeries = v }
        }
        // 4.470：查询侧也折小写 —— 上面 `series(in:)` / `studioVerdict` 给的是显示名
        // （`Deeper` / `Blacked Raw`），索引键是小写，不折就一条都查不到。
        let series = (foundSeries ?? "").lowercased()
        lock.lock()
        let pool = bySeries[series] ?? []
        let index = bySeriesDate
        let tokenIndex: [String: [Int]] = bySeriesToken[series] ?? [:] // 显式标注：不标会退化成 [String: Any]
        lock.unlock()
        guard !pool.isEmpty else { return nil }

        let nt = Self.norm(clean)
        let tt = Set(clean.lowercased()
                        .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                        .map(String.init)
                        .filter { $0.count > 2 })
        let day = MagnetParse.date(clean)

        //  ① 先在发行日期附近找（±1 天）
        //
        // 以前是 ±3 天、门槛 4 分：只要片名里碰上一个常见人名就能挂到隔壁那场上去。
        // 用户点出来的正是这个 ——「这个站上挂着 Milfy 的片，跟 Vixen 官网那个 Milfy
        // 系列根本不是一回事」（网上另有一家也叫 Milfy 的厂商）。
        // 现在收紧到 ±1 天，而且要真撞到片名里的词（或者两个演员名）才算。
        if !day.isEmpty, let d = Self.day(day) {
            var cands: [Entry] = []
            for k in -1...1 {
                guard let dd = Calendar(identifier: .gregorian)
                    .date(byAdding: .day, value: k, to: d) else { continue }
                cands += index[series + "|" + Self.stamp(dd)] ?? []
            }
            if let best = Self.best(cands, nt: nt, tt: tt, day: day),
               best.0 >= 6, best.1 >= 1 || best.0 >= 10 {
                return best.2.scene
            }
        }

        //  ①½ 「系列 + 发片日期」精确命中。
        //
        //  115 里的中文合集 / 字幕组文件名被改写过（`[中文字幕]Blacked.19.08.03.…`），
        //  片名词跟官网英文 title 撞不上两个，第①步虽然日期对得上、却过不了分数门槛，
        //  结果整区没有官图、只有抽帧甚至空白 —— 用户报的「欧美TVB 中文合集封面不显示」。
        //
        //  同一系列同一天，官网通常只有一场：日期本身就是硬证据，唯一一场直接用。
        //  同一天不止一场时，仍然要求片名 / 演员名有实打实的证据，宁缺勿错。
        if !day.isEmpty, let exact = index[series + "|" + day], !exact.isEmpty {
            if exact.count == 1 { return exact[0].scene }
            if let best = Self.best(exact, nt: nt, tt: tt, day: day),
               best.0 >= 6, best.1 >= 1 || best.0 >= 10 {
                return best.2.scene
            }
        }

        //  ② 日期对不上（站上写的日期和官网差得远、或者片子重命名过）：
        //     退回整个系列里找，但必须撞到官网写的演员名，而且只能有一个明显最像的。
        //     这一步是「宁可少一部，也别串系列」的最后一道，门槛比第①步更高。
        // 先按词倒排把候选缩下来：只扫「跟这条片至少撞上一个词」的场次。
        // 一个都撞不上就没必要打分（打出来也全是 0 分 / 只有日期分）。
        var seen = Set<Int>()
        var cand: [Entry] = []
        for t in tt {
            // 钳位是兜底：以后谁再改倒排的建法，也不许因为一个坏下标把整个 App trap 掉。
            for i in tokenIndex[t] ?? [] where i >= 0 && i < pool.count && seen.insert(i).inserted {
                cand.append(pool[i])
            }
        }
        guard !cand.isEmpty else { return nil }

        // ④ 日期差一年以上的候选直接不要（4.378/428）。
        //
        // ② 步本来就是「片名里的日期跟官网对不上」的兜底，可它以前把整个系列都当候选：
        // 2023 年的老片会被拿去跟 2026 年那场比分数，撞上演员名就挂过去 ——
        // 既慢（一个区六十张卡就是五秒多，427 报告里 Sophia 封面采样 5584ms），
        // 也错（把三年前的片配到今年的官图上，用户要的是「宁可缺，不可错」）。
        //
        // 现在：片名里有日期、官网那场也有日期，差超过 400 天就不参与打分。
        // 片名里没日期（被字幕组改没了）的照旧全系列找 —— 那种只能靠片名证据。
        let dayOrd = Self.dayOrdinal(day)
        if dayOrd > 0 {
            cand = cand.filter { $0.ord == 0 || abs($0.ord - dayOrd) <= 400 }
            if cand.isEmpty { return nil }
        }

        // 撞上的词特别多（比如满屏都是 amalia / davis 这种常见人名）时给个上限，
        // 别让一次查询又退化成全系列扫描；这种片第一步按日期基本都能命中。
        if cand.count > 600 { cand = Array(cand.prefix(600)) }
        var scored: [(Int, Int, Entry)] = []
        scored.reserveCapacity(cand.count)
        for e in cand {
            let s = Self.score(e, nt: nt, tt: tt, day: day)
            scored.append((s.0, s.1, e))
        }
        scored.sort { $0.0 > $1.0 }
        guard let top = scored.first else { return nil }
        let second = scored.count > 1 ? scored[1].0 : -1
        // 门槛 8 分 + 至少撞上两个片名词（或 10 分以上，等于两个演员名都对上），
        // 而且要领先第二名 3 分以上 —— 两条都不满足就宁可判「官网上没有这一场」。
        if top.0 >= 8, top.1 >= 2 || top.0 >= 10, top.0 >= second + 3 {
            return top.2.scene
        }
        return nil
    }

    /// (总分, 片名撞上的词数, 场景)。以前只回 (分, 场景)，调用处想按「撞了几个词」
    /// 卡一道就没得用 —— 现在一并带回来。
    private static func best(_ cands: [Entry], nt: String, tt: Set<String>, day: String) -> (Int, Int, Entry)? {
        var best: (Int, Int, Entry)?
        for e in cands {
            let s = score(e, nt: nt, tt: tt, day: day)
            if best == nil || s.0 > best!.0 { best = (s.0, s.1, e) }
        }
        return best
    }

    /// (总分, 片名撞上的词数)
    private static func score(_ e: Entry, nt: String, tt: Set<String>, day: String) -> (Int, Int) {
        var sc = 0
        for m in e.models where m.count >= 4 {
            if nt.contains(m) { sc += 5 }
        }
        var hit = 0
        for w in e.tokens where tt.contains(w) { hit += 1 }
        sc += hit
        if !day.isEmpty, e.scene.date == day { sc += 3 }
        return (sc, hit)
    }

    // MARK: - 小工具

    /// 片名开头那一段属于哪个系列（跟片墙的认厂口径同一套表）
    static func series(in raw: String) -> String? {
        if let s = MagnetParse.studioLeading(raw), !s.isEmpty { return s }
        return nil
    }

    /// 规范化：只留小写字母数字
    static func norm(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s.lowercased() where ch.isLetter || ch.isNumber { out.append(ch) }
        return out
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func day(_ s: String) -> Date? { dayFormatter.date(from: s) }

    /// `yyyy-MM-dd` → 日序号（y*372 + m*31 + d）。
    /// 只用来算「两个日期差多少天」，不做日历运算，也不需要闰年精确 ——
    /// 一个月最多差 3 天，对「差一年以上」这种判据毫无影响。
    static func dayOrdinal(_ s: String) -> Int {
        guard s.count >= 10 else { return 0 }
        guard let y = Int(s.prefix(4)),
              let m = Int(s.dropFirst(5).prefix(2)),
              let d = Int(s.dropFirst(8).prefix(2)),
              y > 1900, m >= 1, m <= 12, d >= 1, d <= 31 else { return 0 }
        return y * 372 + m * 31 + d
    }

    static func stamp(_ d: Date) -> String { dayFormatter.string(from: d) }
}
