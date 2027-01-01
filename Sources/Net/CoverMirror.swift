import Foundation
import CryptoKit

/// Vixen Group 八个系列的官图镜像。
///
/// 为什么要有这一层：官图挂在各家官网的 CDN 上（`cdn.vixen.com` / `cdn.blacked.com` …），
/// 这些域名在国内网络里经常连不上、或者 TLS 直接被掐。表现就是用户看到的那样 ——
/// 八个系列的片**整面墙全是空白胶片占位**，而站上那批图（imgxclub）一直好好的。
///
/// 所以把官网那 3910 张图原样搬到咱们自己那台站上（同一份文件、同一个尺寸
/// 640×724，不压缩不改名），客户端优先取镜像；镜像万一没传上去，
/// 自动退回官网原址，再退站上原图 —— 一路挂着兜底，不让卡片黑着。
///
/// 文件名 = 原地址的 SHA-256 前 20 位 + `.jpg`：
/// 官网数据库里同一张图可能挂在两个系列站上（片名不同、地址不同），
/// 用地址哈希才不会撞车；客户端拿同一个算法现算，不需要额外查表。
enum CoverMirror {

    /// 镜像根地址。能在「设置 -> 站点配置」里改（`cover.mirror`），下次不用重装。
    static var base: String { SiteConfig.base("cover.mirror") }

    /// 日本片商官网（FANZA / DMM）那批官图的镜像根。
    ///
    /// 为什么单开一份：`pics.dmm.co.jp` 在国内网络里基本连不上，客户端自己去拿
    /// 十次有九次超时 —— 用户看到的就是「官网上新了一张也没看到」。
    /// 现在服务器那边按番号把 800×538 的官图抓下来存好，客户端直接读自家这台。
    static var dmmBase: String { SiteConfig.base("cover.mirror.dmm") }

    /// 需要走镜像的官网 CDN。命中这些主机的图一律换到镜像站。
    static let cdnHosts: Set<String> = [
        "cdn.vixen.com", "cdn.deeper.com", "cdn.tushy.com", "cdn.tushyraw.com",
        "cdn.blacked.com", "cdn.blackedraw.com", "cdn.milfy.com", "cdn.wifey.com",
        "cdn.vixengroup.com"
    ]

    /// 日本片商图库的主机（只放官方 package 大图那一批）。
    ///
    /// `awsimgsrc.dmm.co.jp` 是同一张官图的**原始大图**（2184×1468），
    /// 比 `pics.dmm.co.jp` 那档 800×538 大三倍多。日本区要「竖版大图」，
    /// 就从这张里裁右半正面（裁出来 1076×1468），比拿 800 宽的去撑卡片清楚得多。
    static let dmmHosts: Set<String> = ["awsimgsrc.dmm.co.jp", "pics.dmm.co.jp", "pics.dmm.com"]

    static func isDMM(_ url: URL) -> Bool {
        guard let h = url.host?.lowercased() else { return false }
        return dmmHosts.contains(h)
    }

    /// 「官方包装图」那家的主机（DMM 没上架的厂牌，官方 package 图 800×538）。
    ///
    /// DLDSS / START / CHUC 这批无码破解在 DMM 压根没有条目（连 DLDSS-001 都回占位图），
    /// 但它们的官方包装图是有的 —— 同一张 800×538 的 A+B 拼图，无水印。
    /// 服务器那边已经按番号把确认过的那批裁好、铺在 `dmm` 这个镜像目录里，
    /// 客户端先用镜像（自家域名秒回），镜像没传上去再退回原址。
    static let packageHosts: Set<String> = ["fourhoi.com"]

    static func isPackage(_ url: URL) -> Bool {
        guard let h = url.host?.lowercased() else { return false }
        return packageHosts.contains(h)
    }

    /// XXXClub 那批（站上自己的图床 imgxclub）。
    ///
    /// 这批图不是官网 CDN，也没登记在站点配置里，客户端以前是直连 imgxclub.com 去拿的 ——
    /// 国内网络到那台机器又慢又容易断，表现就是一整面墙的胶片占位。
    /// 现在服务器把它整批搬到自己的镜像上（同名规则：地址哈希），客户端零改动就能吃上。
    static let xcHosts: Set<String> = ["imgxclub.com", "www.imgxclub.com", "imgxclub.cc"]

    static func isXC(_ url: URL) -> Bool {
        guard let h = url.host?.lowercased() else { return false }
        return xcHosts.contains(h)
    }

