import Foundation

/// 位图表（「这条片属于哪些专区」）落盘。
///
/// 为什么要这一层：
/// 这张表以前只活在内存里，App 一重启就全没了。两万四千条要重新过一遍 `facts`，
/// 再逐条对 14 个专区判一遍 —— 那几秒里用户切任何一个区，都是在主线程上现算。
/// 423 报告里 Jasna「分区筛选 2589ms」（同一段代码 422 量到 83ms）就是这么来的：
/// 表还没建全，`inZone` 走的是「逐条现算」那条兜底路。
///
/// 424 的办法是「自检先等预热建完再量」—— 数字好看了，但用户装上去照样卡。
/// 等它算完不等于问题解决，只是把秒表按住了。
///
/// 这一层是真正的解：按「片单指纹」把表存成一份文件。
///   · 片单没变（绝大多数时候）：开机直接读回来，切区从第一秒就是查表；
///   · 片单变了：只算新增的那些，旧的原样保留，不用整库重来。
enum ZoneMaskDisk {

    /// 判定规则（`VaultCategory.matches` / `VideoItem.facts`）改了就把这里 +1，旧表自动作废。
    ///
    /// 这一条很重要：缓存不是越久越好。规则变了还在用旧表，用户看到的就是「明明改了却没变」，
    /// 那种问题查起来最费劲 —— 报告里哪儿都对不上。
    static let schema = 6
    // 4.421：**从 5 提到 6。** 这一版改了 `matches(.eutvb)` 的两道门：
    // 网盘里归到「115·欧美」的片直接进这一区（不再要求 8 厂牌 + 4K）。
    // 老表里那些条目的这一位必须重算 —— 不然用户装上看到的还是空区，
    // 又是那句「改了跟没改一样」。
    // 4.413：**从 4 提到 5。** 这一版改了 `matches(.eutvb)` 的周更那一道
    // （周更目录不再无条件进区，必须说出自己是 8 家之一）。用户机器上那张表里
    // `01 + 02` / `06魔.mkv` / `11号.mkv` 那批仍旧带着 eutvb 位，不抬号就会原样读回来，
    // 装上还是那一屏 —— 前面几轮「改了跟没改一样」全是这个原因。
    //
    // 4.408：**从 3 提到 4。**
    //
    // 4.408 又改了 `matches(.eutvb)`：中文原盘按片名硬挡（去噪后判汉字），
    // 而且 `inZone` 那一道不再看这张表。位图也跟着作废重算，别留旧账。
    //
    // 4.437：**从 2 提到 3。**
    //
    // 4.437 改了 `matches(.eutvb)` 的周更那一道（中文原盘不再无条件进区），
    // 老表里那批条目的 eutvb 位必须作废重算 —— 不然用户装上新手看到的还是一整屏中文剧集。
    //
    // 4.397：**从 1 提到 2。**
    //
    // 4.396 改了 `matches(.eutvb)` 的规则（中文合集不再进这一区），却没动这个号，
    // 于是老用户盘上那张「片单指纹完全对得上」的表被原样读回来 —— 表里那几百条合集
    // 还带着 eutvb 那位，查表命中就直接显示。用户装上新版看到的一模一样，
    // 就是「明明改了却没变」。规则一改，这个号必须跟着 +1。

    struct Payload: Codable {
        var schema: Int
        var count: Int
        var hash: UInt64
        var catalogReady: Bool
        /// 4.420：这份表里**真正带专区位**的条数。
        ///
        /// 为什么要单存一个数：4.419 云端自检读到过一张「1432 条、每条 8 字节全是 0」的表，
        /// 行数、指纹全对，于是被当成有效表整张读回来 —— 用户开机看到的就是**所有专区全空**。
        /// 行数对不代表表有用，这个数才是「表有没有内容」的唯一凭据。
        var nonZero: Int = 0
        var masks: [String: UInt64]
    }

    /// 片单指纹：所有 id 过一遍 FNV-1a。
    ///
    /// 只比条数不够 —— 片单换了内容但条数一样的时候（删一部、加一部）会误判成没变，
    /// 于是拿着一张错位的老表去切区，卡片会落到错的专区里。
    static func hash(_ ids: [String]) -> UInt64 {
        // 4.420：**指纹与顺序无关。**
        //
        // 以前逐条「串联」算 FNV：id 的**顺序**一变，指纹就变。
        // 而片单每次开机都是重新扫出来的（115 目录遍历顺序、并进来的新片位置都不固定），
        // 顺序一变 → 指纹对不上 → 这张表永远用不上 → 每次开机整库重算两万多条。
        // 用户那台真机上「从磁盘读回：否」连报几版，根子就是这里：不是没存，是每次都判「片单变了」。
        //
        // 现在每条各自算个散列再累加（加法与顺序无关），内容一样就一定对得上。
        var h: UInt64 = 0
        for s in ids {
            var x: UInt64 = 0xcbf2_9ce4_8422_2325
            for b in s.utf8 {
                x ^= UInt64(b)
                x = x &* 0x0000_0100_0000_01b3
            }
            // 搅一下，避免「两条 id 换位相加抵掉」这类弱碰撞
            x ^= x >> 33
            x = x &* 0xff51_afd7_ed55_8ccd
            x ^= x >> 29
            h = h &+ x
        }
        return h
    }

