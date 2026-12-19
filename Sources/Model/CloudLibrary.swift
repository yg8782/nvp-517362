import Foundation

/// 中字版的文件名标记。放在类型外面是因为 CloudLibrary 整个类是 @MainActor 隔离的，
/// 里面的静态存储属性在 nonisolated 的识别/归并函数里读不到。
let cnSubtitleWords = [
    "中字", "中文字幕", "中文", "简中", "繁中", "简体", "繁体",
    "熟肉", "内嵌字幕", "内封字幕", "带字幕", "有字幕", "字幕版",
    "硬字幕", "hardsub", "hard-sub", "内嵌中字",
    "中英双字", "中英字幕", "中文字幕版", "中文版", "chs", "cht"
]

/// 片单落盘队列。
///
/// 为什么放在类型外面：`CloudLibrary` 整个类是 @MainActor 隔离的，
/// 里面的静态队列 / 计数在后台闭包里碰不到；这两样必须能被后台直接访问。
private let nvCloudSaveQueue = DispatchQueue(label: "nv.cloud115.save", qos: .utility)

/// 只写「最新那一版」片单：先拍快照的慢、后拍快照的快的时侯，别让旧的那份后写完盖回去。
private final class NVSaveCounter: @unchecked Sendable {
    static let shared = NVSaveCounter()
    private let lock = NSLock()
    private var written = 0
    func mark(_ seq: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard seq > written else { return false }
        written = seq
        return true
    }
}

/// 115 自动片库（纯客户端挂载）。
///
/// 干的活：把你在 App 里挂载的 115 目录扫成片单，按 Lada / LTX / 真 4K 分好类，
/// 分辨率以 115 报的真实宽高为准（文件名里的标签只当参考）。
///
/// **115 这块全部在客户端完成**：登录在 App 内扫码、目录在 App 内列、
/// 播放地址在 App 内取、分片由播放内核直连 115，中途不经过任何服务器。
/// 片单也只来自你自己挂载的目录，不再跟站上那份 json 打交道；
/// 包里带的那份只当「分辨率缓存」，让你第一次扫的时候不用逐部去探。
@MainActor
final class CloudLibrary {

    static let shared = CloudLibrary()

    struct Node: Codable, Hashable, Identifiable {
        var id: String          // pickcode
        var title: String
        var code: String
        var cat: String         // 115·Lada / 115·LTX / 115·4K无码
        var res: String         // 4K / 1080P / 720P / ""
        var size: Int64
        var date: String
        var folder: String
        var h: Int = 0          // 115 报的真实高度
        var src: String = ""    // Lada / LTX / 4K无码 / FC2 / 日本无码
        /// 同一部片在网盘里还存着的其它版本（原版 / 中字版 / 不同画质）。
        /// 主条目录的是「该播哪个」，这里是备选，详情页可以手动换。
        var alts: [NodeAlt]? = nil
        /// 这个文件在 115 里所在目录的 cid。压制组常把 .srt/.ass 跟片放一个目录，
        /// 找「同目录配套字幕」要靠它。老版本存下来的库里没有这个字段，取不到就当空。
        var cid: String? = nil
        /// 这个文件在 115 里「加入网盘」的时间（unix 秒）。
        /// 4.436：LTXDA 合集这种按目录整块镜像的专区，用户要「新加进来的排最前面」。
        /// 老库里没有这个字段 → 可空，解码照旧；下次扫盘会从 115 的列表接口补上。
        var addedAt: Int? = nil
        /// 这条片**第一次进本机片库**的时间（unix 秒）。
        /// 4.442：115 并不总给「加入网盘时间」（老接口、分享转存的一批经常是 0），
        /// 那批片按 0 排序就沉到最后 —— 用户往文件夹里丢了新片，打开这一区只看得到
        /// 开头那几排老片，看着就是「压根没进来」。现在没有加入时间时用这个兜底，
        /// 反正它也是「刚进来的」，排前面才对。
        var seenAt: Int? = nil

        var is4K: Bool { h >= 2000 || res.uppercased().contains("4K") }

        /// 这个文件是不是中字版（文件名优先，其次看它所在的目录）
        var isCN: Bool {
            CloudLibrary.cnScore(title: title, folder: folder) > 0
        }
    }

    /// 同一部片的另一个版本。只留播放和界面要用的几样，不重复存标题以外的噪音。
    struct NodeAlt: Codable, Hashable, Identifiable {
        var id: String          // pickcode
        var title: String
        var res: String
        var h: Int
        var cn: Bool
        var size: Int64
        /// 所在 115 目录的 cid（切到这个版本播时，同样要能找到同目录字幕）
        var cid: String? = nil

        init(id: String, title: String, res: String, h: Int, cn: Bool, size: Int64,
             cid: String? = nil) {
            self.id = id
            self.title = title
            self.res = res
            self.h = h
            self.cn = cn
            self.size = size
            self.cid = cid
        }

