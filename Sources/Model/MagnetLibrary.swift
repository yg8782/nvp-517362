import Foundation
import Combine

/// 磁力库里的一条。
///
/// 数据不是客户端自己爬的：站上每天把「无码高清」那批帖子抓成一份 json，
/// 客户端只负责拿下来按天摆开。这样片单更新不用重装 App。
struct MagnetItem: Identifiable, Hashable {
    let id: String
    let num: String
    let name: String
    let display: String
    let studio: String
    let actress: String
    let size: String
    let mb: Double
    let censored: String
    let seed: String
    let tools: String
    let date: String
    let day: String
    let magnet: String
    /// west / jp
    ///
    /// 4.457：从 `let` 改成 `var` —— 老条目里这一格是错的（`crawlToday` 以前写死 jp，
    /// 欧美片全被标成日本片，「送 115」就永远落进 LTX 合集），要能一次性重判回来。
    var region: String
    /// 站上存了这个帖子几张图
    let imgN: Int
    /// 站上没存图时退回原图床那一张
    let fallback: String
    let pageURL: String

    /// 欧美片吗 —— **现判，不信存下来的 region**。
    ///
    /// 4.468：用户截图里那部 `[中文字幕]Vixen.26.12.08.Zofia.Dao 海景别墅…`
    /// 送 115 时进了「LTX 与 LADA 无码破解合集」。根因是抓取时 region 判据里的
    /// 番号识别用错了函数（`matchKey` 认不出番号会把整串原样吐回来），
    /// 于是每一条都被判成日本片、region 恒为 "jp"，欧美片全落进日本合集。
    ///
    /// 老库里已经存成 "jp" 的条目不会自己变，所以这里拿片名再判一遍：
    /// 现判出欧美片就按欧美片走，存下来的值只当兜底。
    var isWest: Bool {
        if region == "west" { return true }
        let t = cardTitle
        return !t.isEmpty && MagnetLibrary.regionForTitle(t) == "west"
    }

    var cardTitle: String {
        let d = display.trimmingCharacters(in: .whitespacesAndNewlines)
        return d.isEmpty ? name : d
    }

    /// 磁力尾巴那 6 位，卡片上代替一长串哈希
    var shortHash: String {
        guard let r = magnet.range(of: "btih:") else {
            return String(magnet.suffix(6)).lowercased()
        }
        return String(magnet[r.upperBound...].prefix(6)).lowercased()
    }

    /// 2026-11-24 → 11月24日
    var dayText: String {
        let parts = day.split(separator: "-")
        guard parts.count == 3,
              let m = Int(parts[1]), let d = Int(parts[2]) else { return day }
        return "\(m)月\(d)日"
    }

    var weekdayText: String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.locale = Locale(identifier: "zh_CN")
        guard let d = fmt.date(from: day) else { return "" }
        let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let idx = Calendar(identifier: .gregorian).component(.weekday, from: d) - 1
        guard idx >= 0, idx < names.count else { return "" }
        return names[idx]
    }

    /// 发帖时间只留时分：2026-11-24 07:19:28 → 07:19
    var timeText: String {
        let parts = date.split(separator: " ")
        guard parts.count >= 2 else { return "" }
        return String(parts[1].prefix(5))
    }

    /// 站上那份图（由后台每天抓帖时一并存下来）
    var siteCoverURL: URL? { MagnetLibrary.imageURL(id: id, index: 0) }

    /// 卡片封面。
    ///
    /// 4.437：**站上没有这一帖的图时，别再硬请求那张不存在的图。**
    /// 本机自己抓的当天新帖 `imgN == 0`（站上那份 json 是机房抓的，抓不动这家站），
    /// 可封面照样去请求 `<id>_0.webp`；那台站对不存在的路径回的是首页 HTML（状态 200），
    /// 解不出图 → 卡片永远灰底占位。用户说的「每日更新的片子封面不显示」就是这一条，
    /// 跟图在不在、网络通不通都没关系。
    /// 现在：站上有图就用站上的；没有就退回帖子里那张原图。
    var coverURL: URL? {
        if imgN > 0 { return siteCoverURL }
        if let u = URL(string: fallback),
           fallback.lowercased().hasPrefix("http") { return u }
        return siteCoverURL
    }

    /// 取图顺序：站上图 → 原帖图床 → 自家按番号铺的那张。
    /// 站上偶尔有图没生成、缓存里是脏的那一份（那台站会把首页 HTML 当图回），
    /// 所以第一张拿不到时还要有得换，不能直接摆占位。
    var coverCandidates: [URL] {
        var out: [URL] = []
        if imgN > 0, let u = siteCoverURL { out.append(u) }
        if fallback.lowercased().hasPrefix("http"), let u = URL(string: fallback) { out.append(u) }
        if !num.isEmpty { out += MagnetLibrary.codeCoverURLs(code: num) }
        if let u = siteCoverURL { out.append(u) }
        var seen = Set<String>()
        return out.filter { seen.insert($0.absoluteString).inserted }
    }

    init?(json: [String: Any]) {
        func s(_ k: String) -> String {
            if let v = json[k] as? String { return v }
            if let v = json[k] as? NSNumber { return v.stringValue }
            return ""
        }
        let pid = s("id")
        if pid.isEmpty { return nil }
        id = pid
        num = s("num")
        name = s("name")
        display = s("display")
        studio = s("studio")
        actress = s("actress")
        size = s("size")
        if let v = json["mb"] as? Double { mb = v }
        else if let v = json["mb"] as? NSNumber { mb = v.doubleValue }
        else { mb = 0 }
        censored = s("censored")
        seed = s("seed")
        tools = s("tools")
        date = s("date")
        day = s("day")
        magnet = s("magnet")
        region = s("region")
        if let v = json["imgN"] as? Int { imgN = v }
        else if let v = json["imgN"] as? NSNumber { imgN = v.intValue }
        else { imgN = 0 }
        fallback = s("fallback")
        pageURL = s("url")
    }

    /// 回写成站上那份 `nv-magnets.json` 的结构。
    ///
    /// 用在哪：设备抓到的这一批要送回中转站（`MagnetIngest.push`），别的设备读回来时
    /// 走的还是 `init(json:)` 这条路 —— 字段名跟站上那份保持一致，两边不用各写一套解析。
    var jsonDict: [String: Any] {
        [
            "id": id, "num": num, "name": name, "display": display,
            "studio": studio, "actress": actress, "size": size,
            "mb": mb, "censored": censored, "seed": seed, "tools": tools,
            "date": date, "day": day, "magnet": magnet, "region": region,
            "imgN": imgN, "fallback": fallback, "url": pageURL,
        ]
    }
}

/// 磁力库的诊断快照。
///
/// 为什么要单独一份：磁力库这一格吃的是自己的清单（`MagnetLibrary.items`），
/// 和主片单是两套数据。以前的诊断对它只能报一句「这一区吃自己的数据源」，
/// 于是「磁力库封面看不见」这类问题在报告里永远是
/// 「封面（日系）…… 扫了本区 0 部」—— 扫的就是主片单，一条磁力条目都不在里面。
/// 现在把磁力库自己的三个数（站上原图 / 只能靠帖子图床 / 两样都没有）算出来。
struct MagnetDiagSnapshot {
    var total = 0
    var dayCount = 0
    var latestDay = ""
    var latestCount = 0
    var lastUpdate = ""
    var crawlNote = ""
    /// 站上有图（`imgN > 0`，客户端取 `<id>_0.webp`）
    var sitePic = 0
    /// 站上没图，但帖子里给了原图床那张
    var fallbackOnly = 0
    /// 两样都没有 —— 只能按番号去铺好的官图里找，找不到就是灰卡
    var noPic = 0
    /// 没有番号（这类连「按番号找官图」这条路都走不了）
    var noCode = 0
    var noPicList: [String] = []
    var imageRev = ""
    /// 最新一天距今几天（站上那份抓不动时，这个数会一天天大起来）
    var daysBehind = 0
    /// 补空档追到哪一天（跟最新一天不是一回事：这个数一天天往前挪，才说明设备真在补）
    var backfillFloor = ""
    /// 补空档那天到今天还差几天（0 = 中间没有洞）
    var gapDays = 0
    /// 具体缺哪几天（最多列 8 天）—— 只说「还缺 3 天」看不出是哪三天
    var gapDayList: [String] = []
}