    private static var fileURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory,
                                                 in: .userDomainMask).first else { return nil }
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir.appendingPathComponent("nv-zone-masks.plist")
    }

    struct Loaded {
        /// 磁盘上那份表（可能只覆盖片单的一部分）
        let masks: [String: UInt64]
        let catalogReady: Bool
        /// 片单指纹完全对得上 —— 这份表可以直接整张用
        let exact: Bool
        /// 从旧 schema 迁过来时，有哪些位被清掉了、还需要重算。
        ///
        /// 4.415：以前 schema 一变就 `removeItem` —— 规则改一位，两万多条要整库重算，
        /// 用户装上新版就是「打开直接卡死」。现在只作废真变了的那几位，其余原样留着。
        var dirtyBits: UInt64 = 0
    }

    /// 旧 schema 迁到这一版，只需要作废哪些位。
    ///
    /// 2 / 3 / 4 → 5 这几版改动全在 `matches(.eutvb)` 那道门上（中文合集、中文原盘、
    /// 周更必须认出厂牌），别的区一个字没动。返回 nil 表示「不知道差异，别复用」。
    static func dirtyBitsForMigration(from old: Int) -> UInt64? {
        switch old {
        case 2, 3, 4, 5:
            return VaultCategory.eutvb.bit
        default:
            return nil
        }
    }

    /// 读回来。
    ///
    /// 指纹对不上**不删文件**：片单只是多了几部新片的时候，旧表里那两万多条还全是对的，
    /// 扔掉等于整库重算一遍（那就是两秒多的卡顿）。交给调用方按 id 挑能复用的。
    /// 只有 schema（判定规则）变了才删 —— 那种情况旧表每一条都可能是错的。
    static func load(ids: [String]) -> Loaded? {
        guard let url = fileURL,
              let data = try? Data(contentsOf: url),
              let p = try? PropertyListDecoder().decode(Payload.self, from: data)
        else { return nil }

        // 4.420：**全 0 位的表不许用。**
        //
        // 4.419 自检里那张表就是这样：1432 条、指纹对得上、却一条专区位都没有，
        // 被当成「片单没变，整张读回来」——开机各专区全空，比不缓存还糟。
        // 这种表一律当坏的：删掉、重算。
        let live = p.nonZero > 0 ? p.nonZero : p.masks.values.reduce(0) { $0 + ($1 == 0 ? 0 : 1) }
        if !p.masks.isEmpty, live == 0 {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        // 半张表（只存了一部分 id）不能当「整张对得上」用：
        // 以前只看条数 + 指纹，可指纹是**当前片单**算的，跟表里到底写了几条没关系。
        // 缺的那些条目读不回来就永远查不到 —— 界面上就是「这区少了一半」。
        var coversAll = p.masks.count >= ids.count
        if coversAll {
            // 条数够不代表每条都在：旧表里可能混着已经删掉的条目。
            for id in ids where p.masks[id] == nil { coversAll = false; break }
        }

        guard p.schema == schema else {
            // 4.415：**不再整份删掉。**
            //
            // 4.414 及以前：规则一改 schema 就删表 → 用户两万四千条开机重算，
            // 位图、facts、厂牌、官网总账全来一遍 —— 真机上就是「打开直接卡死」。
            // 现在只有「片单指纹对得上 + 知道这次改的是哪几位」才复用：
            // 旧表原样用，只把那几位清掉，交给调用方在后台补（`dirtyBits`）。
            let hashOK = (p.count == ids.count && p.hash == hash(ids))
            guard hashOK, let dirty = dirtyBitsForMigration(from: p.schema) else {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            var reused = p.masks
            if dirty != 0 { reused = reused.mapValues { $0 & ~dirty } }
            return Loaded(masks: reused, catalogReady: p.catalogReady,
                          exact: coversAll, dirtyBits: dirty)
        }
        // 4.420：`exact` = 指纹对得上 **并且** 每一条 id 都在表里。
        let exact = (p.count == ids.count && p.hash == hash(ids) && coversAll)
        return Loaded(masks: p.masks, catalogReady: p.catalogReady, exact: exact)
    }

    /// 存一份。调用方**必须在后台线程**调 —— 两万多条的编码不便宜。
    static func save(masks: [String: UInt64], ids: [String], catalogReady: Bool) {
        guard let url = fileURL else { return }
        // 4.420：**不许用一张全 0 位的表盖掉盘上那份好的。**
        //
        // 片单拿到手但条目还没喂全（扫盘中间态、刚重建的空壳）时算出来的位就是全 0；
        // 照旧写下去，下一次开机读回来的就是「1432 条、条条没有专区」——
        // 各专区全空，用户以为片子全丢了。
        if !ids.isEmpty, !masks.isEmpty, masks.values.allSatisfy({ $0 == 0 }) { return }
        var live = 0
        for (_, m) in masks where m != 0 { live += 1 }
        let p = Payload(schema: schema, count: ids.count, hash: hash(ids),
                        catalogReady: catalogReady, nonZero: live, masks: masks)
        let enc = PropertyListEncoder()
        enc.outputFormat = .binary
        guard let data = try? enc.encode(p) else { return }
        // `write(options: .atomic)` 自己就是「先写临时文件再换上去」，
        // 写到一半被杀掉不会留下半截文件。
        //
        // 以前这里用 replaceItemAt，而它要求目标文件**已经存在** ——
        // 第一次保存时文件还不存在，那一下就抛错、被 catch 吞掉，
        // 结果是这份缓存永远存不上：每次开机都在重算，看上去就像「改了没生效」。
        try? data.write(to: url, options: .atomic)
    }

    static func drop() {
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