        // 老版本存下来的库里没有 alts，这里全部按「缺就取默认」解，别让整库读不出来
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? c.decode(String.self, forKey: .id)) ?? ""
            title = (try? c.decode(String.self, forKey: .title)) ?? ""
            res = (try? c.decode(String.self, forKey: .res)) ?? ""
            h = (try? c.decode(Int.self, forKey: .h)) ?? 0
            cn = (try? c.decode(Bool.self, forKey: .cn)) ?? false
            size = (try? c.decode(Int64.self, forKey: .size)) ?? 0
            cid = (try? c.decodeIfPresent(String.self, forKey: .cid)) ?? nil
        }
    }

    private let key = "nv.115.library.v2"
    private let stampKey = "nv.115.library.ts"
    private let catalogStampKey = "nv.115.catalog.ts"
    private let mountKey = "nv.115.mounts.v1"

    /// 一个挂载点 = 你 115 里挑中的一个文件夹。客户端只扫这些目录。
    struct MountPoint: Codable, Hashable, Identifiable {
        var cid: String          // 115 的目录 id（列目录时用 pickcode 当 cid）
        var name: String
        var src: String = ""     // Lada / LTX / 4K无码 / 留空按名字自动认
        var id: String { cid }
    }

    private(set) var mounts: [MountPoint] = []

    // MARK: - 清理（从库里移除的条目）

    /// 手动「从库里移除」的 pickcode。只是本机黑名单：网盘里的文件一个字节都不动，
    /// 重新扫盘也不会再冒出来；想找回来点一下「恢复」就全回来。
    private(set) var removed: Set<String> = []
    private let removedKey = "nv.115.removed.v1"

    /// 115 亲口回话说「文件不存在 / 已删除」的 pickcode。
    ///
    /// 对账靠的是「上一轮全量扫描的基准」，可实际用下来经常撞不上：
    /// 目录里的条目还在、只是文件被删了，扫盘照样列得到，对账就永远判「对得上」。
    /// 播放时 115 自己说「文件不存在」是最硬的证据，记在这儿，清理页能一键剔掉。
    private(set) var goneIDs: Set<String> = []
    private let goneKey = "nv.115.gone.v1"

    /// 最近一次「全量扫描」在网盘里真看到的 pickcode（对账用）
    private(set) var lastScanIDs: Set<String> = []
    private let lastScanKey = "nv.115.lastScanIDs.v1"
    private let lastScanFailKey = "nv.115.lastScanFail.v1"
    /// 上一轮有没有目录没列出来（有就不敢对账：列不出来 ≠ 网盘里没有）
    private(set) var lastScanHadFailure = false

    private(set) var nodes: [Node] = []
    private(set) var scanning = false
    var progressText: String = ""
    /// 最近一轮扫描新加进来多少部（界面用来提示「同步到 N 部新片」）
    private(set) var lastAdded = 0
    /// 最近一次真的扫过网盘的时间。落盘保存——别用 library.ts 那个时间戳，
    /// 那个每次保存片单都会刷新（改设置、重排都会），拿它判断会一直以为「刚扫过」。
    private let scanStampKey = "nv.115.scanAt"
    var lastScanAt: Date? {
        let t = UserDefaults.standard.double(forKey: scanStampKey)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    /// 记一笔「刚真扫过网盘」（只扫描结束时调，别的保存不碰它）
    private func markScannedNow() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: scanStampKey)
        CloudLibrary.diagLastScanAt = Date().timeIntervalSince1970
        CloudLibrary.diagLastScanText = CloudLibrary.textOf(CloudLibrary.lastScanStamp())
    }

    /// 4.463：给诊断报告用的扫盘状态快照。
    ///
    /// 为什么要有这一层：诊断报告的计算跑在 detached 任务里（`ZoneDiag.build` 是 nonisolated），
    /// 读不到 `CloudLibrary`（@MainActor）上的属性 —— 直接引用就是编译红：
    /// `main actor-isolated property 'nodes' can not be referenced from a nonisolated context`。
    /// 所以扫盘每动一下，顺手把几个数写进这几个 nonisolated 静态量，报告那边直接读。
    nonisolated(unsafe) static var diagLastScanText = "还没扫过"
    nonisolated(unsafe) static var diagLastScanAt: TimeInterval = 0
    nonisolated(unsafe) static var diagNodeCount = 0
    nonisolated(unsafe) static var diagScanning = false

    private static func lastScanStamp() -> TimeInterval {
        max(UserDefaults.standard.double(forKey: "nv.115.scanAt"),
            UserDefaults.standard.double(forKey: "nv.115.catalogAt"))
    }

    private static func textOf(_ t: TimeInterval) -> String {
        guard t > 0 else { return "还没扫过" }
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    private init() {
        load(); loadMounts(); pruneAutoMountedOnce(); loadRemoved(); loadGone(); loadLastScan()
    }

    /// 4.446：用户自己挂的那 9 个目录（他在「挂载 115 目录」页里点出来的就是这些）。
    ///
    /// 4.443 那次「目录映射重建」把这些之外、根目录里所有认得出分区的目录也**自动挂上了**
    /// （9 → 27），于是「115 库同步」变成扫 27 个目录，用户说的「就同步这几个文件夹」
    /// 根本没生效。这里一次性把挂载列表收回他自己那 9 个；之后不再自动加挂。
    /// 只跑一次（`nv.115.mounts.prune.v1`）：往后他手动挂新的，不会被这条再摘掉。
    private static let userMountNames: [String] = [
        "LTX与LADA无码破解合集",
        "电报卡卡欧美中文字幕视频",
        "Sophia Locke - PART 3",
        "Sophia Locke - PART 1+2 MegaPACK",
        "Sophia Locke_mylf_pack_4k",
        "Lada原档破解",
        "欧美4K中文",
        "历年欧美TVB4K中文精选合集",
        "2026欧美TVB4K合集"
    ]

    private func pruneAutoMountedOnce() {
        let flag = "nv.115.mounts.prune.v1"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        UserDefaults.standard.set(true, forKey: flag)
        guard !mounts.isEmpty else { return }
        let want = Set(Self.userMountNames)
        let kept = mounts.filter { want.contains($0.name) }
        // 一个都对不上就别动（名字全改过的情况），免得把人挂载清空
        guard !kept.isEmpty else { return }
        if kept.count != mounts.count {
            let dropped = mounts.count - kept.count
            mounts = kept
            saveMounts()
            NVTrace.note("mounts-prune · 挂载收回 \(kept.count) 个（摘掉自动多挂的 \(dropped) 个）")
        }
    }

    var count: Int {
        // 体检隐藏的 + 手动移除的都算出去；两边可能有交集，逐条数一遍才不会多减
        let hidden = hiddenIDs
        if hidden.isEmpty && removed.isEmpty { return nodes.count }
        return nodes.reduce(0) { $0 + ((hidden.contains($1.id) || removed.contains($1.id)) ? 0 : 1) }
    }

    /// 体检判定「播不了」的片自动从列表里剔掉，不给用户点到黑屏。
    /// 体检每轮会把上次判死的重验一遍，修好了会自己回到列表里。
    ///
    /// 保险：要是判死的超过全库四成，多半不是片子的问题（登录掉了 / 网络被挡 /
    /// 115 在限流），这时候一律不隐藏，宁可让用户自己点，也不能让整库变空。
    private var hiddenIDs: Set<String> {
        let doctor = CloudPlayDoctor.shared
        if doctor.checking { return [] }   // 体检进行中先照常显示，免得列表跳来跳去
        let bad = doctor.badIDs
        if bad.isEmpty || nodes.isEmpty { return bad }
        if bad.count * 10 > nodes.count * 4 { return [] }
        return bad
    }

    var hiddenCount: Int {
        let ids = hiddenIDs
        if ids.isEmpty { return 0 }
        return nodes.filter { ids.contains($0.id) }.count
    }

    /// 一次遍历把几个专区的数目一起算出来。
    /// 界面那一行要同时显示 7 个数，逐个调 count(for:) 等于把全库扫 7 遍，
    /// 现在这一行是「现读」而不是快照，隔几秒就要算一次，所以合成一次扫。
    func counts(for cats: [String]) -> [String: Int] {
        let hidden = hiddenIDs
        var out: [String: Int] = [:]
        for c in cats { out[c] = 0 }
        for n in nodes where out[n.cat] != nil {
            if hidden.contains(n.id) || removed.contains(n.id) { continue }
            out[n.cat, default: 0] += 1
        }
        return out
    }

    // MARK: - 缓存

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: key) else { return }
        if let list = try? JSONDecoder().decode([Node].self, from: data) {
            nodes = list
            loadGen &+= 1
            refreshCodes()
            mergeWesternOnce()
            fixEutvbPackOnce()
            fixWeeklyLooseOnce()
            dropFragmentNodesOnce()
        }
    }

    /// 2026-12：周更目录这次没找到时，扫盘会退回「云下载 / 最近接收」兜底，
    /// 老版本把那批片的 folder 记成了「2026欧美TVB4K合集」这个**它们并不在里面**的目录名。
    /// 结果 `isWeeklyFolder(folder)` 成立 → 打上周更标 → 「欧美TVB」区无条件收下，
    /// 满屏都是国产 TS 剧集（`01人鬼情` / `02不准吸烟` / `03变异的火种`）。
    ///
    /// 扫盘那边已经改成照实记目录名、并且只收认得出厂牌的片；这里把老库里已经被写错的
    /// 那一批就地纠正，用户不用重扫网盘就能看到「欧美TVB」区干净了。
    /// 只动「folder 是周更目录名、但片名一看就是中文原盘」的那些，真周更目录里的片一个不碰。
    private func fixWeeklyLooseOnce() {
        // v2（4.408）：判定换成去噪版，`www.98T.la@01人鬼情…` 这类也认得出。
        // 另外 v1 有两处毛病，用户那边看到的就是「装了新版还是老样子」：
        //   ① 旗号是**先置位再判库空**，第一次启动要是在库还没加载完的时候跑到，
        //      这一轮什么都没修，旗号却已经记下了，以后永远不再跑；
        //   ② 判不出来的（带拉丁前缀的那批）本来就没被清 —— 这正是那屏国产剧集。
        let flag = "nv.115.weeklyLoose.v2"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        guard !nodes.isEmpty else { return }
        UserDefaults.standard.set(true, forKey: flag)
        var changed = 0
        for i in nodes.indices {
            let n = nodes[i]
            guard CloudLibrary.isWeeklyFolder(n.folder),
                  CloudLibrary.isChineseNativeName(n.title) else { continue }
            var v = n
            // 它真实的目录是「云下载 / 最近接收」这一层，但具体是哪个已经不知道了 ——
            // 留空比留一个错的强：空目录名不会被任何专区当成来源。
            v.folder = ""
            v.cat = CloudLibrary.zone(src: v.src, h: v.h, res: v.res)
            nodes[i] = v
            changed += 1
        }
        guard changed > 0 else { return }
        NVTrace.note("纠正被记成周更目录的中文原盘 \(changed) 条")
        save()
        loadGen &+= 1
    }

    /// 2026-11-25：老库里把「被切成几段的视频」当成片子收进来了（`01.ts`、`02.ts`、
    /// `01 + 02` 那一排）。扫盘那边已经改成不再收，老库这里一次性清掉，
    /// 不用重扫网盘。只认「名字里只有卷标数字 / cd1 part2」这种，正常片名一个不动。
    private func dropFragmentNodesOnce() {
        // v2（4.408）：认法里加了带分隔符的卷标（`01+02` / `1-2` / `01_02`），
        // 旗号跟着抬 —— 不抬的话老库里那条 `01+02` 永远留着（用户截图中间那张）。
        let flag = "nv.115.fragments.v2"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        UserDefaults.standard.set(true, forKey: flag)
        guard !nodes.isEmpty else { return }
        let before = nodes.count
        nodes.removeAll { node in
            // 老库里有的存着带扩展名的原文件名（`01.ts`），有的存清过扩展名的标题（`01`）。
            // 不带扩展名的那种，补一个 `.ts` 再认一遍，才能连 `0102`、`cd1` 一起认出来。
            if Cloud115.isFragmentName(node.title) { return true }
            if Cloud115.isFragmentName(node.title + ".ts") { return true }
            return false
        }
        guard nodes.count != before else { return }
        NVTrace.note("清掉分段条目 \(before - nodes.count) 条")
        save()
    }

    /// 2026-11-25：中文合集那一格的认法改过。
    ///
    /// 以前只要目录名里带「合集 / 精选」就算中文合集，把周更自动下载的落地目录
    /// 「2026欧美TVB4K合集」也吸了进去——那批普通欧美片整批挂到「欧美TVB中文合集」，
    /// 欧美TVB 区反倒少了几部。这里把误收的按目录名退回去，不用重扫网盘。
    private func fixEutvbPackOnce() {
        let flag = "nv.115.eutvbPack.v3"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        UserDefaults.standard.set(true, forKey: flag)
        guard !nodes.isEmpty else { return }
        var changed = 0
        for i in nodes.indices where nodes[i].cat == CloudLibrary.eutvbPackCat {
            // 目录名还认得出是中文合集（tvb + 中文/中字）就留着
            if CloudLibrary.isEutvbPack(nodes[i].folder) { continue }
            var v = nodes[i]
            v.cat = CloudLibrary.zone(src: v.src, h: v.h, res: v.res)
            nodes[i] = v
            changed += 1
        }
        guard changed > 0 else { return }
        nodes = CloudLibrary.reconcile(nodes, preferCN: CloudLibrary.preferCN)
        save()
    }

    /// 老库一次性补做欧美片去重：以前没有这条规则，同一部片的 4K / 1080P
    /// 在库里是两条。这里直接合掉，不用等下次扫网盘。只做一次。
    private func mergeWesternOnce() {
        // v2：合并规则改过（按日期分桶 + 小站厂牌），老库要按新规则重跑一遍
        let flag = "nv.115.westMerge.v2"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        guard !nodes.isEmpty else { return }
        let merged = CloudLibrary.mergeWestern(nodes)
        UserDefaults.standard.set(true, forKey: flag)
        guard merged.count != nodes.count else { return }
        nodes = merged
        save()
    }

    /// 老版本存下来的番号是按旧规则认的（`HHD-800` / `IPX-32710` 这种），
    /// 升级后按新规则从标题重算一遍——番号对了，免登录索引、按番号找字幕、
    /// 搜番号才都跟着对。
    ///
    /// 2026-11-26 起「空值也覆盖」：新规则认不出来，说明原来那个是假的
    /// （`TIME-1080`、`BTS-1080` 这些英文词 + 分辨率凑出来的），留着它比没有更糟——
    /// 卡片照样写、封面照样按它去对，对不上就是一张黑卡。
    private func refreshCodes() {
        // 这条以前是每次启动都跑一遍：八千多条 × 每条七八条正则，全压在主线程上，
        // 一开 App 先卡一下，机型越满越明显。规则版本记个号，跑过一次就不再跑。
        // 2026-11-26：规则又改了（FC2 的 PPV 号码被截成 5 位、SONE/SSIS 补零没归一）。
        // 这个旗号以前是写死的一次性开关，规则升级却没跟着抬 —— 老库里那些错番号
        // 就永远留着，卡上写得出来、封面按它去对又对不上。
        // 现在旗号跟着 JavCode.rulesVersion 走：规则一动，老库自动重算一遍。
        let flag = "nv.115.codeRules.\(JavCode.rulesVersion)"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }

        let snapshot = nodes
        // 4.417：**先判库空，再置旗号**。
        // 老写法是先 `set(true)` 再 `guard !snapshot.isEmpty`，一旦这次启动撞在
        // 「库还没从磁盘加载完」的那一刻，旗号已经记下了、这一轮却什么都没修，
        // 以后永远不再跑 —— 用户那边「规则改了番号还是空」有一半是它。
        guard !snapshot.isEmpty else { return }
        UserDefaults.standard.set(true, forKey: flag)   // 记在这儿，并发进来也只会跑一遍
        // 这两个值在后台线程读不到 @MainActor 的东西，先在这儿取好带过去
        let preferCN = CloudLibrary.preferCN
        let gen = loadGen
        DispatchQueue.global(qos: .utility).async {
            var out = snapshot
            var changed = false
            for i in out.indices {
                let fresh = JavCode.extract(from: out[i].title)
                // 关键：**空值也要覆盖**。v5 那个假番号（`TIME-1080`）在新规则下认不出来，
                // 以前这里 `guard !fresh.isEmpty` 直接跳过，假番号就一直留在库里，
                // 卡片上照样写着它、封面照样按它去对，用户看到的就是「改了规则也没用」。
                guard fresh != out[i].code else { continue }
                out[i].code = fresh
                changed = true
            }
            guard changed else { return }
            // 番号变了等于身份变了，重新合并一次，别让同一部片留两条
            let merged = CloudLibrary.reconcile(out, preferCN: preferCN)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.loadGen == gen else { return }
                guard self.nodes.count == snapshot.count,
                      self.nodes.first?.id == snapshot.first?.id,
                      self.nodes.last?.id == snapshot.last?.id else { return }
                self.nodes = merged
                self.save()
                NVTrace.note("番号按 \(JavCode.rulesVersion) 重算完 · \(merged.count) 条")
            }
        }
    }

    /// 落盘（编码挪到后台）。
    ///
    /// 4.437：两万四千条编成 JSON 一两秒，原来全在主线程上；扫盘每扫完一个目录就存一次，
    /// 主线程连着被按住 → 看门狗拉闸 → 后面的目录整轮跳过（新片进不来）。
    /// 现在主线程只拍一张快照，编码和写盘交给串行队列，并且只写最新那一版，
    /// 免得旧快照后写完把新的盖回去。
    private func save() {
        dataRev &+= 1
        CloudLibrary.enqueueSave(SaveJob(key: key, stamp: stampKey, nodes: nodes))
    }

    /// 一次落盘任务。
    private struct SaveJob {
        let key: String
        let stamp: String
        let nodes: [Node]
    }

    private static let saveJobLock = NSLock()
    private static var pendingSave: SaveJob?
    private static var savingUp = false

    /// 把「要落盘的那一版」交出去 —— **合并写**，队列里永远只留最新这一份。
    ///
    /// ⚠️ 4.437.3：4.437 把编码挪到后台之后，扫盘那节奏是「每扫完一个目录存一次」
    /// 加上「每两秒补存一次」，两万四千条的 JSON 一次一两秒，排进来的活儿越积越多。
    /// 串行队列一直堵着，而它和开机读厂牌缓存 / 位表用的是同一个 UserDefaults，
    /// 读盘被这一串写堵死：模拟器上新版就是「等读盘超时 2.0s」，
    /// 接着预热一张位都建不出来（1432 条库、60 秒 0 行，11 个专区全空）。
    /// 现在中间不管叫多少次，队列里只留最新那版，写完再取一次就收工。
    private static func enqueueSave(_ job: SaveJob) {
        saveJobLock.lock()
        pendingSave = job
        if savingUp { saveJobLock.unlock(); return }
        savingUp = true
        saveJobLock.unlock()
        nvCloudSaveQueue.async { drainSaves() }
    }

    private static func drainSaves() {
        while true {
            saveJobLock.lock()
            guard let job = pendingSave else {
                savingUp = false
                saveJobLock.unlock()
                return
            }
            pendingSave = nil
            saveJobLock.unlock()
            if let data = try? JSONEncoder().encode(job.nodes) {
                UserDefaults.standard.set(data, forKey: job.key)
            }
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: job.stamp)
        }
    }

    /// 快照序号（只在主线程读写）
    private static var saveSeq = 0

    // MARK: - 片单缓存（列表不重算）

    /// 片库内容一动就 +1：扫完、去重、改了中字优先、移出/恢复、体检更新…
    /// `videoItems` 之前是每来一次就现场把八千多条全转一遍（每条还要跑番号、
    /// 中字识别、免登录查询），而进一次 115 库页会连着转三遍——这就是那一顿卡。
    private var dataRev = 0
    /// 片库内容动了多少版（主库重建签名要用：只改字段不增条数时也得重建）
    var dataRevision: Int { dataRev }
    private var itemsRev = -1
    private var itemsCache: [VideoItem] = []
    /// 每次从磁盘载入片库 +1：后台算完番号回来时用它核对「这期间片库没被换过」
    private var loadGen = 0

    /// 影响片单结果的全部输入，任何一个变了才重算
    private var itemsSignature: Int {
        var h = Hasher()
        h.combine(dataRev)
        h.combine(nodes.count)
        h.combine(removed.count)
        h.combine(hiddenIDs.count)
        h.combine(CloudPlayDoctor.shared.checking)
        h.combine(CloudLibrary.preferCN)
        h.combine(CloudLibrary.preferDirect115)
        h.combine(Cloud115.shared.isLoggedIn)
        h.combine(FreeSource.shared.rev)
        return h.finalize()
    }

    // MARK: - 挂载点（纯客户端）

    private func loadMounts() {
        guard let data = UserDefaults.standard.data(forKey: mountKey) else { return }
        if let list = try? JSONDecoder().decode([MountPoint].self, from: data) {
            mounts = list
        }
    }

    private func saveMounts() {
        if let data = try? JSONEncoder().encode(mounts) {
            UserDefaults.standard.set(data, forKey: mountKey)
        }
    }

    var hasMounts: Bool { !mounts.isEmpty }

    /// 4.443：「目录 → 专区」映射最近一次重建的时刻。
    nonisolated(unsafe) static var lastFolderMapAt = Date.distantPast
    /// 4.443：最近一次重建的结论（诊断里直接读：哪几个目录认出来了、哪几个没认出来）。
    nonisolated(unsafe) static var folderMapLog = ""

    /// 把「115 目录 → 客户端专区」整套映射**按网盘里的真实目录重新认一遍**。
    ///
    /// 为什么需要：挂载表是存在本机的，目录一改名、一转存、一新建，旧表就对不上了。
    /// 对不上时 `plan(for:)` 认不出这个目录 → 扫盘直接跳过 → 新片永远进不了专区，
    /// 界面上只会写「可能改名或挪了位置」。用户的口径是「感觉以前的设置现在都不扫描了」，
    /// 说的就是这件事。
    ///
    /// 现在每 6 小时（以及每次手动同步前）列一次根目录，把能认出专区的目录
    /// 按真实 cid 补回/更正进挂载表；认不出的只记一笔，不硬塞。
    /// - Returns: 这一轮认出来并写进挂载表的目录数
    @discardableResult
    func rebuildFolderMap(reason: String = "") async -> Int {
        guard Cloud115.shared.isLoggedIn else {
            CloudLibrary.folderMapLog = "115 没登录态，没重建"
            return 0
        }
        guard let root = try? await Cloud115.shared.listFolder(cid: "0") else {
            CloudLibrary.folderMapLog = "根目录这次没列出来，映射没动"
            return 0
        }
        var recognized: [String] = []
        var unknown: [String] = []
        var fixed = 0
        var renamed = 0
        var unmounted = 0
        // 4.449：**「认出但没挂」要单独点名。**
        // 报告里原来只写「没挂的 28」，用户看不出这 28 个是些什么目录 ——
        // 其中一批正是日系无码 / 破解 / 原档（神木丽无码破解合集、HEYZO 无码合集、
        // 无码流出、FC2 精选…）。它们认得出、但没挂 → 扫盘不扫 → 「无码破解」区一直没片，
        // 而界面上没有任何一行提示这件事。
        // 现在把这批目录带着「挂了会进哪个区」一起写出来，用户自己在挂载页勾一下就行。
        var unmountedList: [String] = []
        for f in root.folders where !f.name.isEmpty {
            guard let p = CloudLibrary.plan(for: f.name) else {
                unknown.append(f.name)
                continue
            }
            recognized.append("\(f.name)→\(p.zone)")
            // 4.454：**比对名字要规范化，命中了还要把名字改回来。**
            //
            // 用户报告里那句「没挂的 28」里，混着这一轮明明扫过的目录
            // （LTX与LADA无码破解合集 / 2026欧美TVB4K合集 / 历年欧美TVB4K中文精选合集…）。
            // 根子是这里用 `$0.name == f.name` 死比：挂载表里存的是当初勾选时的名字，
            // 网盘那边多了个空格、全角空格、大小写或括号写法变了，就再也对不上 →
            // ①每次都被算成「没挂」；②挂载表里的名字永远纠不回来，
            // 而 `scanOneFolder` 又是拿这个名字去找目录的 → 补扫一路找不到。
            // 现在按 cid / 规范化名字两种方式认，命中就把 cid 和名字都改成网盘里的真名。
            let idx = mounts.firstIndex { m in
                m.cid == f.pickcode
                    || CloudLibrary.sameFolderName(m.name, f.name)
            }
            if let i = idx {
                if mounts[i].cid != f.pickcode {
                    mounts[i].cid = f.pickcode      // 目录 id 变了：按真实的改回来
                    fixed += 1
                }
                if mounts[i].name != f.name {
                    mounts[i].name = f.name         // 4.454：名字也纠回来（补扫靠它找目录）
                    renamed += 1
                }
            } else {
                // 4.446：**认出来不代表要挂。**
                //
                // 4.443 这里原来是 mounts.append —— 根目录里只要名字认得出分区就自动挂上，
                // 用户自己只挂了 9 个目录，一扫就被加成 27 个，扫盘时间翻三倍，
                // 而他的口径一直是「115 库就同步我挂的这几个文件夹」。
                // 现在只更正已挂目录的 cid，不再自己加；要扫哪个由用户自己挂。
                unmounted += 1
                unmountedList.append("\(f.name)→\(p.zone)")
            }
        }
        if fixed > 0 || renamed > 0 { saveMounts() }
        CloudLibrary.lastFolderMapAt = Date()
        // 拼字符串也拆成几段：一整条长表达式编译器会 type-check 超时（4.443.0 就栽在这）。
        var log = reason.isEmpty ? "" : (reason + " · ")
        log += "认出 \(recognized.count) 个目录 · 更正 \(fixed)"
        if renamed > 0 { log += " · 名字纠正 \(renamed)" }
        log += " · 没挂的 \(unmounted)（扫盘只扫已挂的）"
        if !recognized.isEmpty {
            log += "：「"
            log += recognized.joined(separator: "」「")
            log += "」"
        }
        if !unmountedList.isEmpty {
            log += " · 认出但没挂的 \(unmountedList.count) 个（扫盘只扫已挂的；要扫哪个自己去挂载页勾）：「"
            log += unmountedList.prefix(24).joined(separator: "」「")
            if unmountedList.count > 24 { log += "」…等 \(unmountedList.count) 个" }
            log += "」"
        }
        if !unknown.isEmpty {
            log += " · 认不出、没挂的 \(unknown.count) 个：「"
            log += unknown.prefix(40).joined(separator: "」「")
            if unknown.count > 40 { log += "」…等 \(unknown.count) 个" }
            log += "」"
        }
        CloudLibrary.folderMapLog = log
        NVTrace.note("folder-map · \(CloudLibrary.folderMapLog)")
        return recognized.count
    }

    /// 挂一个 115 目录。已经在挂载列表里就只更新名字。
    func mount(cid: String, name: String) {
        guard !cid.isEmpty else { return }
        if let i = mounts.firstIndex(where: { $0.cid == cid }) {
            mounts[i].name = name
        } else {
            // src 只用来在「挂载目录」页上给人看一行说明：4.410 起归区由
            // plan(for:) 按目录名定，不再用这个字段。合集目录的 src 是 "MIX"，
            // 直接显示出去像乱码 —— 一律留空，界面写「自动归类」。
            mounts.append(MountPoint(cid: cid, name: name, src: ""))
        }
        saveMounts()
    }

    func unmount(cid: String) {
        mounts.removeAll { $0.cid == cid }
        saveMounts()
    }

    func isMounted(cid: String) -> Bool {
        mounts.contains { $0.cid == cid }
    }

    /// 卸掉挂载点后，把只属于它、又不是挂载目录外扫来的片子清掉？
    /// 不清——片子本身还在你网盘里，留着不会少块肉，重扫时自然会被覆盖。
    var mountText: String {
        mounts.isEmpty ? "没设挂载，按库里常见的几个目录名自动扫"
                       : "已挂载 \(mounts.count) 个目录"
    }

    var lastScanText: String {
        let t = max(UserDefaults.standard.double(forKey: stampKey),
                    UserDefaults.standard.double(forKey: catalogStampKey))
        guard t > 0 else { return "还没扫过" }
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    /// 包内分辨率缓存什么时候并进来的
    private var catalogStamp: Double {
        UserDefaults.standard.double(forKey: catalogStampKey)
    }

    /// 多久没跟网盘对一遍了。
    ///
    /// 4.463：5 分钟 → 30 分钟。
    /// 5 分钟的意思等于「差不多每次回前台都要扫一遍」，而扫一轮是 9 个目录、
    /// 每个目录最多 75 秒，串起来就是十分钟 —— 这就是「打开就卡住十分钟」。
    private static let autoScanGap: TimeInterval = 30 * 60

    /// 该不该自动对一遍网盘
    var needsAutoScan: Bool {
        // 4.463：**开机头 90 秒一律不自动扫网盘。**
        //
        // 扫盘本来挂在「冷启动 20 秒 / 25 秒」和「每次回前台」两处，
        // 而一轮扫盘是 9 个已挂目录 × 每个最多 75 秒的逐层翻 —
        // 用户看到的就是「打开就卡住十分钟、手划不动」，而且每个旧版都这样。
        // 现在开机和回前台都不自动扫：进「115 库」页、进对应专区、或手动点同步才扫。
        if HeavyGuard.bootAge < 90 { return false }
        if nodes.isEmpty { return true }
        guard let at = lastScanAt else { return true }
        return Date().timeIntervalSince(at) > CloudLibrary.autoScanGap
    }

    /// 只入档、不补分辨率的那种快扫（进 115 库页时用）
    ///
    /// 4.463：**自动路径（回前台 / 开机）一律不整盘扫。**
    /// 一轮扫盘是 9 个已挂目录 × 每个最多 75 秒，串起来十分钟；
    /// 它以前挂在开机和每次回前台，用户看到的就是「打开就卡住十分钟」。
    /// 现在只有「用户就在 115 库页 / 刚点同步 / 刚登录」这种 interactive 路径才扫。
    func quickSyncIfStale(interactive: Bool = false) async {
        guard Cloud115.shared.isLoggedIn else { return }
        guard interactive else {
            NVTrace.note("auto-scan-skip · 回前台 / 开机不自动整盘扫（进「115 库」页或点同步才扫）")
            return
        }
        guard needsAutoScan else { return }
        _ = await scan(quick: true)
    }

    /// 启动时先把片单装上——**这一步不看有没有登 115**。
    /// 包里自带那份 1461 部的清单（逐部探过真分辨率），装上就该能看，
    /// 以前它被挂在「扫描」里、而扫描要求已登录，登录一过期整个 115 区就全空了。
    func bootstrap() async {
        if !nodes.isEmpty && Date().timeIntervalSince1970 - catalogStamp < 6 * 3600 { return }
        progressText = "正在载入片单…"
        _ = await mergeCatalog()
        // 包里已经不带 115 清单了：装好第一次打开，115 那几个区要先扫一次网盘才会出。
        if nodes.isEmpty {
            progressText = "还没有片单 · 到「115 库」登录后扫一次网盘"
        } else {
            progressText = "片单 \(count) 部（本机缓存，扫网盘后以你的网盘为准）"
        }
    }

    /// 片单里一共有多少部（给界面显示用，跟登录无关）
    var catalogOnlyText: String {
        nodes.isEmpty ? "还没有片单" : "片单 \(count) 部（本地缓存，扫网盘后以你的网盘为准）"
    }

    func clear() {
        nodes = []
        itemsRev = -1
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: stampKey)
        UserDefaults.standard.removeObject(forKey: catalogStampKey)
    }

    // MARK: - 清理：移除 / 恢复 / 分区清 / 对账

    private func loadRemoved() {
        if let list = UserDefaults.standard.array(forKey: removedKey) as? [String] {
            removed = Set(list)
        }
    }

    private func saveRemoved() {
        UserDefaults.standard.set(Array(removed), forKey: removedKey)
        dataRev &+= 1
    }

    private func loadGone() {
        if let list = UserDefaults.standard.array(forKey: goneKey) as? [String] {
            goneIDs = Set(list)
        }
    }

    private func saveGone() {
        UserDefaults.standard.set(Array(goneIDs), forKey: goneKey)
        dataRev &+= 1
    }

    private func loadLastScan() {
        if let list = UserDefaults.standard.array(forKey: lastScanKey) as? [String] {
            lastScanIDs = Set(list)
        }
        lastScanHadFailure = UserDefaults.standard.bool(forKey: lastScanFailKey)
    }

    private func saveLastScan() {
        // 只留库里真有的那些，别让这份基准无限长
        let known = Set(nodes.map { $0.id })
        UserDefaults.standard.set(Array(lastScanIDs.filter { known.contains($0) }), forKey: lastScanKey)
        UserDefaults.standard.set(lastScanHadFailure, forKey: lastScanFailKey)
    }

    /// 115 说这部文件没了（播放时问出来的）。记一笔，清理页能一键剔掉。
    func markGone(_ pickcode: String) {
        guard !pickcode.isEmpty, !goneIDs.contains(pickcode) else { return }
        goneIDs.insert(pickcode)
        saveGone()
    }

    /// 取流成功了：之前记的「已删」作废（文件又回来了 / 之前是误判）
    func clearGone(_ pickcode: String) {
        guard goneIDs.contains(pickcode) else { return }
        goneIDs.remove(pickcode)
        saveGone()
    }

    /// 片库里有多少条是 115 亲口说「没了」的
    var goneInLibrary: Int {
        goneIDs.isEmpty ? 0 : nodes.reduce(0) { $0 + (goneIDs.contains($1.id) ? 1 : 0) }
    }

    /// 把「115 说没了」的那批从片单里剔掉
    @discardableResult
    func removeGoneFromLibrary() -> Int {
        let ids = nodes.reduce(into: [String]()) { acc, n in
            if goneIDs.contains(n.id) && !removed.contains(n.id) { acc.append(n.id) }
        }
        let n = remove(ids: ids)
        if n > 0 {
            goneIDs.subtract(ids)
            saveGone()
        }
        return n
    }

    /// 库里现在还剩多少条被移出去的（界面上那行「已移除 N 部」用它）
    var removedInLibrary: Int {
        removed.isEmpty ? 0 : nodes.reduce(0) { $0 + (removed.contains($1.id) ? 1 : 0) }
    }

    /// 从库里移除几条（网盘文件一个字节都不动）。
    /// 移除的记在本机黑名单里，重新扫盘也不会再冒出来；恢复点一下就全回来。
    @discardableResult
    func remove(ids: [String]) -> Int {
        var n = 0
        for id in ids where !removed.contains(id) {
            removed.insert(id)
            n += 1
        }
        if n > 0 { saveRemoved() }
        return n
    }

    @discardableResult
    func remove(_ node: Node) -> Int { remove(ids: [node.id]) }

    /// 按专区整片清：把这一格现有的条目全移出库（同样是本机黑名单，能恢复）
    @discardableResult
    func removeCategory(_ cat: String) -> Int {
        remove(ids: nodes.filter { $0.cat == cat && !removed.contains($0.id) }.map { $0.id })
    }

    /// 某个专区现在还有多少条（不算已移除的）
    func visibleCount(inCategory cat: String) -> Int {
        nodes.reduce(0) { $0 + (($1.cat == cat && !removed.contains($1.id)) ? 1 : 0) }
    }

    /// 「已移除 N 部 · 点这里恢复」那一下
    @discardableResult
    func restoreAllRemoved() -> Int {
        let n = removed.count
        guard n > 0 else { return 0 }
        removed.removeAll()
        saveRemoved()
        return n
    }

    struct SweepResult {
        var missing = 0        // 网盘里没看到的条数
        var applied = 0        // 真移出库的条数
        var message = ""
        var canForce = false   // 超过保险线：要用户再点一次才动手
    }

    /// 对账：把「上一轮全量扫描在网盘里没看到」的条目移出库。
    ///
    /// 两条保险，宁可不动手也不乱剔：
    /// 1. 上一轮有目录没列出来 → 直接不干（列不出来 ≠ 网盘里没有了）
    /// 2. 要剔的超过全库一成 → 只报数，等你自己再点一次确认
    func reconcileWithDisk(force: Bool = false) -> SweepResult {
        var r = SweepResult()
        guard !lastScanIDs.isEmpty else {
            r.message = "先点一次「同步片库」整轮扫一遍，再来对账"
            return r
        }
        if lastScanHadFailure {
            r.message = "上一轮有目录没列出来，这轮不对账（列不出来不等于网盘里删了）。下次同步成功后再试。"
            return r
        }
        let missing = nodes.filter { !removed.contains($0.id) && !lastScanIDs.contains($0.id) }.map { $0.id }
        r.missing = missing.count
        guard !missing.isEmpty else {
            // 以前这里只说一句「对得上」，看着像没干活。把两边的数摆出来，
            // 就能一眼看出是「真对得上」还是「基准压根没更新」
            r.message = "跟网盘对得上（库里 \(nodes.count) 部 / 上一轮网盘看到 \(lastScanIDs.count) 部），没有要清掉的。"
                + (goneInLibrary > 0 ? "另外有 \(goneInLibrary) 部 115 亲口说文件没了，在上面那条里清。" : "")
            return r
        }
        let threshold = max(12, nodes.count / 10)
        if missing.count > threshold && !force {
            r.canForce = true
            r.message = "疑似 \(missing.count) 部对不上，超过全库一成，先没动手。确认网盘里确实删了，再点「确认清掉」。"
            return r
        }
        r.applied = remove(ids: missing)
        r.message = "已从库里移除 \(r.applied) 部（网盘文件没动，点「恢复」随时回来）"
        return r
    }

    // MARK: - 归类

    /// 目录名 → 来源。有码的、欧美的这里一律不收。
    ///
    /// 国产单独认一条路：以前这里把它当「不收」直接扔了，
    /// 国产专区永远拿不到任何条目（标签里根本没有「国产」这两个字）。
    /// 一个网盘目录 → 主屏上的一个分区。
    ///
    /// 4.410：用户的口径是「115 库扫的每个目录都得对应一个分区」。
    /// 以前是「名字能认出什么就算什么，认不出的整块当日本无码」，
    /// 于是「国产原版 TS」「G」「云下载」这些**没有分区**的目录也被整块扫进来
    /// （他机器上是 国产 3107 + 其它 14766），115 库里一半是这些永远没地方显示的条目，
    /// 顺带还多打几百次 115 接口、多占几十分钟扫描。
    ///
    /// 现在只有这张表里的目录会被扫；表里没有的目录一律不扫。
    /// `src` 是给「按来源归区」用的；合集目录（LTX 与 LADA 混放）用 `mixSrc`，逐条判。
    struct FolderPlan {
        let cat: String     // 内部归类键（115·LTX / 115·LTX&LADA合集 …）
        let src: String     // LTX / Lada / 欧美 / mixSrc
        let zone: String    // 主屏那一格叫什么（给人看，诊断和状态行里用）
    }

    /// 合集目录（LTX 与 LADA 混放）：来源按每一条自己的名字判
    static let mixSrc = "MIX"

    /// 4.454：目录名规范化 —— 只为了**判断"是不是同一个目录"**，不改显示。
    ///
    /// 起因：诊断里"没挂的 28"混进了这一轮明明扫过的目录。挂载表存的是当初勾选时的名字，
    /// 网盘那边多一个空格 / 全角空格 / 大小写或括号写法一变，精确比对就永远对不上：
    /// ①每次都被算成"没挂"；②挂载表名字永远纠不回来，而补扫正是拿这个名字去 115 找目录。
    /// 这里统一干掉空白、把全角标点折成半角、破折号统一成 '-'，再比。
    static func normalizedFolderName(_ s: String) -> String {
        var out = ""
        for ch in s.lowercased() {
            if ch.isWhitespace || ch == "\u{3000}" { continue }
            switch ch {
            case "（": out.append("(")
            case "）": out.append(")")
            case "【": out.append("[")
            case "】": out.append("]")
            case "＆": out.append("&")
            case "／": out.append("/")
            case "＿": out.append("_")
            case "－", "—", "–", "−", "‐", "‑": out.append("-")
            case "＋": out.append("+")
            case "：": out.append(":")
            default: out.append(ch)
            }
        }
        return out
    }

    static func sameFolderName(_ a: String, _ b: String) -> Bool {
        normalizedFolderName(a) == normalizedFolderName(b)
    }

    /// 目录名 → 分区。顺序就是优先级，合集要排在 LTX 前面
    /// （「LTXDA 合集」里带 ltx，先判 ltx 的话整块会被当成 LTX 区）。
    static func plan(for folder: String) -> FolderPlan? {
        let f = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !f.isEmpty else { return nil }
        let s = f.lowercased()
        // 卡卡 / 欧美TVB 中文合集 / LTXDA 合集：整块目录镜像成一格
        if isKakaSeries(f) {
            return FolderPlan(cat: kakaCat, src: "欧美", zone: "卡卡欧美中文字幕")
        }
        if isEutvbPack(f) {
            return FolderPlan(cat: eutvbPackCat, src: "欧美", zone: "欧美TVB 中文合集")
        }
        if isLtxLadaPack(f) {
            return FolderPlan(cat: packCat, src: mixSrc, zone: "LTXDA 合集")
        }
        // 周更落地目录（2026欧美TVB4K合集）：喂「欧美TVB」那一格
        if isWeeklyFolder(f) {
            return FolderPlan(cat: "115·欧美", src: "欧美", zone: "欧美TVB")
        }
        // 索菲娅本人的目录：她的片归欧美那一路，专区自己按名字认
        if isSophiaFolder(f) {
            return FolderPlan(cat: "115·欧美", src: "欧美", zone: "Sophia Locke")
        }
        // 「有码破解合集」是 LTX 那批（原来有码、被破解成无码），不能当有码丢掉
        if s.contains("有码破解") {
            return FolderPlan(cat: "115·LTX", src: "LTX", zone: "LTX 无码破解")
        }
        // 只有一个 LTX：名字里带 ltx 的才是。以前把 jasna 也塞进 LTX，
        // 结果 Jasna 那批被算进了 LTX 专区。
        if s.contains("ltx") {
            return FolderPlan(cat: "115·LTX", src: "LTX", zone: "LTX 无码破解")
        }
        // Jasna / Lada 都是非 LTX 那一路的破解组，归同一个池子（主屏统一进 Jasna 区）
        if s.contains("jasna") || s.contains("jansa") || s.contains("lada") {
            return FolderPlan(cat: "115·Lada", src: "Lada", zone: "Jasna 无码破解")
        }
        if s.contains("4k无码") || s.contains("4k 无码") || s.contains("4k破解") || s.contains("无码4k") {
            return FolderPlan(cat: "115·4K无码", src: "日本无码", zone: "4K 无码")
        }
        // 欧美目录（`欧美系列4K…` / `欧美4K中文`）：喂「欧美TVB」那一格
        if WesternScene.westernFolder(f) {
            return FolderPlan(cat: "115·欧美", src: "欧美", zone: "欧美TVB")
        }
        // 4.445：日系无码 / 破解那一路的落地目录。
        //
        // 用户 115 里这类目录名五花八门：「神木丽无码破解合集」「HEYZO 无码合集」「日本无码」
        // 「无码流出」「MDON系列 4K原档合集」「JUX_766 原盘」…… 以前 `plan` 一条都认不出
        // （只认 ltx / jasna / lada / 4k无码 / 有码破解）。**认不出 = 这个目录整个不扫**，
        // 里面的片永远进不了任何专区 —— 用户报的「115 库对应专区文件夹全都重新设置、
        // 新片子进不去对应专区」，大头就是这一批（他那份诊断里认不出的是 658 个目录）。
        if isJapaneseRawFolder(f) {
            return FolderPlan(cat: "115·无码破解", src: "日本无码", zone: "无码破解")
        }
        // 名字里带「国产 / 大陆 / 国内」的目录：首页早把国产那一格撤了，
        // 扫进来没有任何地方显示（以前就是这一条，让他 115 库里堆了三千多条国产）。
        // 和「认不出的目录」一样处理：不扫。
        return nil
    }

    /// 日系无码 / 破解那一路的落地目录（用户网盘里这类目录名很不统一）。
    ///
    /// 判据是「宁可漏、不许误收」：剧集 / 动画 / 游戏 / 纪录片 / 教程这些目录名里
    /// 也会出现「原盘」「合集」，收进来就是几千条杂物，把预热和扫盘一起拖死。
    /// 所以先排掉这些，再只认明确的日系信号。
    nonisolated static func isJapaneseRawFolder(_ name: String) -> Bool {
        let s = name.lowercased().replacingOccurrences(of: " ", with: "")
        for bad in ["电视剧", "剧集", "连戏剧", "港剧", "粤语", "综艺", "动画", "动漫",
                    "剧场版", "游戏", "模拟器", "rom", "纪录片", "有声", "评书", "漫画",
                    "教材", "中医", "课程", "教程", "演唱会", "短剧", "电影"] {
            if s.contains(bad) { return false }
        }
        // 国产那一路不是日系无码（首页也没有国产格，收进来没地方显示）
        for cn in ["国产", "大陆", "国内", "麻豆", "91", "探花", "约炮", "抖音", "快手", "电报"] {
            if s.contains(cn) { return false }
        }
        for key in ["无码", "無碼", "破解", "流出", "fc2", "heyzo", "carib", "1pondo",
                    "10musume", "东京热", "一本道", "加勒比"] {
            if s.contains(key) { return true }
        }
        // 「原档 / 原盘」歧义大（港片、DVD 原盘也叫这个名），得再带个日系信号才收：
        // 要么写 4K/FHD/1080，要么目录名里有番号样式（jux_766、mdon-025 这种）。
        if s.contains("原档") || s.contains("原盤") || s.contains("原盘") {
            if s.contains("4k") || s.contains("fhd") || s.contains("1080") { return true }
            if let r = s.range(of: "[a-z]{2,5}[-_]?\\d{3,5}", options: .regularExpression) {
                let hit = String(s[r])
                // dvd2017 / bd1080 这种是碟号不是番号
                if !hit.hasPrefix("dvd") && !hit.hasPrefix("bd") && !hit.hasPrefix("iso") {
                    return true
                }
            }
        }
        return false
    }

    static func sourceOf(_ name: String) -> String? {
        // 以 plan 为准：那张表是「目录 → 分区」的唯一口径
        return plan(for: name)?.src
    }

    /// 合集目录里**这一条**是哪一路：文件名和它所在的子目录一起看。
    /// lada / jasna → Lada（主屏 Jasna 区）；ltx → LTX；两个都没有就按 LTX
    /// （那个目录本身叫「LTX与LADA…」，排在前面的是 LTX）。
    static func packItemSrc(fileName: String, folder: String) -> String {
        let s = (fileName + " " + folder).lowercased()
        if s.contains("lada") || s.contains("jasna") || s.contains("jansa") { return "Lada" }
        if s.contains("ltx") { return "LTX" }
        return "LTX"
    }

    /// 「电报卡卡欧美中文字幕视频」这一类目录：115 里那一格专区专属的来源。
    ///
    /// 认法（4.356.0 放宽）：目录名里有「卡卡」（或拉丁写法 kaka）就算，
    /// 不再强求同时带「字幕 / 中字 / 欧美」。
    /// 以前多这一道门槛，用户把目录改名成「卡卡」「卡卡合集」「卡卡字幕」之外
    /// 的写法（比如「卡卡归档」「卡卡 2026」）就整格扫不到，界面还提示「可能改名」——
    /// 结果确实改了名，却因为新名字不达标一直认不出来。
    /// 一个网盘里叫「卡卡」的目录基本只有这一个来源，放宽的风险可控。
    nonisolated static func isKakaSeries(_ name: String) -> Bool {
        let s = name.lowercased()
        if s.contains("卡卡") { return true }
        let flat = s.filter { $0.isLetter || $0.isNumber }
        return flat.contains("kaka")
    }

    /// 115 里「Sophia Locke / 索菲娅」这类目录：她本人的片都收在这儿。
    ///
    /// 为什么按目录认：她这批片是各家上传者自己起的名字，一半以上文件名里
    /// 根本不写她的名字（`Madrid Shoot BTS 1080p.mp4` 这种），只看片名会漏掉一半。
    nonisolated static func isSophiaFolder(_ name: String) -> Bool {
        let low = name.lowercased()
        if low.contains("索菲亚") || low.contains("索菲娅") || low.contains("苏菲亚")
            || low.contains("索菲亞") {
            return true
        }
        let flat = low.filter { $0.isLetter || $0.isNumber }
        if flat.contains("sophialocke") || flat.contains("sofialocke") { return true }
        if (flat.contains("sophia") || flat.contains("sofia")) && flat.contains("locke") { return true }
        // 只写名字的目录（「Sophia」「SOPHIA 合集」）同样算她的
        return flat == "sophia" || flat == "sofia" || flat == "sophia合集" || flat == "sophia合集"
    }

    /// 115 里「LTX与LADA无码破解合集」这类目录：整块镜像成一格。
    ///
    /// 认法：目录名里 LTX 和 LADA 两个词都在（大小写、中间带不带空格都算），
    /// 并且带「合集 / 破解 / 无码」其中任意一个——网盘里这类目录就是那批合集的
    /// 落地目录，里面 LTX / Lada 两个来源的片子混着放。
    nonisolated static func isLtxLadaPack(_ name: String) -> Bool {
        let s = name.lowercased().replacingOccurrences(of: " ", with: "")
        // 只留字母数字：「LTX & LADA 合集」「LTX-LADA」这些写法都归一成 ltxlada
        let flat = s.filter { $0.isLetter || $0.isNumber }
        let hasLTX = flat.contains("ltx")
        // ⚠️ 用户网盘里那一格叫「LTXDA 合集」——LTX + LADA 的缩写。
        // 以前这里只认 lada / jasna 两个全称，于是 "ltxda" 一条都对不上：
        // 合集目录认不出来 → 里面的片被当成普通 LTX 归进「LTX 无码破解」，
        // 「LTXDA 合集」那一格永远是空的（用户报的就是这个）。
        let hasLada = flat.contains("lada") || flat.contains("jasna") || flat.contains("ltxda")
        guard hasLTX && hasLada else { return false }
        return s.contains("合集") || s.contains("破解") || s.contains("无码")
            || s.contains("pack") || s.contains("集")
            // 光叫「LTXDA」也是那一格（缩写本身就是「LTX+LADA 合集」的意思）
            || flat.contains("ltxda")
    }

    /// 115 里「历年欧美TVB 4K 中文合集」这类目录：整块镜像成一格。
    ///
    /// 认法：目录名里带 tvb，**并且带「中文 / 中字」**——这一格的定位是「中文合集」，
    /// 靠「合集 / 精选」两个字认会把周更自动下载的落地目录「2026欧美TVB4K合集」
    /// 也吸进来（名字里只有「合集」），结果那批普通欧美片整批跑到中文合集格，
    /// 欧美TVB 区反倒少了几部（2026-11-25 实测）。
    nonisolated static func isEutvbPack(_ name: String) -> Bool {
        let s = name.lowercased().replacingOccurrences(of: " ", with: "")
        // 「TVB」除了那八家欧美厂，还是香港那家电视台：只写 tvb + 中字，
        // 用户网盘里的港剧、电视剧合集全会被算进这一格（实测：一堆剧集混进来了）。
        // 所以三样都得有：欧美 + tvb + 中文/中字。
        guard s.contains("tvb"), s.contains("欧美") else { return false }
        // 剧集类的目录一律不算：这一格只放欧美厂的片子
        for bad in ["电视剧", "剧集", "连戏剧", "港剧", "粤语", "第一季", "第二季",
                    "第三季", "s01", "s02", "e01", "e02", "全20集", "全集"] {
            if s.contains(bad) { return false }
        }
        // 周更下载目录名（「2026欧美TVB4K合集」）永远不算中文合集格，双保险
        let download = StudioWeekly.defaultFolderName
            .lowercased().replacingOccurrences(of: " ", with: "")
        if !download.isEmpty, s == download { return false }
        return s.contains("中文") || s.contains("中字")
    }

    /// 「欧美TVB 中文合集」这一格的目录标记
    static let eutvbPackCat = "115·欧美TVB中文合集"

    /// 周更自动下载的落地目录名（设置里可以改，认的时候两个都算）。
    /// 这批片归「115·欧美」，再由「欧美TVB」区按「8 厂 + 4K」收进去。
    @MainActor
    static func weeklyFolderNames() -> Set<String> {
        var out = Set<String>()
        for n in [StudioWeekly.folderName, StudioWeekly.defaultFolderName] {
            let s = n.trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { out.insert(s) }
        }
        return out
    }

    /// 扫盘的先后顺序：越小的越先扫。
    ///
    /// 4.416：以前 targets 是按「根目录遍历顺序 + 后补的 append 在末尾」排的，
    /// 周更落地目录（2026欧美TVB4K合集）永远排在最后。而这一轮扫盘随时可能被掐断
    /// （`HeavyGuard` 一拉闸就 break），于是它永远轮不到 —— 界面还写「根目录里没找到
    /// 周更目录」，可那个文件夹就在根目录里列着（用户 12-09 的诊断报告里两句话自相矛盾）。
    /// 结果就是「欧美TVB」这一区一条都不多。
    /// 现在把「用户最在意的那几个专区目录」排到队首：掐也先掐没分区的杂物。
    /// 按目录整块镜像成一格的那几格：周更落地目录 / 卡卡 / LTXDA 合集 /
    /// 欧美TVB 中文合集 / 索菲娅。
    ///
    /// 这几格的片**只可能来自「网盘里那个文件夹扫没扫」**，没有第二条来源。
    /// 所以批活闸拉下来也必须先把它们扫完 —— 跳过去就等于这一格永远不更新新片。
    static func isKeyMirrorFolder(_ name: String) -> Bool {
        isWeeklyFolder(name) || isKakaSeries(name) || isLtxLadaPack(name)
            || isEutvbPack(name) || isSophiaFolder(name)
    }

    /// 上一轮扫盘的结论（给诊断报告直接引一行）：扫完几个目录、哪几个还没扫。
    nonisolated static var scanLastResult: String {
        get { UserDefaults.standard.string(forKey: "nv.115.scan.last.v1") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "nv.115.scan.last.v1") }
    }

    /// 上一轮没扫到的目录名（断点续扫，落盘）。
    /// 一轮被掐断时不至于每轮都从队首重头来，排到后面的目录永远轮不到。
    nonisolated static var scanPending: [String] {
        get { UserDefaults.standard.stringArray(forKey: "nv.115.scan.pending.v1") ?? [] }
        set {
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: "nv.115.scan.pending.v1")
            } else {
                UserDefaults.standard.set(newValue, forKey: "nv.115.scan.pending.v1")
            }
        }
    }

    static func scanPriority(_ name: String) -> Int {
        if isWeeklyFolder(name) { return 0 }
        if isKakaSeries(name) { return 1 }
        if isLtxLadaPack(name) { return 2 }
        if isEutvbPack(name) { return 3 }
        if isSophiaFolder(name) { return 4 }
        return 5
    }

    /// 这个目录名是不是周更落地目录（2026欧美TVB4K合集）。
    ///
    /// 以前只做「一模一样的名字」比对，用户把目录名多写一个 [4K]、
    /// 或者把它塞进「欧美系列4K」下面（文件夹只存最后一段名字）时，
    /// 整块目录就认不出来，扫盘记的是「没扫到」，欧美TVB 区自然一条都不多。
    /// 现在先严后宽：名字完全相同 → 目录名里包含它 → 带 TVB 又带 4K/合集。
    static func isWeeklyFolder(_ folder: String) -> Bool {
        let f = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !f.isEmpty else { return false }
        // 4.436：「历年欧美TVB 4K 中文合集」这一格永远不算周更落地目录。
        // 它名字里同样带 tvb + 4k，下面那条宽判会把它整块认成周更目录：
        // 中文合集里上千部片就全被打上「欧美TVB·周更」标，一股脑灌进「欧美TVB」区
        // （用户看到的就是「这一区里全是中文合集的片」）。先摘出去，再走后面的判断。
        if isEutvbPack(f) { return false }
        let raw = f.lowercased().replacingOccurrences(of: " ", with: "")
        // 名字里写明了「中文 / 中字」的目录不是周更落地目录
        // （那个目录叫「2026欧美TVB4K合集」，不带这两个词）。
        if raw.contains("中文") || raw.contains("中字") { return false }
        let names = weeklyFolderNames()
        if names.contains(f) { return true }
        for n in names where f.contains(n) { return true }
        let low = f.lowercased()
        if low.contains("tvb") && (low.contains("4k") || f.contains("合集")) { return true }
        // 4.388：用户网盘里那个目录现在长这样 ——「(2026 欧美TVB 4k 合集」，
        // 前面多了个括号（有的是全角括号、有的前后带【】、有的中间空格数不一样）。
        // 上面那几条按原文比对全会漏，界面就写「根目录里没找到周更目录」，
        // 而它明明就在那儿。这里把两个名字都压成「只剩字母数字」再比一次。
        let flatName = Self.flatName(f)
        for n in names where !n.isEmpty && flatName.contains(Self.flatName(n)) { return true }
        if flatName.contains("tvb") && (flatName.contains("4k") || flatName.contains("合集")) {
            return true
        }
        return false
    }

    /// 目录名压平：去掉括号、空格、标点、全角半角差异，只留字母和数字。
    static func flatName(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s.lowercased() {
            if ch.isLetter || ch.isNumber { out.append(ch) }
        }
        return out
    }

    /// 这个名字是不是「中文原盘 / 国产剧集」那一类（`01人鬼情`、`02不准吸烟`）。
    ///
    /// 只看片名本身，不看目录：115 里那批国产 TS 剧集被上传者加了 `www.98T.la@`
    /// 这类拉丁前缀，靠「拉丁字母数」判断会被骗；所以这里数的是汉字个数，
    /// 汉字占多数、又认不出任何一家欧美厂牌，就算这一类。
    ///
    /// 用途只有一个：不能让它们借着周更目录的标进「欧美TVB」区。
    static func isChineseNativeName(_ title: String) -> Bool {
        // 4.408：换成去噪版判定（`www.98T.la@01人鬼情.1993.4K修复.HD.ts` 也认得出）。
        // 老写法数原始片名的字母，这类名字字母一定比汉字多 → 判不出来 →
        // 周更标照打 → 「欧美TVB」区里全是国产剧集。
        ChineseNative.looks(title, code: JavCode.extract(from: title))
    }


    /// 「下载落地」这类目录名（云下载 / 最近接收 / 最近下载…）。
    ///
    /// 周更目录这次真找不到时用它兜底：115 的任务下完就落在这几个目录里，
    /// 8 大厂的片先按片名收进来，别让新片埋在里面一条都看不见。
    static func isWeeklyLandingName(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return false }
        let keys = ["云下载", "最近接收", "最近下载", "最近上传", "我的接收",
                    "离线下载", "离线任务", "下载"]
        return keys.contains { n.contains($0) }
    }

    /// 文件名里有没有她的名字（Sophia 那一路）。
    ///
    /// 只在「按名字搜片」那一步用：全盘搜回来的东西必须再筛一遍，
    /// 不然叫 Sophia 的别人、同名片子会一并混进来。
    nonisolated static func nameLooksLikeSophia(_ name: String) -> Bool {
        let low = name.lowercased()
        if low.contains("索菲亚") || low.contains("索菲娅") || low.contains("苏菲亚") { return true }
        let flat = low.filter { $0.isLetter || $0.isNumber }
        return flat.contains("sophialocke")
    }

    /// 「LTX&LADA 合集」这一格的目录标记
    static let packCat = "115·LTX&LADA合集"

    /// 这条片子归到「卡卡欧美中文字幕」那一格的目录标记
    static let kakaCat = "115·卡卡中文字幕"

    /// 上一轮扫盘时「卡卡」那一格的自查记录（列出多少条 / 库里剩多少部）
    static let kakaNoteKey = "nv.115.kakaNote"

    /// 主屏卡卡区实际铺出来的张数（进过一次这一格才写得进来）
    static let kakaShownKey = "nv.115.kakaShown"

    /// 「LTX&LADA 合集」这一格上一轮扫盘的自查记录
    /// （目录里列出多少条视频 / 入库多少条 / 片库多少部），对不上时一眼看出卡在哪
    static let packNoteKey = "nv.115.packNote"
    /// 4.454：给非隔离的诊断代码读的几个结论（ZoneDiag 不在 MainActor 上，碰不了实例属性）。
    nonisolated static var packNoteText: String {
        UserDefaults.standard.string(forKey: packNoteKey) ?? ""
    }
    nonisolated static var goneHint: Int {
        (UserDefaults.standard.stringArray(forKey: "nv.115.gone.v1") ?? []).count
    }

    /// 4.454：最近一次「合集目录对账」的结论（诊断报告直接读）。
    nonisolated(unsafe) static var packReconcileLog = ""
    /// 4.455：Jasna / LTX 两区「目录对账」的结论（诊断直接读）。
    /// 用户报「这两区出现已删掉的片子、有的不能播」——把「核过没核过、清了几个」写进报告，
    /// 免得下一轮又只能猜是没核还是真没死卡。
    nonisolated(unsafe) static var mirrorReconcileLog: [String: String] = [:]

    /// 周更落地目录（2026欧美TVB4K合集）上一轮扫盘的自查记录。
    /// 「欧美TVB 区怎么少了那批新片」时先看这一行：是没读到目录，还是读到了没进区。
    static let weeklyNoteKey = "nv.115.weeklyNote"

    var weeklyScanNote: String {
        UserDefaults.standard.string(forKey: CloudLibrary.weeklyNoteKey) ?? ""
    }

    // MARK: - 扫描范围（目录 → 分区）

    /// 上一轮到底扫了哪几个目录、各自喂给哪一格、哪些目录没扫（没有对应分区）。
    /// 用户问「为什么 115 库里没有那个文件夹的片」时，这一行直接给答案。
    static let scanScopeKey = "nv.115.scanScope.v1"

    /// 上一轮清掉多少条「不属于任何分区」的老条目
    static let prunedKey = "nv.115.pruned.v1"

    var scanScopeNote: String {
        UserDefaults.standard.string(forKey: CloudLibrary.scanScopeKey) ?? ""
    }

    /// 记下这一轮的扫描范围。`scanned` 是（目录名, 分区名），`skipped` 是没有对应分区的目录名。
    static func saveScanScope(scanned: [(String, String)], skipped: [String]) {
        var parts: [String] = []
        if scanned.isEmpty {
            parts.append("这一轮没有可扫的目录")
        } else {
            let list = scanned.prefix(8).map { pair -> String in
                pair.1.isEmpty ? pair.0 : "\(pair.0) → \(pair.1)"
            }
            parts.append("扫了 \(scanned.count) 个目录：" + list.joined(separator: " · ")
                         + (scanned.count > 8 ? " …" : ""))
        }
        if !skipped.isEmpty {
            parts.append("没扫 \(skipped.count) 个（没有对应分区）："
                         + skipped.prefix(6).joined(separator: "、")
                         + (skipped.count > 6 ? " …" : ""))
        }
        UserDefaults.standard.set(parts.joined(separator: " ｜ "), forKey: scanScopeKey)
    }

    var packScanNote: String {
        UserDefaults.standard.string(forKey: CloudLibrary.packNoteKey) ?? ""
    }

    /// 分区部数和网盘对不上时，界面上直接把这一行打出来：
    /// 「列出 44 条 · 片库 14 部」就能一眼分清是没扫到还是被合并掉。
    var kakaScanNote: String {
        let base = UserDefaults.standard.string(forKey: CloudLibrary.kakaNoteKey) ?? ""
        guard !base.isEmpty else { return "" }
        let shown = UserDefaults.standard.integer(forKey: CloudLibrary.kakaShownKey)
        guard shown > 0 else { return base }
        return base + " · 主屏显示 \(shown) 部"
    }

    /// 一条片子归到哪：真 4K 统一进「115·4K无码」，其余按来源分。
    /// 两个区互斥，不会同一部片出现两次。
    /// 国产例外：整类都留在「国产」，4K 也留在这儿（只多一个 4K 角标），
    /// 否则国产的 4K 片会跑进日本 4K 那一区，国产专区又空一半。
    static func zone(src: String, h: Int, res: String) -> String {
        if src == "国产" { return "国产" }
        // 欧美片单独一区：4K 也不进「115·4K无码」，那是日本 4K 的地方，
        // 混进去之后欧美区反而找不到片
        if src == "欧美" { return "115·欧美" }
        if h >= 2000 || res.uppercased().contains("4K") { return "115·4K无码" }
        switch src {
        case "Lada": return "115·Lada"
        case "LTX":  return "115·LTX"
        default:     return "115·无码破解"
        }
    }

    nonisolated static func quality(_ name: String) -> (String, Int) {
        let s = name.lowercased()
        if s.contains("4k") || s.contains("2160") || s.contains("uhd") { return ("4K", 3) }
        if s.contains("1080") { return ("1080P", 2) }
        if s.contains("720") || s.contains("_hd") || s.contains("-hd") { return ("720P", 1) }
        return ("", 2)
    }

    /// 一条文件名的三段解析（清标题 / 认番号 / 判画质），全部是纯函数。
    ///
    /// 4.437：扫盘时「两万多条 × 三条正则」原先全在主线程上跑，主线程一被按住，
    /// 看门狗就把批活闸拉下来，排在后面的目录整轮被跳过 —— 用户那格
    /// 「LTXDA 合集」的新片永远进不来，根子就在这儿。现在这三段先在后台算好。
    nonisolated static func parseRow(_ name: String) -> (title: String, code: String, res: String) {
        (cleanTitle(name), codeOf(name), quality(name).0)
    }

    nonisolated static func qualityRank(_ res: String) -> Int {
        let r = res.uppercased()
        if r.contains("4K") || r.contains("2160") { return 3 }
        if r.contains("1080") { return 2 }
        return 1
    }

    // MARK: - 中字版识别（同一部片有中字版时优先播中字版）

    /// 这个名字里带不带中字标记（标记词表在文件最上面的 cnSubtitleWords）。
    /// 只认「确实是中文字幕」的说法，纯英文字幕（sub / eng sub）不算。
    /// chs / cht 这种三字母缩写要卡边界，不然「ketchs」「chtest」之类的会被误判。
    nonisolated static func hasCNMark(_ raw: String) -> Bool {
        let s = raw.lowercased()
        guard !s.isEmpty else { return false }
        for w in cnSubtitleWords where s.contains(w) {
            if w == "chs" || w == "cht" {
                if containsToken(s, w) { return true }
                continue
            }
            return true
        }
        return false
    }

    /// 按整词比对：前后不能是英文字母/数字
    private nonisolated static func containsToken(_ s: String, _ token: String) -> Bool {
        var idx = s.startIndex
        while let r = s.range(of: token, range: idx..<s.endIndex) {
            let before = r.lowerBound == s.startIndex ? nil : s[s.index(before: r.lowerBound)]
            let after = r.upperBound == s.endIndex ? nil : s[r.upperBound]
            let badBefore = before.map { $0.isLetter || $0.isNumber } ?? false
            let badAfter = after.map { $0.isLetter || $0.isNumber } ?? false
            if !badBefore && !badAfter { return true }
            idx = r.upperBound
        }
        return false
    }

    /// 中字权重：0 不是中字版，2 文件名带中字，1 只有所在目录带中字。
    /// 文件名比目录可信——目录名可能是「中字合集」，里面混了几部原版。
    nonisolated static func cnScore(title: String, folder: String) -> Int {
        if hasCNMark(title) { return 2 }
        if hasCNMark(folder) { return 1 }
        return 0
    }

    /// 设置里的开关：同一部片有中字版时优先播中字版。默认开。
    private static let preferCNKey = "nv.115.preferCN"

    /// 「115 里扫出来的片，只用 115 直链播」。
    /// 开着（默认）就不会拿公开源的免登录地址去顶替——你要的是一点点即播、
    /// 用自己的登录态直连 115 那条原档，而不是别处转来的一路流。
    private static let direct115Key = "nv.115.directOnly"

    static var preferDirect115: Bool {
        get {
            if UserDefaults.standard.object(forKey: direct115Key) == nil { return true }
            return UserDefaults.standard.bool(forKey: direct115Key)
        }
        set { UserDefaults.standard.set(newValue, forKey: direct115Key) }
    }

    static var preferCN: Bool {
        get {
            if UserDefaults.standard.object(forKey: preferCNKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: preferCNKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: preferCNKey) }
    }

    /// 「起播画质不够就自动往上爬一档」。
    ///
    /// 115 给一部片的不止一个地址：原档一条，转码档好几条。取流那一步是按
    /// 「探针能真取到分片」挑第一条能用的——探不通的高档会被跳过，
    /// 于是 4K 片点开先落在 480 上。开着这个（默认开）就会在画面已经在放之后，
    /// 再去问 115 手里有没有更高的那一档，有就换上去试九秒，出不来画面自动退回。
    private static let autoRaiseKey = "nv.115.autoRaiseQuality"

    static var autoRaiseQuality: Bool {
        get {
            if UserDefaults.standard.object(forKey: autoRaiseKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: autoRaiseKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: autoRaiseKey) }
    }

    /// 这条 115 片是不是欧美片。
    /// 声明了 src=欧美 的（挂在欧美目录下扫进来的）直接算；
    /// 有番号的是日本片，一律不算；剩下按片名/目录认厂牌。
    nonisolated static func isWesternNode(_ n: Node) -> Bool {
        if n.src == "欧美" { return true }
        guard n.code.isEmpty else { return false }
        return WesternScene.isWestern(n.title, folder: n.folder)
    }

    /// 两个版本谁更适合当「点开就播」的那一条。
    /// 中字优先（开关开着时），同档里画质高者优先，再同档取文件大的（更接近原档），最后看日期。
    nonisolated static func better(_ a: Node, _ b: Node, preferCN: Bool) -> Bool {
        // sample / 预告片段不是完整的片，同画质下永远让位给完整那份
        let sa = WesternScene.isSample(title: a.title), sb = WesternScene.isSample(title: b.title)
        if sa != sb { return sb }
        // 4.473：同一部片在网盘里存着「有码原档」和「破解版」两条时，破解版优先。
        // 以前只看画质 —— 4K 原档（马赛克没动）会把 1080 的破解版顶成备选，
        // 无码区里那条原档一藏，整部片就跟着一起消失了。
        let oa = CloudLibrary.nodeIsCensoredOriginal(a)
        let ob = CloudLibrary.nodeIsCensoredOriginal(b)
        if oa != ob { return ob }
        if preferCN {
            let ca = cnScore(title: a.title, folder: a.folder)
            let cb = cnScore(title: b.title, folder: b.folder)
            if ca != cb { return ca > cb }
        }
        let ra = (a.h >= 2000 || a.res.uppercased().contains("4K")) ? 3 : qualityRank(a.res)
        let rb = (b.h >= 2000 || b.res.uppercased().contains("4K")) ? 3 : qualityRank(b.res)
        if ra != rb { return ra > rb }
        if a.size != b.size { return a.size > b.size }
        return a.date > b.date
    }

    /// 4.473：这个节点其实是「日本有码原档」吗（马赛克从没动过）。
    ///
    /// 跟 `VideoItem.isCensoredJpOriginal` 是同一套判据，只是这边对着扫盘节点算
    /// （去重挑版本那一步在节点层，还没有 VideoItem）。
    nonisolated static func nodeIsCensoredOriginal(_ n: Node) -> Bool {
        // 片名挂着 `4k688.com` 水印的，用户口径：全是有码的（带破解标记的除外）
        if VideoItem.hasCensoredWatermark(n.title) && !VideoItem.hasJpCrackMark(n.title) {
            return true
        }
        if n.title.lowercased().contains("restored") { return true }
        let path = n.folder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return false }
        let comps = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if let root = comps.first, VideoItem.isCensoredSheetFolder(root) {
            let sub = comps.dropFirst().joined(separator: "/")
            return !VideoItem.hasJpCrackMark(n.title + " " + sub)
        }
        if comps.count == 1, n.cat == "115·Lada", !JavCode.extract(from: path).isEmpty {
            return !VideoItem.hasJpCrackMark(n.title)
        }
        return false
    }

    nonisolated static func alt(of n: Node) -> NodeAlt {
        NodeAlt(id: n.id, title: n.title,
                res: (n.h >= 2000 || n.res.uppercased().contains("4K")) ? "4K" : n.res,
                h: n.h, cn: cnScore(title: n.title, folder: n.folder) > 0, size: n.size,
                cid: n.cid)
    }

    /// 同一个 key（同一部片）只留一条最优的，其余的挂到 alts 上。
    /// 这是「有中字版本时优先播中字版本」真正生效的地方：
    /// 以前网盘里同一部片存了原版和中字版两份，代码是「留先来的那份」，
    /// 扫描顺序一变就可能挑到没中字的那份，中字版等于白存。
    nonisolated static func reconcile(_ list: [Node], preferCN: Bool) -> [Node] {
        // 「LTX&LADA 合集」那一格是照网盘目录镜像来的：目录里有多少条视频，这一格就该有多少张卡。
        // 可里面同一部片常存着好几个版本（4K / 1080P / 中字）和分段，交给下面的同番号合并
        // 会被吃掉大半（387 条只剩 116 张就是这么少的），后面的 mergeWestern 还会再吃一遍。
        // 所以这一格的条目一律不合并，有多少条留多少条。
        let packZone = list.filter { $0.cat == CloudLibrary.packCat }
        let body = list.filter { $0.cat != CloudLibrary.packCat }

        var order: [String] = []
        var groups: [String: [Node]] = [:]
        for n in body {
            let raw = dupKey(n.title, code: n.code)
            let key = raw.isEmpty ? "pc:" + n.id : raw
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(n)
        }

        var out: [Node] = []
        out.reserveCapacity(order.count)
        for key in order {
            guard let group = groups[key], !group.isEmpty else { continue }
            var seen = Set<String>()
            let uniq = group.filter { seen.insert($0.id).inserted }

            // 只有一种情况才把这几个合成「一部片的多版本」：
            // 有番号（同一个番号才是同一部片），或者其中一个明确带中字标记
            // （没番号的欧美片只能靠片名认，同名不一定是同一部，不敢乱并）。
            let mergeable = uniq.count > 1
                && (!uniq[0].code.isEmpty
                    || uniq.contains { cnScore(title: $0.title, folder: $0.folder) > 0 })
            if !mergeable {
                out.append(contentsOf: uniq)
                continue
            }

            var winner = uniq[0]
            var alts: [NodeAlt] = []
            // 之前合并过的备选也要接着往下传，不能每扫一次就把旧记录丢了
            for n in uniq { alts.append(contentsOf: n.alts ?? []) }
            for n in uniq.dropFirst() {
                if CloudLibrary.better(n, winner, preferCN: preferCN) {
                    alts.append(CloudLibrary.alt(of: winner))
                    winner = n
                } else {
                    alts.append(CloudLibrary.alt(of: n))
                }
            }

            var seenAlt = Set<String>()
            var clean: [NodeAlt] = []
            for a in alts where a.id != winner.id && !a.id.isEmpty {
                if seenAlt.insert(a.id).inserted { clean.append(a) }
            }
            // 备选也按同样的优先级排，详情页换版本时第一项就是最该看的
            clean.sort { x, y in
                if x.cn != y.cn { return x.cn }
                let rx = (x.h >= 2000 || x.res.uppercased().contains("4K")) ? 3 : qualityRank(x.res)
                let ry = (y.h >= 2000 || y.res.uppercased().contains("4K")) ? 3 : qualityRank(y.res)
                if rx != ry { return rx > ry }
                return x.size > y.size
            }
            // 4.473：备选（详情页「换版本」）里那些有码原档不再摆出来给用户挑。
            if !VideoItem.showCensoredJpOriginals {
                var uniqByID: [String: Node] = [:]
                for n in uniq { uniqByID[n.id] = n }
                clean = clean.filter { a in
                    guard let src = uniqByID[a.id] else { return true }
                    return !CloudLibrary.nodeIsCensoredOriginal(src)
                }
            }
            winner.alts = clean.isEmpty ? nil : clean
            out.append(winner)
        }
        // 卡卡那一格是按目录收的，每一条都是独立片子：
        // 交给 mergeWestern 会被「同厂牌 + 同日期 + 词表相近」当成同一部片的多个版本并掉，
        // 44 部进去只剩下十几部。这一格的节点不参与合并，有多少条就留多少条。
        // 「欧美TVB 中文合集」那一格同理：按目录收的，别让 mergeWestern 按
        // 「同厂牌 + 同日期」把它们当成同一部片的多版本并掉。
        let pack = out.filter { $0.cat == CloudLibrary.kakaCat || $0.cat == CloudLibrary.eutvbPackCat }
        let rest = out.filter { $0.cat != CloudLibrary.kakaCat && $0.cat != CloudLibrary.eutvbPackCat }
        return mergeWestern(rest) + pack + packZone
    }

    /// 115 里那批欧美片没有番号，dupKey 对不上，同一部片的 4K / 1080P /
    /// sample 片段就会各占一条。这里按「厂牌 + 发行日期 + 词表」再认一遍：
    /// 同一部片只留画质最高的那条，其余挂到 alts 上（详情页还能手动换版本）。
    nonisolated static func mergeWestern(_ list: [Node]) -> [Node] {
        guard list.count > 1 else { return list }

        var infos: [Int: WesternScene.Info] = [:]
        var groups: [String: [Int]] = [:]
        for (i, n) in list.enumerated() where isWesternNode(n) {
            let info = WesternScene.info(n.title)
            infos[i] = info
            groups[WesternScene.bucket(info), default: []].append(i)
        }
        guard groups.contains(where: { $0.value.count > 1 }) else { return list }

        var drop = Set<Int>()
        var replacement: [Int: Node] = [:]

        for (_, idxs) in groups where idxs.count > 1 {
            // 🚨 4.479：**桶一大，簇比较就是平方级 —— 这里以前没有上限。**
            //
            // AppStore 那边 4.457 就为同一段逻辑加过 `westernClusterCap`（240），
            // 可 CloudLibrary 这一份（`sortedList` → `reconcile` → `mergeWestern`，
            // 扫盘 / 进目录镜像区补扫都会走）一直没加：厂牌认不出来、同一天的欧美散片
            // 全挤进一个桶，几千条时要做几百万次 `WesternScene.same()`（每次还建两个 Set），
            // 而且这一段是 @MainActor 的 `scanOneFolder` 里同步调用的 ——
            // 主线程直接卡住一两分钟，手划不动。这就是「改了十几个版本还卡」的真凶之一。
            //
            // 超过上限就换 O(n) 便宜分组：厂牌 + 日期 + 实词前 4 个完全一样才算同一部。
            if idxs.count > 240 {
                NVStage.enter("115汇总·欧美便宜分组 \(idxs.count) 条")
                var cheap: [String: [Int]] = [:]
                cheap.reserveCapacity(idxs.count)
                for i in idxs {
                    guard let a = infos[i] else { continue }
                    cheap[WesternScene.cheapKey(a), default: []].append(i)
                }
                for (_, c) in cheap where c.count > 1 {
                    var keep = c[0]
                    for i in c.dropFirst() where betterWestern(list[i], list[keep]) { keep = i }
                    var winner = list[keep]
                    var alts: [NodeAlt] = winner.alts ?? []
                    for i in c { alts.append(contentsOf: list[i].alts ?? []) }
                    for i in c where i != keep {
                        alts.append(alt(of: list[i]))
                        drop.insert(i)
                    }
                    var seen = Set<String>()
                    var clean: [NodeAlt] = []
                    for a in alts where a.id != winner.id && !a.id.isEmpty {
                        if seen.insert(a.id).inserted { clean.append(a) }
                    }
                    winner.alts = clean.isEmpty ? nil : clean
                    replacement[keep] = winner
                }
                continue
            }
            var clusters: [[Int]] = []
            for i in idxs {
                guard let a = infos[i] else { continue }
                var placed = false
                for ci in clusters.indices {
                    guard let b = infos[clusters[ci][0]] else { continue }
                    let dated = (a.date != nil && b.date != nil)
                    if WesternScene.same(a, b, dated: dated) {
                        clusters[ci].append(i)
                        placed = true
                        break
                    }
                }
                if !placed { clusters.append([i]) }
            }

            for c in clusters where c.count > 1 {
                var keep = c[0]
                for i in c.dropFirst() where betterWestern(list[i], list[keep]) { keep = i }
                var winner = list[keep]
                var alts: [NodeAlt] = winner.alts ?? []
                for i in c { alts.append(contentsOf: list[i].alts ?? []) }
                for i in c where i != keep {
                    alts.append(alt(of: list[i]))
                    drop.insert(i)
                }
                var seen = Set<String>()
                var clean: [NodeAlt] = []
                for a in alts where a.id != winner.id && !a.id.isEmpty {
                    if seen.insert(a.id).inserted { clean.append(a) }
                }
                clean.sort { x, y in
                    if x.cn != y.cn { return x.cn }
                    let rx = (x.h >= 2000 || x.res.uppercased().contains("4K")) ? 3 : qualityRank(x.res)
                    let ry = (y.h >= 2000 || y.res.uppercased().contains("4K")) ? 3 : qualityRank(y.res)
                    if rx != ry { return rx > ry }
                    return x.size > y.size
                }
                winner.alts = clean.isEmpty ? nil : clean
                replacement[keep] = winner
            }
        }

        guard !drop.isEmpty else { return list }
        return list.enumerated().compactMap { (i, n) -> Node? in
            if drop.contains(i) { return nil }
            return replacement[i] ?? n
        }
    }

    /// 欧美片合并时谁留下：完整片 > 画质高 > 体积大 > 中字 > 日期新。
    /// 用户要的就是「同一部片只留最高画质那份」，所以这里画质排在体积前面。
    nonisolated static func betterWestern(_ a: Node, _ b: Node) -> Bool {
        let sa = WesternScene.isSample(title: a.title), sb = WesternScene.isSample(title: b.title)
        if sa != sb { return sb }
        let ra = (a.h >= 2000 || a.res.uppercased().contains("4K")) ? 3 : qualityRank(a.res)
        let rb = (b.h >= 2000 || b.res.uppercased().contains("4K")) ? 3 : qualityRank(b.res)
        // 中字顶一档画质：4K 原版 vs 1080P 中字版，留中字（点开直接有中文）。
        // 差两档以上（720 中字 vs 4K 原版）才让位给画质。
        if a.isCN != b.isCN {
            if a.isCN { if ra + 1 >= rb { return true } }
            else if rb + 1 >= ra { return false }
            return a.isCN
        }
        if ra != rb { return ra > rb }
        if a.size != b.size { return a.size > b.size }
        return a.date > b.date
    }

    /// 把库里已有的条目按当前规则重排一遍（升级后第一次跑，或设置里改了开关）
    /// 返回：这次因为「有中字版」而挑中中字版的部数
    @discardableResult
    func reselect(preferCN: Bool? = nil) -> Int {
        // 默认值不能写成 CloudLibrary.preferCN：默认参数在 nonisolated 上下文求值，
        // 读不到 @MainActor 隔离的静态属性（编译报「can not be referenced from a nonisolated context」）。
        let prefer = preferCN ?? CloudLibrary.preferCN
        nodes = CloudLibrary.reconcile(nodes, preferCN: prefer)
            .sorted { a, b in
                if a.is4K != b.is4K { return a.is4K }
                return a.title < b.title
            }
        save()
        return cnPickedCount
    }

    /// 库里已经挑成中字版、同时手上还有非中字备选的部数（= 这条规则真正起作用的数量）
    var cnPickedCount: Int {
        nodes.filter { n in
            CloudLibrary.cnScore(title: n.title, folder: n.folder) > 0
                && (n.alts ?? []).contains { !$0.cn }
        }.count
    }

    /// 库里认出来是中字版的部数
    var cnTotalCount: Int {
        nodes.filter { CloudLibrary.cnScore(title: $0.title, folder: $0.folder) > 0 }.count
    }

    /// 库里存在多个版本（同一部片存了好几份）的部数
    var multiVersionCount: Int {
        nodes.filter { !($0.alts ?? []).isEmpty }.count
    }

    /// 文件名 → 番号。解析规则统一放在 JavCode 里：
    /// 115 的转存名又脏又长，旧正则会把水印（`hhd800.com@`）当番号、
    /// 把画质数字吃进番号（`IPX-3271080P` → `IPX-32710`）。
    nonisolated static func codeOf(_ name: String) -> String {
        JavCode.extract(from: name)
    }

    nonisolated static func cleanTitle(_ name: String) -> String {
        // 去扩展名 + 抹掉 `1www.98T.la@` 这类水印（连前面挂的落盘序号一起），
        // 剩下的就是片名本体。番号留在标题里 —— 搜番号、按番号找字幕都要用。
        var t = JavCode.stripNoise(name)
        t = t.replacingOccurrences(of: "_", with: " ")
        // 4.472：`prob4` / `iris2` / `^WM` / `restored` 这几个**一个都不洗了**。
        //
        // 无码区现在按文件名判「是不是有码原档」（VideoItem.isCensoredJpName）：
        // 认得出番号、又没有破解标记的 → 判成原档挡住。这几个尾巴正是「这条做过破解 /
        // 它只是修了分辨率没破码」的唯一凭据 —— 以前 cleanTitle 顺手把它们洗了，
        // 结果真无码的片子被当成原档全躲起来了（4.468 那版装上就会把 Jasna 砍掉一大半）。
        return t.trimmingCharacters(in: .whitespaces)
    }

    nonisolated static func dupKey(_ name: String, code: String) -> String {
        if !code.isEmpty { return code }
        var s = cleanTitle(name).lowercased()
        for w in ["4k", "2160p", "1080p", "720p", "uhd", "hdr", "x264", "x265", "hevc", "aac", "h264"] {
            s = s.replacingOccurrences(of: w, with: "")
        }
        let kept = s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0.value > 127 }
        var out = ""
        var n = 0
        for c in kept {
            if n >= 60 { break }
            out.append(String(c))
            n += 1
        }
        return out
    }

    // MARK: - 包内分辨率缓存（已取消）

    /// 以前这里读的是包内那份 `115-jp.json`：1461 条，带文件名、大小、画质，
    /// 还有 115 的挑码和所在目录 —— 等于把用户盘里有什么直接打进安装包。
    /// 谁拿到这个 ipa 解开就能看见（这不是账号泄露，是「盘里有什么」泄露）。
    ///
    /// 现在包里没有这份数据。片库靠两条路来：
    ///   1. 本机扫一遍 115（`scan`），扫到的节点带分辨率存本机，重装前一直在；
    ///   2. 之后每次扫盘只补新片，旧条目的画质从本机已存的节点里取，不重复问 115。
    /// 代价说清楚：新装第一次要先扫一次网盘才会出 115 那几个区。
    private func mergeCatalog() async -> Bool { false }

    @discardableResult
    private func applyCatalog(_ data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["items"] as? [[String: Any]] else { return false }

        var map: [String: Node] = [:]
        for it in items {
            guard let pc = it["pc"] as? String, !pc.isEmpty else { continue }
            let h = (it["h"] as? Int) ?? 0
            let src = (it["src"] as? String) ?? ""
            let res = (it["res"] as? String) ?? ""
            let cat = (it["cat"] as? String) ?? CloudLibrary.zone(src: src, h: h, res: res)
            let name = (it["n"] as? String) ?? ""
            map[pc] = Node(id: pc, title: CloudLibrary.cleanTitle(name),
                           code: (it["code"] as? String) ?? CloudLibrary.codeOf(name),
                           cat: cat, res: res,
                           size: Int64((it["size"] as? Int) ?? 0),
                           date: (it["date"] as? String) ?? "",
                           folder: (it["folder"] as? String) ?? "",
                           h: h, src: src)
        }
        guard !map.isEmpty else { return false }
        var merged: [String: Node] = [:]
        for n in nodes { merged[n.id] = n }
        for (k, v) in map { merged[k] = v }        // 缓存里的分辨率覆盖本地旧数据
        // 包内清单里同一部片可能既有原版也有中字版，统一按「中字优先」定主条目
        nodes = CloudLibrary.reconcile(Array(merged.values), preferCN: CloudLibrary.preferCN)
            .sorted { $0.title < $1.title }
        save()
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: catalogStampKey)
        return true
    }

    // MARK: - 单目录补扫（进「目录镜像」专区时自愈）

    /// 正在补扫某一个目录（同一时间只跑一个，别把 115 打得太狠）
    private var scanningOne = false
    /// 每个专区上一次补扫的时刻（避免反复进区反复列目录）
    private static var mirrorSyncAt: [String: Date] = [:]
    /// 4.441：每个专区上一次补扫的结论（跑没跑、为什么没跑、新增几条）。
    /// 诊断报告读它 —— 「新片不进区」这件事，一句话就能看出断在哪一步。
    /// 诊断报告会在非主线程上读它（`ZoneDiag` 是 nonisolated），
    /// 所以标 nonisolated(unsafe)：写的只有主线程的补扫那一条，读的是快照字典。
    nonisolated(unsafe) static var mirrorSyncLog: [String: String] = [:]
    /// 上一次补扫认到的网盘目录名（报告里写出来：名字对不上就说明是认目录这步错了）
    nonisolated(unsafe) static var mirrorSyncFolder: [String: String] = [:]

    /// 4.447：**全盘扫在跑时进目录镜像区，补扫先排队，扫完立刻补。**
    ///
    /// 4.445 是「最多等 30 秒，还没扫完就这一轮不补」。可合集目录一多，全盘扫
    /// 真机上跑好几分钟，30 秒根本不够 —— 用户在同步途中进这一区，报告上就是
    /// 一句「这一轮还没补扫」，他刚丢进文件夹的新片自然看不到（连着几版都这样）。
    /// 现在改成记一条待办，`scan()` 收尾时立刻把排队的目录补一遍（只列一个目录，
    /// 1～3 次请求），既不跟全盘扫抢写，也不会被它挡掉。
    nonisolated(unsafe) static var pendingMirror: [String] = []
    /// 排队的时刻：太久以前的待办（比如 App 中途被切走）不再执行，免得开机就补一堆。
    nonisolated(unsafe) static var pendingMirrorAt: [String: Date] = [:]

    /// 4.443：本进程起来的时刻。冷启动 60 秒内不做网盘补扫 ——
    /// 打开 App 那一下已经够忙了，再叠一条扫描在真机上就是「打开就卡死」。
    nonisolated(unsafe) static let launchAt = Date()

    /// 目录镜像区 → 网盘里那个目录现在叫什么（从根目录 / 挂载里按名字判）。
    private func mirrorFolderNames(for category: VaultCategory) async -> [String] {
        var names: [String] = mounts.map(\.name)
        if let root = try? await Cloud115.shared.listFolder(cid: "0") {
            names += root.folders.map(\.name)
        }
        // 4.442：**同类的目录全收**，不再只认第一个命中的那个。
        // 用户网盘里同时存在「LTX与LADA无码破解合集」和「LTXDA 合集」这种写法时，
        // 旧代码认到第一个就收手，新片丢在另一个文件夹里就永远进不了区。
        var hits: [String] = []
        for n in names {
            // 4.454：去重也按规范化比 —— 挂载表和根目录各给一份、
            // 只差一个空格的话，以前会被当成两个目录各扫一遍（白打一轮请求）。
            guard !hits.contains(where: { CloudLibrary.sameFolderName($0, n) }) else { continue }
            switch category {
            case .ltxLadaPack where CloudLibrary.isLtxLadaPack(n): hits.append(n)
            case .kakaSub where CloudLibrary.isKakaSeries(n): hits.append(n)
            case .eutvbPack where CloudLibrary.isEutvbPack(n): hits.append(n)
            default: continue
            }
        }
        if !hits.isEmpty { return hits }
        // 根目录没列出来（或被挡）时，退回库里记着的那个目录名
        let cat: String
        switch category {
        case .ltxLadaPack: cat = CloudLibrary.packCat
        case .kakaSub: cat = CloudLibrary.kakaCat
        case .eutvbPack: cat = CloudLibrary.eutvbPackCat
        default: return []
        }
        let name = nodes.first(where: { $0.cat == cat && !$0.folder.isEmpty })?.folder
        // 再退一步：库里这一区的条目，按目录名能不能认出来（老库的 folder 常常就是目录名）
        if let guess = name { return [guess] }
        if let byName = nodes.first(where: { n in
            guard !n.folder.isEmpty else { return false }
            switch category {
            case .ltxLadaPack: return CloudLibrary.isLtxLadaPack(n.folder)
            case .kakaSub: return CloudLibrary.isKakaSeries(n.folder)
            case .eutvbPack: return CloudLibrary.isEutvbPack(n.folder)
            default: return false
            }
        })?.folder { return [byName] }
        return []
    }

    /// 只在**那一个**目录里补新片，扫完立刻落盘。
    ///
    /// 为什么需要：LTXDA 合集 / 卡卡中字 / 欧美TVB 中文合集这三区是网盘里那个文件夹的镜像，
    /// 用户往文件夹里丢一部新片，他要的是「打开这一区就看见」。可全盘扫一遍要几十次 115 请求、
    /// 冷启动还得先等 20 秒，中途被批活闸一掐这一轮就白扫了 —— 用户连着报了几次
    /// 「新加入的片子压根都没进这个区」都是卡在这条链上。这里只列那一个目录（1～3 次请求），
    /// 进区就补，几秒见效。
    ///
    /// - Parameters:
    ///   - category: 目录镜像区
    ///   - minGap: 同一个区两次补扫之间至少隔多少秒（默认 180，防手滑来回切区）
    /// - Returns: 新加进来的条数
    @discardableResult
    func syncMirrorZone(_ category: VaultCategory, minGap: Double = 180) async -> Int {
        // 4.441：每一步为什么没跑，都写进 mirrorSyncLog —— 诊断报告直接读它。
        // 以前只写 NVTrace（用户在设置里翻日志），报告上看不出来「这次到底补没补」，
        // 于是「新片不进区」只能一轮轮猜。
        guard category.isFolderMirror else { return 0 }
        let key = category.rawValue
        guard Cloud115.shared.isLoggedIn else {
            CloudLibrary.mirrorSyncLog[key] = "115 没登录态，这一轮没补扫"
            return 0
        }
        // 4.443：**冷启动 60 秒内不自动补扫。**
        // 打开 App 那一下本来就有一堆事（片单落地、登录态、封面），再叠一条网盘扫描，
        // 真机上就是「打开就卡死」。这里让首屏先稳下来，用户过一会儿再切回来、
        // 或者 App 起来 60 秒后再进这一区就会正常补。
        // 4.454：**冷启动那一分钟内进区，不再「这一轮没补扫」了事。**
        //
        // 用户实测：4.453 报告里「补扫实况：网盘目录还没认到 · 刚启动，先让界面稳住，
        // 这一轮没补扫」——他开 App 就直接点进 LTXDA，正好撞在这 60 秒里。
        // 以前这一轮直接放弃，而 4.443 又把「20 秒自动续扫」去掉了，
        // 于是他不退出重进这一区，新片永远补不上。
        // 现在改成**排到启动 60 秒后自动补**（只列这一个目录，1～3 次请求）。
        if Date().timeIntervalSince(CloudLibrary.launchAt) < 60 {
            let wait = 60 - Date().timeIntervalSince(CloudLibrary.launchAt)
            CloudLibrary.mirrorSyncLog[key] = "刚启动，已排到启动后约 \(Int(wait.rounded(.up))) 秒自动补扫（不用退出重进）"
            CloudLibrary.scheduleMirrorAfterLaunch(category, delay: wait + 2)
            return 0
        }
        // 4.445：全盘扫在跑时**排队等它结束再补**，不再直接放弃。
        //
        // 报告里那句「全盘扫在跑 / 正在补别的目录，这次没扫」就是这个分支：
        // 用户进这一区时后台正巧在全盘扫（二十几个目录要跑一会儿），这一区这一轮就压根没补 ——
        // 他连着几次报「新加进去的片子没进来」，有一半撞在这个窗口上。
        // 现在最多等 30 秒，全盘扫一结束立刻补这一个目录（只列一个目录，1～3 次请求）。
        // 4.447：全盘扫在跑时**先等一会儿，等不到就排队**，绝不直接放弃。
        //
        // 等 20 秒是给「快扫完」的那一轮留机会（扫完立刻补，用户当场就能看到新片）；
        // 还没完就记成待办，`scan()` 收尾时自动补这一个目录 —— 以前是等 30 秒硬性放弃，
        // 用户报告里那句「这一轮还没补扫」就是这么来的，新片一直进不了区。
        if scanningOne || scanning {
            let deadline = Date().addingTimeInterval(20)
            while (scanningOne || scanning) && Date() < deadline {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            if scanningOne || scanning {
                CloudLibrary.queueMirror(category)
                CloudLibrary.mirrorSyncLog[key] = "全盘扫在跑，已排队（这一轮扫完立刻补这一个目录）"
                return 0
            }
        }
        if let t = CloudLibrary.mirrorSyncAt[key],
           Date().timeIntervalSince(t) < minGap {
            let left = Int((minGap - Date().timeIntervalSince(t)).rounded(.up))
            CloudLibrary.mirrorSyncLog[key] = "刚补过，还要等 \(left) 秒"
            return 0
        }
        let allNames = await mirrorFolderNames(for: category)
        guard !allNames.isEmpty else {
            CloudLibrary.mirrorSyncLog[key] = "网盘里没找到这个目录（根目录和挂载都没列出来）"
            NVTrace.note("scan-one · 没找到「\(category.title)」对应的网盘目录")
            return 0
        }
        // 4.443：一次最多扫 3 个同类目录。名字里带 LTX 的目录要是有十几个，
        // 一口气全扫就是十几趟网络活，界面能卡到用户以为死机。
        let folderNames = Array(allNames.prefix(3))
        CloudLibrary.mirrorSyncAt[key] = Date()
        CloudLibrary.mirrorSyncFolder[key] = allNames.joined(separator: " / ")
        var total = 0
        var incomplete = false
        for name in folderNames {
            total += await scanOneFolder(named: name)
            if (CloudLibrary.mirrorSyncFolder["!" + name] ?? "") == "incomplete" {
                incomplete = true
            }
        }
        if allNames.count > folderNames.count {
            CloudLibrary.mirrorSyncLog[key] =
                (CloudLibrary.mirrorSyncLog[key] ?? "")
                + " · 同类目录共 \(allNames.count) 个，这一轮先扫前 \(folderNames.count) 个"
        }
        if folderNames.count > 1 {
            CloudLibrary.mirrorSyncLog[key] =
                (CloudLibrary.mirrorSyncLog[key] ?? "")
                + " · 同一类目录扫了 \(folderNames.count) 个：「"
                + folderNames.joined(separator: "」「") + "」"
        }
        // 没扫全（有子目录被挡 / 预算用完）：以前是把「刚补过」的时间往前挪 20 秒，
        // 结果每 20 秒又自动扫一轮，一直占着网络 —— 现在不做这种自动续扫，
        // 等下一个 minGap（3 分钟）或用户手动再进这一区才补。
        _ = incomplete
        return total
    }

    /// 4.447：把「进这一区要补扫」记成待办（全盘扫正在跑时用）。
    static func queueMirror(_ category: VaultCategory) {
        guard category.isFolderMirror else { return }
        let key = category.rawValue
        pendingMirrorAt[key] = Date()
        if !pendingMirror.contains(key) { pendingMirror.append(key) }
    }

    /// 4.454：**冷启动那一分钟进区**时，把补扫排到「启动满 60 秒」之后自己跑。
    ///
    /// 4.447 的排队只在「全盘扫在跑」时生效；冷启动这条分支一直是直接放弃，
    /// 而 4.443 又去掉了自动续扫 → 用户开 App 直接点进 LTXDA 就永远看不到新片。
    /// 这里记一条定时待办，到点自己补一次（只列那一个目录）。
    nonisolated(unsafe) private static var launchMirrorScheduled: Set<String> = []

    static func scheduleMirrorAfterLaunch(_ category: VaultCategory, delay: Double) {
        guard category.isFolderMirror else { return }
        let key = category.rawValue
        guard !launchMirrorScheduled.contains(key) else { return }
        launchMirrorScheduled.insert(key)
        let secs = max(2, delay)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
            launchMirrorScheduled.remove(key)
            guard Cloud115.shared.isLoggedIn,
                  let c = VaultCategory(rawValue: key), c.isFolderMirror else { return }
            // minGap 0：这是他进过区却没补上的那一趟，不该再被「刚补过」挡掉
            _ = await CloudLibrary.shared.syncMirrorZone(c, minGap: 0)
        }
    }

    /// 4.447：全盘扫收尾时把排队的补扫立刻执行掉。
    ///
    /// 只在 `scan()` 的 defer 里调（那时 `scanning` 已经复位）。排太久的待办不再执行，
    /// 免得 App 被切到后台一小时回来还突然扫一堆；用户再进那一区会自动重排。
    static func flushPendingMirror() {
        guard !pendingMirror.isEmpty else { return }
        let now = Date()
        let fresh = pendingMirror.filter { key in
            guard let t = pendingMirrorAt[key] else { return false }
            return now.timeIntervalSince(t) < 15 * 60
        }
        pendingMirror.removeAll()
        pendingMirrorAt.removeAll()
        guard !fresh.isEmpty else { return }
        Task { @MainActor in
            for key in fresh {
                guard let c = VaultCategory(rawValue: key),
                      c.isFolderMirror,
                      Cloud115.shared.isLoggedIn else { continue }
                // minGap 0：这是用户进过区却没补上的活儿，不该再被「刚补过」挡掉
                _ = await CloudLibrary.shared.syncMirrorZone(c, minGap: 0)
            }
        }
    }

    /// 只扫一个目录（名字已知）：把里面新丢进去的片子并进库，老条目的归区跟着目录纠正。
    @discardableResult
    func scanOneFolder(named name: String) async -> Int {
        let folderName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // 全盘扫正在跑的时候不插进来：两边都是「读一遍 nodes → 写回去」，
        // 撞上了后写的那一份会把另一份刚补的条目盖掉（少几条，用户又看不着）。
        guard !folderName.isEmpty, Cloud115.shared.isLoggedIn,
              !scanningOne, !scanning else {
            CloudLibrary.mirrorSyncLog[folderName] = "全盘扫在跑 / 正在补别的目录，这次没扫"
            return 0
        }
        scanningOne = true
        defer { scanningOne = false }

        // 目录 cid：先看挂载表，再列一次根目录，最后按名字搜一次
        // 4.454：三处「按名字找目录」都改成规范化比对。
        // 以前是 `$0.name == folderName` 死比：挂载表里那个名字和网盘里的真名
        // 差一个空格 / 全角标点，这里就一路落空 → 补扫永远写「115 里没找到这个目录」。
        var cid = mounts.first(where: { CloudLibrary.sameFolderName($0.name, folderName) })?.cid ?? ""
        if cid.isEmpty, let root = try? await Cloud115.shared.listFolder(cid: "0") {
            cid = root.folders.first(where: {
                CloudLibrary.sameFolderName($0.name, folderName)
            })?.pickcode ?? ""
        }
        if cid.isEmpty,
           let hits = try? await Cloud115.shared.searchFolders(keyword: folderName, limit: 20) {
            cid = hits.first(where: { CloudLibrary.sameFolderName($0.name, folderName) })?.pickcode ?? ""
        }
        guard !cid.isEmpty else {
            CloudLibrary.mirrorSyncLog[folderName] = "115 里没找到这个目录（挂载表、根目录、搜索都没命中）"
            NVTrace.note("scan-one · 115 里没找到目录「\(folderName)」")
            return 0
        }

        let packFolder = CloudLibrary.isLtxLadaPack(folderName)
        let kakaFolder = CloudLibrary.isKakaSeries(folderName)
        let eutvbFolder = CloudLibrary.isEutvbPack(folderName)
        let depth = (packFolder || kakaFolder || eutvbFolder) ? 3 : 1

        // 4.442：**先试「一次取全」。**
        // 合集类目录是「每部片一个文件夹」，逐层列目录要几百次请求，115 半路风控一挡，
        // 后面那截目录就一条都进不来 —— 这就是「新加入的片子压根不进区」的真根子
        // （报告里库 514 条、实际目录 600 多条，差的那几十上百部全丢在被挡的那截）。
        // 现在先用搜索接口在这个目录里递归取（两三页就完），拿到的比逐层翻多就用它，
        // 少了（接口不给全）再退回逐层翻，两条路取并集，谁多留谁。
        var files: [(CloudFile, String)] = []
        var byPC: [String: (CloudFile, String)] = [:]
        var viaSearch = -1
        var viaWalk = -1
        if packFolder || kakaFolder || eutvbFolder {
            let searched = (try? await Cloud115.shared.searchVideos(cid: cid)) ?? []
            var walkedPairs: [(CloudFile, String)] = []
            // 4.443：**搜索取到够多就不再逐层翻。**
            //
            // 4.442 是两条路无条件都跑一遍（搜索 + 逐层翻），合集目录有几百个子目录，
            // 逐层翻就是几百次请求、每次还带 50ms 间隔，真机上这一趟能跑几分钟，
            // 界面就一直停在「正在扫」——用户看到的就是「打开就卡死」。
            // 现在：搜索一页 500 条、几页就能把这个目录取全，够 120 条就直接用它，
            // 只有搜索取不到 / 明显太少（接口改了口径）才退回逐层翻补齐。
            if searched.count < 120 {
                do {
                    walkedPairs = try await walk(cid: cid, depth: depth, label: folderName)
                    viaWalk = walkedPairs.count
                } catch {
                    CloudLibrary.mirrorSyncLog[folderName] =
                        "逐层翻目录失败：\(Cloud115.humanError(error))"
                    NVTrace.note("scan-one · 「\(folderName)」逐层翻失败：\(Cloud115.humanError(error))")
                }
            } else {
                // -2 = 这一轮没跑逐层翻（诊断里单独显示，不写 0 免得看着像扫空了）
                viaWalk = -2
            }
            // 搜索接口带 cid 就是「只在这个目录里查（含子目录）」。但它要是哪天改成
            // 全盘查，一口气会回来两万多条、把别的区的片也标成这一区 —— 这种量级一眼能认出来，
            // 超过「逐层翻到的那份」四倍就当它不可信，只认逐层翻的结果。
            let cap = max(walkedPairs.count, 200) * 4
            if !searched.isEmpty, searched.count <= cap {
                viaSearch = searched.count
                for f in searched where !Cloud115.isFragmentName(f.name) {
                    byPC[f.pickcode] = (f, "")
                }
            }
            for pair in walkedPairs where byPC[pair.0.pickcode] == nil {
                byPC[pair.0.pickcode] = pair
            }
            files = Array(byPC.values)
        } else {
            do {
                files = try await walk(cid: cid, depth: depth, label: folderName)
            } catch {
                CloudLibrary.mirrorSyncLog[folderName] = "列目录失败：\(error.localizedDescription)"
                NVTrace.note("scan-one · 「\(folderName)」这次列不出来：\(error.localizedDescription)")
                return 0
            }
        }
        let incomplete = walkShort || walkFailed > 0
        guard !files.isEmpty else {
            CloudLibrary.mirrorSyncLog[folderName] = "目录列出了 0 个视频文件"
            CloudLibrary.mirrorSyncFolder["!" + folderName] = "incomplete"
            return 0
        }

        // 先摊成字典（同一个 id 只留一条，别用 uniqueKeysWithValues —— 重号会直接崩）
        var collected: [String: Node] = [:]
        collected.reserveCapacity(nodes.count + files.count)
        for n in nodes where collected[n.id] == nil { collected[n.id] = n }

        let plan = CloudLibrary.plan(for: folderName)
        let fileNames = files.map { $0.0.name }
        let rows = await Task.detached(priority: .utility) {
            fileNames.map { CloudLibrary.parseRow($0) }
        }.value

        var added = 0
        var touched = 0
        var fileTick = 0
        // 4.479：`Task.yield()` 不会让 RunLoop 转一圈，主线程还是收不到手势 ——
        // 这里改成「每跑 6ms 真睡 2ms」，扫几千条时手照样划得动。
        var lastBreath = CFAbsoluteTimeGetCurrent()
        for (i, pair) in files.enumerated() {
            let file = pair.0
            let subFolder = pair.1
            let parsed = i < rows.count ? rows[i] : CloudLibrary.parseRow(file.name)
            fileTick += 1
            if fileTick % 64 == 0,
               CFAbsoluteTimeGetCurrent() - lastBreath >= 0.006 {
                try? await Task.sleep(nanoseconds: 2_000_000)
                lastBreath = CFAbsoluteTimeGetCurrent()
            }

            let folderLabel = (packFolder || kakaFolder || eutvbFolder)
                ? folderName
                : (subFolder.isEmpty ? folderName : subFolder)
            var src = packFolder
                ? CloudLibrary.packItemSrc(fileName: file.name, folder: subFolder)
                : (plan?.src ?? "")
            if src.isEmpty { src = "日本无码" }
            let zone = packFolder ? CloudLibrary.packCat
                : (kakaFolder ? CloudLibrary.kakaCat
                    : (eutvbFolder ? CloudLibrary.eutvbPackCat : (plan?.cat ?? "115·无码破解")))

            if var old = collected[file.pickcode] {
                var changed = false
                if old.cat != zone, (packFolder || kakaFolder || eutvbFolder) {
                    old.cat = zone
                    changed = true
                }
                if (packFolder || kakaFolder || eutvbFolder), old.folder != folderLabel {
                    old.folder = folderLabel
                    changed = true
                }
                if packFolder, old.src != src {
                    old.src = src
                    changed = true
                }
                if (old.addedAt ?? 0) == 0, file.addedAt > 0 {
                    old.addedAt = file.addedAt
                    changed = true
                }
                // 4.447：老条目补「本机首次见到」的时间。
                // 4.445 起排序优先用它，可只有**新建**条目才写，早埋在库里的那批永远是 0，
                // 诊断里「有 firstSeen 0/614 条」就是这么来的 —— 那批只能退回 115 的旧时间，
                // 用户新丢进去的片反而排到后面。这里用 115 给的加入时间填上（顺序不变），
                // 至少让这一格的排序键有值，不再全靠兜底。
                if old.seenAt == nil, file.addedAt > 0 {
                    old.seenAt = file.addedAt
                    changed = true
                }
                if !file.folderID.isEmpty, old.cid != file.folderID {
                    old.cid = file.folderID
                    changed = true
                }
                if changed {
                    collected[file.pickcode] = old
                    touched += 1
                }
                continue
            }
            collected[file.pickcode] = Node(id: file.pickcode,
                                            title: parsed.title,
                                            code: parsed.code,
                                            cat: zone,
                                            res: parsed.res,
                                            size: file.size,
                                            date: "",
                                            folder: folderLabel,
                                            h: 0,
                                            src: src,
                                            cid: file.folderID.isEmpty ? cid : file.folderID,
                                            addedAt: file.addedAt > 0 ? file.addedAt : nil,
                                            seenAt: Int(Date().timeIntervalSince1970))
            added += 1
        }

        let inLib = collected.values.filter { $0.folder == folderName }.count
        var how = "扫到 \(files.count) 个视频"
        if packFolder || kakaFolder || eutvbFolder {
            how += "（一次取全 \(viaSearch < 0 ? 0 : viaSearch) · 逐层翻 "
                + (viaWalk == -2 ? "这轮没跑" : "\(viaWalk < 0 ? 0 : viaWalk)") + "）"
        }
        if incomplete {
            how += " · 没扫全：\(walkFailed) 个目录没列出来"
                + (walkAborted ? "（115 风控冷却，先收手）" : "")
                + (walkShort ? " · 目录预算用完" : "")
        }
        CloudLibrary.mirrorSyncFolder["!" + folderName] = incomplete ? "incomplete" : "ok"
        if added > 0 || touched > 0 {
            nodes = await CloudLibrary.sortedListOffMain(collected, preferCN: CloudLibrary.preferCN)
            save()
            CloudLibrary.mirrorSyncLog[folderName] =
                how + " · 新增 \(added) · 纠正 \(touched) · 库里这一目录 \(inLib) 条"
            NVTrace.note("scan-one · 「\(folderName)」\(how) · 新增 \(added) 部 · 库里这一目录 \(inLib) 条")
        } else {
            CloudLibrary.mirrorSyncLog[folderName] = how + " · 都是库里已有的（新增 0）"
            NVTrace.note("scan-one · 「\(folderName)」没有新片 · \(how)")
        }
        return added
    }

    // MARK: - 扫描

    /// 扫一遍：只扫你挂载的目录（没设挂载就按常见目录名自动认），补新片。
    ///
    /// 抓片子分两步，这是这一版最重要的改动：
    ///   1. 先把列出来的文件**直接入档**（画质先留空），扫一个目录就落盘一次 ——
    ///      这样你刚往 115 里丢进去的 LTX / Jasna 新片，扫完立刻就在专区里出现，能点开播；
    ///   2. 再回头一部部问 115 要真实宽高（一次最多 80 部，问多了会被限流），
    ///      问到的把画质补上、4K 的归到 4K 区。没轮到的下次接着补，不影响看片。
    ///
    /// 以前是「先探分辨率再入档」，新片一多就卡在探测上，看起来像没同步到。
    /// - Parameter quick: true = 只入档不探分辨率（回前台 / 进页面时用，秒出一版）
    /// - Returns: 这一轮新加进来的部数
    @discardableResult
    /// - Parameter force: 人手动点了「同步片库」时为 true。
    ///   这一趟不看批活闸、所有目录都扫（只多让路），用户就在等结果，
    ///   不能因为前面卡过一下就把一半目录跳过去。
    func scan(quick: Bool = false, force: Bool = false) async -> Int {
        guard !scanning else { return 0 }
        scanning = true
        // 4.463：这一轮扫盘的总预算。手点同步给足（用户就在等），自动/快扫短。
        // 到点收手，已扫完的目录都已经落盘，剩下的下一轮接着扫。
        scanRoundDeadline = Date().addingTimeInterval(force ? 300 : (quick ? 60 : 150))
        CloudLibrary.diagScanning = true
        // 4.447：收尾时把「扫盘途中进过目录镜像区、被排队挡下」的补扫立刻执行掉。
        defer {
            scanning = false
            CloudLibrary.diagScanning = false
            CloudLibrary.diagNodeCount = nodes.count
            CloudLibrary.flushPendingMirror()
        }

        // 先装片单，这一步不需要登录
        progressText = "正在同步分类片单…"
        _ = await mergeCatalog()
        // 4.443：扫盘前先把「115 目录 → 专区」这套映射按网盘真实目录对一遍。
        // 老挂载表里的目录一改名 / 一转存就对不上，plan 认不出 → 直接跳过 →
        // 新片进不了专区（用户说的「以前的设置现在都不扫描了」）。
        // 6 小时一次，手动点同步时必做。
        if Cloud115.shared.isLoggedIn,
           force || Date().timeIntervalSince(CloudLibrary.lastFolderMapAt) > 6 * 3600 {
            await rebuildFolderMap(reason: force ? "手动同步前" : "开机对账")
        }
        guard Cloud115.shared.isLoggedIn else {
            progressText = nodes.isEmpty
                ? "片单没取到，先到「115 库」登录一次再同步"
                : "片单 \(count) 部已就绪；115 没登录，跳过扫网盘"
            return 0
        }
        if !nodes.isEmpty { progressText = "已有 \(nodes.count) 部，正在扫 115 补新片…" }
        lastAdded = 0

        var collected: [String: Node] = [:]
        for n in nodes { collected[n.id] = n }
        var added = 0
        // 卡卡那一格的自查：这一轮在它里面列到多少条视频、去重前收了多少条。
        // 分区部数和网盘对不上时，靠这两个数分清是「没扫到」还是「被并掉了」。
        var kakaListedFiles = 0
        var scannedKaka = false
        // 合集那一格的自查（同上）：目录里列到多少条视频、这一轮目录预算有没有用完
        var packListedFiles = 0
        var scannedPack = false
        var packShort = false
        /// 这一轮各目录**真实列到**的 pickcode 全集（对账用）。
        ///
        /// 扫盘是先「把所有老条目塞进候选」再逐目录覆盖的，所以网盘里已经删掉/搬走的文件
        /// 永远留在库里、标签也留着 —— 集合区就会出现「点开播报文件不存在(20018)」的死卡。
        /// 只有「这一轮没出过错、目录也翻完了」时才敢拿它来对账。
        var seenThisRound = Set<String>()
        // 周更落地目录（2026欧美TVB4K合集）的自查：这一轮读到多少条视频。
        // 欧美TVB 区少片时，先看这个数，分清是「没读到目录」还是「读到了但没过门槛」。
        var weeklyListedFiles = 0
        var scannedWeekly = false
        // 这一轮到底是「真扫到了那个目录」还是「目录不在、退回落地目录兜底」
        var weeklyFolderSeen = false
        // 这一轮在网盘里**真看到**的 pickcode（对账就靠它）。
        // 注意不能用 collected —— 那是「库里已有的 + 新扫到的」，网盘里删了的也还在里面。
        var seenIDs = Set<String>()
        var hadFailure = false
        // 4.455：**Jasna / LTX 两区做目录对账用**（声明必须在 `scan()` 这一层，
        // 循环体内和收尾段都要用；放在循环里会出「cannot find in scope」）。
        // cat（115·Lada / 115·LTX）→ 这一轮真正扫到的目录名（规范化后）
        var scannedCatNames: [String: Set<String>] = [:]
        // 该 cat 里有目录「子文件夹没翻完」的，记一笔 —— 这种轮次不能对账
        var catShort: Set<String> = []
        // 这一轮有没有被「批活闸」中途掐掉：掐掉的那轮不能拿来清老库
        var aborted = false
        // 4.416：这一轮扫盘是「跑到一半被中断」还是「真的扫完了但没认出周更目录」。
        // 以前两种都写成「根目录里没找到周更目录」，文件夹明明在根目录里列着 ——
        // 用户看着两句话自相矛盾，也查不出到底哪错了。
        var scanInterrupted = false

        // 扫哪些目录（4.410 重写）：**只扫「目录 → 分区」表里认得出的目录**。
        //
        // 用户的口径：115 库扫描的文件夹应该对应各分区的文件夹名下的资源。
        // 以前是「认得出名字的算一类，认不出的整块当日本无码」——
        // 于是「国产原版 TS」「G」「云下载」这些没有分区的目录也被整块扫进来
        // （他机器上：国产 3107 + 其它 14766），115 库里一半是永远没地方显示的条目，
        // 还白打了几百次 115 接口。现在表里没有的目录一律不扫，只记一笔「跳过了」。
        var targets: [(cid: String, name: String, src: String)] = []
        // 这一轮没扫的目录（没有对应分区），状态行里照实写出来，不闷着
        var skippedFolders: [String] = []
        // 4.446：**用户挂了目录，就只扫挂的那几个。**
        //
        // 以前挂了 9 个目录，下面还会把「根目录里认得出分区的目录 + 周更目录 +
        // 索菲娅目录 + 卡卡/TVB 子层」全加进扫描清单 —— 挂 9 个实际扫 27 个，
        // 用户说的「同步就同步这几个文件夹」根本没生效，还白打几百次 115 接口。
        // 现在：挂载列表非空 → 扫描目标只来自挂载列表；为空才走自动认目录那条老路。
        let onlyMounted = !mounts.isEmpty
        if !mounts.isEmpty {
            for m in mounts {
                if let p = CloudLibrary.plan(for: m.name) {
                    targets.append((m.cid, m.name, p.src))
                    continue
                }
                // 挂的是一个「大类」目录（名字对不上任何分区）：只看它下面一层，
                // 子目录里对得上分区的才扫。以前这里整块当日本无码收 ——
                // 那 14766 条「其它」就是这么来的。
                if let listed = try? await Cloud115.shared.listFolder(cid: m.cid) {
                    var hits = 0
                    for sub in listed.folders {
                        guard let p = CloudLibrary.plan(for: sub.name) else { continue }
                        if !targets.contains(where: { $0.cid == sub.pickcode }) {
                            targets.append((sub.pickcode, sub.name, p.src))
                        }
                        hits += 1
                    }
                    if hits == 0 { skippedFolders.append(m.name) }
                } else {
                    // 列不出来 ≠ 这个目录不存在：这一轮不能拿去对账
                    hadFailure = true
                    skippedFolders.append(m.name)
                }
            }
        }

        // 根目录只列一次（4.356.0）。
        // 115 的风控是按请求次数累加的。以前这一段把 cid=0 连列了五遍
        // （国产 / 欧美 / 卡卡 / TVB / LTXDA 各一遍），排到后面那几遍经常
        // 超时或被挡 ——「卡卡」「LTXDA 合集」这两个最后的探测就静默失败，
        // 界面上却写成「没找到那个文件夹（可能改名或挪了位置）」。
        // 用户看到的是假消息，真正的毛病是自己把自己限流了。
        // 声明放在 do 外面：后面那几条自查记录要拿它区分「根目录没列出来」和「真没这个名字」。
        var rootFolders: [CloudFile]? = nil
        var rootFail = ""
        // 周更目录真的找不到时，退回「下载落地目录」兜底扫的那几个 cid。
        // 兜底扫的目录里只认得出 8 大厂的片，别把整盘别的东西搬进库里。
        var weeklyLooseCIDs = Set<String>()
        // 索菲娅：网盘里真有一个「Sophia Locke / 索菲亚」目录就记下来，
        // 没找到就走全盘搜索兜底（她的片常被丢在「云下载」那种目录里）。
        var sophiaFolders: [String] = []

        do {
            do {
                rootFolders = try await Cloud115.shared.listFolder(cid: "0").folders
            } catch {
                rootFail = error.localizedDescription
                // 只重试这一次：115 罚得越打越久，硬打只会更糟
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if let again = try? await Cloud115.shared.listFolder(cid: "0") {
                    rootFolders = again.folders
                    rootFail = ""
                }
            }
            if let rootFolders {
                // 诊断日志里留一份根目录清单：万一哪天真改名了，能直接看出现在叫什么
                NVTrace.note("root-list · 115 根目录 \(rootFolders.count) 个文件夹："
                             + rootFolders.map(\.name).joined(separator: " / "))
                // 根目录里每个目录按表认：认得出就扫（对到它那一格），认不出的不扫
                // 4.446：只在「没挂载」时才这么自动认 —— 挂了就只扫挂的那几个。
                if !onlyMounted {
                    for f in rootFolders {
                        if let p = CloudLibrary.plan(for: f.name) {
                            if !targets.contains(where: { $0.cid == f.pickcode }) {
                                targets.append((f.pickcode, f.name, p.src))
                            }
                        } else {
                            skippedFolders.append(f.name)
                        }
                    }
                }
            } else {
                // 根目录没列出来：不能说「文件夹没了」，这一轮也不能拿去对账
                hadFailure = true
                NVTrace.note("root-list-fail · 115 根目录没列出来：\(rootFail)")
                if mounts.isEmpty {
                    progressText = "115 根目录这次没列出来（网络或被挡），稍后会自动再试"
                    save()
                    return 0
                }
            }

            // 卡卡 / 欧美TVB 中文合集 / LTXDA 合集这几个「整块镜像成一格」的目录，
            // 4.410 起不再单独补：它们都在 plan(for:) 那张表里，
            // 根目录和挂载目录的子层都已经按表认过一遍，认到就扫，重复一次只是白打接口。

            // 「2026欧美TVB4K合集」这类**周更落地下载目录**：按用户要求必须读到。
            //
            // 以前只靠 `westernFolder(名字)` 顺带认出来（名字里带「欧美」就算），
            // 有三个漏洞：
            //   1. 用户把目录改名成不带「欧美」的写法 → 直接漏扫，欧美TVB 区那批新片就没了
            //   2. 目录被收在「欧美系列4K」这类大类下面 → 根目录这一层认不到
            //   3. 读到了也没个准数，用户看不出到底扫进来几部
            // 现在按设置里那个目录名（含默认名）显式认，根目录没有就往下翻一层。
            let weeklyNames = CloudLibrary.weeklyFolderNames()
            if !onlyMounted, let rootList = rootFolders, !weeklyNames.isEmpty {
                for f in rootList where CloudLibrary.isWeeklyFolder(f.name) {
                    if !targets.contains(where: { $0.cid == f.pickcode }) {
                        targets.append((f.pickcode, f.name, "欧美"))
                    }
                }
                // 根目录里一个都没认到：再往已挂目录的子层翻一层
                if !targets.contains(where: { CloudLibrary.isWeeklyFolder($0.name) }) {
                    for t in targets {
                        guard let listed = try? await Cloud115.shared.listFolder(cid: t.cid) else { continue }
                        for sub in listed.folders where CloudLibrary.isWeeklyFolder(sub.name) {
                            if !targets.contains(where: { $0.cid == sub.pickcode }) {
                                targets.append((sub.pickcode, sub.name, "欧美"))
                                NVTrace.note("子层找到周更目录：\(t.name) / \(sub.name)")
                            }
                        }
                    }
                }
                // 还有一种藏法：被挪进更深的层级，或者改名改到跟设置里那串名字
                // 都不沾边。以前到这一步就收工，界面写「没找到周更目录」，
                // 用户明明有这个文件夹却永远扫不到。这里直接用 115 的搜索接口
                // 按目录名搜（全盘，两页封顶），搜到哪个就扫哪个。
                if !targets.contains(where: { CloudLibrary.isWeeklyFolder($0.name) }) {
                    var keys = Array(weeklyNames.prefix(3))
                    keys += ["TVB4K", "TVB 4K", "欧美TVB", "周更"]
                    var hit = ""
                    for k in keys {
                        guard hit.isEmpty else { break }
                        guard let found = try? await Cloud115.shared.searchFolders(keyword: k, limit: 40) else {
                            continue
                        }
                        for f in found where CloudLibrary.isWeeklyFolder(f.name) {
                            if !targets.contains(where: { $0.cid == f.pickcode }) {
                                targets.append((f.pickcode, f.name, "欧美"))
                            }
                            hit = f.name
                            NVTrace.note("按名字搜到周更目录：\(f.name)（关键词「\(k)」）")
                            break
                        }
                        try? await Task.sleep(nanoseconds: 350_000_000)
                    }
                }
                // 搜也搜不到：这个目录此刻真的不在网盘里。
                // 那就退回「下载落地目录」兜底：8 大厂的片先按片名认出来收进欧美TVB，
                // 别让新下的片埋在「云下载」里一条都看不见。
                // 只收认得出厂牌的片（下面入库时按 weeklyLoose 过滤），不搬整盘。
                if !targets.contains(where: {
                    CloudLibrary.isWeeklyFolder($0.name) || weeklyLooseCIDs.contains($0.cid)
                }) {
                    for f in rootList where CloudLibrary.isWeeklyLandingName(f.name) {
                        if !targets.contains(where: { $0.cid == f.pickcode }) {
                            targets.append((f.pickcode, f.name, "欧美"))
                        }
                        weeklyLooseCIDs.insert(f.pickcode)
                        NVTrace.note("周更目录这次没找到：先把「\(f.name)」当落地目录扫，只收 8 大厂的片")
                        break
                    }
                }
            }

            // 索菲娅（Sophia Locke）：她的片散在「云下载」和各家上传者自己的目录里。
            // ① 先按目录名找（在根目录或已挂目录的子层里）；
            // ② 还找不到就全盘搜一遍目录名；
            // ③ 目录也没有，就按文件名搜（sophia / sophialocke / 索菲亚），
            //    搜到的片直接进库并打上「Sophia Locke」标，专区才收得全。
            do {
                if onlyMounted {
                    // 只扫挂载的那几个：索菲娅以挂的目录为准，不去全盘搜目录
                    for m in mounts where CloudLibrary.isSophiaFolder(m.name) {
                        sophiaFolders.append(m.cid)
                    }
                } else {
                var names = ["Sophia Locke", "Sophia", "索菲亚", "索菲娅"]
                var foundNames = Set<String>()
                for f in (rootFolders ?? []) where CloudLibrary.isSophiaFolder(f.name) {
                    if !targets.contains(where: { $0.cid == f.pickcode }) {
                        targets.append((f.pickcode, f.name, "欧美"))
                    }
                    sophiaFolders.append(f.pickcode)
                    foundNames.insert(f.pickcode)
                }
                if sophiaFolders.isEmpty {
                    for t in targets {
                        guard let listed = try? await Cloud115.shared.listFolder(cid: t.cid) else { continue }
                        for sub in listed.folders where CloudLibrary.isSophiaFolder(sub.name) {
                            if !targets.contains(where: { $0.cid == sub.pickcode }) {
                                targets.append((sub.pickcode, sub.name, "欧美"))
                                NVTrace.note("子层找到索菲娅目录：\(t.name) / \(sub.name)")
                            }
                            sophiaFolders.append(sub.pickcode)
                            foundNames.insert(sub.pickcode)
                        }
                    }
                }
                if sophiaFolders.isEmpty {
                    for k in names {
                        guard let found = try? await Cloud115.shared.searchFolders(keyword: k, limit: 40) else { continue }
                        for f in found where CloudLibrary.isSophiaFolder(f.name) {
                            if !foundNames.contains(f.pickcode) {
                                if !targets.contains(where: { $0.cid == f.pickcode }) {
                                    targets.append((f.pickcode, f.name, "欧美"))
                                }
                                sophiaFolders.append(f.pickcode)
                                foundNames.insert(f.pickcode)
                                NVTrace.note("按名字搜到索菲娅目录：\(f.name)（关键词「\(k)」）")
                            }
                        }
                        if !sophiaFolders.isEmpty { break }
                        try? await Task.sleep(nanoseconds: 300_000_000)
                    }
                }
                }
            }

            // 根目录没认出来就再往下找一层：有人会把卡卡 / LTXDA 合集 / TVB 合集
            // 收在「欧美系列4K…」「国产原版」这类大类下面。
            // 只翻已经要扫的那几个目录，不整盘乱翻（115 会限流）。
            // 一趟列表同时认三种：以前只认 TVB，卡卡和 LTXDA 藏在子层就永远找不到。
            // 4.446：挂了目录就只扫挂的那些，不再去子层翻卡卡 / TVB / LTXDA。
            let missingKaka = onlyMounted ? false
                : !targets.contains(where: { CloudLibrary.isKakaSeries($0.name) })
            let missingPack = onlyMounted ? false
                : !targets.contains(where: { CloudLibrary.isLtxLadaPack($0.name) })
            let missingTvb = onlyMounted ? false
                : !targets.contains(where: { CloudLibrary.isEutvbPack($0.name) })
            if missingKaka || missingPack || missingTvb {
                for t in targets {
                    guard let listed = try? await Cloud115.shared.listFolder(cid: t.cid) else { continue }
                    for sub in listed.folders {
                        let isKaka = CloudLibrary.isKakaSeries(sub.name)
                        let isPack = CloudLibrary.isLtxLadaPack(sub.name)
                        let isTvb = CloudLibrary.isEutvbPack(sub.name)
                        guard isKaka || isPack || isTvb else { continue }
                        if !targets.contains(where: { $0.cid == sub.pickcode }) {
                            let src = isKaka || isTvb
                                ? "欧美"
                                : (CloudLibrary.sourceOf(sub.name) ?? "LTX")
                            targets.append((sub.pickcode, sub.name, src))
                            NVTrace.note("子层找到专栏目录：\(t.name) / \(sub.name)")
                        }
                    }
                }
            }

            // 4.416：**扫盘顺序按分区优先级排。**
            // 周更落地目录（2026欧美TVB4K合集）以前永远排在队尾，而这一轮随时可能被掐断
            // （`HeavyGuard` 一拉闸就 break），于是它永远轮不到 —— 界面还写「根目录里没找到
            // 周更目录」，可它就在根目录里列着（用户诊断报告里那两句话自相矛盾）。
            // 现在用户最在意的那几个专区目录排最前，掐也先掐没分区的杂物。
            // 4.437：**断点续扫。**
            //
            // 以前每轮都从「周更 → 卡卡 → LTXDA 合集 → …」重头排一遍，而这一轮随时会被
            // 批活闸掐断（`HeavyGuard` 一拉就 break）。于是每轮只有队首那一两个目录真正扫到，
            // 排在后面的「LTXDA 合集」永远轮不到 —— 用户把新片丢进那个文件夹，
            // 界面里能看见，专区里永远没有，片单总数也一直不动。
            // 现在把上一轮没扫到的目录排到最前面：哪怕一次只扫得动两个，几轮下来也会轮完。
            let pendingNames = Set(CloudLibrary.scanPending)
            targets = targets.enumerated().sorted { l, r in
                let lpPending = pendingNames.contains(l.element.name)
                let rpPending = pendingNames.contains(r.element.name)
                if lpPending != rpPending { return lpPending }
                let lp = CloudLibrary.scanPriority(l.element.name)
                let rp = CloudLibrary.scanPriority(r.element.name)
                if lp != rp { return lp < rp }
                return l.offset < r.offset
            }.map { $0.element }

            // 一个能扫的目录都没有：别装作扫过了，照实说清楚没扫的是哪几个
            if targets.isEmpty {
                CloudLibrary.saveScanScope(scanned: [], skipped: skippedFolders)
                progressText = "115 里没有对应分区的目录，这一轮没扫"
                    + (skippedFolders.isEmpty ? ""
                       : "（没扫：" + skippedFolders.prefix(6).joined(separator: "、") + "）")
                save()
                return 0
            }
            // 这一轮扫了哪些目录、各自喂给哪一格，记下来给「115 库」顶上那行用
            CloudLibrary.saveScanScope(
                scanned: targets.map { ($0.name, CloudLibrary.plan(for: $0.name)?.zone ?? "") },
                skipped: skippedFolders)

            // 4.437：这一轮真正扫完的目录名，以及被批活闸跳过的。
            // 扫完一轮后「没扫到的」会落盘成 pending，下一轮从它们接着扫。
            var scannedNames: [String] = []

            for t in targets {
                // 4.463：**这一轮扫盘总时长到点就收手。**
                // 9 个目录各守 75 秒，合起来能到十分钟 —— 以前没人管这一层。
                // 现在到点就停，剩下的目录下一轮接着扫（已扫的都已落盘）。
                if !force, Date() > scanRoundDeadline {
                    scanInterrupted = true
                    aborted = true
                    progressText = "这一轮扫盘时间到（\(quick ? 60 : 150) 秒），剩下的目录下次接着扫"
                    NVTrace.note("scan-budget · 扫盘总时长到点（\(quick ? 60 : 150)s），"
                                 + "这一轮扫了 \(scannedNames.count)/\(targets.count) 个目录，剩下的下一轮接着扫")
                    break
                }
                // 4.329/378：批活闸拉下来了（主线程被按住过）就别继续扫了。
                // 这个类是 @MainActor 的，扫的时候每一部片的标题清洗 / 认番号都占着主线程；
                // 停下来最多是这一轮少发现几部新片，下次进「115 库」手动同步一样能补上。
                //
                // 4.435：**周更目录这一格例外。**
                // 4.437：**按目录整块镜像的那几格全部例外**（周更 / 卡卡 / LTXDA 合集 /
                // 欧美TVB 中文合集 / 索菲娅）。
                //
                // 为什么必须这样：用户天天盯着的那几格全部是「网盘里那个文件夹的镜像」，
                // 新片进不进得来只取决于这个目录扫没扫。而旧写法闸一拉就 break，
                // 排在队首之外的目录永远轮不到 —— 用户 12-17 那两份报告里，
                // 「LTXDA 合集」列表 7 部、查表 519 部，新丢进文件夹的片一条都没进来，
                // 就是因为它排在周更、卡卡后面，每轮都在它前面被掐断。
                // 现在：关键目录哪怕闸已拉也扫完（最多多花几秒），其余目录跳过、
                // 记进 pending，下一轮排到最前面接着扫。
                let keyMirror = CloudLibrary.isKeyMirrorFolder(t.name)
                    || weeklyLooseCIDs.contains(t.cid)
                if HeavyGuard.aborted && !force {
                    if keyMirror {
                        NVTrace.note("scan-key-force · 批活闸已拉，仍把「\(t.name)」扫完（关键专区目录）")
                    } else {
                        NVTrace.note("scan-defer · 批活闸已拉，这一轮先跳过「\(t.name)」，下一轮从它接着扫")
                        aborted = true
                        scanInterrupted = true
                        continue
                    }
                }
                progressText = "正在扫「\(t.name)」…"
                // 这一轮扫的目录是不是周更落地目录（2026欧美TVB4K合集）：
                // 放 do 外面，后面 depth / 打标 / 自查都要用
                let weeklyFolder = CloudLibrary.isWeeklyFolder(t.name)
                // 周更目录这次没找到时临时当落地目录扫的那几个（云下载 / 最近接收…）
                let weeklyLoose = weeklyLooseCIDs.contains(t.cid)
                let files: [(CloudFile, String)]
                do {
                    // 卡卡那个文件夹常按「厂牌 / 年份 / 每部片一个文件夹」分层放，
                    // 只扫一层会漏掉大半：这一格下到三层，其余照旧一层。
                    // 周更落地目录（2026欧美TVB4K合集）也下三层：下载器有时候
                    // 会把一部片留在自己的子文件夹里，只看一层就整部漏掉。
                    // 索菲娅的目录同理（她的片常按年份 / 拍摄地分层）。
                    let depth = (CloudLibrary.isKakaSeries(t.name)
                                 || CloudLibrary.isEutvbPack(t.name)
                                 || CloudLibrary.isLtxLadaPack(t.name)
                                 || weeklyFolder
                                 || sophiaFolders.contains(t.cid)) ? 3
                              : (weeklyLoose ? 2 : 1)
                    var got = try await walk(cid: t.cid, depth: depth, label: t.name)
                    let walkedCount = got.count
                    // 4.472：**Sophia 这三个目录用搜索接口再补一遍。**
                    //
                    // 用户报「115 库里关于 Sophia Locke 的片子不止这区看到的这些」：
                    // 她的三个挂载目录（PART 1+2 / PART 3 / _mylf_pack_4k）是三层结构，
                    // walk 的目录预算（300 个）× 75 秒截止 + 风控，翻到一半就停了，
                    // 剩下的片这一轮当没看见 → 专区里只有几十部。
                    // 115 的搜索接口带 cid 就是「递归列这个目录」，一页 500 条、最多 8 页，
                    // 几个请求就能把整个目录的片子（连同真实加入时间）一次取完。
                    if sophiaFolders.contains(t.cid) {
                        if let more = try? await Cloud115.shared.searchVideos(cid: t.cid), !more.isEmpty {
                            var have = Set(got.map { $0.0.pickcode })
                            for f in more where !have.contains(f.pickcode) {
                                have.insert(f.pickcode)
                                got.append((withFolder(f, f.folderID), t.name))
                            }
                            NVTrace.note("索菲娅目录补全：\(t.name) 逐层 \(walkedCount) + 搜索补进 \(got.count - walkedCount)")
                        }
                    }
                    files = got
                } catch {
                    // 一个目录列不出来不影响别的目录，接着扫下一个。
                    // 但要记一笔：有目录没列出来这一轮就不能对账，否则会把整格的片误判成「网盘里没了」
                    hadFailure = true
                    progressText = "「\(t.name)」这次没列出来，稍后自动再试"
                    continue
                }
                var freshHere = 0
                var touched = 0
                scannedNames.append(t.name)
                // 4.455：记下「这一格这一轮真扫到了哪个目录」——对账要靠它判断整格是不是都扫完了。
                if let p = CloudLibrary.plan(for: t.name) {
                    scannedCatNames[p.cat, default: []].insert(CloudLibrary.normalizedFolderName(t.name))
                    if walkShort { catShort.insert(p.cat) }
                }
                for pair in files { seenThisRound.insert(pair.0.pickcode) }
                // 这一轮扫的目录是不是「卡卡欧美中文字幕」那个文件夹：
                // 是的话，里面所有片都归到那一格，不看片名也不逐条降级
                let kakaFolder = CloudLibrary.isKakaSeries(t.name)
                if kakaFolder {
                    scannedKaka = true
                    kakaListedFiles += files.count
                }
                // 「LTX与LADA无码破解合集」这类目录：同样整块镜像成一格，
                // 里面新丢进去的片扫一次就自己进那一区，不用等站上片单
                let packFolder = CloudLibrary.isLtxLadaPack(t.name)
                if packFolder {
                    scannedPack = true
                    packListedFiles += files.count
                    packShort = walkShort
                }
                // 「历年欧美TVB 4K 中文合集」那个文件夹：整块归到它自己那一格
                let eutvbPackFolder = CloudLibrary.isEutvbPack(t.name)
                // 周更落地目录：片子照常归「115·欧美」，由「欧美TVB」区按「8 厂 + 4K」收；
                // 这里只记一笔读到的条数，方便对账。
                if weeklyFolder || weeklyLoose {
                    scannedWeekly = true
                    weeklyListedFiles += files.count
                    if weeklyFolder { weeklyFolderSeen = true }
                }
                // 4.421：这一批文件是**在主线程上**逐条过（清标题、认番号、建条目）。
                // 一个目录几千条时，中间不给别人机会，界面就是「点几下不动」。
                // 每 120 条让一次，界面能接着响应，总耗时基本不变。
                var fileTick = 0
                // 周更目录每 40 条让一次（别的一律 120）：这一格是「闸拉了也要扫完」的那一个，
                // 让得勤一点，主线程才不会被它自己按住。
                let yieldEvery = weeklyFolder ? 40 : 120
                var lastBreath = CFAbsoluteTimeGetCurrent()
                // 4.437：**三段正则先在后台算好。**
                // 以前「两万多条 × 清标题 / 认番号 / 判画质」全在主线程逐条跑；
                // 主线程一被按住 2 秒，看门狗就拉闸，排在后面的目录整轮被跳过 ——
                // 用户那格「LTXDA 合集」的新片永远进不来，第一张多米诺骨牌就是这里。
                // 现在后台算完，主线程只剩字典赋值。
                let fileNames = files.map { $0.0.name }
                let parsedRows = await Task.detached(priority: .utility) {
                    fileNames.map { CloudLibrary.parseRow($0) }
                }.value
                for (fileIndex, pair) in files.enumerated() {
                    let file = pair.0
                    let folderName = pair.1
                    let parsed = fileIndex < parsedRows.count
                        ? parsedRows[fileIndex]
                        : CloudLibrary.parseRow(file.name)
                    fileTick += 1
                    if fileTick % yieldEvery == 0,
                       CFAbsoluteTimeGetCurrent() - lastBreath >= 0.006 {
                        try? await Task.sleep(nanoseconds: 2_000_000)
                        lastBreath = CFAbsoluteTimeGetCurrent()
                    }
                    // 兜底扫的落地目录（云下载 / 最近接收…）：整盘东西太杂，
                    // 只收认得出 8 大厂牌、或者认得出是她本人的片，
                    // 其余的连 seenIDs 都不记，别让它们干扰对账。
                    //
                    // 4.437：这一道的门槛以前用的是 `WesternStudio.identify`，
                    // 而 identify 认不出厂牌时还有一条「像西文片名就给 42 分」的兜底
                    // （looksWestern：拉丁字母 ≥6 就算）。115 上传者给文件名加的
                    // `www.98T.la@`、`[XC]`、`2160p` 这些拉丁垃圾正好凑满 6 个字母，
                    // 于是「最近接收」里的国产 TS 剧集（`01人鬼情`、`02不准吸烟`）
                    // 全部被判成「认得出厂牌的欧美片」收了进来，还带着周更目录的标
                    // 一路灌进「欧美TVB」区（用户截图那一整屏就是它们）。
                    // 现在只认 brandOnly：别名必须在开头、或者别名本身够长（≥8 字符），
                    // 或者干脆是她的片。认不出厂牌的杂物一条都不收。
                    if weeklyLoose,
                       WesternStudio.brandOnly(file.name) == nil,
                       !CloudLibrary.isSophiaFolder(file.name),
                       !Self.nameLooksLikeSophia(file.name) {
                        continue
                    }
                    seenIDs.insert(file.pickcode)
                    // 已经收了的不重复收（同一部片的多版本由 reconcile 合并），
                    // 但卡卡目录里的要顺手把归区改过来（老库没有这一格）
                    if let old = collected[file.pickcode] {
                        if kakaFolder, old.cat != CloudLibrary.kakaCat {
                            var v = old
                            v.cat = CloudLibrary.kakaCat
                            if v.src != "欧美" { v.src = "欧美" }
                            collected[file.pickcode] = v
                            touched += 1
                        }
                        // 欧美TVB 中文合集：老库里按欧美/4K 散着归过的，统一收进这一格
                        if eutvbPackFolder, old.cat != CloudLibrary.eutvbPackCat {
                            var v = old
                            v.cat = CloudLibrary.eutvbPackCat
                            v.folder = t.name
                            if v.src != "欧美" { v.src = "欧美" }
                            collected[file.pickcode] = v
                            touched += 1
                        }
                        // 合集目录：老库里按 Lada / LTX 分开归过的，统一收进这一格
                        if packFolder, old.cat != CloudLibrary.packCat {
                            var v = old
                            v.cat = CloudLibrary.packCat
                            v.folder = t.name
                            collected[file.pickcode] = v
                            touched += 1
                        }
                        // 老库里那两类「按来源+画质猜出来的」归区，改成跟目录走：
                        // 目录对应哪一格就归哪一格。卡卡 / 中文合集 / 合集上面已经单独处理。
                        if let p = CloudLibrary.plan(for: t.name),
                           old.cat != p.cat,
                           old.cat == "115·无码破解" || old.cat == "115·4K无码" {
                            var v = collected[file.pickcode] ?? old
                            v.cat = p.cat
                            v.folder = t.name
                            collected[file.pickcode] = v
                            touched += 1
                        }
                        // 合集里每一条的 LTX / Lada 归属也要跟着重算：
                        // 4.410 以前整块目录记成 LTX，老的 Lada 那批不重算就永远进不了 Jasna 区
                        if packFolder {
                            let want = CloudLibrary.packItemSrc(fileName: file.name, folder: folderName)
                            if let cur = collected[file.pickcode], cur.src != want {
                                var v = cur
                                v.src = want
                                v.cat = CloudLibrary.packCat
                                v.folder = t.name
                                collected[file.pickcode] = v
                                touched += 1
                            }
                        }
                        // 4.396：网盘里改了文件名，这里必须跟着改。
                        //
                        // 以前老条目一律 `continue`：pickcode 没变，片名就被永久冻在
                        // 第一次扫到的那一份上。用户在 115 里把
                        // `www 98T La@dldss-504 Restored` 改成正经名字，重扫一遍
                        // 卡上还是老文件名、封面占位图里印的也是老名字 ——
                        // 他连着问了两轮「为什么还是显示没改之前的名字」，就是这一行。
                        //
                        // 只改真正变了的字段：片名、认出来的番号、画质角标、体积、所在目录。
                        // 归区（cat）除了上面那几个整块目录，别的不动 —— 免得把
                        // 用户手挑过的分区冲掉。
                        let nowTitle = parsed.title
                        let nowCode = parsed.code
                        let nowRes = parsed.res
                        var v = collected[file.pickcode] ?? old
                        var renamed = false
                        if !nowTitle.isEmpty, nowTitle != old.title {
                            v.title = nowTitle
                            renamed = true
                        }
                        if nowCode != old.code { v.code = nowCode }
                        if !nowRes.isEmpty, nowRes != old.res { v.res = nowRes }
                        if file.size > 0, file.size != old.size { v.size = file.size }
                        if eutvbPackFolder || packFolder || kakaFolder || weeklyFolder {
                            v.folder = t.name
                        }
                        if !file.folderID.isEmpty, file.folderID != old.cid { v.cid = file.folderID }
                        // 4.436：老库里没记「加入时间」的，这趟扫到就补上（补一次就够）。
                        // LTXDA 合集按这个时间倒序排，不补的话老片永远沉在最后。
                        if (v.addedAt ?? 0) == 0, file.addedAt > 0 {
                            v.addedAt = file.addedAt
                            collected[file.pickcode] = v
                            touched += 1
                        }
                        // 4.447：老条目补「本机首次见到」的时间（目录镜像区排序用它）。
                        // 用 115 给的加入时间填，顺序跟以前一样，不会把老片顶到新片前面；
                        // 不补的话诊断里永远是「有 firstSeen 0/614 条」，排序全靠兜底。
                        if v.seenAt == nil, file.addedAt > 0 {
                            v.seenAt = file.addedAt
                            collected[file.pickcode] = v
                            touched += 1
                        }
                        if renamed || nowCode != old.code || v.res != old.res || v.size != old.size {
                            collected[file.pickcode] = v
                            touched += 1
                            // 改了名的这条，本机按番号/片名存过的封面索引就作废了：
                            // 老的「按名字借图」结果留着的话，卡上会继续挂别人的图。
                            if renamed { CoverStore.shared.forget(code: old.code, title: old.title) }
                        }
                        continue
                    }
                    let title = parsed.title
                    let code = parsed.code
                    // 文件名里写的画质先拿来当角标用；真实宽高后面再问 115 校正
                    let resName = parsed.res
                    // 归类先按「来源」走（h 还没探，不猜是不是 4K），
                    // 免得新片先蹦到 4K 区、探完又跳回来
                    // 卡卡这一格：folder 固定记成卡卡那个目录名——
                    // 深扫到子文件夹时，folder 会变成「Blacked」「2024」这种名字，
                    // 那样「中字」判定（靠目录名认）就失效了，卡片上的中字标会掉。
                    // 周更目录同理：深扫到子文件夹时也把 folder 记成目录本名，
                    // 不然那条「是不是周更落地目录」的判定就对不上，标签会掉。
                    //
                    // 4.437 修的另一处：落地目录（云下载 / 最近接收）里的片，
                    // 以前把 folder 记成「2026欧美TVB4K合集」这个**它根本不在的目录名**。
                    // 记成周更目录的后果是 `isWeeklyFolder(folder)` 成立 → 打上周更标 →
                    // 「欧美TVB」区第一道判断直接 return true，厂牌、画质两道门全绕过去了。
                    // 现在照实记它真正的目录；真周更目录里的片（weeklyFolder）照旧记目录本名，
                    // 它们要进「欧美TVB」靠的是真目录，不是编的。
                    let folderLabel = (kakaFolder || packFolder || eutvbPackFolder || weeklyFolder)
                        ? t.name
                        : (folderName.isEmpty ? t.name : folderName)
                    // 欧美目录里混着一批日文名文件（`mywifeNo.499保坂芽衣…`），
                    // 它们跟着目录一起被归成欧美片的话，欧美区就废了 —— 逐条按片名再认一次
                    var src = t.src
                    // 合集目录（LTX 与 LADA 混放）：来源**逐条**判。
                    // 以前整块目录记成 LTX（目录名里带 ltx，sourceOf 先命中它），
                    // 里面 Lada 那批于是全被打成 LTX 标，Jasna 区永远看不到它们。
                    if packFolder {
                        src = CloudLibrary.packItemSrc(fileName: file.name, folder: folderName)
                    }
                    if src == "欧美", !kakaFolder, !eutvbPackFolder,
                       !code.isEmpty || !WesternScene.isWestern(title, folder: folderLabel) {
                        src = "日本无码"
                    }
                    // 卡卡那个文件夹里的片，归区固定是它自己那一格；
                    // 其余还是按来源/画质分
                    // 归区跟着**目录**走（目录 → 分区表）：网盘里那个文件夹对应哪一格，
                    // 里面的片就进哪一格。以前是按来源再猜一遍，于是「4K 无码」目录里的
                    // 1080P 片会被丢进「其它无码破解」——那一格首页根本不显示。
                    let zone = kakaFolder
                        ? CloudLibrary.kakaCat
                        : (eutvbPackFolder ? CloudLibrary.eutvbPackCat
                            : (packFolder ? CloudLibrary.packCat
                                          : (CloudLibrary.plan(for: t.name)?.cat
                                             ?? CloudLibrary.zone(src: src, h: 0, res: ""))))
                    // 4.447：**全盘扫进来的新片也要记「本机首次扫到」的时间。**
                    // 4.445 起这一区（LTXDA 合集等目录镜像区）按这个时间排，可只有
                    // 「进区补扫」那条路写它，用户点「同步片库」全盘扫进来的片全是 0 ——
                    // 只能退回 115 的原始上传时间（合集里的片常是几年前的），
                    // 于是他刚同步进来的新片排在几百张卡之后，一眼就是「新片没进来」。
                    let seenNow = Int(Date().timeIntervalSince1970)
                    collected[file.pickcode] = Node(id: file.pickcode, title: title, code: code,
                                                    cat: zone, res: resName, size: file.size, date: "",
                                                    folder: folderLabel,
                                                    h: 0, src: src,
                                                    cid: file.folderID.isEmpty ? t.cid : file.folderID,
                                                    addedAt: file.addedAt > 0 ? file.addedAt : nil,
                                                    seenAt: seenNow)
                    added += 1
                    freshHere += 1
                }
                if freshHere > 0 || touched > 0 {
                    // 扫完一个目录就落盘 + 让界面能立刻看到，不等后面探分辨率
                    nodes = await CloudLibrary.sortedListOffMain(collected, preferCN: CloudLibrary.preferCN)
                    save()
                    progressText = "「\(t.name)」新增 \(freshHere) 部 · 本轮共新增 \(added) 部"
                }
            }

            // 4.437：这一轮没扫到的目录留给下一轮（排到最前面）。
            // 一轮被掐断时不再「永远从头排」，扫不完的会接力；全扫完就清空记录。
            let left = targets.map(\.name).filter { !scannedNames.contains($0) }
            CloudLibrary.scanPending = left
            CloudLibrary.scanLastResult = "这一轮扫完 \(scannedNames.count)/\(targets.count) 个目录"
                + (scannedNames.isEmpty ? ""
                   : "（" + scannedNames.prefix(6).joined(separator: "、") + "）")
                + (left.isEmpty ? " · 全部扫完"
                   : " · 下一轮先扫：" + left.prefix(6).joined(separator: "、"))
            if !left.isEmpty {
                NVTrace.note("scan-pending · 这一轮扫了 \(scannedNames.count)/\(targets.count) 个目录，"
                             + "下一轮先扫：" + left.prefix(6).joined(separator: "、"))
            } else if !scannedNames.isEmpty {
                NVTrace.note("scan-done · 这一轮 \(targets.count) 个目录全扫完了")
            }
        } catch {
            progressText = "扫描中断：\(error.localizedDescription)"
            nodes = await CloudLibrary.sortedListOffMain(collected, preferCN: CloudLibrary.preferCN)
            save()
            return added
        }

        // 她的片补齐：上面只按目录扫了一轮，可她的片常被人丢在「云下载」
        // 「最近接收」这类目录，或者挂在只列过一层的子目录下面，扫目录收不全。
        // 这里直接用 115 的搜索接口按名字搜一轮（几条请求，不至于触风控），
        // 搜到的片收进片库并打上她的名字标；专区自己按 4K/1080 去重挑最高画质。
        if !quick {
            var sophiaHits = 0
            var seenSearch = Set<String>()
            for k in ["Sophia Locke", "SophiaLocke", "Sofia Locke", "SofiaLocke", "索菲亚", "索菲娅", "索菲亞"] {
                guard sophiaHits < 400 else { break }
                guard let found = try? await Cloud115.shared.searchFiles(keyword: k, limit: 150) else {
                    continue
                }
                for f in found {
                    guard Self.nameLooksLikeSophia(f.name) else { continue }
                    guard seenSearch.insert(f.pickcode).inserted else { continue }
                    if seenIDs.contains(f.pickcode) { continue }
                    let (resName, _) = CloudLibrary.quality(f.name)
                    collected[f.pickcode] = Node(id: f.pickcode,
                                                 title: CloudLibrary.cleanTitle(f.name),
                                                 code: CloudLibrary.codeOf(f.name),
                                                 cat: "115·欧美", res: resName,
                                                 size: f.size, date: "",
                                                 folder: "Sophia Locke", h: 0, src: "欧美",
                                                 cid: f.folderID)
                    seenIDs.insert(f.pickcode)
                    sophiaHits += 1
                    added += 1
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            if sophiaHits > 0 {
                NVTrace.note("索菲娅：按名字在 115 全盘搜到 \(sophiaHits) 条她的片，已并入片库")
                progressText = "索菲娅：又补了 \(sophiaHits) 条她的片"
            }
        }

        // 先把新片铺上去：这一步做完，专区里就能看到、能点开播了
        nodes = await CloudLibrary.sortedListOffMain(collected, preferCN: CloudLibrary.preferCN)
        save()

        // 第二步：补真实分辨率。只问那些还没探过的（h == 0），一次最多 80 部
        if !quick {
            // 卡卡那一格的片排前面先探：这批片是这一格唯一的数据来源，
            // 排到下一轮才补的话，卡片上画质角标会一直空着
            let needProbe = collected
                .filter { $0.value.h == 0 }
                .sorted { a, b in
                    // 她专区只认 4K / 1080：这几条不知道真高就会被判成「画质未标」，
                    // 所以先探她这批
                    let sa = SophiaVault.nameLooksHer(a.value)
                    let sb = SophiaVault.nameLooksHer(b.value)
                    if sa != sb { return sa }
                    let ka = a.value.cat == CloudLibrary.kakaCat
                    let kb = b.value.cat == CloudLibrary.kakaCat
                    if ka != kb { return ka }
                    return a.key < b.key
                }
                .map { $0.key }
            if !needProbe.isEmpty {
                var budget = 80
                var done = 0
                for id in needProbe {
                    guard budget > 0 else { break }
                    guard let cur = collected[id] else { continue }
                    budget -= 1
                    if let m = await Cloud115.shared.videoMeta(pickcode: id) {
                        // 720 以下不要——但「卡卡欧美中文字幕」那一格例外：
                        // 字幕组转的多半是 480/540 的压缩版，按 720 砍会把这一格砍掉一大半
                        // （44 部进去只剩十几部就是这么来的）。中字优先，画质次之。
                        // 「合集」那一格同样例外：它是照网盘目录镜像的，
                        // 探到低画质就删只会让这一格越扫越少（删了之后这一轮不再收，
                        // 下一轮目录预算翻不到就直接没了）。低画质就低画质，留着。
                        if m.height > 0 && m.height < 700,
                           cur.cat != CloudLibrary.kakaCat,
                           cur.cat != CloudLibrary.eutvbPackCat,
                           cur.cat != CloudLibrary.packCat {
                            collected.removeValue(forKey: id)
                            continue
                        }
                        var v = cur
                        v.h = m.height
                        v.res = m.res
                        // 卡卡那一格按目录定，不跟着画质走，否则一探到 4K 就被改成「115·欧美」
                        // 4.410：归区由目录定死，探到 4K 不再把这条搬去别的区
                        // （画质交给筛选条）。只有老库里没有目录依据的「其它无码破解」
                        // 还按画质再分一次 —— 那批本来就会在下一轮被清掉。
                        v.cat = cur.cat == "115·无码破解"
                            ? CloudLibrary.zone(src: cur.src, h: m.height, res: m.res)
                            : cur.cat
                        collected[id] = v
                        done += 1
                    }
                    if done % 10 == 0 && done > 0 {
                        progressText = "已补 \(done) 部的真实画质…"
                    }
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
                nodes = await CloudLibrary.sortedListOffMain(collected, preferCN: CloudLibrary.preferCN)
                save()
            }
        }

        // 4.410 老库清理：以前「认不出的目录整块当日本无码」扫进来的那批
        // （他机器上 国产 3107 + 其它 14766）现在一个分区都不显示它们了，
        // 留着只会在「115 库」里堆一大截数字、还拖慢每次全库重算。
        // 只清本机片单，网盘文件一个字节不动；以后真要显示，重新扫一遍就回来。
        if !quick && !hadFailure && !aborted {
            let staleCats: Set<String> = ["国产", "115·无码破解"]
            let before = collected.count
            collected = collected.filter { !staleCats.contains($0.value.cat) }
            let dropped = before - collected.count
            if dropped > 0 {
                NVTrace.note("prune · 清掉 \(dropped) 条不属于任何分区的老条目（国产 / 其它无码破解）")
                UserDefaults.standard.set(dropped, forKey: CloudLibrary.prunedKey)
            }
        }

        // 卡卡那一格的自查记录：网盘里列到多少条、库里去重后剩多少，界面上看得到也能复制
        if scannedKaka {
            let before = collected.values.filter { $0.cat == CloudLibrary.kakaCat }.count
            let after = nodes.filter { $0.cat == CloudLibrary.kakaCat }.count
            let multi = nodes.filter {
                $0.cat == CloudLibrary.kakaCat && !($0.alts ?? []).isEmpty
            }.count
            let note = "卡卡目录列出 \(kakaListedFiles) 条视频 · 入库 \(before) 条 · 片库 \(after) 部"
                + (multi > 0 ? "（其中 \(multi) 部含多版本）" : "")
            UserDefaults.standard.set(note, forKey: CloudLibrary.kakaNoteKey)
        } else if nodes.contains(where: { $0.cat == CloudLibrary.kakaCat }) {
            // 库里有这一格的片，这轮却连目录都没列到。
            // 两种原因必须分开说：根目录没列出来 ≠ 文件夹改名了。
            // 以前一律写成「可能改名或挪了位置」，用户照着去找根本不存在的改名，
            // 实际上是那一次 115 请求被自己前面几遍列举拖到超时/被挡了。
            let note: String
            if rootFolders == nil {
                note = "「卡卡」这轮没扫到：115 根目录没列出来（网络或被挡），稍后会自动再试"
            } else {
                let names = (rootFolders ?? []).map(\.name).prefix(12).joined(separator: "、")
                note = "根目录里没找到「卡卡」那个文件夹（可能改名或挪了位置）"
                    + (names.isEmpty ? "" : " · 根目录现有：\(names)")
            }
            UserDefaults.standard.set(note, forKey: CloudLibrary.kakaNoteKey)
        }

        // 合集那一格的自查：目录里多少条视频、入库多少条、主屏多少张卡。
        // 三个数应该一样（这一格不合并）；不一样就说明有环节在吃条目。
        if scannedPack {
            // 4.453：**目录对账。** 扫盘是「先把所有老条目塞进候选，再逐目录覆盖」——
            // 网盘里删掉 / 搬走 / 重传过的文件，老条目会一直留在库里、标签也留着，
            // 于是这一格出现「点开就报 20018 文件不存在」的死卡（用户报：JUR-165
            // 文件夹里明明有，进区点开却说被删）。
            // 只在「这一轮没出错、目录也翻完了」时才清：目录没翻完 / 中途报错的时候
            // 拿它当依据，会把整格都误判成「网盘里没了」。
            var droppedPack = 0
            // 4.454：**对账到底做没做、清没清，写进报告。**
            // 4.453 只有真清了才会在合集自查那行写一句，没清就一个字都没有 ——
            // 用户看到「移除名单：全库 1 条 · 本区没有被移出的」，根本分不清是
            // 「核过了、确实没有死卡」还是「这一轮压根没核」。
            let packNodeCount = nodes.filter { $0.cat == CloudLibrary.packCat }.count
            if packShort || hadFailure || aborted {
                var why: [String] = []
                if packShort { why.append("子文件夹没翻完") }
                if hadFailure { why.append("有目录列失败") }
                if aborted { why.append("扫到一半被掐断") }
                CloudLibrary.packReconcileLog = "这轮跳过（" + why.joined(separator: " / ")
                    + "），条目一条没动 —— 这时候拿目录当依据会把整格误判成「网盘里没了」"
            } else {
                let gone = nodes.filter {
                    $0.cat == CloudLibrary.packCat
                        && CloudLibrary.isLtxLadaPack($0.folder)     // 只动「自称来自这个合集」的条目
                        && !seenThisRound.contains($0.id)            // 这一轮目录里确实没有它
                }
                if !gone.isEmpty {
                    let goneIDs = Set(gone.map(\.id))
                    nodes.removeAll { goneIDs.contains($0.id) }
                    droppedPack = gone.count
                    NVTrace.note("合集对账 · 清掉 \(droppedPack) 条网盘里已不在的条目（否则点开会报文件不存在）")
                }
                CloudLibrary.packReconcileLog = "核过 \(packNodeCount) 条 · 目录里这次真看到 \(packListedFiles) 条"
                    + (droppedPack > 0 ? " · 清掉 \(droppedPack) 条网盘里已不在的" : " · 没有网盘里已不在的")
            }
            let before = collected.values.filter { $0.cat == CloudLibrary.packCat }.count
            let after = nodes.filter { $0.cat == CloudLibrary.packCat }.count
            let multi = nodes.filter { $0.cat == CloudLibrary.packCat && !($0.alts ?? []).isEmpty }.count
            let note = "合集目录列出 \(packListedFiles) 条视频 · 入库 \(before) 条 · 片库 \(after) 部"
                + (multi > 0 ? "（其中 \(multi) 部含多版本）" : "")
                + (packShort ? " · 子文件夹太多，目录预算用完了，下一轮接着翻" : "")
                + (droppedPack > 0 ? " · 清掉 \(droppedPack) 条网盘里已不在的（点开会报文件不存在的那批）" : "")
            UserDefaults.standard.set(note, forKey: CloudLibrary.packNoteKey)
            if droppedPack > 0 { save() }
        } else if nodes.contains(where: { $0.cat == CloudLibrary.packCat }) {
            let note: String
            if rootFolders == nil {
                note = "「LTXDA 合集」这轮没扫到：115 根目录没列出来（网络或被挡），稍后会自动再试"
            } else {
                let names = (rootFolders ?? []).map(\.name).prefix(12).joined(separator: "、")
                note = "根目录里没找到「LTX 与 LADA 合集」那个文件夹（可能改名或挪了位置）"
                    + (names.isEmpty ? "" : " · 根目录现有：\(names)")
            }
            UserDefaults.standard.set(note, forKey: CloudLibrary.packNoteKey)
        }

        // 4.455：**Jasna / LTX 无码破解两区的目录对账。**
        //
        // 用户报：「这两个区出现不属于这个区的片子、已经删掉的片子也出现在这里，
        // 有的都不能播了 —— 这两个区的片子就只走 115 网盘对应文件夹这一条线路。」
        // 归区那条已经改成只认扫盘按目录打的标签（见 `VaultCategory.matches`），
        // 这里补最后一层：网盘里真删掉 / 搬走的条目从片库清掉 ——
        // 不清的话它们照样带着标签留在区里，点开就是「文件不存在」。
        //
        // 条件卡死：这一格的**所有**挂载目录这一轮都扫到了、没有列失败、没被掐断、
        // 子文件夹也翻完了，才敢拿「这一轮没看到」当依据。少一条都可能把整格误删。
        //
        // 4.457：**跳过也要写一句。**以前整个 if 不成立就一个字都不记，诊断里那两行
        // 干脆不出现 —— 用户报「已删的片还赖在区里」，我这边看不出到底是
        // 「对账跑了但没找到该清的」还是「对账压根没跑」，只能再猜一轮。
        if hadFailure || aborted {
            let why = aborted ? "这一轮扫盘被掐断" : "这一轮有目录没列出来"
            for cat in ["115·Lada", "115·LTX"] {
                CloudLibrary.mirrorReconcileLog[cat] = "这轮跳过（\(why)，不敢拿不完整的目录清片）"
            }
        } else {
            for cat in ["115·Lada", "115·LTX"] {
                let want = mounts
                    .filter { CloudLibrary.plan(for: $0.name)?.cat == cat }
                    .map { CloudLibrary.normalizedFolderName($0.name) }
                // 这一类目录一个都没挂：库里的片只能靠「上次扫到的」留着，
                // 网盘里删掉的就清不掉 —— 报告里必须说清，不然听着像功能没做。
                guard !want.isEmpty else {
                    CloudLibrary.mirrorReconcileLog[cat] =
                        "这轮跳过（没挂这一类目录：挂上对应 115 文件夹才会核「网盘里还在不在」）"
                    continue
                }
                if catShort.contains(cat) {
                    CloudLibrary.mirrorReconcileLog[cat] = "这轮跳过（有目录的子文件夹没翻完）"
                    continue
                }
                let got = scannedCatNames[cat] ?? []
                guard want.allSatisfy({ got.contains($0) }) else {
                    CloudLibrary.mirrorReconcileLog[cat] =
                        "这轮跳过（挂载 \(want.count) 个目录，这轮扫到 \(got.count) 个，不全）"
                    continue
                }
                let gone = nodes.filter { $0.cat == cat && !seenThisRound.contains($0.id) }
                if !gone.isEmpty {
                    let ids = Set(gone.map(\.id))
                    nodes.removeAll { ids.contains($0.id) }
                    CloudLibrary.mirrorReconcileLog[cat] =
                        "核过 \(nodes.filter { $0.cat == cat }.count) 条 · 清掉 \(gone.count) 条网盘里已不在的"
                    NVTrace.note("对账 \(cat) · 清掉 \(gone.count) 条网盘里已不在的")
                    save()
                } else {
                    CloudLibrary.mirrorReconcileLog[cat] =
                        "核过 \(nodes.filter { $0.cat == cat }.count) 条 · 没有网盘里已不在的"
                }
            }
        }

        // 周更落地目录的自查：读了几条、库里现在多少条欧美片。
        if scannedWeekly {
            let inEu = collected.values.filter { $0.cat == "115·欧美" }.count
            let head = weeklyFolderSeen
                ? "周更目录列出 \(weeklyListedFiles) 条视频"
                : "网盘里没有「\(StudioWeekly.folderName)」这个目录,已退回扫「云下载 / 最近接收」:"
                    + "\(weeklyListedFiles) 条视频(只收 8 大厂牌的片)"
            UserDefaults.standard.set(
                head + " · 欧美库 \(inEu) 条 · 目录里的片全部进欧美TVB 区(按同一场去重)",
                forKey: CloudLibrary.weeklyNoteKey)
        } else if nodes.contains(where: { $0.cat == "115·欧美" }) {
            let note: String
            if scanInterrupted {
                // 4.416：这一轮是**跑到一半被中断**，不是目录不在。
                // 以前这两种都写成「根目录里没找到周更目录」，用户报告里两句话自相矛盾。
                note = "这一轮扫盘没跑完（设备忙，扫到一半先停了），周更目录「\(StudioWeekly.folderName)」还没轮到"
                    + " · 进「115 库」手动同步一次就会补上"
            } else if rootFolders == nil {
                note = "这轮没扫到周更目录：115 根目录没列出来（网络或被挡），稍后会自动再试"
            } else {
                let names = (rootFolders ?? []).map(\.name).prefix(12).joined(separator: "、")
                note = "根目录里没找到周更目录「\(StudioWeekly.folderName)」（可能改名或挪了位置）"
                    + (names.isEmpty ? "" : " · 根目录现有：\(names)")
            }
            UserDefaults.standard.set(note, forKey: CloudLibrary.weeklyNoteKey)
        }

        let k4 = nodes.filter { $0.is4K }.count
        let lada = nodes.filter { $0.cat == "115·Lada" }.count
        let ltx = nodes.filter { $0.cat == "115·LTX" || ($0.cat == "115·4K无码" && $0.src == "LTX") }.count
        let cn = nodes.filter { $0.cat == "国产" }.count
        let sub = cnTotalCount
        lastAdded = added
        // 只有全量扫描（quick == false）才更新对账基准：quick 只扫一部分目录，
        // 拿它当基准会把没扫的整格都判成「网盘里没了」
        if !quick {
            lastScanIDs = seenIDs
            lastScanHadFailure = hadFailure
            saveLastScan()
        }
        markScannedNow()
        progressText = (added > 0 ? "新增 \(added) 部 · " : "没有新片 · ")
            + "4K \(k4) · Lada \(lada) · LTX \(ltx)"
            + (cn > 0 ? " · 国产 \(cn)" : "")
            + (sub > 0 ? " · 中字 \(sub)" : "")
        return added
    }

    /// 4.479：汇总 + 去重 + 排序挪到后台线程。
    ///
    /// `sortedList` → `reconcile` → `mergeWestern` 要过整库两万多条（分组、词表比对、排序），
    /// 在 `@MainActor` 的 `scanOneFolder` / `scan` 里同步调就是「切区 / 回前台卡两分钟」。
    /// 现在整段 `Task.detached` 算完再回主线程赋值。
    nonisolated static func sortedListOffMain(_ map: [String: Node],
                                              preferCN: Bool) async -> [Node] {
        await Task.detached(priority: .userInitiated) {
            let t0 = CFAbsoluteTimeGetCurrent()
            NVStage.background("115汇总·去重排序 \(map.count) 条")
            let out = sortedList(map, preferCN: preferCN)
            NVStage.background("-")
            let ms = Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded())
            if ms > 400 { NVTrace.note("cloud-sort-slow \(ms)ms · \(map.count) 条") }
            return out
        }.value
    }

    /// 收集到的节点按「中字优先」定主条目并排好序
    nonisolated static func sortedList(_ map: [String: Node], preferCN: Bool) -> [Node] {
        reconcile(Array(map.values), preferCN: preferCN).sorted { a, b in
            if a.is4K != b.is4K { return a.is4K }
            return a.title < b.title
        }
    }

    static func dateText(_ ts: Int) -> String {
        guard ts > 0 else { return "" }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    func count(for cat: String) -> Int {
        let hidden = hiddenIDs
        return nodes.filter { $0.cat == cat && !hidden.contains($0.id) }.count
    }

    /// 某部片在 115 里的目录 id。播放页拿它去找「同目录配套字幕」。
    /// 主条目和备选版本都查一遍——详情页切到另一个版本播时也要能找到。
    func folderID(of pickcode: String) -> String? {
        let want = pickcode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !want.isEmpty else { return nil }
        if let n = nodes.first(where: { $0.id == want }), let c = n.cid, !c.isEmpty { return c }
        for n in nodes where !(n.alts ?? []).isEmpty {
            if let a = (n.alts ?? []).first(where: { $0.id == want }),
               let c = a.cid, !c.isEmpty { return c }
        }
        return nil
    }

    /// 这部播的到底是不是「中字译本」（画面自带中文字幕的那种成品）。
    /// 是的话播放页就不再去网上找字幕、也不拿机翻盖上去——中字译本本身就是最好的字幕。
    func isChineseVersion(_ pickcode: String) -> Bool {
        let want = pickcode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !want.isEmpty else { return false }
        if let n = nodes.first(where: { $0.id == want }) {
            return CloudLibrary.cnScore(title: n.title, folder: n.folder) > 0
        }
        for n in nodes where !(n.alts ?? []).isEmpty {
            if let a = (n.alts ?? []).first(where: { $0.id == want }) { return a.cn }
        }
        return false
    }

    // MARK: - 搜索

    /// 搜索用的归一化：小写、全角转半角、去掉空格和符号，只留字母数字和中文。
    /// 所以「SSIS-001」「ssis 001」「ＳＳＩＳ００１」都能对上同一部。
    nonisolated static func searchKey(_ s: String) -> String {
        let lowered = s.lowercased().folding(options: [.widthInsensitive, .caseInsensitive], locale: nil)
        let kept = lowered.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0.value > 127 }
        return String(String.UnicodeScalarView(kept))
    }

    /// 在已扫的自动片库里搜。番号全等排最前，其次番号前缀，再按标题包含。
    /// 番号比较走 JavCode.matchKey：`ADN-00147` / `ADN-147` / `adn147` 认成同一部，
    /// 不然网盘里那批带前导零的转存名怎么搜都搜不出来。
    /// 同一档里 4K 优先、新加入的优先（date 降序）——跟主屏「按最后加入时间」保持一致。
    func search(_ raw: String, limit: Int = 200) -> [Node] {
        let q = CloudLibrary.searchKey(raw)
        guard !q.isEmpty else { return [] }
        let qKey = JavCode.matchKey(raw)
        let hidden = hiddenIDs
        var scored: [(node: Node, score: Int)] = []
        scored.reserveCapacity(min(nodes.count, 400))

        for n in nodes {
            if hidden.contains(n.id) { continue }
            let codeKey = CloudLibrary.searchKey(n.code)
            let titleKey = CloudLibrary.searchKey(n.title)
            var score = 0

            if !codeKey.isEmpty {
                let nodeKey = JavCode.matchKey(n.code)
                if nodeKey == qKey || codeKey == q { score = 100 }        // 番号全等
                else if qKey.contains("-"), nodeKey.hasPrefix(qKey) { score = 85 }
                else if codeKey.hasPrefix(q) { score = 80 }
                else if codeKey.contains(q) { score = 60 }
            }
            if score == 0 {
                if titleKey == q { score = 50 }
                else if titleKey.hasPrefix(q) { score = 45 }
                else if titleKey.contains(q) { score = 35 }
                else if CloudLibrary.searchKey(n.folder).contains(q) { score = 20 }
            }
            if score > 0 { scored.append((n, score)) }
        }

        scored.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.node.is4K != b.node.is4K { return a.node.is4K }
            if a.node.date != b.node.date { return a.node.date > b.node.date }
            return a.node.title < b.node.title
        }
        return scored.prefix(limit).map { $0.node }
    }

    /// 深扫时的目录预算。串行扫描，用一个实例变量就够；
    /// 不用 inout 参数——async 函数带 inout 会过不了编译。
    private var walkBudget = 0
    /// 这一轮列目录时预算用完了（还有子文件夹没翻到）
    private var walkShort = false
    /// 这一轮有几个子目录没列出来（被挡 / 超时）。>0 就说明这一区没扫全，得下一轮接着补。
    private var walkFailed = 0
    /// 撞上 115 风控冷却了：立刻收手，别再一条条硬打（越打罚得越久）
    private var walkAborted = false
    /// 4.443：这一趟逐层翻的硬截止时刻。目录预算只能管住「翻多少个目录」，
    /// 管不住「每个目录都慢」——115 一抖，90 个目录也能磨几分钟。
    /// 到点就停手、记 incomplete，下一轮接着补，绝不让它拖着界面。
    private var walkDeadline = Date.distantFuture

    /// 4.463：**一整轮扫盘的总时长上限。**
    ///
    /// 用户连着好几个版本报「打开就卡住十分钟」—— 算一下就是这个数：
    /// 9 个已挂目录 × 每个最多 75 秒（深扫 deadline）≈ 11 分钟，
    /// 而这轮扫盘以前是开机 20/25 秒就自动起、每次回前台又来一遍。
    /// 每个目录各自守 75 秒，合起来没人管 —— 现在给它一个整轮的总闸。
    /// 到点就收手、记 incomplete，剩下的目录下一轮接着扫（已扫的都已落盘，不会白跑）。
    private var scanRoundDeadline = Date.distantFuture

    /// 递归列目录（深度有限，避免扫太狠被 115 限流）
    /// 返回的每一项都带上「这个文件在哪个目录」，找同目录字幕要用
    ///
    /// 以前这里写死「根目录 + 一层子目录（再带一层写死的两层）」：
    /// 碰上「厂牌 / 年份 / 每部片一个文件夹」这种分层放的目录，大半片子根本列不到，
    /// 页面上显示的部数就比网盘里少一大截。现在按 depth 真递归，目录数给个预算。
    private func walk(cid: String, depth: Int, label: String = "") async throws -> [(CloudFile, String)] {
        var out: [(CloudFile, String)] = []
        // 4.442：这一趟有几个子目录没列出来（被风控挡 / 网络抖）——
        // 以前 `try?` 一吞就当这个目录里没片，合集区「新片不进」有一半丢在这儿。
        walkFailed = 0
        walkAborted = false
        // 目录预算：深扫给得多一点，浅扫照旧，别把 115 点狠了被限流。
        // 深扫那几个「按目录镜像成一格」的目录（合集/卡卡/TVB）是「厂牌/年份/每部片一个文件夹」
        // 三层结构，260 个目录根本不够：预算一用完，剩下的片子这一轮就当作不存在，
        // 以后再被清理掉就等于从片库里消失了（387 条只剩 116 条的根子之一）。
        // 4.443：深扫预算 900 → 300 个目录。900 个目录 × (请求 + 50ms) 在真机上
        // 就是好几分钟，而且还在风控里越打越久。现在搜索接口是主路，逐层翻只当兜底，
        // 300 个目录足够把「搜索取不到的那一截」补上；没扫完会记 incomplete，下次接着补。
        walkBudget = depth > 1 ? 300 : 520
        walkShort = false
        walkDeadline = min(Date().addingTimeInterval(depth > 1 ? 75 : 45), scanRoundDeadline)
        // 第一层列不出来要能上报，所以这里用 throws 版本
        let (folders, files) = try await Cloud115.shared.listFolder(cid: cid)
        for f in files where f.isVideo && !Cloud115.isFragmentName(f.name) {
            out.append((withFolder(f, cid), ""))
        }
        guard depth > 0 else { return out }
        for sub in folders {
            guard walkBudget > 0 else { walkShort = true; break }
            if Date() > walkDeadline { walkShort = true; break }
            walkBudget -= 1
            // 深扫要翻几十个目录，中途给个进度，别让界面看着像卡住
            if depth > 1, !out.isEmpty, walkBudget % 6 == 0 {
                progressText = "正在扫「\(label)」…已找到 \(out.count) 条"
            }
            try? await Task.sleep(nanoseconds: depth > 1 ? 50_000_000 : 90_000_000)
            out.append(contentsOf: await walkInto(cid: sub.pickcode,
                                                  depth: depth - 1,
                                                  label: sub.name))
        }
        return out
    }

    /// walk 的下钻部分：列一遍目录，收视频，再按剩余深度往下走
    private func walkInto(cid: String, depth: Int, label: String) async -> [(CloudFile, String)] {
        var out: [(CloudFile, String)] = []
        // 4.442：列不出来**不再静默跳过**。
        // 以前这里是 `guard let listed = try? await ...` —— 115 半路风控一挡，
        // 这个子目录里的片子就当不存在，界面上少了多少条谁也看不出来，
        // 用户看到的就是「新丢进去的片压根不进区」。现在：先重试一次，
        // 还不行就记数 + 记下断点，并且一旦进了风控冷却就立刻收手（越打罚得越久）。
        var listed: (folders: [CloudFile], files: [CloudFile])? =
            try? await Cloud115.shared.listFolder(cid: cid)
        if listed == nil {
            try? await Task.sleep(nanoseconds: 800_000_000)
            listed = try? await Cloud115.shared.listFolder(cid: cid)
        }
        guard let l = listed else {
            walkFailed += 1
            if Cloud115.wafRemaining > 0 { walkAborted = true }
            return out
        }
        for f in l.files where f.isVideo && !Cloud115.isFragmentName(f.name) {
            out.append((withFolder(f, cid), label))
        }
        guard depth > 0 else { return out }
        for sub in l.folders {
            guard walkBudget > 0 else { walkShort = true; break }
            if walkAborted { walkShort = true; break }
            if Date() > walkDeadline { walkShort = true; break }
            walkBudget -= 1
            try? await Task.sleep(nanoseconds: depth > 0 ? 50_000_000 : 90_000_000)
            out.append(contentsOf: await walkInto(cid: sub.pickcode,
                                                  depth: depth - 1,
                                                  label: sub.name))
        }
        return out
    }

    /// 把所在目录 id 记到文件上（CloudFile 里本来就有 folderID 字段，
    /// 只是一直没被填过，同目录字幕因此从来没找到过）
    private func withFolder(_ f: CloudFile, _ cid: String) -> CloudFile {
        var copy = f
        copy.folderID = cid
        return copy
    }

    // MARK: - 转成片单条目

    /// 把所有版本都摊开成条目。
    ///
    /// 主片库为了不重复陈列，把「同一部片的 4K / 1080P / 中字」合成了「主 + 备选」，
    /// 主屏只看到选中的那一条。索菲娅专题要的是「在这一堆版本里挑最高画质」——
    /// 它得先能看见所有版本，不然 4K 被合成了备选，专区里就只剩 1080。
    ///
    /// 同步执行、当场还原，不会有别的地方看到这个临时状态。
    ///
    /// 4.466：按片库签名缓存。以前每进一次 Sophia 区（`.task { rebuild() }`）
    /// 都要把两万多条重新摊开 + 逐条建条目，全在主线程上 —— 自检那份 27 秒卡顿
    /// 有一半是它。片库没变就直接用上一份。
    private var explodedRev = -1
    private var explodedCache: [VideoItem] = []

    func explodedVideoItems() -> [VideoItem] {
        let sig = itemsSignature
        if sig == explodedRev { return explodedCache }
        let backup = nodes
        var flat: [Node] = []
        for n in backup {
            var main = n
            main.alts = nil
            flat.append(main)
            for a in (n.alts ?? []) {
                var x = n
                x.id = a.id
                x.title = a.title
                x.res = a.res
                x.h = a.h
                x.size = a.size
                x.alts = nil
                flat.append(x)
            }
        }
        nodes = flat
        let out = buildVideoItems()
        nodes = backup
        explodedCache = out
        explodedRev = sig
        return out
    }

    var videoItems: [VideoItem] {
        let sig = itemsSignature
        if sig == itemsRev { return itemsCache }
        let built = buildVideoItems()
        itemsCache = built
        itemsRev = sig
        return built
    }

    private func buildVideoItems() -> [VideoItem] {
        let hidden = hiddenIDs
        let gone = goneIDs
        return nodes.compactMap { raw -> VideoItem? in
            // 手动从库里移除的，主屏各大专区都不再出现（网盘里的文件还在）
            if removed.contains(raw.id) { return nil }
            // 4.463：**115 亲口说「文件不存在」的，不再铺到任何区里。**
            //
            // 用户连着几版说「区里还有播不出的片子」：这批条目是播放时踩到 20018
            // 记下来的（`markGone`），以前只在「115 库」那一页给一个「一键剔掉」的按钮，
            // 没人会去点 —— 于是它一直躺在 Jasna / LTX / MissAV 里，点开就报错。
            // 现在直接不显示；文件回来了（换账号 / 重传）`clearGone` 会把它放回来。
            if gone.contains(raw.id) { return nil }
            // 主条目体检判死（这条播不动）时，退回同片的另一个版本，别让整部片消失
            let n = fallbackNode(raw, hidden: hidden)

            var tags: [String]
            // 顺手打上主屏两大专区的标：115 网盘里新扫进来的片，
            // 不用等站上片单更新，扫完就会自己出现在 Jasna / LTX 那两格
            switch n.cat {
            case "115·欧美":   tags = ["欧美", "115·欧美"]
            case "115·Lada":   tags = ["115·Lada", "Lada", "无码破解", "Jasna无码破解"]
            case "115·LTX":    tags = ["115·LTX", "LTX", "无码破解", "LTX无码破解"]
            case "115·4K无码": tags = ["115·4K无码", "4K无码", "无码破解",
                                       n.src == "LTX" ? "LTX无码破解" : "Jasna无码破解"]
            case "国产":       tags = ["国产"]
            case "115·卡卡中文字幕": tags = ["欧美", "115·欧美", "卡卡欧美中文字幕"]
            case "115·欧美TVB中文合集": tags = ["欧美", "115·欧美", VideoItem.eutvbPackTag]
            case "115·LTX&LADA合集":
                // 合集那一格自己一张卡，同时仍然算进 LTX / Jasna 两路，
                // 免得这两区因为归并少了一半片
                var t = ["115·LTX&LADA合集", "无码破解"]
                if n.src == "LTX" { t += ["LTX", "115·LTX", "LTX无码破解"] }
                else { t += ["Lada", "115·Lada", "Jasna无码破解"] }
                tags = t
            default:           tags = ["无码破解"]
            }
            // 4.463：**日本那三格不许混欧美片。**
            //
            // 用户连着几版说「Jasna 区、LTX 区里怎么还有欧美片」。这两区按目录收
            // （115·Lada / 115·LTX 是扫盘按文件夹打的标），而网盘里那几个文件夹
            // 本身混着欧美片（`Lada原档破解`、`LTX与LADA无码破解合集` 里都有几部），
            // 所以按目录收就必然带进来 —— 判据没错，缺的是「这条到底是不是日本片」。
            //
            // 这里按片名判（不看标签，标签正是出错的那一层）：
            // 纯拉丁片名 + 认得出欧美厂牌 / 带 xxx / 带发行日期 → 欧美片，
            // 把日本区的标全摘掉，改归「欧美 / 115·欧美」。中日文片名一律不动。
            if n.cat == "115·Lada" || n.cat == "115·LTX" || n.cat == "115·4K无码"
                || n.cat == CloudLibrary.packCat,
               WesternScene.isWestern(n.title, folder: n.folder) {
                tags.removeAll { $0.contains("无码破解") || $0 == "115·Lada" || $0 == "115·LTX"
                                 || $0 == "115·4K无码" || $0 == "Lada" || $0 == "LTX" || $0 == "4K无码" }
                tags.append(contentsOf: ["欧美", "115·欧美"])
            }
            // 老库里这一批（扫的时候还没有「卡卡」这一格）：按所在目录名再认一遍，
            // 认得出的补标，不用重新扫一遍网盘就能进那一区
            if !tags.contains("卡卡欧美中文字幕"),
               n.cat == CloudLibrary.kakaCat || CloudLibrary.isKakaSeries(n.folder) {
                tags.append("卡卡欧美中文字幕")
                if !tags.contains("欧美") { tags.append("欧美") }
            }
            // 老库里这一批（扫的时候还没有这一格）：按所在目录名再认一遍。
            // 只要它躺在「…TVB…中文合集」这种目录里，就补上专区标，
            // 不用重新扫一遍网盘也能进那一区。
            if !tags.contains(VideoItem.eutvbPackTag),
               n.cat == CloudLibrary.eutvbPackCat || CloudLibrary.isEutvbPack(n.folder) {
                tags.append(VideoItem.eutvbPackTag)
                if !tags.contains("欧美") { tags.append("欧美") }
            }
            // 合集那一格：老库里这批是按 LTX / Lada 分开归过的（扫的时候还不认 "LTXDA"），
            // 按所在目录名补上合集标 —— 不用重新扫一遍网盘，「LTXDA 合集」当场就有片。
            if !tags.contains(VideoItem.packTag),
               n.cat == CloudLibrary.packCat || CloudLibrary.isLtxLadaPack(n.folder) {
                tags.append(VideoItem.packTag)
            }
            // 周更落地目录（「2026欧美TVB4K合集」）里的片：给一个来源标，
            // 「欧美TVB」区认它 —— 用户明确要求这一格要读到这个目录里的片。
            //
            // 4.437：老库里有批国产 TS 剧集（`01人鬼情` / `02不准吸烟`）的 folder
            // 被记成了周更目录名（扫「最近接收」兜底时的老毛病），这里按片名再挡一道：
            // 汉字为主、又认不出厂牌的，不给周更标 —— 不进「欧美TVB」区。
            if CloudLibrary.isWeeklyFolder(n.folder),
               !CloudLibrary.isChineseNativeName(n.title) {
                if !tags.contains(VideoItem.weeklyTag) { tags.append(VideoItem.weeklyTag) }
                if !tags.contains("欧美") { tags.append("欧美") }
            }
            // 4.436：两个标同时落上的，一律以「中文合集」为准。
            // 「历年欧美TVB 4K 中文合集」这个名字过去会被宽判成周更落地目录，
            // 整块片于是同时是「周更」又是「中文合集」，欧美TVB 区里全是它。
            // 现在目录判断已经修好，这里再兜一道：中文合集里的片不带周更标。
            if tags.contains(VideoItem.eutvbPackTag) {
                tags.removeAll { $0 == VideoItem.weeklyTag }
            }
            if !n.res.isEmpty { tags.append(n.res) }
            if n.is4K && !tags.contains("4K") { tags.append("4K") }
            // 索菲娅专区：她的片有的存在「Sophia Locke」目录下、文件名本身不带她名字，
            // 只看片名会漏一半。这里按目录补一个标，专区才收得全。
            if CloudLibrary.isSophiaFolder(n.folder) && !tags.contains("Sophia Locke") {
                tags.append("Sophia Locke")
            }
            // 老库里扫进来的欧美片（那时还没有「115·欧美」这一区）：按片名再认一遍，
            // 认得出的补上「欧美」标，欧美区不用重新扫网盘也能收全
            if !tags.contains("欧美"), CloudLibrary.isWesternNode(n) {
                tags.append("欧美")
                // 以前这批片被当成日本无码破解扫进来的，那些标要清掉，
                // 否则它们还会在 Jasna / LTX / 4K 无码区里再冒一遍
                tags.removeAll {
                    $0.contains("无码破解") || $0 == "115·4K无码" || $0 == "4K无码" || $0 == "无码破解"
                }
                if n.is4K, !tags.contains("欧美4K") { tags.append("欧美4K") }
            }
            // 中字版打标：卡片和详情页都会显示「中文字幕」，
            // 一眼能看出这条播的就是带字幕的那份
            if CloudLibrary.cnScore(title: n.title, folder: n.folder) > 0 {
                tags.append("中字")
            }

            // Lada / LTX 这两区：公开源上有同一部就直接播那条，全程不用登 115。
            // 标签保留原样（分区靠它归类），只额外加一个「免登录」角标。
            // 但这条片子手上已经有中字版时，不走公开源——公开源那边没有字幕。
            var play = ""
            var page = ""
            if !CloudLibrary.preferDirect115,
               !CloudLibrary.preferCN || !tags.contains("中字"),
               !Cloud115.shared.isLoggedIn,
               n.cat == "115·Lada" || n.cat == "115·LTX",
               let hit = FreeSource.shared.hit(for: n.code),
               hit.play.lowercased().hasPrefix("http"),
               hit.res != "720P" {          // 画质只认 1080 / 4K，720 那档宁可走 115 原档
                play = hit.play
                page = hit.page
                tags.append("免登录")
            }
            let source = "115"

            let json: [String: Any] = [
                "id": n.id,
                "title": n.title,
                // 真文件名也要带上：片名是加工过的，索菲娅这类「按文件名认人」、
                // 字幕找同名 srt、去重洗片名全靠它。
                "fname": n.title,
                "code": n.code,
                "cover": "",
                "date": n.date,
                // 4.473：目录出身也带上 —— 「这条其实是日本有码原档吗」只能靠它判，
                // 片名被上游洗干净以后什么都认不出来（用户这轮的 `ADN-804`）。
                "folder": n.folder,
                "tags": tags,
                "res": n.res,
                "h": n.h,
                "play": play,
                "page": page,
                "source": source,
                // 详情页上直接显示分区名：合集那一格用「欧美TVB·中文合集」这种写法，
                // 不把内部目录标记（115·…）摆给用户看。
                // LTXDA 合集同理：内部标记还是 115·LTX&LADA合集（筛选用），
                // 卡片 / 详情页上写「LTXDA 合集」——用户点名「文件夹显示错误应该是 LTXDA 合集」。
                "label": n.cat == CloudLibrary.eutvbPackCat ? VideoItem.eutvbPackTag
                       : (n.cat == CloudLibrary.packCat ? "LTXDA 合集" : n.cat),
                "dur": 0,
                "size": Int(n.size),
                // 4.436：115 里的「加入网盘时间」带给条目 —— LTXDA 合集按它倒序排，
                // 新丢进文件夹的片排最前面。
                "added": n.addedAt ?? 0,
                "seen": n.seenAt ?? 0
            ]
            return VideoItem(json: json)
        }
    }

    /// 这条播不动时换哪条：先按中字优先找备选，再退回任意能播的备选。
    private func fallbackNode(_ node: Node, hidden: Set<String>) -> Node {
        guard hidden.contains(node.id), let alts = node.alts, !alts.isEmpty else { return node }
        let alive = alts.filter { !hidden.contains($0.id) }
        guard let pick = alive.first else { return node }
        var n = node
        n.id = pick.id
        n.title = pick.title
        n.res = pick.res
        n.h = pick.h
        return n
    }

    // MARK: - 版本切换（详情页用）

    /// 某一条片子的所有版本（主条目排第一）。传进来的是 pickcode，
    /// 主条目的 id 或 alts 里任意一个 id 都能查到。
    func versions(of pickcode: String) -> [(id: String, title: String, res: String, cn: Bool, current: Bool)] {
        func pack(_ n: Node) -> [(id: String, title: String, res: String, cn: Bool, current: Bool)] {
            var list: [(id: String, title: String, res: String, cn: Bool, current: Bool)] = []
            let mine = n.alts?.contains { $0.id == pickcode } ?? false
            list.append((id: n.id, title: n.title, res: n.is4K ? "4K" : n.res,
                         cn: CloudLibrary.cnScore(title: n.title, folder: n.folder) > 0,
                         current: n.id == pickcode))
            for a in n.alts ?? [] {
                let r = (a.h >= 2000 || a.res.uppercased().contains("4K")) ? "4K" : a.res
                list.append((id: a.id, title: a.title, res: r, cn: a.cn, current: a.id == pickcode))
            }
            return mine || n.id == pickcode ? list : []
        }
        for n in nodes {
            let r = pack(n)
            if !r.isEmpty { return r }
        }
        return []
    }

    /// 用某个版本拼一条能直接丢给播放器的条目。
    func item(forVersionID id: String, base: VideoItem) -> VideoItem? {
        guard id != base.id else { return base }
        for n in nodes {
            if n.id == id { return makeItem(n) }
            if let a = (n.alts ?? []).first(where: { $0.id == id }) {
                var tags = base.tags.filter { $0 != "中字" && $0 != "中文字幕" }
                if a.cn { tags.append("中字") }
                if !a.res.isEmpty { tags.append(a.res) }
                let json: [String: Any] = [
                    "id": a.id,
                    "title": a.title,
                    "fname": a.title,
                    "code": base.code,
                    "cover": base.coverPath,
                    "date": base.date,
                    "tags": tags,
                    "res": a.res,
                    "play": "",
                    "page": "",
                    "source": "115",
                    "label": base.label,
                    "dur": base.duration
                ]
                return VideoItem(json: json)
            }
        }
        return nil
    }

    // MARK: - 在 115 里删片（对应文件夹里那颗删除按钮）

    /// 按 pickcode 找这条片和它所在目录。主条目、备选版本都认。
    /// 目录 cid 老库里可能没存，取不到就翻一次网盘补上。
    private func nodeAndCid(for pickcode: String) -> (node: Node, cid: String)? {
        guard !pickcode.isEmpty else { return nil }
        for n in nodes {
            if n.id == pickcode { return (n, n.cid ?? "") }
            if let a = (n.alts ?? []).first(where: { $0.id == pickcode }) {
                var v = n
                v.id = a.id
                v.title = a.title
                v.res = a.res
                v.h = a.h
                v.size = a.size
                return (v, a.cid ?? n.cid ?? "")
            }
        }
        return nil
    }

    /// 在 115 里把这一条删掉（进回收站，能在 115 里恢复）。
    /// 这是用户自己要的：不喜欢的新片，直接在对它那一格上删。
    /// 删成功 = 网盘那边确实回了成功，才从本机片单撤掉；失败原样留着，把原因带回去。
    func deleteInCloud(id: String) async -> String {
        guard !id.isEmpty else { return "没拿到这部片在 115 里的编号" }
        guard Cloud115.shared.isLoggedIn else { return "115 还没登录，去「115 库」登录一次再删" }
        guard nodeAndCid(for: id) != nil else { return "本机片单里没找到这一条" }
        // 同一部片在网盘里可能有好几份（4K / 1080P / 中字版，或分在两个目录）：
        // 用户点的是「删掉这部片」，那就整部一起删，别留一份 1080P 还挂在那儿
        var targets = [id]
        if let pack = nodes.first(where: { $0.id == id || ($0.alts ?? []).contains(where: { $0.id == id }) }) {
            targets += (pack.alts ?? []).map { $0.id }
        }
        var seen = Set<String>()
        targets = targets.filter { !$0.isEmpty && seen.insert($0).inserted }

        var okCount = 0
        var firstNote = ""
        for t in targets {
            guard let hit = nodeAndCid(for: t) else { continue }
            var cid = hit.cid
            if cid.isEmpty { cid = folderID(of: t) ?? "" }
            if cid.isEmpty, !hit.node.folder.isEmpty {
                // 老库连目录 id 都没存：按目录名去网盘里对一次（同名多个取第一个）
                cid = await Cloud115.shared.sameNameFolders(named: hit.node.folder).first ?? ""
            }
            let r = await Cloud115.shared.deleteItems(fids: [t], parent: cid)
            if r.ok > 0 {
                okCount += 1
                _ = remove(ids: [t])
                clearGone(t)
            } else if firstNote.isEmpty, !r.note.isEmpty {
                firstNote = r.note
            }
        }
        if okCount > 0 {
            return okCount > 1
                ? "已删掉 \(okCount) 份（都在 115 回收站里，能恢复）"
                : "已删掉（在 115 回收站里，能恢复）"
        }
        return firstNote.isEmpty ? "115 没删掉，稍后再试" : firstNote
    }

    /// 同一部片在网盘里还存着的**其它**版本（换一份播用）。
    /// 先看合并出来的 alts（同一部片的 4K / 1080P / 中字版），
    /// 一条备选都没有时再按片名在库里找同名条目——有些片两个版本分在两个目录，
    /// 扫盘时没被合成一部，这种也能找出来。
    func otherCopies(of id: String, title: String) -> [(id: String, title: String, res: String, cn: Bool)] {
        var out: [(id: String, title: String, res: String, cn: Bool)] = []
        var seen = Set<String>([id])
        for v in versions(of: id) where v.id != id {
            guard !v.id.isEmpty, !removed.contains(v.id), seen.insert(v.id).inserted else { continue }
            out.append((id: v.id, title: v.title, res: v.res, cn: v.cn))
        }
        if out.isEmpty {
            let key = CloudLibrary.dupKey(title, code: "")
            guard !key.isEmpty else { return out }
            for n in nodes {
                guard n.id != id, !removed.contains(n.id) else { continue }
                let other = CloudLibrary.dupKey(n.title, code: n.code)
                guard !other.isEmpty, other == key || (other.count > 12 && key.count > 12
                     && (other.contains(key) || key.contains(other))) else { continue }
                guard seen.insert(n.id).inserted else { continue }
                out.append((id: n.id, title: n.title, res: n.is4K ? "4K" : n.res,
                            cn: CloudLibrary.cnScore(title: n.title, folder: n.folder) > 0))
            }
        }
        // 中字优先、画质高的在前
        out.sort { x, y in
            if x.cn != y.cn { return x.cn }
            return x.res == "4K" && y.res != "4K"
        }
        return out
    }

    /// 单独把一条 Node 转成片单条目（版本切换时用）
    func makeItem(_ n: Node) -> VideoItem? {
        var tags = [n.cat]
        if n.cat == "115·Lada" { tags += ["Lada", "无码破解", "Jasna无码破解"] }
        if n.cat == "115·LTX" { tags += ["LTX", "无码破解", "LTX无码破解"] }
        if CloudLibrary.cnScore(title: n.title, folder: n.folder) > 0 { tags.append("中字") }
        if !n.res.isEmpty { tags.append(n.res) }
        if n.is4K && !tags.contains("4K") { tags.append("4K") }
        let json: [String: Any] = [
            // fname 才是网盘里那个文件的真名，比对同一部片就认它（title 是界面看的）
            "id": n.id, "title": n.title, "fname": n.title, "code": n.code, "cover": "",
            "date": n.date, "tags": tags, "res": n.res, "play": "", "page": "",
            "source": "115", "label": n.cat, "dur": 0,
            "folder": n.folder
        ]
        return VideoItem(json: json)
    }

    /// 手上的这一条（可能是站上 / 外站源）在 115 里有没有中字版。
    /// 有就换成 115 那个中字版播 —— 这就是「同一部片有中字版本时优先播中字版本」
    /// 跨片源那一层：你在站上点开某部片，只要网盘里有对应的中字版，播的就是中字版。
    func cnTwin(for item: VideoItem) -> Node? {
        guard CloudLibrary.preferCN else { return nil }
        let code = item.code.trimmingCharacters(in: .whitespaces)
        guard !code.isEmpty else { return nil }
        let want = CloudLibrary.searchKey(code)
        guard !want.isEmpty else { return nil }
        let hidden = hiddenIDs
        for n in nodes where !hidden.contains(n.id) {
            guard CloudLibrary.searchKey(n.code) == want else { continue }
            for alt in n.alts ?? [] where alt.cn && !hidden.contains(alt.id) {
                var v = n
                v.id = alt.id; v.title = alt.title; v.res = alt.res; v.h = alt.h
                return v
            }
            if CloudLibrary.cnScore(title: n.title, folder: n.folder) > 0 { return n }
        }
        return nil
    }

    /// Lada / LTX 这两区免登录能看多少部（给界面显示）
    var freeStats: FreeSource.Stats {
        FreeSource.shared.stats(of: nodes.map { (code: $0.code, cat: $0.cat) })
    }

    /// 片单里带番号的 Lada / LTX 条目，给「批量补查」用
    var freeCandidates: [(code: String, cat: String)] {
        nodes.filter { $0.cat == "115·Lada" || $0.cat == "115·LTX" }
            .map { (code: $0.code, cat: $0.cat) }
    }
}