/// 筛选条上一个厂牌
struct MagnetStudio: Identifiable, Hashable {
    let name: String
    let count: Int
    var id: String { name }
}

/// 一天一小堆
struct MagnetDay: Identifiable {
    let id: String
    let items: [MagnetItem]
    var count: Int { items.count }
}

/// 磁力库的取数与本地缓存。
///
/// 取一次整份（600 条约 450KB），存在 Caches 里；下次进来先用缓存秒开，
/// 网络那份回来了再换掉。断网也能翻上次看到的片单。
@MainActor
final class MagnetLibrary: ObservableObject {
    static let shared = MagnetLibrary()

    nonisolated static let site = "https://magnet-vault.web.zaka.live"
    /// 每小时换一个查询串：站上那份 json 由后台每天生成，CDN 会缓存旧的那份。
    /// 以前固定地址 + 缓存头一压，客户端拿到的就一直是几天前的内容
    /// （用户看到的「每天更新只更到 25 号」有这一半原因）。
    nonisolated static var dataURL: URL {
        let h = Int(Date().timeIntervalSince1970 / 3600)
        return URL(string: "https://magnet-vault.web.zaka.live/nv-magnets.json?h=\(h)")!
    }

    /// 图片地址带一个版本参数。
    ///
    /// 为什么必须带：那台站是单页站，请求一个还不存在的路径会回**首页 HTML**（状态 200），
    /// 边缘缓存把这份 HTML 一起缓存了。图后来补上去了，客户端拿到的还是那份 HTML
    /// ——「最新一天那批封面一直不显示」就是这个，跟图在不在站上没关系。
    /// 换一个版本参数就是换一套缓存键，脏缓存整批绕开。
    /// 图片内容整批更新过（补图、换尺寸）就抬一次这个号。
    ///
    /// 4.437.5：**12-17 实测这号脏了。** 站上那批图明明都在（直接带 `?zz=随机` 取就是
    /// image/webp），可带 `?v=20261126b` 的一律回 750 字节首页 HTML —— 边缘缓存把
    /// 「当时还没有这张图」的那次响应整批记住，之后一直回那份。于是「每日更新的片子
    /// 封面还是不显示」，跟客户端取图逻辑一点关系都没有。
    /// 换新号 = 整套缓存键重来，客户端第一下就拿到真图。
    nonisolated static let imageRev = "20261217a"

    nonisolated static func imageURL(id: String, index: Int) -> URL? {
        guard !id.isEmpty else { return nil }
        return URL(string: "\(site)/img/\(id)_\(index).webp?v=\(imageRev)")
    }

    /// 按番号去自家站上那张铺好的官方图（服务端把站内已有的海报按 `<番号>_s.jpg`
    /// 又铺了一份，一个地址就命中）。
    ///
    /// 为什么磁力库要用它：本机今天现抓的新帖，站上既没有 `<id>_0.webp`、
    /// 帖子里也可能一张图都没有，这时候只剩这条能拿到封面。
    nonisolated static func codeCoverURLs(code: String) -> [URL] {
        let c = code.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard c.count >= 3,
              c.allSatisfy({ ($0.isLetter && $0.isASCII)
                             || ($0.isNumber && $0.isASCII)
                             || $0 == "-" || $0 == "_" }) else { return [] }
        // 按番号铺好的那批图在「片单库」那个站上（vault.host），不在磁力库这个站上；
        // 磁力库这个域名也留一条，万一哪天真搬过去了不用再改。
        var bases = [Defaults.siteBase, site].filter { !$0.isEmpty }
        var out: [URL] = []
        for b in bases {
            let base = b.hasSuffix("/") ? String(b.dropLast()) : b
            for name in ["\(c)_s.jpg?c=1", "\(c).jpg?c=1"] {
                if let u = URL(string: "\(base)/cvcode/\(name)") { out.append(u) }
            }
        }
        return out
    }

    @Published private(set) var items: [MagnetItem] = []
    @Published private(set) var days: [MagnetDay] = []
    @Published private(set) var loading = false
    @Published private(set) var note = ""
    @Published private(set) var updatedText = ""

    /// 最新一天（站上抓取时的最后一天）
    @Published private(set) var latestDay = ""
    @Published private(set) var latestCount = 0
    @Published private(set) var dayCount = 0
    /// 4.446：厂牌筛选条用。以前视图每次 body 都调 `topStudios()` ——
    /// 那是「遍历全部 2200 多条 + 建字典 + 排序」，而抓取时 crawlNote 每变一次
    /// 整个 body 就重算一次，卡顿有一半来自这里。现在只在 apply() 里算一遍。
    @Published private(set) var studioTop: [MagnetStudio] = []

    private var started = false
    /// 上一次成功从站上拿到新数据的时刻。
    /// 以前只在进程第一次进这一页时拉一次，App 挂着不动、隔天再点进来，
    /// 看到的还是昨天那份（「最新一天一直停在昨天」就是这么来的，跟站上更没更无关）。
    ///
    /// 4.380/430：改成落盘。以前只存内存，重启 App 就等于「从没拉过」——
    /// 于是每次冷启动都要拉一遍；而挂后台几天不重启的，又永远不知道隔了几天。
    /// 现在有了「上一次成功是什么时候」这个真实时间，每日自动更新才有判据。
    private let lastLoadKey = "nv.magnet.lastLoadAt"
    private var lastLoadedAt: Date? {
        get {
            let t = UserDefaults.standard.double(forKey: lastLoadKey)
            return t > 0 ? Date(timeIntervalSince1970: t) : nil
        }
        set { UserDefaults.standard.set(newValue?.timeIntervalSince1970 ?? 0, forKey: lastLoadKey) }
    }

    private static let autoDailyKey = "nv.magnet.autoDaily"
    private static let autoCrawlKey = "nv.magnet.autoCrawl"
    /// 4.457：老条目「片种」一次性重判的旗（以前 crawlToday 写死 jp，欧美帖全被标成日本片）
    private static let regionFixKey = "nv.magnet.regionFix.v2"

    /// 进磁力库那一页时，用本机抓当天的新帖（默认开，一天只跑一趟）。
    ///
    /// 4.457：单独拆出来的开关。抓帖不是普通网络请求 —— 要起网页内核、翻版块、
    /// 逐帖取磁力，最多 8 帖、45 秒封顶，是这一页里最重的一件活。
    /// 之前它挂在 `dailyRefreshIfNeeded()` 上，而那是 **App 启动和每次回前台**都调的，
    /// 于是「打开 App 就卡」。现在：启动不抓、进这一页才抓、想彻底不抓就把这个关掉
    /// （关掉之后只有点右上角「现在更新一次」才抓）。
    @Published var autoCrawl: Bool {
        didSet { UserDefaults.standard.set(autoCrawl, forKey: Self.autoCrawlKey) }
    }