    static func isOfficialCDN(_ url: URL) -> Bool {
        guard let h = url.host?.lowercased() else { return false }
        if cdnHosts.contains(h) { return true }
        // 官网偶尔上新的子域（img.xxx / media.xxx 那种），按主域兜一层
        return h.hasSuffix(".vixen.com") || h.hasSuffix(".blacked.com")
            || h.hasSuffix(".tushy.com") || h.hasSuffix(".deeper.com")
            || h.hasSuffix(".milfy.com") || h.hasSuffix(".wifey.com")
    }

    /// 日本片区：**按番号**直接从自家镜像取这条片子自己的高清官方图。
    ///
    /// 为什么能这么干：片单里每条都记着它的原始出处
    /// （`/msv/<番号>` = MissAV 那条、`/jdb/<javdb 短 id>` = javdb 那条），
    /// 服务端就是拿这个 id 去**同一条目**取高清原图，再跟站上那张缩略图
    /// 做一次图像指纹比对（dHash）—— 指纹对得上才铺上来。
    ///
    /// 所以这一档不需要 OCR、也不会错配：它不是「拿番号猜地址」，
    /// 而是「照片单记的那个 id 把同一张图的大图取回来」。
    /// 客户端拿到就是能直接用的官方图。
    static let byCodeRev = "20261209b"

    /// 按番号取镜像地址。文件名就是番号大写（`START-141.jpg`）。
    /// 先用带横杠的，再试去掉横杠的（片单里两种写法都出现过）。
    static func byCodeURLs(_ code: String) -> [URL] {
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard c.count >= 4, !dmmBase.isEmpty else { return [] }
        let plain = c.replacingOccurrences(of: "-", with: "")
        var names = [c]
        if plain != c { names.append(plain) }
        var out: [URL] = []
        for n in names {
            guard var comps = URLComponents(string: dmmBase) else { continue }
            var path = comps.path
            if !path.hasSuffix("/") { path += "/" }
            comps.path = path + n + ".jpg"
            comps.query = "v=" + byCodeRev
            if let u = comps.url { out.append(u) }
        }
        return out
    }

    /// 镜像地址带一个版本参数。
    ///
    /// 为什么要带：那台站是单页站（找不到的路径回首页 HTML），CDN 又会把这个 HTML
    /// 缓存一段时间 —— 图后来传上去了，客户端还在拿那份缓存下来的 HTML，
    /// 表现为「图明明在站上，片子里就是不显示」。换一个版本号就是换一套缓存键，
    /// 旧的那批脏缓存直接绕开。镜像内容整批换过一次就抬一次这个号。
    static let mirrorRev = "20261127a"

    // MARK: - 「这台镜像上没有」的黑名单

    /// 4.403：镜像站是静态站，没有这个番号就回一段首页 HTML（客户端解不出图）。
    /// 以前不管有没有，只要算出地址就**当成封面交出去** —— 卡片指着镜像站要图，
    /// 拿回来是 HTML，于是整张卡空白，而 115 里那部片自己的画面（截帧那条路）
    /// 排在后面永远轮不到。用户问的就是这个：明明是 115 自己的片，为什么要去问别的站。
    ///
    /// 现在取图失败一次就记一笔，下一轮直接跳过镜像、往 115 自己的画面走；
    /// 记的是「这一版镜像没有」，镜像补图后抬 `mirrorRev` 就整批作废重来。
    private static let missKey = "nv.cover.miss.dmm"

    // 🚨 4.479：**内存里只留一份，别再每次现读 UserDefaults。**
    //
    // 以前 `missCodes` 是个计算属性：每问一次 `isKnownMiss`，都要
    // `UserDefaults.stringArray` 把几千条字符串读出来、再 `Set(...)` 重新建一遍。
    // 这个函数在**每张卡的封面地址**上被问两三次（`coverURL` → `computeCoverURLRaw`），
    // 一屏 150 张卡就是几百次；卡片每次重绘 / 每次补图信号又重来一轮。
    // 用户那台机器攒满 4000 条 miss 之后，光这一项就能把主线程按住一两分钟 ——
    // 「打开卡、切区卡、手划不动」里有一大块是它。
    // `markMiss` 也一样：每失败一张就把 4000 条重新编码写一次 UserDefaults。
    //
    // 现在：读一次进内存 Set，之后 O(1) 查表；写盘攒 2 秒一次、后台合并写。
    private static let missLock = NSLock()
    private static var missCache: Set<String>?
    private static var missSaveAt: CFAbsoluteTime = 0
    private static var _missRev = 0

    private static func missSnapshot() -> Set<String> {
        missLock.lock(); defer { missLock.unlock() }
        if let c = missCache { return c }
        let loaded = Set((UserDefaults.standard.stringArray(forKey: missKey) ?? [])
            .map { $0.uppercased() })
        missCache = loaded
        return loaded
    }

