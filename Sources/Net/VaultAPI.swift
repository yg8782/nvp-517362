import Foundation
import CryptoKit

enum VaultError: LocalizedError {
    case badURL
    case badResponse(Int)
    case emptyLibrary

    var errorDescription: String? {
        switch self {
        case .badURL:               return "站点地址不对"
        case .badResponse(let c):   return "站点没响应（\(c)）"
        case .emptyLibrary:         return "片单是空的"
        }
    }
}

/// 直接读站上的 JSON 片单，不依赖网页。
struct VaultAPI {
    /// 规范化站点地址
    static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { s = Defaults.siteBase }
        if !s.lowercased().hasPrefix("http") { s = "https://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    static func absolute(_ path: String, base: String) -> URL? {
        let p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return nil }
        if p.lowercased().hasPrefix("http") { return URL(string: p) }
        let b = normalize(base)
        let joined = p.hasPrefix("/") ? b + p : b + "/" + p
        return URL(string: joined)
    }

    /// 站点片单是加密的，只有客户端能解；陌生爬虫抓下来是乱码
    private static let vaultKeyText = "NightVault/v15/vault-secret/2026"

    static func vaultDecrypt(_ data: Data) throws -> Data {
        let key = SymmetricKey(data: SHA256.hash(data: Data(vaultKeyText.utf8)))
        let box = try AES.GCM.SealedBox(combined: data)
        return try AES.GCM.open(box, using: key)
    }

    /// 片单本地缓存（4.458）。
    ///
    /// 12-18 那份诊断是决定性证据：`库 0 条 · 位图表 0 行 · 从磁盘读回：否 ·
    /// 建表实况：还没启动`，而这一区自己有数据（磁力库 2263 部）。
    /// 也就是说 **App 起来了、界面在了，主片单一条都没进来**——
    /// 而主片单以前是「每次启动纯联网拉、没有任何本地兜底」：
    /// 站慢一拍、或者那一下网络不好，打开就是一个空壳（界面写「正在取片单…」），
    /// 用户看到的就是「打开直接卡死」。设备上明明存着上一次的整份片单，却不用。
    ///
    /// 现在：拉成功就落一份到缓存目录，启动时先把这份读出来铺上屏，
    /// 网络那份回来再替换。断网、站挂、机场抽风，打开都有片。
    static var cacheURL: URL? {
        guard let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return nil }
        return d.appendingPathComponent("nv-library-cache.json")
    }

    private static let cacheQ = DispatchQueue(label: "nv.library.cache", qos: .utility)

    /// 把这次拿到的片单原样落盘（后台队列，不占启动那几秒）。
    static func saveCachedLibrary(_ data: Data) {
        guard data.count > 1024, let u = cacheURL else { return }
        cacheQ.async {
            try? data.write(to: u, options: .atomic)
        }
    }

    /// 读上一次那份片单。**必须在后台线程调**（几十 MB 的 JSON 解析，主线程会卡）。
    static func cachedLibrary() -> (items: [VideoItem], age: TimeInterval)? {
        guard let u = cacheURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: u.path),
              let mtime = attrs[.modificationDate] as? Date,
              let data = try? Data(contentsOf: u, options: .alwaysMapped)
        else { return nil }
        guard let rootObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawItems = rootObj["items"] as? [[String: Any]]
        else { return nil }
        let items = rawItems.compactMap { VideoItem(json: $0) }.filter { item in
            !item.tags.contains { tag in
                let t = tag.lowercased().replacingOccurrences(of: " ", with: "")
                return t == "slayed" || t == "vixenplus" || t == "vixen+"
            }
        }
        guard !items.isEmpty else { return nil }
        return (items, Date().timeIntervalSince(mtime))
    }

    static func fetchData(_ path: String, root: String) async throws -> Data {
        guard let url = URL(string: root + path) else { throw VaultError.badURL }
        var req = URLRequest(url: url)
        // 4.458：25 秒 → 12 秒。等 25 秒才认输，界面上就是「正在取片单…」干转半分钟；
        // 早点失败早点走缓存 / 重试，比硬等强。
        req.timeoutInterval = 12
        req.setValue("NightVault/2.0 (iPad)", forHTTPHeaderField: "User-Agent")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw VaultError.badResponse(http.statusCode)
        }
        return data
    }

    static func fetchLibrary(base: String) async throws -> [VideoItem] {
        let root = normalize(base)

        // 先拿加密版；解不开再退老接口（兼容旧站点）
        var data: Data
        do {
            let enc = try await fetchData("/home-data.enc", root: root)
            data = try vaultDecrypt(enc)
        } catch {
            data = try await fetchData("/home-data.json", root: root)
        }

        guard
            let rootObj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let rawItems = rootObj["items"] as? [[String: Any]]
        else {
            throw VaultError.emptyLibrary
        }
        // 拉到了就落一份到本地：下次启动先拿它铺屏，不用干等网络（见 cacheURL 那段）。
        saveCachedLibrary(data)

        let all = rawItems.compactMap { VideoItem(json: $0) }
        // 不收录 Slayed、Vixen Plus 系列
        let items = all.filter { item in
            !item.tags.contains { tag in
                let t = tag.lowercased().replacingOccurrences(of: " ", with: "")
                return t == "slayed" || t == "vixenplus" || t == "vixen+"
            }
        }
        if items.isEmpty { throw VaultError.emptyLibrary }
        return items
    }
}

enum Defaults {
    /// 片单库那个站的地址。走 SiteConfig，换域名在设置页改，不用重装。
    static var siteBase: String { SiteConfig.base("vault.host") }

    /// 封面地址的版本号。补过图就改一下这个值，客户端会去拿新的一份。
    /// 20261121a：欧美区官方海报（片商官网竖版原图）上线，抬一版让 CDN 和客户端都重取。
    static let coverRev = "20261122a"

    private static let siteKey = "nv.site.base"
    private static let passKey = "nv.pass.ok"
    private static let speedKey = "nv.player.speed"

    static var site: String {
        get { UserDefaults.standard.string(forKey: siteKey) ?? siteBase }
        set { UserDefaults.standard.set(newValue, forKey: siteKey) }
    }

    static var unlocked: Bool {
        get { UserDefaults.standard.bool(forKey: passKey) }
        set { UserDefaults.standard.set(newValue, forKey: passKey) }
    }

    static var preferredSpeed: Double {
        get {
            let v = UserDefaults.standard.double(forKey: speedKey)
            return v > 0 ? v : 1.0
        }
        set { UserDefaults.standard.set(newValue, forKey: speedKey) }
    }

    private static let skipExternalForEmbeddedKey = "nv.sub.skipExternalIfEmbedded"

    /// 片子里自带中文（内嵌）字幕轨时，不自动挂外挂字幕文件。
    /// 默认开：内置中文字幕的片子（115 原档、破解版里封了中文轨的）就吃它自己那条，
    /// 不再叠一层外挂的上去。
    static var skipExternalWhenEmbedded: Bool {
        get {
            let d = UserDefaults.standard
            if d.object(forKey: skipExternalForEmbeddedKey) == nil { return true }
            return d.bool(forKey: skipExternalForEmbeddedKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: skipExternalForEmbeddedKey) }
    }

    private static let gestureTipKey = "nv.player.gestureTip"

    /// 手势说明只弹一次
    static var gestureTipShown: Bool {
        get { UserDefaults.standard.bool(forKey: gestureTipKey) }
        set { UserDefaults.standard.set(newValue, forKey: gestureTipKey) }
    }
}
