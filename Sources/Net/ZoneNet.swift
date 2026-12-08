import Foundation
import CFNetwork

/// 分区网络通道：哪些区直连、哪些区必须走代理。
///
/// 为什么要有这一层：这个 App 里各个区的片源根本不在同一个网络环境里 ——
/// 自建的片单库 / 图床（`*.web.zaka.live`）在国内直连最快，绕代理反而更慢更容易断；
/// 而 DMM、MissAV、XXXClub、Vixen 官网这些境外站，国内直连基本就是超时。
/// 以前全靠用户自己在代理软件里配规则硬扛，配漏一条那片墙就是空的。
///
/// 现在客户端自己认：按域名判断这个请求属于哪条通道，用户什么都不用设。
/// 默认「自动」——在系统代理（VPN 全局）下所有请求本来就走系统网络栈，
/// 这一层只负责①标出这个区是否需要代理 ②用户填了本地代理端口时按通道分流。
enum ZoneNet {

    enum Channel: String {
        /// 自建站，国内直连
        case direct
        /// 境外站，需要代理
        case proxy
    }

    // MARK: - 域名表

    /// 自建、国内可直连。这里的东西**绝不**往用户填的代理上送 ——
    /// 代理绕一圈回国内自建站，只会更慢更断。
    static let directSuffixes: [String] = [
        "web.zaka.live",
        "zaka.live"
    ]

    /// 境外站。命中这些主域的请求，属于「这个区要走代理」。
    static let proxySuffixes: [String] = [
        // 日本片商官图 / 详情
        "dmm.co.jp", "dmm.com", "fanza.co.jp", "awsimgsrc.dmm.co.jp",
        // 欧美八系列官网
        "vixen.com", "blacked.com", "tushy.com", "deeper.com",
        "milfy.com", "wifey.com", "vixengroup.com",
        // 无码破解 / 免账号站
        "missav.live", "missav.ws", "missav.com", "fourhoi.com",
        "javtiful.com", "javmix.tv", "javhdporn.net", "njav.tv",
        "supjav.com", "sevenmm.com", "javguru.com", "hhd800.com",
        "javgg.com", "sextb.net", "javdoe.com", "javmost.com",
        // XXXClub 图床 / 站点
        "imgxclub.com", "imgxclub.cc", "xxxclub.to",
        // 论坛 / 资料站
        "sehuatang.net", "javdb.com", "jdbstatic.com",
        "subtitlecat.com"
    ]

    /// 一个域名该走哪条通道。
    static func channel(forHost host: String) -> Channel {
        let h = host.lowercased()
        if h.isEmpty { return .proxy }
        // 自建的先判：万一以后 zaka.live 也被挂到某个境外域下，直连这条优先
        for s in directSuffixes where h == s || h.hasSuffix("." + s) { return .direct }
        for s in proxySuffixes where h == s || h.hasSuffix("." + s) { return .proxy }
        // 认不出来的（内网 IP、115、局域网）按系统走
        return .direct
    }

    static func channel(for url: URL) -> Channel {
        channel(forHost: url.host ?? "")
    }

    /// 某个区是否需要代理。界面上用它出一枚小标，取不到图时也好提示用户。
    static func needsProxy(hosts: [String]) -> Bool {
        hosts.contains { channel(forHost: $0) == .proxy }
    }

    // MARK: - 设置

    private static let autoKey = "nv.net.auto"
    private static let proxyKey = "nv.net.proxy"

    static let changed = Notification.Name("nv.net.changed")

    /// 自动分流。默认开 —— 用户不用管，客户端自己认区。
    static var autoRouting: Bool {
        get {
            if UserDefaults.standard.object(forKey: autoKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: autoKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: autoKey)
            rebuild()
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// 本地代理地址，形如 `http://127.0.0.1:8080` 或 `127.0.0.1:8080`。
    ///
    /// 留空 = 全部交给系统：代理软件开的是 VPN 全局，系统网络栈本来就接管了，
    /// 客户端再指一次反而容易指错。只有用户代理软件是「本地代理端口」模式时，
    /// 才需要在这儿填一下，让需要代理的区直连那个端口。
    static var proxyURLString: String {
        get { UserDefaults.standard.string(forKey: proxyKey) ?? "" }
        set {
            UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines),
                                      forKey: proxyKey)
            rebuild()
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// 现在实际会用到的代理（nil = 走系统）
    static var activeProxy: (host: String, port: Int)? {
        guard autoRouting else { return nil }
        var s = proxyURLString.lowercased()
        guard !s.isEmpty else { return nil }
        for p in ["http://", "https://", "socks5://", "socks://"] where s.hasPrefix(p) {
            s = String(s.dropFirst(p.count))
            break
        }
        if s.hasSuffix("/") { s = String(s.dropLast()) }
        let parts = s.split(separator: ":")
        guard let host = parts.first, !host.isEmpty else { return nil }
        let port = parts.count > 1 ? Int(parts[1]) : 8080
        guard let port, port > 0, port < 65536 else { return nil }
        return (String(host), port)
    }

    // MARK: - 会话

    private static var sysSession: URLSession = makeSession(nil)
    private static var proxySession: URLSession?
    private static let lock = NSLock()

    private static func rebuild() {
        lock.lock()
        proxySession = activeProxy.map { makeSession($0) }
        lock.unlock()
    }

    private static func makeSession(_ proxy: (host: String, port: Int)?) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        cfg.httpAdditionalHeaders = ["Accept-Language": "en-US,en;q=0.9,ja;q=0.8"]
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        if let proxy {
            // iOS 上 URLSession 认这两组键；HTTPS 走 CONNECT，同一个端口。
            cfg.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable as String: 1,
                kCFNetworkProxiesHTTPProxy as String: proxy.host,
                kCFNetworkProxiesHTTPPort as String: proxy.port,
                "HTTPSEnable": 1,
                "HTTPSProxy": proxy.host,
                "HTTPSPort": proxy.port
            ]
        }
        // 只留本地模式下这条会话也要断干净（ephemeral 不吃全局注册表）
        LocalOnlyGate.install(into: cfg)
        return URLSession(configuration: cfg)
    }

    /// 按这个地址该走的通道拿会话。
    ///
    /// 自建站永远用系统直连那条；境外站只有在用户填了本地代理端口时才分流，
    /// 没填就跟以前一样走系统（VPN 全局自动接管）。
    static func session(for url: URL?) -> URLSession {
        guard let url, autoRouting, channel(for: url) == .proxy else { return sysSession }
        lock.lock()
        if proxySession == nil, let p = activeProxy { proxySession = makeSession(p) }
        let s = proxySession ?? sysSession
        lock.unlock()
        return s
    }
}