    /// 每天自动更新（默认开）。
    ///
    /// 这一项只管「拉站上那份片单」（纯 HTTP、后台解析，很轻）。
    /// 关掉之后只有进「磁力库」这一页才会对一次网络（老行为）；
    /// 打开的话，开机和回前台都会看一眼——跨天就自己换新片单，
    /// 不用先点进磁力库。
    @Published var autoDaily: Bool {
        didSet { UserDefaults.standard.set(autoDaily, forKey: Self.autoDailyKey) }
    }

    /// 上次成功更新的日子，界面直接显示（「每天自动更新 · 今天 07:12 已更新」）
    var lastUpdateText: String {
        guard let t = lastLoadedAt else { return "还没更新过" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = Calendar.current.isDateInToday(t) ? "今天 HH:mm" : "M月d日 HH:mm"
        return "上次更新 \(f.string(from: t))"
    }

    private var reloadingNow = false
    private var cacheKey = "nv-magnet-library-v1"

    init() {
        let d = UserDefaults.standard
        autoDaily = d.object(forKey: Self.autoDailyKey) == nil ? true : d.bool(forKey: Self.autoDailyKey)
        autoCrawl = d.object(forKey: Self.autoCrawlKey) == nil ? true : d.bool(forKey: Self.autoCrawlKey)
    }

    /// 每天自动更新：App 起来之后和每次回前台各调一次（不用进磁力库）。
    ///
    /// 判据是「跨了一天」**或**「距上次成功满 20 小时」：一天最多拉一趟，
    /// 拉到就落盘记时间。没网、被挡都不算成功，不会把时间刷新掉——
    /// 下次回前台还会再试，不会出现「昨天没拉到就等明天」。
    func dailyRefreshIfNeeded() async {
        guard autoDaily else { return }
        var needServer = true
        if let t = lastLoadedAt {
            let sameDay = Calendar.current.isDate(t, inSameDayAs: Date())
            if sameDay, Date().timeIntervalSince(t) < 20 * 3600 { needServer = false }
        }
        if needServer, !reloadingNow {
            NVTrace.step("磁力库·每日自动更新")
            await reload(silent: true)
            NVTrace.step("")
        }
        // 4.457：**本机抓帖从这里挪走了 —— 它才是「一打开就卡」的真身。**
        //
        // 以前这里末尾还有一句 `await crawlToday()`，而 `dailyRefreshIfNeeded()`
        // 是 **App 一启动、每次回前台** 都会调的（NightVaultApp 里两处）。
        // 抓帖不是网络请求那么轻：它要起网页内核、翻版块、逐帖取磁力（最多 8 帖、
        // 45 秒封顶），中间解析和合并都在主线程附近 —— 启动最忙的那几秒压上来，
        // 界面就是死的。用户连着几版说的「每次进去就自动抓贴、画面卡住不动」，
        // 指的其实是「每次打开 App 就抓」，不是进磁力库那一页。
        //
        // 现在：启动 / 回前台只做轻的那一件（拉站上那份 json，纯 HTTP、后台解析）。
        // 抓帖只在**进磁力库那一页**时跑，而且一天一趟（见 `start()` 里的 `crawlWorkDue`）。
    }

    // MARK: - 本机抓今天的新帖

    /// 本机这一趟的状态，磁力库头栏直接显示（失败原因也写在这儿，不闷着）。
    @Published private(set) var crawlNote = ""
    @Published private(set) var crawling = false

    private static let crawlDayKey = "nv.magnet.crawl.day"

    /// 「今天已经试过一趟了」——**不管抓没抓到、有没有抓到一半**都记。
    ///
    /// 4.455（用户明确要求）：「磁力库每次进去就自动抓贴，造成画面卡住不动，
    /// 能不能设置成每天只扫一次新帖，不用每次打开都抓。」
    ///
    /// 以前只有「抓完且没被 45 秒预算掐断」才记 `crawlDayKey`；于是只要某天版块慢一点
    /// （预算用光）、或者站上当天还没发帖（`latestDay` 追不上今天），
    /// **每次进磁力库都从头再抓一遍**：版块列表 + 8 帖、四五十秒的网络活，
    /// 期间界面一直被解析 / 合并 / 重建拖着 —— 体感就是「进去就卡住不动」。
    ///
    /// 现在试过就算：当天不再自动抓；想立刻重抓，点右上角「现在更新一次」（force 那条路）。
    private static let crawlTriedKey = "nv.magnet.crawl.tried"

    /// 今天还有没有「抓今天 / 补空档」要干（false = 今天已经试过一遍了）。
    var crawlWorkDue: Bool {
        let today = Self.todayString()
        if UserDefaults.standard.string(forKey: Self.crawlTriedKey) == today { return false }
        if UserDefaults.standard.string(forKey: Self.crawlDayKey) == today,
           latestDay >= today { return false }
        return true
    }

    /// 这一趟是从什么时候开始抓的（报告里写「已跑 N 秒」，别让人猜是卡住还是真在抓）。
    private var crawlBeganAt: Date?

    /// 单趟「本机抓今天」的硬截止（秒）。
    ///
    /// 4.453：这一趟以前**没有总闸**。版块列表预算 35 秒 + 8 帖 × 每帖 25 秒 ≈ 三分钟以上，
    /// 而 `start()` 是 `await crawlToday()` 的 —— 用户看到的就是「打开磁力库一直停在
    /// 正在抓今天…」，报告里也只有这一句「正在…」，看不出是在跑还是死了。
    /// 现在整趟 45 秒封顶：到点立刻收手，已经抓到的先并进片单，剩下的下次进来接着抓。
    private static let crawlBudget: TimeInterval = 45

    /// 报告里那句「正在抓…」的实时写法（带上第几帖、跑了多少秒）。
    private var crawlProgressNote: String {
        let secs = crawlBeganAt.map { Int(Date().timeIntervalSince($0).rounded()) } ?? 0
        return "正在用本机抓今天的新帖…（已 \(secs) 秒）"
    }

    /// 用设备自己的网络去论坛版块抓当天的新帖，抓完并进现有片单。
    ///
    /// 为什么必须由设备来抓：站上那份 `nv-magnets.json` 是机房 IP 抓的，
    /// 那家站对机房回 403、18+ 入口还要点一下「进入」——它抓一天停一天。
    /// 用户点多少次「更新」都只会拿到同一份（「一直是 28 号」就是这么来的）。
    @discardableResult
    func crawlToday(force: Bool = false) async -> Int {
        // 4.457：自动抓由 `autoCrawl` 管（默认开）。关掉之后只有 force（点「现在更新一次」）才抓。
        guard autoCrawl || force else { return 0 }
        if crawling { return 0 }
        let today = Self.todayString()
        if !force {
            // 4.455：今天试过就不自动抓了 —— 不管上一趟抓没抓到、抓没抓完。
            if UserDefaults.standard.string(forKey: Self.crawlTriedKey) == today { return 0 }
            if UserDefaults.standard.string(forKey: Self.crawlDayKey) == today,
               latestDay >= today { return 0 }
        }
        // 先记「今天试过了」：中途被系统收掉、或到点收手，下次进来也不会从头再来一遍。
        if !force { UserDefaults.standard.set(today, forKey: Self.crawlTriedKey) }

        let hostRaw = SiteConfig.base("magforum.host")
        guard let base = URL(string: hostRaw),
              let listURL = URL(string: "/forum.php?mod=forumdisplay&fid=103&orderby=dateline",
                                relativeTo: base)?.absoluteURL else {
            crawlNote = "版块地址不对"
            return 0
        }

        crawling = true
        defer { crawling = false }
        crawlBeganAt = Date()
        let crawlDeadline = Date().addingTimeInterval(Self.crawlBudget)
        crawlNote = crawlProgressNote
        NVTrace.step("磁力库·本机抓今天")

        // 4.446：整趟共用一个网页内核（以前每帖新建一个，起 8 个网页进程，主线程跟着卡）
        let crawler = MagnetCrawler()
        defer { Task { @MainActor in crawler.endSession() } }
        // 4.453：列表这一步也吃总预算，别再固定 35 秒往后排。
        let listBudget = max(8, min(35, crawlDeadline.timeIntervalSinceNow))
        let threads = await crawler.forumThreads(url: listURL, budget: listBudget, reuse: true)
        guard !threads.isEmpty else {
            crawlNote = "这次没进到版块（验证没过或被挡），上次那份还在"
            NVTrace.step("")
            return 0
        }

        // 先只挑今天发的；今天一帖都没有就退一步抓列表最上面那几条 ——
        // 免得站上当天没发帖时界面一句话都没有，看着像没跑。
        var picked = threads.filter { Self.normalizedDay($0.day) == today }
        var scope = "今天"
        if picked.isEmpty {
            scope = "最新"
            picked = Array(threads.prefix(15))
        }
        // 4.443：一次最多 8 帖（原来 15 帖 × 每帖最多 60 秒，真机上能拖十几分钟）
        picked = Array(picked.prefix(8))

        var fresh: [MagnetItem] = []
        var seen = Set(items.map { $0.shortHash })
        var cutByBudget = false
        for (idx, t) in picked.enumerated() {
            // 4.453：到点就收手 —— 已经抓到的照样并进片单，别把整页拖成三分钟。
            guard Date() < crawlDeadline else { cutByBudget = true; break }
            crawlNote = "正在用本机抓今天的新帖… 第 \(idx + 1)/\(picked.count) 帖 · 已 \(Int(Date().timeIntervalSince(crawlBeganAt ?? Date()).rounded())) 秒"
            let postBudget = max(6, min(25, crawlDeadline.timeIntervalSinceNow))
            guard let post = await crawler.forumPost(tid: t.tid, base: base, budget: postBudget,
                                                     reuse: true) else { continue }
            let day = Self.normalizedDay(t.day)
            let title = t.title.isEmpty ? post.title : t.title
            let code = JavCode.extract(from: title)
            let dict: [String: Any] = [
                "id": t.tid,
                "num": code,
                "name": title,
                "display": title,
                "studio": MagnetParse.studio(title),
                "actress": "",
                "size": "", "mb": 0,
                "magnet": post.magnet,
                "date": "\(day) 00:00:00", "day": day,
                // 4.457：**这一行以前写死 "jp"。**
                //
                // 后果很实在：本机抓来的帖子每一条都被当成日本片，
                // 「送 115 离线」按片种落目录时，欧美片也全进了「LTX与LADA无码破解合集」，
                // 用户要的「欧美片 → 历年欧美TVB4K中文精选」等于根本没生效。
                // 他报「磁力库要求的片子离线下载进对应文件夹没改掉」，根子就在这一行。
                "region": Self.regionForTitle(title),
                "fallback": post.images.first ?? "",
                "imgN": 0,
                "url": ""
            ]
            guard let mi = MagnetItem(json: dict) else { continue }
            if seen.contains(mi.shortHash) { continue }
            seen.insert(mi.shortHash)
            fresh.append(mi)
        }

        if fresh.isEmpty {
            crawlNote = cutByBudget
                ? "这一趟到点收手，一帖都没进（版块慢 / 卡在验证），下次进来接着抓"
                : "这次没抓到新帖（\(scope)这批已经在库里了）"
            NVTrace.step("")
            return 0
        }

        fresh.sort { $0.date > $1.date }
        absorbHarvest(fresh)
        apply(fresh + items)
        // 4.453：**被抓到一半就别记「今天抓完了」。** 记了下次直接跳过，剩下的帖子永远补不上。
        if !cutByBudget { UserDefaults.standard.set(today, forKey: Self.crawlDayKey) }
        // 送回中转站：别的端读片单时能并进来（PC / 安卓 / 重装后的这台）
        let shared = await MagnetIngest.push(fresh, day: today)
        crawlNote = "本机补了 \(fresh.count) 条（\(scope)）· 最新 \(latestDay)"
            + (cutByBudget ? " · 到点收手，剩下的下次接着抓" : "")
            + (shared.isEmpty ? "" : " · \(shared)")
        NVTrace.step("磁力库·本机补了 \(fresh.count) 条")
        return fresh.count
    }

    nonisolated static func todayString() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    /// 一条帖子算日本片还是欧美片 —— **决定「送 115 离线」落哪个合集目录**。
    ///
    /// 4.457：`crawlToday` 里原来写死 `"region": "jp"`，于是本机抓来的每一条都是日本片，
    /// 欧美片也被送进「LTX与LADA无码破解合集」，用户要的
    /// 「欧美 → 历年欧美TVB4K中文精选」等于没生效（他报的「离线进对应文件夹没改掉」）。
    /// 补空档那条路以前写 `code.isEmpty ? "west" : "jp"`，会把中文片名的国产帖丢进欧美合集。
    ///
    /// 两条路现在统一走这里：
    ///   · 认得出番号（SSIS-001 / START-123 这类）→ 日本片
    ///   · 认得出欧美厂牌 / 带 xxx 标记（Vixen、Blacked、Tushy…）→ 欧美片，
    ///     **哪怕帖名外面挂着「[中文字幕]」「《顿悟》」「[自译征用]」这些中日文**
    ///     （那是字幕组 / 站上加的，不代表片子产地）
    ///   · 剩下带中日文的（国产 / 日系无番号帖）→ 日本片，别往欧美合集里塞
    ///   · 其余（纯拉丁片名、按日期命名那种）→ 欧美片
    nonisolated static func regionForTitle(_ title: String) -> String {
        // 4.468：**这里以前写的是 `JavCode.matchKey(title)`，等于永远 "jp"。**
        //
        // matchKey 是「给已知番号归一比对键」用的，认不出番号时它把整串原样吐回来
        // （`[中文字幕]Vixen.26.12.08.Zofia.Dao 海景别墅…` → 整条贴回来，非空），
        // 于是 `!matchKey.isEmpty` 恒真，4.457 那版「按片种分目录」根本没生效：
        // 欧美片照样全被送进「LTX 与 LADA 无码破解合集」（用户截图）。
        // 认番号要用 extract（认不出返回空串）。
        if !JavCode.extract(from: title).isEmpty { return "jp" }
        // 欧美厂牌（Vixen / Blacked / Tushy…）认出来就是欧美片 —— 帖名外面那层
        // 「[中文字幕]」「《顿悟》」「[自译征用]」是字幕组加的中日文，不代表片子产地。
        let info = WesternScene.info(title)
        if !info.brand.isEmpty || info.tokens.contains("xxx") { return "west" }
        for u in title.unicodeScalars {
            // 汉字 + 平假名 + 片假名：有这些就不当欧美片
            if (0x4E00...0x9FFF).contains(u.value)
                || (0x3040...0x30FF).contains(u.value)
                || (0xAC00...0xD7AF).contains(u.value) {
                return "jp"
            }
        }
        return "west"
    }

    // MARK: - 补空档（站上那份停住的那些天）

    private static let backfillKey = "nv.magnet.backfill.day"
    /// 版块列表最多翻到第几页（一页 20 帖，12 页 = 240 帖，够覆盖十几天的缺口）
    private static let backfillMaxPages = 12
    /// 每趟最多进几帖。
    ///
    /// 4.452：**8 帖太少了。** 12-18 的报告写着「已追到 2026-12-15 · 中间还缺 3 天」，
    /// 而一天版块上十几帖，一轮 8 帖连一天都补不满，用户每次进来只往前挪半天，
    /// 看到的永远是「新片不全」。现在上限提到 40 帖，真正收工与否交给时间预算
    /// （`backfillBudget`）—— 快的话一轮就能把几天补完，慢的话到点就收手，不占着屏幕空转。
    private static let backfillPostsPerRun = 40
    /// 一轮补空档最多花多少秒（超出就停，进度已经记下了，下次进来接着补）
    ///
    /// 4.452：55 秒 × 最多 4 轮 = 两分钟，用户进磁力库只是想看片，不是来等补档的。
    /// 收到 25 秒/轮、最多 2 轮（总 ≤ 50 秒，且受 start() 那段总预算管）。
    private static let backfillBudget: TimeInterval = 25

    /// 补空档的「进度该推到哪儿」——纯函数，自检直接量它。
    ///
    /// 规则：从 floor 往后按天连续推进；某一天里还有帖没处理到，就停在那天之前。
    /// 一轮只进 8 帖，所以十来天的缺口要分几轮走 —— 关键是**中间不能留洞**。
    /// 以前那版取最新 8 帖、进度却推到最新那天，中间那几天就永久跳过了。
    nonisolated static func advancedFloor(floor: String,
                                          picked: [(tid: String, day: String)],
                                          handled: Set<String>,
                                          reachedFloor: Bool,
                                          today: String) -> String {
        guard !picked.isEmpty else { return reachedFloor ? today : floor }
        // 元组不能用 key path 取元素，这里就手写闭包
        let days = Set(picked.map { $0.day }).sorted()
        var covered = floor
        for day in days {
            let dayAll = picked.filter { $0.day == day }
            if dayAll.allSatisfy({ handled.contains($0.tid) }) { covered = day } else { break }
        }
        if let newest = days.last, reachedFloor, covered >= newest { return today }
        return covered > floor ? covered : floor
    }

    /// 补空档追到哪一天了（诊断里要看这个数，不然「为什么还缺几天」没法确认）
    var backfillFloor: String {
        UserDefaults.standard.string(forKey: Self.backfillKey) ?? latestDay
    }

    /// 把「站上那份片单停住的那天」到「今天」之间缺的每一天都补上来。
    ///
    /// 站上 `nv-magnets.json` 是机房 IP 抓的，那家论坛对机房回挑战，抓一天停一天，
    /// 所以它停在哪天就停在哪天 —— 用户看到的就是「磁力库最新还是 12-07，后面十天全空」。
    /// 设备是家宽 + 真浏览器，翻页、进帖都过得去，所以缺的那几天由设备自己补：
    /// 翻版块列表 → 挑出比已知最新那天更新的帖 → 逐帖取磁力 → 并进片单
    /// （配置了中转钥匙的话还会送回中转站，PC / 安卓也能看到同一份）。
    ///
    /// 每次最多补 8 帖，补不完下次进来接着补 —— 不占着屏幕空转，也不把论坛点狠了。
    /// - Returns: 这一趟补进来的条数
    @discardableResult
    func backfillGap(force: Bool = false, deadline: Date? = nil) async -> Int {
        guard autoDaily || force, !crawling else { return 0 }
        let today = Self.todayString()
        let floor = UserDefaults.standard.string(forKey: Self.backfillKey) ?? latestDay
        if floor >= today { return 0 }
        // 4.455：补空档也一天只跑一趟（跟「抓今天」同一个理由）。
        // 这一趟最多翻 12 页版块列表 + 40 帖，比抓今天更重；以前每次进磁力库都排上，
        // 界面就一直被它拖着。今天已经补过就跳过，用户点「现在更新一次」才继续。
        let triedKey = "nv.magnet.backfill.tried"
        if !force {
            if UserDefaults.standard.string(forKey: triedKey) == today { return 0 }
            UserDefaults.standard.set(today, forKey: triedKey)
        }
        let hostRaw = SiteConfig.base("magforum.host")
        guard let base = URL(string: hostRaw) else { return 0 }

        crawling = true
        defer { crawling = false }
        crawlNote = "正在补 \(floor) 之后的新帖…"
        NVTrace.step("磁力库·补空档 \(floor)→\(today)")
        let stop = deadline ?? Date().addingTimeInterval(Self.backfillBudget)

        // 4.446：整趟共用一个网页内核（同 crawlToday）
        let crawler = MagnetCrawler()
        defer { Task { @MainActor in crawler.endSession() } }
        // ① 翻版块列表，凑齐「比 floor 新」的那批帖
        //   4.451：以前只翻 3 页。一页 20 帖，缺口十来天时第 4 页往后的帖子根本看不到，
        //   中间那几天就永远补不上（用户看到的是「只有最新两天是满的」）。
        //   现在翻到翻过 floor 为止，最多 12 页。
        var picked: [(tid: String, title: String, day: String)] = []
        var reachedFloor = false
        for page in 1...Self.backfillMaxPages {
            guard let listURL = URL(string: "forum.php?mod=forumdisplay&fid=103&orderby=dateline&page=\(page)",
                                    relativeTo: base)?.absoluteURL else { break }
            let rows = await crawler.forumThreads(url: listURL, budget: 25, reuse: true)
            if rows.isEmpty { break }
            var anyNew = false
            for r in rows {
                let d = Self.normalizedDay(r.day)
                if d <= floor { reachedFloor = true; continue }
                anyNew = true
                if !picked.contains(where: { $0.tid == r.tid }) { picked.append(r) }
            }
            if reachedFloor { break }
            if !anyNew { break }   // 这页全是已知的，再翻也是旧的
        }

        guard !picked.isEmpty else {
            // 版块上确实没有比 floor 更新的帖了：记下这一天，下次不用再翻
            if reachedFloor { UserDefaults.standard.set(today, forKey: Self.backfillKey) }
            crawlNote = "版块上没有比 \(floor) 更新的帖子（可能还没发）"
            NVTrace.step("")
            return 0
        }

        // ② 逐帖取磁力：**从旧到新补**。
        //   4.451：以前取的是「最新的 8 帖」，补完却把 floor 推到最后那帖的日期 ——
        //   中间那几天就被永久跳过。缺口十来天时，结果就是「只有最新两天满的、
        //   中间一串空着」，而进度条还写着「已追平」。
        //   现在按日期升序取，floor 只推进到「这一天该补的都补到了」为止，中间不留洞。
        picked.sort { $0.day < $1.day }
        var seen = Set(items.map { $0.shortHash })
        var fresh: [MagnetItem] = []
        var handled = Set<String>()   // 取到磁力的 / 库里已有的 / 这条压根建不出条目，都算这一天处理过了
        var stopped = false
        for t in picked.prefix(Self.backfillPostsPerRun) {
            // 4.452：到点就收手。已经取到的先算数（`handled` 里的那些会推进 floor），
            // 没取到的留到下一轮 —— 界面不能一直被这一趟占着。
            if Date() >= stop { stopped = true; break }
            guard let post = await crawler.forumPost(tid: t.tid, base: base, budget: 14,
                                                     reuse: true) else { continue }
            let day = Self.normalizedDay(t.day)
            let title = t.title.isEmpty ? post.title : t.title
            let code = JavCode.extract(from: title)
            let dict: [String: Any] = [
                "id": t.tid,
                "num": code,
                "name": title,
                "display": title,
                "studio": MagnetParse.studio(title),
                "actress": "",
                "size": "", "mb": 0,
                "magnet": post.magnet,
                "date": "\(day) 00:00:00", "day": day,
                "region": Self.regionForTitle(title),
                "fallback": post.images.first ?? "",
                "imgN": 0,
                "url": ""
            ]
            guard let mi = MagnetItem(json: dict) else { handled.insert(t.tid); continue }
            if seen.contains(mi.shortHash) { handled.insert(t.tid); continue }
            seen.insert(mi.shortHash)
            handled.insert(t.tid)
            fresh.append(mi)
        }

        // ③ 进度只推进到「连续补完」的那一天（算法在 advancedFloor 里，自检直接量它）
        let covered = Self.advancedFloor(floor: floor,
                                         picked: picked.map { (tid: $0.tid, day: $0.day) },
                                         handled: handled,
                                         reachedFloor: reachedFloor,
                                         today: today)
        if covered != floor {
            UserDefaults.standard.set(covered, forKey: Self.backfillKey)
        }

        guard !fresh.isEmpty else {
            crawlNote = "这批 \(picked.count) 帖都已在库里 · 已追到 \(covered)"
            NVTrace.step("")
            return 0
        }
        fresh.sort { $0.date > $1.date }
        absorbHarvest(fresh)
        apply(fresh + items)
        let shared = await MagnetIngest.push(fresh, day: today)
        crawlNote = "补上 \(fresh.count) 帖（\(fresh.last?.day ?? "")～\(fresh.first?.day ?? "")）"
            + " · 已追到 \(covered) · 最新 \(latestDay)"
            + (stopped ? " · 这一趟到点收手，下次进来接着补" : "")
            + (shared.isEmpty ? "" : " · \(shared)")
        NVTrace.step("磁力库·补空档 +\(fresh.count)")
        return fresh.count
    }

    // MARK: - 本机抓到的这批（不靠中转站也能留住）

    private static let harvestKey = "nv.magnet.harvest.v1"
    private var harvest: [MagnetItem] = []

    private func loadHarvest() {
        guard let data = UserDefaults.standard.data(forKey: Self.harvestKey),
              let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        else { return }
        harvest = arr.compactMap { MagnetItem(json: $0) }
    }

    private func saveHarvest() {
        if harvest.count > 800 { harvest = Array(harvest.prefix(800)) }
        if let d = try? JSONSerialization.data(withJSONObject: harvest.map { $0.jsonDict }) {
            UserDefaults.standard.set(d, forKey: Self.harvestKey)
        }
    }

    private func absorbHarvest(_ fresh: [MagnetItem]) {
        guard !fresh.isEmpty else { return }
        var byId: [String: MagnetItem] = [:]
        for it in harvest { byId[it.id] = it }
        for it in fresh { byId[it.id] = it }
        harvest = Array(byId.values)
        saveHarvest()
    }

    private func withFallback(_ it: MagnetItem, _ img: String) -> MagnetItem? {
        var d = it.jsonDict
        d["fallback"] = img
        return MagnetItem(json: d)
    }

    // MARK: - 封面补齐

    private var repairing = false

    /// 把「站上没存图 + 帖子里也没取到图」那批的封面补回来。
    ///
    /// 为什么需要：本机抓到的那批 `imgN == 0`，封面只能靠帖子里的原图；
    /// 4.441 之前取图那一步取的是 `src`（懒加载占位 none.gif），一条图都拿不到，
    /// 于是那批早就在缓存里躺着的条目 `fallback` 是空的 —— 光把取图逻辑修好，
    /// 已经抓过的还是灰的。这里回帖子里再取一次，取到就写回本机那批。
    /// 每趟最多补 `limit` 条，补不完下次进来接着补（别一次把论坛点狠）。
    @discardableResult
    func repairCovers(limit: Int = 4) async -> Int {
        guard !repairing else { return 0 }
        let pool = harvest + items
        var seenID = Set<String>()
        let targets = pool
            .filter { $0.imgN == 0 && $0.fallback.isEmpty }
            .sorted { $0.day > $1.day }
            .filter { seenID.insert($0.id).inserted }
        guard !targets.isEmpty else { return 0 }
        let hostRaw = SiteConfig.base("magforum.host")
        guard let base = URL(string: hostRaw) else { return 0 }

        repairing = true
        defer { repairing = false }
        crawlNote = "正在补 \(min(limit, targets.count)) 部新片的封面…"
        var fixed: [MagnetItem] = []
        // 4.446：这一趟也共用一个网页内核
        let crawler = MagnetCrawler()
        defer { Task { @MainActor in crawler.endSession() } }
        for t in targets.prefix(limit) {
            guard let post = await crawler.forumPost(tid: t.id, base: base, budget: 12,
                                                     reuse: true) else { continue }
            guard let img = post.images.first, img.lowercased().hasPrefix("http") else { continue }
            guard let updated = withFallback(t, img) else { continue }
            fixed.append(updated)
        }
        guard !fixed.isEmpty else {
            crawlNote = "这批新片的封面帖子里也没给图"
            return 0
        }
        // 本机那批 + 界面上那批一起换掉，当场重画
        var byId: [String: MagnetItem] = [:]
        for it in harvest { byId[it.id] = it }
        for it in fixed { byId[it.id] = it }
        harvest = Array(byId.values)
        saveHarvest()
        let replaced = Set(fixed.map { $0.id })
        apply(items.map { replaced.contains($0.id) ? (byId[$0.id] ?? $0) : $0 })
        // 送一份到中转站：别的端也能拿到同一条的封面
        _ = await MagnetIngest.push(fixed, day: Self.todayString())
        crawlNote = "补了 \(fixed.count) 部新片的封面"
        NVTrace.step("磁力库·补封面 \(fixed.count)")
        return fixed.count
    }

    /// 4.457：把当前 `items`（带着重判过的片种）写回本机缓存。
    ///
    /// 平时缓存文件是「从网络拿到什么就原样写什么」，不会带上内存里改过的字段。
    /// 片种纠正只跑一次（旗子翻过就不再跑），所以那一次必须当场落盘，
    /// 否则下次启动读回来又是旧的 region，「送 115 进对应合集」照样不生效。
    private func saveCacheNow() {
        guard let f = cacheFilePath, !items.isEmpty else { return }
        let rows = items.map { $0.jsonDict }
        guard JSONSerialization.isValidJSONObject(rows),
              let data = try? JSONSerialization.data(withJSONObject: rows) else { return }
        try? data.write(to: f, options: .atomic)
    }

    private var cacheFilePath: URL? {        guard let dir = FileManager.default.urls(for: .cachesDirectory,
                                                 in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("nv-magnets.json")
    }

    /// 进页面调一次：有缓存先上屏，随后再对一次网络
    func start() async {
        guard !started else {
            // 已经开着：回过这一页就看一眼是不是隔太久了，久了就顺手对一次网络
            await refreshIfStale()
            return
        }
        started = true
        // 4.452：**先把本机缓存铺上，界面立刻出来，别让网络挡在门口。**
        // 用户报「磁力库打开就卡住」：以前 start() 一进门就 await 一串网络活
        // （中转补送 → 拉新版 → 抓今天 → 补空档 → 补封面），整整七十秒预算，
        // 这中间界面虽然能滑，但主线程被解析、合并、建分组一路占着，
        // 体感就是「打开就卡住」。现在本地那份先上屏，网络那几段在同一个 Task 里往后排。
        NVTrace.step("磁力库·读本机缓存")
        loadHarvest()
        loadCache()
        // 上回没送出去的那批先补送（出门抓的那批不至于白丢）
        await MagnetIngest.retryPending()
        NVTrace.step("磁力库·拉新版")
        await reload(silent: true)
        // 4.455（用户明确要求）：**今天该抓的都抓过了，网络批活就到此为止。**
        //
        // 他的原话：「磁力库每次进去就自动抓贴，造成画面卡住不动，
        // 能不能设置成每天只扫一次新帖，不用每次打开都抓。」
        // 以前每进一次这一页就排一遍「抓今天 + 补空档 + 补封面」，七十秒预算，
        // 界面一直被网络回来那几批数据拖着重建 —— 进去就是卡。
        // 现在只在本机缓存 + 站上那份（30 分钟节流）上屏，抓帖一天一趟；
        // 想立刻重抓就点右上角「现在更新一次」。
        // 4.457：自动抓关掉时，连「补空档 / 补封面」也一起停 —— 那两段同样是网页内核活，
        // 光关抓帖、留着它们照样卡。要抓就点右上角「现在更新一次」（force）。
        guard autoCrawl else {
            crawlNote = "自动抓帖已关（磁力库设置里可开） · 想现在抓就点右上角「现在更新一次」"
            NVTrace.step("")
            return
        }
        guard crawlWorkDue else {
            crawlNote = "今天已经扫过了 · 想立刻看重抓就点右上角「现在更新一次」"
            NVTrace.step("")
            return
        }
        // 进来这一页时也补一趟：用户点进磁力库就是想看今天的新片，
        // 而站上那份是机房抓的、抓不动这家站。当天已经抓过就直接跳过。
        //
        // 4.443：这三段（抓今天 / 补空档 / 补封面）加起来以前最坏能跑十几分钟，
        // 界面一直停在「正在补…」，用户直接当成卡死。现在给一个总预算 70 秒：
        // 到点就收手，剩下的下次进来接着补（每一步自己也都有小预算）。
        let budgetEnd = Date().addingTimeInterval(70)
        await crawlToday()
        // 站上那份停在哪天，就把那天到今天之间缺的补上来（设备自己翻版块）。
        // 以前只补「今天」这一帖一批，中间空掉的十天永远补不上。
        //
        // 4.452：**一轮不够就接着来。** 现场报告「已追到 12-15 · 中间还缺 3 天」——
        // 缺口是按天算的，而一天版块上十几帖；以前一轮只进 8 帖、进一次也就跑一轮，
        // 用户点好几次才往前挪一天。现在在同一个预算内连着补，补完或到点为止：
        // 快的机器一次进页面就能把几天补满，慢的也能一次多挪几天。
        var rounds = 0
        var backfilled = 0
        while Date() < budgetEnd, latestDay < Self.todayString(), rounds < 2 {
            let floorBefore = backfillFloor
            let got = await backfillGap()
            backfilled += got
            rounds += 1
            // 这一轮一条没补到、进度也没动：版块上确实没新帖 / 卡在验证页，别连着打
            if got == 0, backfillFloor == floorBefore { break }
        }
        if rounds > 1 {
            let tail = "这次连补 \(rounds) 轮 · +\(backfilled) 帖 · 已追到 \(backfillFloor)"
            crawlNote = crawlNote.isEmpty ? tail : crawlNote + " · " + tail
        }
        // 站上没存图、帖子里也没取到的那批：回帖子里再取一次封面
        if Date() < budgetEnd { await repairCovers() }
        NVTrace.step("")
    }

    /// 缓存超过 30 分钟就再对一次网络；不到就不动，免得每次翻页都打一趟请求
    func refreshIfStale(minutes: Double = 30) async {
        if let t = lastLoadedAt, Date().timeIntervalSince(t) < minutes * 60 { return }
        if reloadingNow { return }
        await reload(silent: true)
    }

    func reload(silent: Bool = false) async {
        if reloadingNow { return }
        reloadingNow = true
        defer { reloadingNow = false }
        if !silent { loading = true }
        defer { loading = false }

        var req = URLRequest(url: Self.dataURL)
        req.timeoutInterval = 25
        req.cachePolicy = .reloadRevalidatingCacheData
        req.setValue("NightVault/1.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
                throw NSError(domain: "MagnetLibrary", code: http.statusCode,
                              userInfo: [NSLocalizedDescriptionKey: "服务器回了 \(http.statusCode)"])
            }
            // 4.452：**解析别在主线程做。** 2200 多条 JSON、每条一个 MagnetItem(json:)，
            // 在主线程上是两百多毫秒，而这一步正好压在「打开磁力库」的第一下。
            // 现在整段丢到后台线程，回来只在主线程做赋值。
            let parsedRows = try await Task.detached(priority: .userInitiated) { () -> [MagnetItem] in
                guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                    throw NSError(domain: "MagnetLibrary", code: -1,
                                  userInfo: [NSLocalizedDescriptionKey: "数据不是列表"])
                }
                return list.compactMap { MagnetItem(json: $0) }
            }.value
            var parsed = parsedRows
            guard !parsed.isEmpty else {
                throw NSError(domain: "MagnetLibrary", code: -2,
                              userInfo: [NSLocalizedDescriptionKey: "一条都没解出来"])
            }
            // 别的端（PC / 安卓 / 这台以前抓过的）送到中转站的那批也并进来。
            // 站上那份是机房抓的，抓不动这家论坛；设备抓到的才补得上「今天」。
            let shared = await MagnetIngest.recent()
            if !shared.isEmpty {
                var seen = Set(parsed.map { $0.id })
                var added = 0
                for it in shared where !seen.contains(it.id) {
                    seen.insert(it.id)
                    parsed.append(it)
                    added += 1
                }
                if added > 0 { parsed.sort { $0.date > $1.date } }
            }
            apply(parsed)
            // 只有真从网络上拿到的才算「刚更新过」；读本机缓存的那份不算，
            // 否则拿旧缓存上屏也会把时间戳刷新，隔天再进来看的还是旧的
            lastLoadedAt = Date()
            if let f = cacheFilePath {
                try? data.write(to: f, options: .atomic)
            }
            note = ""
        } catch {
            if items.isEmpty {
                note = "没能连上片单库：\(error.localizedDescription)"
            } else {
                note = "这次没更新上，先给你看上次那份"
            }
        }
    }