    static var missCodes: Set<String> {
        get { missSnapshot() }
        set {
            missLock.lock()
            missCache = newValue
            missLock.unlock()
            persistMissThrottled()
        }
    }

    /// 名单变过就换一个号，让上层把「已算好的封面地址」重算一遍。
    static var missRev: Int {
        missLock.lock(); defer { missLock.unlock() }
        return _missRev
    }

    static func isKnownMiss(_ code: String) -> Bool {
        guard !code.isEmpty else { return false }
        let up = code.uppercased()
        missLock.lock()
        if missCache == nil {
            missCache = Set((UserDefaults.standard.stringArray(forKey: missKey) ?? [])
                .map { $0.uppercased() })
        }
        let hit = missCache?.contains(up) ?? false
        missLock.unlock()
        return hit
    }

    /// 4.480：**这个地址是不是已经确认废掉的那一张。**
    ///
    /// 卡片取图失败会重试三次（0 / 2 / 5 秒）。镜像站缺图时回的是首页 HTML，
    /// 属于**永久失败** —— 再等 2 秒、5 秒各拉一次纯属白等，一屏几十张失败的卡
    /// 就是几十个任务各占 7 秒，主屏一直转圈、用户看着就是「封面不显示」。
    /// 现在第一次失败就会被记进名单（`markMiss`），后面那两次直接跳过，
    /// 立刻退到下一档（官网原址 / 115 截帧 / 占位卡）。
    static func isKnownMiss(url: URL) -> Bool {
        guard url.absoluteString.hasPrefix(dmmBase) else { return false }
        let name = url.lastPathComponent
            .replacingOccurrences(of: ".jpg", with: "")
            .uppercased()
        guard name.count >= 4 else { return false }
        return isKnownMiss(name)
    }

    private static func persistMissThrottled() {
        let now = CFAbsoluteTimeGetCurrent()
        missLock.lock()
        if now - missSaveAt < 2.0 { missLock.unlock(); return }
        missSaveAt = now
        let snap = missCache ?? []
        missLock.unlock()
        DispatchQueue.global(qos: .utility).async {
            UserDefaults.standard.set(Array(snap), forKey: missKey)
        }
    }

    /// 一张镜像图取回来是空的 / 不是图 —— 记下来，别再拿它当封面。
    static func markMiss(url: URL) {
        guard url.absoluteString.hasPrefix(dmmBase) else { return }
        let name = url.lastPathComponent.replacingOccurrences(of: ".jpg", with: "").uppercased()
        guard name.count >= 4 else { return }
        let now = CFAbsoluteTimeGetCurrent()
        var saveSnap: Set<String>?
        missLock.lock()
        if missCache == nil {
            missCache = Set((UserDefaults.standard.stringArray(forKey: missKey) ?? [])
                .map { $0.uppercased() })
        }
        if missCache!.contains(name) { missLock.unlock(); return }
        missCache!.insert(name)
        // 名单只留最近一批，别无限长
        if missCache!.count > 4000 { missCache = Set(Array(missCache!).suffix(3000)) }
        _missRev &+= 1
        if now - missSaveAt >= 2.0 {
            missSaveAt = now
            saveSnap = missCache
        }
        missLock.unlock()
        if let snap = saveSnap {
            DispatchQueue.global(qos: .utility).async {
                UserDefaults.standard.set(Array(snap), forKey: missKey)
            }
        }
    }

    /// 「官方包装图」那一批自己的缓存版本（跟上面分开，各换各的）。
    static let packageRev = "20261208a"