#if targetEnvironment(simulator)
// MARK: - 模拟器自检：灌一份真实片单

extension CloudLibrary {
    /// 自检专用（真机不编进来）。
    ///
    /// 以前自检是直接把 `[VideoItem]` 塞进主片单，标签是手写的 —— 那等于绕过
    /// 「扫盘 → 打标 → 归类 → 去重」这一整条真逻辑，量出来的专区数、封面命中、
    /// 番号全都不代表用户装上的样子（上一轮报告里「LTXDA 0 条」就是这么来的）。
    ///
    /// 现在改成写 115 节点，再走 `videoItems` 那条正路：标签怎么打、合集怎么归、
    /// 索菲娅怎么认，全按真实代码跑。
    func nvSeedFromBundle() {
        var seeded: [Node] = []

        // 115-jp.json 是用户私库清单，不进仓库（.gitignore 里挡着）。
        // 仓库里放一份脱敏的 sample-jp.json（只留番号 / 分类 / 画质，没有真文件名和 pickcode），
        // 自检读它 —— 这样云端自检验的是「真实番号分布下封面能不能对上」，
        // 而不是一堆现造的 ADN-101 假样本（那种怎么测都满分，测不出问题）。
        if let url = Bundle.main.url(forResource: "115-jp", withExtension: "json")
            ?? Bundle.main.url(forResource: "sample-jp", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let raw = obj["items"] as? [[String: Any]] {
            for (i, r) in raw.enumerated() {
                guard let pc = r["pc"] as? String, pc.count > 5 else { continue }
                // code 一律按**当前**规则从真文件名重算：样本里那份 code 是
                // 导出时按老规则算的，直接拿来用就测不出规则改没改对。
                let name = (r["n"] as? String) ?? (r["title"] as? String) ?? ""
                var code = JavCode.extract(from: name)
                if code.isEmpty { code = (r["code"] as? String) ?? "" }
                seeded.append(Node(id: pc,
                                   title: (r["title"] as? String) ?? name,
                                   code: code,
                                   cat: (r["cat"] as? String) ?? "115·无码破解",
                                   res: (r["res"] as? String) ?? "",
                                   size: Int64((r["size"] as? Int) ?? 0),
                                   date: (r["date"] as? String) ?? "",
                                   folder: (r["folder"] as? String) ?? "",
                                   h: (r["h"] as? Int) ?? 0,
                                   src: (r["src"] as? String) ?? "",
                                   alts: nil,
                                   cid: nil))
                _ = i
            }
        }

        // 包里已经没有真实 115 清单了（那是用户的私库目录）。
        // 自检要的只是「量级像真库、分类齐全」的样本，所以这里现造一批，
        // 番号/目录/画质按真实形态拼，验的分类逻辑和真库是同一套。
        if seeded.isEmpty {
            let cats: [(String, String, Int)] = [
                ("115·LTX", "LTX-", 1010),
                ("115·无码破解", "ADN-", 101),
                ("115·4K无码", "MIAA-", 501),
                ("115·欧美", "BLK-", 201),
                ("115·有码", "SSIS-", 301),
            ]
            for (ci, c) in cats.enumerated() {
                for i in 0..<16 {
                    let code = "\(c.1)\(c.2 + i)"
                    seeded.append(Node(id: "simbase\(ci)\(i)",
                                       title: "\(code) 自检样本 \(i + 1)",
                                       code: code,
                                       cat: c.0,
                                       res: c.0 == "115·4K无码" ? "4K" : (i % 3 == 0 ? "1080P" : "720P"),
                                       size: Int64(1_200_000_000 + i * 90_000_000),
                                       date: "",
                                       folder: c.0.replacingOccurrences(of: "115·", with: ""),
                                       h: c.0 == "115·4K无码" ? 2160 : 1080,
                                       src: c.0 == "115·LTX" ? "LTX" : "",
                                       alts: nil, cid: nil))
                }
            }
        }

        // LTXDA 合集：真库里有这么个目录，抽样几条并进来，专区的命名 / 只显示番号
        // / 封面按番号对，才能在同一份报告里验到。
        for (i, base) in seeded.filter({ $0.cat == "115·LTX" }).prefix(40).enumerated() {
            var n = base
            n.id = "simltxda\(i)"
            n.cat = "115·LTX&LADA合集"
            n.folder = "LTX&LADA合集"
            seeded.append(n)
        }
        // 欧美TVB 中文合集：那格全是 115 里「历年欧美TVB 4K 中文合集」目录下的片。
        for (i, base) in seeded.filter({ $0.cat == "115·4K无码" && $0.src != "LTX" }).prefix(30).enumerated() {
            var n = base
            n.id = "simeutvb\(i)"
            n.cat = "115·欧美TVB中文合集"
            n.folder = "历年欧美TVB 4K 中文合集"
            n.res = "4K"
            n.h = 2160
            seeded.append(n)
        }
        // 索菲娅：4 部片 × 3 个版本（4K / 1080 / 1080 中字）= 12 条，去重后应正好 4 条。
        // 再加 2 条放在「Sophia Locke」目录下、文件名不带她名字的：专区的目录识别要靠它验。
        let titles = ["Sophia Locke - First Time",
                      "Sophia Locke - Pool Day",
                      "Sophia Locke - Night Shift",
                      "Sophia Locke - Office Hours"]
        let versions: [(String, Int, Int64)] = [("4K", 2160, 8_000_000_000),
                                                ("1080P", 1080, 3_000_000_000),
                                                ("1080P 中字", 1080, 3_100_000_000)]
        for (i, t) in titles.enumerated() {
            for (j, v) in versions.enumerated() {
                seeded.append(Node(id: "simsophia\(i)\(j)",
                                   title: "\(t) \(v.0)",
                                   code: "",
                                   cat: "115·欧美",
                                   res: j == 0 ? "4K" : "1080P",
                                   size: v.2, date: "",
                                   folder: "Sophia Locke",
                                   h: v.1, src: "", alts: nil, cid: nil))
            }
        }
        for (i, t) in ["Madrid Shoot BTS", "Poolside Session"].enumerated() {
            seeded.append(Node(id: "simsophiaDir\(i)", title: "\(t) 1080p",
                               code: "", cat: "115·欧美", res: "1080P",
                               size: 2_500_000_000, date: "", folder: "Sophia Locke",
                               h: 1080, src: "", alts: nil, cid: nil))
        }

        guard !seeded.isEmpty else { return }
        nodes = seeded
        save()
        refreshCodes()
        NVTrace.mark("selfcheck-seed", "灌了 \(nodes.count) 个 115 节点")
    }
}
#endif