    private func loadCache() {
        guard items.isEmpty, let f = cacheFilePath,
              let data = try? Data(contentsOf: f) else { return }
        // 4.452：**这一份原来是在主线程上解 JSON 的**，两千多条一样是两百毫秒起，
        // 而 `start()` 一进门就调它 —— 「打开磁力库卡住」的第一下就在这里。
        // 现在后台解完再回主线程铺上；这段跟网络那段并行，谁先好谁上屏。
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let obj = try? JSONSerialization.jsonObject(with: data),
                  let list = obj as? [[String: Any]] else { return }
            let parsed = list.compactMap { MagnetItem(json: $0) }
            guard !parsed.isEmpty else { return }
            await MainActor.run {
                guard let self, self.items.isEmpty else { return }
                self.apply(parsed)
            }
        }
    }

    /// 本机自己抓到的磁力也并进磁力库(欧美 8 大厂周更那批)。
    ///
    /// 为什么需要:服务端那份 nv-magnets.json 是机房 IP 去抓的,色花堂/磁力站会挡,
    /// 所以它停在哪天就停在哪天(用户看到的「点更新一直是 28 号」就是它)。
    /// 设备这边是家宽 + 真浏览器,抓得到当天的片,所以只用它补「比服务端更新」的几条,
    /// 不覆盖服务端那份,两边不打架。
    private func mergeLocalHarvest(_ list: [MagnetItem]) -> [MagnetItem] {
        let recs = StudioWeekly.shared.records
        guard !recs.isEmpty else { return list }
        var seen = Set(list.map { $0.shortHash })
        var extra: [MagnetItem] = []
        for r in recs {
            let raw = r.magnet.trimmingCharacters(in: .whitespacesAndNewlines)
            guard raw.lowercased().hasPrefix("magnet:"), !r.infohash.isEmpty else { continue }
            let h = String(r.infohash.lowercased().prefix(40))
            guard !h.isEmpty, !seen.contains(String(h.prefix(6))) else { continue }
            seen.insert(String(h.prefix(6)))
            let day = Self.normalizedDay(r.date)
            let dict: [String: Any] = [
                "id": r.infohash,
                "num": JavCode.matchKey(r.title),
                "name": r.title,
                "display": r.title,
                "studio": r.studio,
                "size": "", "mb": 0,
                "magnet": raw,
                "date": day, "day": day,
                "region": "west",
                "fallback": r.cover ?? "",
                "imgN": 0,
                "url": ""
            ]
            guard let mi = MagnetItem(json: dict) else { continue }
            extra.append(mi)
        }
        guard !extra.isEmpty else { return list }
        // 新抓到的排前面:磁力库是按日期倒着分组的,不先放就得翻到最底下才看得见
        return extra.sorted { $0.day > $1.day } + list
    }

    /// 周更记录里的日期写法不一(2026-11-24 / 11-24 / 空),统一成 2026-11-24
    nonisolated static func normalizedDay(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        if s.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil { return s }
        if s.range(of: #"^\d{2}-\d{2}$"#, options: .regularExpression) != nil {
            f.dateFormat = "yyyy-MM-dd"
            let y = Calendar.current.component(.year, from: Date())
            return "\(y)-\(s)"
        }
        if let d = f.date(from: s) { return f.string(from: d) }
        return f.string(from: Date())
    }

    private func apply(_ list: [MagnetItem]) {
        // 4.442：本机抓到的那批（今天新帖 / 补空档）在这里并回去。
        // 以前只并进内存，一次 reload（拉站上那份、或中转站没配钥匙）就整份被换掉，
        // 用户看到的就是「刚抓的新片又没了 / 封面还是不出」。
        var merged = mergeLocalHarvest(list)
        if !harvest.isEmpty {
            var seen = Set(merged.map { $0.id })
            for it in harvest where !seen.contains(it.id) {
                seen.insert(it.id)
                merged.append(it)
            }
            merged.sort { $0.date > $1.date }
        }
        // 4.457 一次性修复：**把「日本片 / 欧美片」按片名重判一遍。**
        //
        // `crawlToday` 以前把 region 写死成 "jp"，本机抓来的欧美帖也成了「日本片」，
        // 于是「送 115 离线」永远落进「LTX与LADA无码破解合集」，
        // 用户要的「欧美片 → 历年欧美TVB4K中文精选」一条都没进过。
        // 光改新抓的没用 —— 他已经抓下来的两千多条全是错的，所以这里整库重判一次。
        // 只在启动时跑一趟（用户默认里记个旗），之后靠新数据自己的 region。
        //
        // 4.468：旗子从 v1 抬到 v2。v1 那一趟判据本身是坏的（番号识别用错函数，
        // 永远返回日本片），跑完还把旗子翻上了 —— 老库一点没纠正，却被记成「已修复」。
        // 判据改对以后必须再跑一趟，不然已经升级过的机器永远不动。
        var regionFixed = 0
        if !UserDefaults.standard.bool(forKey: Self.regionFixKey) {
            for i in merged.indices {
                let want = Self.regionForTitle(merged[i].cardTitle)
                if merged[i].region != want {
                    merged[i].region = want
                    regionFixed += 1
                }
            }
            UserDefaults.standard.set(true, forKey: Self.regionFixKey)
            if regionFixed > 0 {
                NVTrace.note("磁力库·片种纠正 \(regionFixed) 条（以前欧美帖被标成日本片，送 115 会进错合集）")
            }
        }
        items = merged
        // 纠正过的片种要**立刻写回本机缓存**。
        // 缓存文件平时是「拿到网络那份就原样写盘」，不会带着这里的内存改动走 ——
        // 不写一次的话，下次启动旗子已经翻过、不再重判，region 又变回旧的。
        if regionFixed > 0 { saveCacheNow() }
        var order: [String] = []
        var bucket: [String: [MagnetItem]] = [:]
        for it in merged {
            let d = it.day.isEmpty ? "未知日期" : it.day
            if bucket[d] == nil { order.append(d) }
            bucket[d, default: []].append(it)
        }
        order.sort { $0 > $1 }
        days = order.map { MagnetDay(id: $0, items: bucket[$0] ?? []) }
        dayCount = order.count
        latestDay = order.first ?? ""
        latestCount = days.first?.count ?? 0
        if let first = merged.first {
            updatedText = "\(first.dayText) \(first.timeText)"
        }
        UserDefaults.standard.set(merged.count, forKey: cacheKey + ".count")
        studioTop = Self.buildTopStudios(merged)
    }

    /// 厂牌计数排行（视图直接读 `studioTop`，不再每次重算）
    nonisolated static func buildTopStudios(_ list: [MagnetItem], limit: Int = 14) -> [MagnetStudio] {
        var m: [String: Int] = [:]
        for it in list where !it.studio.isEmpty { m[it.studio, default: 0] += 1 }
        let sorted = m.map { MagnetStudio(name: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count }
        return Array(sorted.prefix(limit))
    }

    /// 站上热门厂牌（欧美那批），筛选条用
    func topStudios(_ limit: Int = 14) -> [MagnetStudio] {
        if limit == 14 { return studioTop }
        return Self.buildTopStudios(items, limit: limit)
    }

    /// 诊断报告里那一块：磁力库自己的封面实况。
    ///
    /// 只统计、不联网 —— 诊断是用户点一下就要出结果的，
    /// 这里再去逐条问图在不在，报告得等好几分钟（这一页本来就是 2000 多条）。
    /// 判据用的是界面真实取图的那条链（`coverCandidates`）：
    /// 站上原图 → 帖子图床 → 按番号铺的那张。
    var diagSnapshot: MagnetDiagSnapshot {
        var s = MagnetDiagSnapshot()
        s.total = items.count
        s.dayCount = dayCount
        s.latestDay = latestDay
        s.latestCount = latestCount
        s.lastUpdate = lastUpdateText
        s.crawlNote = crawlNote
        s.imageRev = Self.imageRev
        s.backfillFloor = backfillFloor
        if !s.backfillFloor.isEmpty {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            if let d = f.date(from: s.backfillFloor) {
                s.gapDays = max(0, Calendar.current.dateComponents([.day], from: d, to: Date()).day ?? 0)
            }
            // 4.452：把「缺的到底是哪几天」列出来。以前只有个数，用户（和我）看到
            // 「中间还缺 3 天」还得自己数；列出来才知道是 12-16～12-18 还是中间断了一截。
            if s.gapDays > 0, let from = f.date(from: s.backfillFloor) {
                var cal = Calendar(identifier: .gregorian)
                cal.locale = Locale(identifier: "en_US_POSIX")
                let today0 = f.date(from: Self.todayString()) ?? Date()
                for n in 1...min(s.gapDays, 8) {
                    guard let dd = cal.date(byAdding: .day, value: n, to: from) else { break }
                    if dd > today0 { break }
                    s.gapDayList.append(f.string(from: dd))
                }
            }
        }
        if !latestDay.isEmpty {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            if let d = f.date(from: latestDay) {
                s.daysBehind = max(0, Calendar.current.dateComponents([.day], from: d, to: Date()).day ?? 0)
            }
        }
        for it in items {
            let site = it.imgN > 0
            let fb = it.fallback.lowercased().hasPrefix("http")
            if site { s.sitePic += 1 }
            else if fb { s.fallbackOnly += 1 }
            else {
                s.noPic += 1
                if s.noPicList.count < 60 {
                    let title = String(it.cardTitle.prefix(24))
                    s.noPicList.append(it.num.isEmpty ? "（无番号）" + title : it.num + "（" + title + "）")
                }
            }
            if it.num.isEmpty { s.noCode += 1 }
        }
        return s
    }
}