    /// 镜像上那张图的名字（和服务器上搬过去的那份一一对应）
    static func fileName(for original: URL) -> String {
        let s = original.absoluteString
        let digest = SHA256.hash(data: Data(s.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(20)) + ".jpg"
    }

    /// 官图 → 镜像地址；不是官网 CDN 的返回 nil（别人的图别乱换）
    ///
    /// - Parameter thumb: 卡片用的小图。官网横版原图 1256×704 有 150KB 左右，
    ///   一屏四十张就是 6MB；卡片实际只要 620px 宽。镜像那边同时存了一份
    ///   628×352 的（就是官网列表页自己用的那档），放在 `t/` 子目录里。
    ///   详情页仍取原图 —— 用户点开要看清楚，这条不省。
    static func mirrorURL(for original: URL, thumb: Bool = false) -> URL? {
        var root = ""
        let isVixen = isOfficialCDN(original)
        if isVixen { root = base }
        else if isDMM(original) { root = dmmBase }
        else if isPackage(original) { root = dmmBase }
        else if isXC(original) { root = base }
        else { return nil }
        guard !root.isEmpty, var comps = URLComponents(string: root) else { return nil }
        let name = fileName(for: original)
        var prefix = comps.path.hasSuffix("/") ? comps.path : comps.path + "/"
        // 只给 Vixen 那批出小图；DMM 的 800×538 本身就不大，没必要再切一档
        // 只给**横版**那张出小图：镜像那边 `t/` 目录里存的是官网列表页自己用的
        // 628×352（横版）。竖版 640×724 在 `t/` 里没有对应文件，取了会拿到
        // 单页站兜底的 HTML（1KB 一坨），解码失败 → 卡片空白。
        // 用户报的「有的封面永远不显示」，一部分就是这里取错了档。
        let isLandscape = original.absoluteString.contains("mainLandscape")
        if thumb && isVixen && isLandscape { prefix += "t/" }
        comps.path = prefix + name
        // 「官方包装图」那批用自己的版本号：它们后铺上来，之前同一批地址被 CDN
        // 按老版本号缓存过一份「查无此文件」的站首页（750 字节 HTML）——
        // 换一个版本号就是换一套缓存键，直接绕开那份脏缓存，也不用动 DMM 那几千张。
        comps.query = "v=" + (isPackage(original) ? packageRev : mirrorRev)
        return comps.url
    }

    /// 入口：**原样返回官方图**，只把镜像地址记下来备用。
    ///
    /// 4.374/424：以前这里是把地址改写成镜像的 —— 结果是全站封面都成了我们二次搬过的那一份，
    /// 尺寸、裁切、压缩全跟官网不是一回事，用户一眼就看出来「跟官网不一样」。
    /// 现在一律用官方原图原尺寸，镜像只在**原图取不到**的时候兜底：
    /// 取图那一步（`ImageStore.fetch`）会按 `mirrorURL(for:)` 再试一次，
    /// 所以这张映射表照记，一行不删。
    static func mapIfNeeded(_ url: URL, thumb: Bool = false) -> URL {
        if let m = mirrorURL(for: url, thumb: thumb) { remember(mirror: m, original: url) }
        return url
    }

    /// 官网 CDN 的防盗链要靠 Referer：不发就回 403，一张都出不来。
    ///
    /// 以前只在「站点配置里登记过这个域」时才带 Referer，官网那批没登记，
    /// 于是八个系列整墙空白。这里按域名直接算出该带的来源站。
    static func refererOrigin(for host: String) -> String? {
        let h = host.lowercased()
        guard isOfficialCDN(URL(string: "https://\(h)/")!) || dmmHosts.contains(h) else { return nil }
        if dmmHosts.contains(h) { return "https://www.dmm.co.jp/" }
        // cdn.vixen.com -> https://www.vixen.com/
        var site = h
        if site.hasPrefix("cdn.") { site = String(site.dropFirst(4)) }
        else if site.hasPrefix("img.") || site.hasPrefix("media.") { site = String(site.dropFirst(4)) }
        return "https://www.\(site)/"
    }

    /// 镜像地址 -> 原图地址。
    ///
    /// 存这一张表是为了「镜像上还没有这张图」时能自己退回原图，
    /// 而且带上防盗链 Referer —— 不靠上层界面再拼一次兜底链。
    /// 只在内存里放最近的一批，够用且不占空间。
    private static var originals: [String: URL] = [:]
    private static let originalsLock = NSLock()

    static func remember(mirror: URL, original: URL) {
        originalsLock.lock(); defer { originalsLock.unlock() }
        // 4.484：真机两万五千条，4000 太小 —— 一到上限整张「官网原图」表清空，
        // 之后每张卡都要重新走一遍官图判定（切区时最明显）。
        if originals.count > 40_000 { originals.removeAll(keepingCapacity: true) }
        originals[mirror.absoluteString] = original
    }

    static func original(for mirror: URL) -> URL? {
        originalsLock.lock(); defer { originalsLock.unlock() }
        return originals[mirror.absoluteString]
    }

    /// 同一张官图的「卡片缩略图」地址（`/vg/x.jpg` → `/vg/t/x.jpg`）。
    /// 原图万一还没搬上去，卡片退到这一档也不会空着。
    static func thumbSibling(of url: URL) -> URL? {
        let s = url.absoluteString
        guard let r = s.range(of: "/vg/"), s.range(of: "/vg/t/") == nil else { return nil }
        var out = s
        out.replaceSubrange(r, with: "/vg/t/")
        return URL(string: out)
    }

    /// 是不是已经指向镜像了（避免重复套一层）
    static func isMirrored(_ url: URL) -> Bool {
        guard let h = url.host?.lowercased() else { return false }
        return h == URL(string: base)?.host?.lowercased()
            || h == URL(string: dmmBase)?.host?.lowercased()
    }
}
