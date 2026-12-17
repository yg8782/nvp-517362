import Foundation

/// 位图表（「这条片属于哪些专区」）落盘。
///
/// 为什么要这一层：
/// 这张表以前只活在内存里，App 一重启就全没了。两万四千条要重新过一遍 `facts`，
/// 再逐条对 14 个专区判一遍 —— 那几秒里用户切任何一个区，都是在主线程上现算。
///   · 片单没变（绝大多数时候）：开机直接读回来，切区从第一秒就是查表；
///   · 片单变了：只算新增的那些，旧的原样保留，不用整库重来。
///
/// 4.421/473 这一版换了**存储格式**，原因是「从磁盘读回：否」一直报：
/// 老格式用 `PropertyListEncoder` 把 `hash: UInt64` 存进 plist。plist 的整数只有
/// 有符号 64 位那一路，哈希有一半的概率超过 `Int64.max` —— `try?` 又把错误吞了，
/// 于是「写盘失败」这件事**一次都没露过面**，表现就是每次开机都在整库重算。
/// 现在改成自己写一段二进制（magic + 定长头 + 逐条记录）：
///   · 不经过 plist / Codable，`UInt64` 原样按位写；
///   · 两万多条解开是纯内存拷贝，比解码字典快一个量级；
///   · 写完立刻回读校验，成功与否都记在 `lastSaveNote` 里，诊断报告直接能看到。
enum ZoneMaskDisk {

    /// 判定规则（`VaultCategory.matches` / `VideoItem.facts`）改了就把这里 +1，旧表自动作废。
    ///
    /// 这一条很重要：缓存不是越久越好。规则变了还在用旧表，用户看到的就是「明明改了却没变」，
    /// 那种问题查起来最费劲 —— 报告里哪儿都对不上。
    static let schema = 6
    // 4.421：从 5 提到 6 —— 改了 `matches(.eutvb)` 的两道门（「115·欧美」标签直接进区）。
    // 4.413：从 4 提到 5 —— 周更目录不再无条件进区，必须说出自己是 8 家之一。
    // 4.408：从 3 提到 4 —— 中文原盘按片名硬挡。
    // 4.397：从 1 提到 2 —— 中文合集不再进「欧美TVB」。
    // 规则一改，这个号必须跟着 +1；旧表里那一位得重算，否则装上还是老样子。

    /// 二进制格式版本。跟 `schema` 不是一回事：
    /// `schema` 管「判定规则变没变」（变了要重算位），这里管「文件怎么读」（变了只是换编码）。
    private static let formatVersion: UInt8 = 2
    private static let magic: [UInt8] = [0x4E, 0x56, 0x4D, 0x4B, 0x32, 0x00]   // "NVMK2\0"

    /// 读盘 / 存盘的结果，给诊断报告用。
    ///
    /// 以前这两个动作失败得悄无声息：`try?` 吞掉一切，报告里只剩一句
    /// 「从磁盘读回：否」，谁也说不清是没存上、还是存上了读不回来。
    private(set) static var lastLoadNote = "还没读过"
    private(set) static var lastSaveNote = "还没存过"
    private(set) static var lastSavedCount = 0

    struct Loaded {
        /// 磁盘上那份表（可能只覆盖片单的一部分）
        let masks: [String: UInt64]
        let catalogReady: Bool
        /// 片单指纹完全对得上、并且每一条 id 都在表里 —— 这份表可以直接整张用
        let exact: Bool
        /// 从旧 schema 迁过来时，有哪些位被清掉了、还需要重算。
        var dirtyBits: UInt64 = 0
    }

    /// 片单指纹：每条 id 各自算一个散列再累加。
    ///
    /// **与顺序无关。** 以前逐条串联算 FNV：id 的顺序一变指纹就变，
    /// 而片单每次开机都是重新扫出来的（115 目录遍历顺序、并进来的新片位置都不固定），
    /// 顺序一变 → 指纹对不上 → 这张表永远用不上。
    static func hash(_ ids: [String]) -> UInt64 {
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

    // MARK: - 文件位置

    /// 主位置：Application Support。
    private static var primaryURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory,
                                                 in: .userDomainMask).first else { return nil }
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir.appendingPathComponent("nv-zone-masks.bin")
    }

    /// 备用位置：Documents。主位置写不进去（沙盒权限、目录被清）时退到这儿。
    private static var fallbackURL: URL? {
        guard let dir = FileManager.default.urls(for: .documentDirectory,
                                                 in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("nv-zone-masks.bin")
    }

    /// 老格式（plist）的位置，只用来做一次性迁移。
    private static var legacyURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory,
                                                 in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("nv-zone-masks.plist")
    }

    // MARK: - 旧的 plist 结构（只为迁移）

    private struct LegacyPayload: Codable {
        var schema: Int
        var count: Int
        var hash: UInt64
        var catalogReady: Bool
        var nonZero: Int?
        var masks: [String: UInt64]

        // 4.421：老文件里可能没有 `nonZero`、甚至 hash 存成了浮点。
        // 手写 init 宽容一点，能救的表就救回来，别整份丢掉。
        enum CodingKeys: String, CodingKey {
            case schema, count, hash, catalogReady, nonZero, masks
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            schema = (try? c.decode(Int.self, forKey: .schema)) ?? 0
            count = (try? c.decode(Int.self, forKey: .count)) ?? 0
            hash = (try? c.decode(UInt64.self, forKey: .hash)) ?? 0
            catalogReady = (try? c.decode(Bool.self, forKey: .catalogReady)) ?? false
            nonZero = try? c.decode(Int.self, forKey: .nonZero)
            masks = (try? c.decode([String: UInt64].self, forKey: .masks)) ?? [:]
        }

        func encode(to encoder: Encoder) throws {}
    }

    // MARK: - 旧 schema 迁移

    /// 2 / 3 / 4 / 5 → 6：改动全在 `matches(.eutvb)` 那道门上，别的区一个字没动。
    /// 返回 nil 表示「不知道差异，别复用」。
    static func dirtyBitsForMigration(from old: Int) -> UInt64? {
        switch old {
        case 2, 3, 4, 5:
            return VaultCategory.eutvb.bit
        default:
            return nil
        }
    }

    // MARK: - 读

    static func load(ids: [String]) -> Loaded? {
        let started = CFAbsoluteTimeGetCurrent()
        if let raw = readBinary(from: primaryURL) ?? readBinary(from: fallbackURL) {
            let p = raw
            // 4.440：**整张表全是 0 位的那种「僵尸表」，一律作废重算。**
            //
            // 4.439 那轮自检就是被它坑的：盘上那份表 1432 行一个都不缺、回读校验还通过，
            // 可**每一位都是 0**。预热一看「每一行都在表里」，整张表一条都不用算，
            // 于是 Jasna / LTX / 115 库切过去全是 0 条（用户看到的就是「那一区什么都没有」），
            // 而且这辈子都修不回来 —— 每次开机都读到同一张烂表。
            //
            // 判据：健康表里每条片至少属于一个区（115 来源的至少带 `.cloud115`），
            // 零位行占比不可能过半。这里取 85% 作阈值（几百条时也稳），
            // 超了就当没有这张表，让预热重新算一遍。
            if p.masks.count >= 50 {
                var zero = 0
                for (_, v) in p.masks where v == 0 { zero += 1 }
                if Double(zero) / Double(p.masks.count) >= 0.85 {
                    lastLoadNote = "盘上那张表 \(p.masks.count) 行里 \(zero) 行是 0 位（坏表），作废重算"
                    NVTrace.note("mask-zombie · \(lastLoadNote)")
                    drop()
                    return nil
                }
            }
            // 4.440：只要**有**一条是 0 位，就不许把这张表当「整张对得上」直接用。
            // 那几条会在下面走增量重算（预热里 `already` 只收位不为 0 的行）。
            // 否则一条算错的 0 位会跟着开机一直传下去 —— LTXDA / 卡卡徽标位的老毛病。
            var zeroRows = 0
            for (_, v) in p.masks where v == 0 { zeroRows += 1 }
            // 半张表（只存了一部分 id）不能当「整张对得上」用。
            //
            // 4.435：**按去重后的 id 数比。** 片单里同一个 pickcode 偶尔会重（用户那台 24748 条里重了 5 条），
            // 而位图表是按 id 存的字典，行数最多就是去重后的 24743 —— 拿 `p.masks.count >= ids.count`
            // 去比永远差 5 行，`exact` 永远是 false，于是每次开机都写「片单变过，按 id 复用」、
            // 再把那几条重算一遍。改成跟去重后的 id 集合比，表齐了就是齐了。
            let uniqIDs = Set(ids)
            let dupNote = uniqIDs.count < ids.count ? "（去重 id \(uniqIDs.count) · 同 id \(ids.count - uniqIDs.count) 条）" : ""
            var coversAll = p.masks.count >= uniqIDs.count
            // 4.452：**缺几条要数出来。**
            //
            // 12-18 那份报告里条数一样（25093 / 25093）、位也都不为 0，却写「没建全」，
            // 从报告上完全看不出到底差在哪 —— 其实是片单里换了一两条 id。
            // 现在把「表里没有当前片单的多少条」直接写进报告，一眼就知道是不是只差几条新片。
            var missingIDs = 0
            for id in uniqIDs where p.masks[id] == nil {
                coversAll = false
                missingIDs += 1
            }
            let hashOK = (p.count == ids.count && p.hash == hash(ids))
            let ms = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
            if p.schema != schema {
                guard hashOK, let dirty = dirtyBitsForMigration(from: p.schema) else {
                    lastLoadNote = "格式 \(p.schema) 比这一版(\(schema)) 老，整份作废"
                    drop()
                    return nil
                }
                var reused = p.masks
                if dirty != 0 { reused = reused.mapValues { $0 & ~dirty } }
                lastLoadNote = "旧规则表迁过来（\(reused.count) 行 · 作废 1 位 · \(ms)ms）"
                return Loaded(masks: reused, catalogReady: p.catalogReady,
                              exact: coversAll, dirtyBits: dirty)
            }
            // 4.440：有 0 位行的表不许当整张用（见上面的 zeroRows）
            //
            // 4.449：**片单「缩了」不该整张作废。**
            //
            // 现场（磁力库那份 v6 报告）：`库 25053 条 · 位图表 25091 行（没建全，切区时逐条现算）`。
            // 表比片单多 38 行 —— 是那 38 条被清理 / 去重掉的片留下的行。
            // 表是按 id 存的，当前片单每条都在表里、位也都不为 0，这一张表对这一份片单
            // **一个字都不缺**；可指纹那关要求 count 严格相等，于是 exact 恒为 false，
            // 预热把两万多条从头再算一遍，切区在这期间全程走「逐条现算」那条兜底 —— 就是那个卡。
            // 现在只要「当前片单全覆盖 + 没有 0 位行」就直接当整张用，
            // 多出来的残行裁掉后台重存一份，下次开机指纹也就对上了。
            let staleRows = max(0, p.masks.count - uniqIDs.count)
            let exact = coversAll && zeroRows == 0
            lastLoadNote = "读到 \(p.masks.count) 行 / 片单 \(ids.count) 条\(dupNote)"
                + (hashOK ? " · 指纹对得上"
                          : (exact ? " · 片单变过但这一份全覆盖（多 \(staleRows) 行是已删片的残行，裁掉重存）"
                                   : " · 片单变过，按 id 复用"
                                     + (missingIDs > 0 ? "（缺 \(missingIDs) 条新片，只补这几条）" : "")
                                     + (staleRows > 0 ? "（表里多 \(staleRows) 行已删片残行）" : "")))
                + (zeroRows > 0 ? " · 其中 \(zeroRows) 行 0 位（重算）" : "")
                + " · \(ms)ms"
            if exact, staleRows > 0 {
                // 只留当前片单用得上的行。后台写，不占这一趟开机的路。
                var trimmed: [String: UInt64] = [:]
                trimmed.reserveCapacity(uniqIDs.count)
                for id in uniqIDs {
                    if let v = p.masks[id] { trimmed[id] = v }
                }
                saveAsync(masks: trimmed, ids: ids, catalogReady: p.catalogReady, verify: false)
            }
            return Loaded(masks: p.masks, catalogReady: p.catalogReady, exact: exact)
        }
        // 老 plist 还在（从 4.420 及以前升上来的）：试着迁一份，迁不动就算了。
        if let legacy = readLegacy(ids: ids) { return legacy }
        if lastLoadNote == "还没读过" { lastLoadNote = "盘上没有这份表" }
        return nil
    }

    private struct Raw {
        let schema: Int
        let count: Int
        let hash: UInt64
        let catalogReady: Bool
        let masks: [String: UInt64]
    }

    private static func readBinary(from url: URL?, quiet: Bool = false) -> Raw? {
        func note(_ s: String) { if !quiet { lastLoadNote = s } }
        guard let url, let d = try? Data(contentsOf: url) else { return nil }
        guard d.count > 24 else { note("文件太短（\(d.count) 字节）"); return nil }
        let b = [UInt8](d)
        for (i, m) in magic.enumerated() where b[i] != m {
            note("文件头不对（第 \(i) 字节）")
            return nil
        }
        var p = magic.count
        guard b[p] == formatVersion else {
            note("编码版本 \(b[p]) 不是 \(formatVersion)")
            return nil
        }
        p += 1
        func u32() -> UInt32 {
            let v = UInt32(b[p]) | (UInt32(b[p + 1]) << 8)
                | (UInt32(b[p + 2]) << 16) | (UInt32(b[p + 3]) << 24)
            p += 4
            return v
        }
        func i32() -> Int { Int(Int32(bitPattern: u32())) }
        func u64() -> UInt64 {
            defer { p += 8 }
            var v: UInt64 = 0
            for k in 0..<8 { v |= UInt64(b[p + k]) << (8 * UInt64(k)) }
            return v
        }
        guard p + 18 <= b.count else { note("头部不完整"); return nil }
        let sch = i32()
        let count = i32()
        let h = u64()
        guard p < b.count else { note("头部不完整"); return nil }
        let ready = b[p] != 0
        p += 1
        guard p + 4 <= b.count else { note("头部不完整"); return nil }
        let rows = i32()
        guard rows >= 0, rows < 400_000 else { note("行数异常 \(rows)"); return nil }
        var masks = [String: UInt64](minimumCapacity: rows)
        for _ in 0..<rows {
            guard p + 2 <= b.count else { note("记录被截断"); return nil }
            let n = Int(b[p]) | (Int(b[p + 1]) << 8)
            p += 2
            guard p + n + 8 <= b.count else { note("记录被截断"); return nil }
            let s = String(decoding: b[p..<(p + n)], as: UTF8.self)
            p += n
            var m: UInt64 = 0
            for k in 0..<8 { m |= UInt64(b[p + k]) << (8 * UInt64(k)) }
            p += 8
            masks[s] = m
        }
        // 全 0 位的表不许用：行数、指纹全对，可一条专区位都没有 —— 开机各专区全空。
        if !masks.isEmpty, masks.values.allSatisfy({ $0 == 0 }) {
            note("表里全是 0 位（坏表），作废")
            drop()
            return nil
        }
        return Raw(schema: sch, count: count, hash: h, catalogReady: ready, masks: masks)
    }

    private static func readLegacy(ids: [String]) -> Loaded? {
        guard let url = legacyURL, let data = try? Data(contentsOf: url) else { return nil }
        guard let p = try? PropertyListDecoder().decode(LegacyPayload.self, from: data),
              !p.masks.isEmpty else {
            lastLoadNote = "旧表读不出来"
            return nil
        }
        if p.masks.values.allSatisfy({ $0 == 0 }) {
            try? FileManager.default.removeItem(at: url)
            lastLoadNote = "旧表全是 0 位，作废"
            return nil
        }
        let dirty = p.schema == schema ? UInt64(0) : (dirtyBitsForMigration(from: p.schema) ?? ~UInt64(0))
        if dirty == ~UInt64(0) {
            try? FileManager.default.removeItem(at: url)
            lastLoadNote = "旧表规则太老，作废"
            return nil
        }
        var reused = p.masks
        if dirty != 0 { reused = reused.mapValues { $0 & ~dirty } }
        let uniq = Set(ids)
        var coversAll = reused.count >= uniq.count
        if coversAll { for id in uniq where reused[id] == nil { coversAll = false; break } }
        lastLoadNote = "旧格式迁过来 \(reused.count) 行"
        // 迁完立刻按新格式存一份，下次就不用再走这条老路。
        saveAsync(masks: reused, ids: ids, catalogReady: p.catalogReady)
        return Loaded(masks: reused, catalogReady: p.catalogReady, exact: coversAll, dirtyBits: dirty)
    }

    // MARK: - 写

    /// 把盘上那张表删掉（压测之后用）。
    ///
    /// 为什么需要：自检里的 2.4 万条压测会走**真实**那条预热，于是位图表里会灌进
    /// 两万四千条 `stress-*` 的条目、并且落到盘上。下一轮启动读到这张表，
    /// 真正的一千多条反而一条都不在表里 → 每个专区都是 0 条。
    /// 4.424 的云端自检就是这么红的（`{'cloud115': 0, 'jasna': 0, 'ltx': 0}`）。
    /// 压测结束必须把这份污染清干净，并把标记写成「没有表」。
    static func wipe() {
        for u in [primaryURL, fallbackURL].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: u)
        }
        lastLoadNote = "压测后已清空"
        lastSaveNote = "压测后已清空"
        lastSavedCount = 0
    }

    /// `verify=false` 是给「建表途中每几百条增量存一次」用的：
    /// 那种存法要的是「进度别丢」，不是「当场证明格式」—— 每次回读一遍等于把表解码两遍，
    /// 两万多条上就是白烧几十秒。收尾那次仍旧走 `verify=true`。
    static func save(masks: [String: UInt64], ids: [String], catalogReady: Bool,
                     verify: Bool = true) {
        // 空表不写：这一轮还没算，写下去只会把好的那份盖掉。
        if masks.isEmpty { lastSaveNote = "这一轮没有可写的位"; return }
        // 不许用一张全 0 位的表盖掉盘上那份好的：片单拿到手但条目还没喂全时算出来的就是全 0。
        if !ids.isEmpty, masks.values.allSatisfy({ $0 == 0 }) {
            lastSaveNote = "全 0 位的表，不写"
            return
        }
        var d = Data()
        d.append(contentsOf: magic)
        d.append(formatVersion)
        appendI32(&d, schema)
        appendI32(&d, ids.count)
        appendU64(&d, hash(ids))
        d.append(catalogReady ? 1 : 0)
        appendI32(&d, masks.count)
        for (k, v) in masks {
            let bytes = Array(k.utf8)
            let n = min(bytes.count, 255)
            d.append(UInt8(n & 0xFF))
            d.append(UInt8((n >> 8) & 0xFF))
            d.append(contentsOf: bytes[0..<n])
            appendU64(&d, v)
        }
        var wrote: URL?
        for target in [primaryURL, fallbackURL].compactMap({ $0 }) {
            if (try? d.write(to: target, options: .atomic)) != nil { wrote = target; break }
        }
        guard let url = wrote else {
            lastSaveNote = "两个位置都写不进去"
            return
        }
        guard verify else {
            lastSaveNote = "增量存了 \(masks.count) 行（未回读）"
            lastSavedCount = masks.count
            return
        }
        // 写完立刻回读校验 —— 「存上了但读不回来」以前是隐形的，现在当场就能看见。
        if let back = readBinary(from: url, quiet: true), back.masks.count == masks.count, back.schema == schema {
            lastSaveNote = "已存 \(masks.count) 行（回读校验通过）"
            lastSavedCount = masks.count
        } else {
            lastSaveNote = "存了但回读校验没过（\(masks.count) 行）"
        }
    }

    /// 后台存一份 —— 两万多条的编码不便宜，别占着调用方的线程。
    static func saveAsync(masks: [String: UInt64], ids: [String], catalogReady: Bool,
                          verify: Bool = true) {
        DispatchQueue.global(qos: .utility).async {
            save(masks: masks, ids: ids, catalogReady: catalogReady, verify: verify)
        }
    }

    private static func appendI32(_ d: inout Data, _ v: Int) {
        let x = UInt32(bitPattern: Int32(clamping: v))
        d.append(UInt8(x & 0xFF))
        d.append(UInt8((x >> 8) & 0xFF))
        d.append(UInt8((x >> 16) & 0xFF))
        d.append(UInt8((x >> 24) & 0xFF))
    }

    private static func appendU64(_ d: inout Data, _ v: UInt64) {
        for k in 0..<8 { d.append(UInt8((v >> (8 * UInt64(k))) & 0xFF)) }
    }

    static func drop() {
        for u in [primaryURL, fallbackURL].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: u)
        }
        if let l = legacyURL { try? FileManager.default.removeItem(at: l) }
    }
}
