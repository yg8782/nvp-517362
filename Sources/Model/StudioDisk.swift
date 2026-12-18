import Foundation

/// 厂牌 / 官网场景解析的结果落盘。
///
/// 为什么要这一层：
/// 位图表（`ZoneMaskDisk`）虽然落了盘，可建表时最难的那一步——**厂牌判定**
/// （`strictStudio` / `studio`，要拿片名去官网总账 3926 场里比）——一直只在内存里。
/// 于是每台机器**每次冷启动**都要把这批片重新解析一遍：
///   · 阶段一建位图表时，`.western` / `.eu4k` 都要问 `studio`；
///   · 阶段二（厂牌预热）两万多条又跑一遍；
///   · 欧美去重第一次打开时 `WesternScene.info` 还是冷的。
/// 模拟器上就是 32 秒起步，真机更久。用户说的「第一次开机那段等待」就是它。
///
/// 现在把三样一起写盘：
///   · 每条片的严格厂牌（`|s`）与宽松厂牌（`|a`）；
///   · 每个片名的欧美场景解析（日期 / 厂牌 / 词表）。
/// 下次开机读回来直接注入缓存，并且标成「钉住（pinned）」——不再按内容指纹重算，
/// 也不再受「官网总账还没加载完」影响（写盘时是总账就绪的结论才算数，见 `catalogReady`）。
///
/// 格式同样是手写二进制：`UInt64` 不经过 plist，写完立刻回读校验，
/// 成败都记进 `lastSaveNote`，诊断报告里能直接看到。
enum StudioDisk {

    /// 判定规则版本：厂牌识别 / 场景解析的规则一改就把这里 +1，旧文件自动作废。
    static let schema = 1

    private static let formatVersion: UInt8 = 1
    /// "NVSX1"
    private static let magic: [UInt8] = [0x4E, 0x56, 0x53, 0x58, 0x31]

    /// 一行厂牌缓存 = 这一条片算出来的两个结论。
    struct Row {
        var strict: String
        var loose: String
    }

    struct Loaded {
        let rows: [String: Row]
        let scenes: [String: WesternScene.Info]
        /// 写盘那一刻官网总账就绪了没有。
        /// 没就绪时严格厂牌是「占位结论」，读回来不能当精确值用。
        let catalogReady: Bool
    }

    // MARK: - 给诊断报告看的说明

    private(set) static var lastLoadNote = "还没读过"
    private(set) static var lastSaveNote = "还没存过"
    private(set) static var lastLoadedRows = 0
    private(set) static var lastLoadedScenes = 0
    private(set) static var lastSavedRows = 0
    private(set) static var lastSavedScenes = 0
    private(set) static var lastSavedBytes = 0

    // MARK: - 文件位置

    private static var primaryURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory,
                                                 in: .userDomainMask).first else { return nil }
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir.appendingPathComponent("nv-studio-cache.bin")
    }

    private static var fallbackURL: URL? {
        guard let dir = FileManager.default.urls(for: .documentDirectory,
                                                 in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("nv-studio-cache.bin")
    }

    // MARK: - 读

    static func load() -> Loaded? {
        let started = CFAbsoluteTimeGetCurrent()
        guard let raw = readBinary(from: primaryURL) ?? readBinary(from: fallbackURL) else {
            if lastLoadNote == "还没读过" { lastLoadNote = "盘上没有这份缓存" }
            return nil
        }
        let ms = Int(((CFAbsoluteTimeGetCurrent() - started) * 1000).rounded())
        guard raw.schema == schema else {
            lastLoadNote = "规则版本 \(raw.schema) 比这一版(\(schema)) 老，整份作废"
            removeFiles()
            return nil
        }
        lastLoadedRows = raw.rows.count
        lastLoadedScenes = raw.scenes.count
        noteBestRows(raw.rows.count)
        lastLoadNote = "读到厂牌 \(raw.rows.count) 行 · 场景 \(raw.scenes.count) 条"
            + (raw.catalogReady ? " · 总账已就绪" : " · 总账未就绪（只当占位）")
            + " · \(ms)ms"
        return Loaded(rows: raw.rows, scenes: raw.scenes, catalogReady: raw.catalogReady)
    }

    private struct Raw {
        let schema: Int
        let catalogReady: Bool
        let rows: [String: Row]
        let scenes: [String: WesternScene.Info]
    }

    /// 读文件 → 解码。文件不在就 nil（不写说明，调用方自己判断）。
    private static func readBinary(from url: URL?, quiet: Bool = false) -> Raw? {
        guard let url, let d = try? Data(contentsOf: url) else { return nil }
        return decode(d, quiet: quiet)
    }

    /// 只读 19 字节文件头，拿「盘上这份有多少行」——不解码整份（几百毫秒）。
    ///
    /// 用途只有一个：写盘前判断这次要写的是不是比盘上那份小得离谱（4.462）。
    private static func headerCounts(from url: URL?) -> (rows: Int, scenes: Int)? {
        guard let url else { return nil }
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: 19), d.count >= 19 else { return nil }
        let b = [UInt8](d)
        for (i, m) in magic.enumerated() where b[i] != m { return nil }
        var p = magic.count
        guard b[p] == formatVersion else { return nil }
        p += 1
        func i32at(_ q: Int) -> Int {
            Int(Int32(bitPattern: UInt32(b[q]) | (UInt32(b[q + 1]) << 8)
                        | (UInt32(b[q + 2]) << 16) | (UInt32(b[q + 3]) << 24)))
        }
        let rows = i32at(p + 5)          // schema(4) + 总账标记(1) 之后
        let scenes = i32at(p + 9)
        guard rows >= 0, scenes >= 0 else { return nil }
        return (rows, scenes)
    }

    /// 从字节解出内容。落盘往返自检走的是同一条路 —— 存的格式要是读不回来，这里就会说话。
    private static func decode(_ d: Data, quiet: Bool = false) -> Raw? {
        func note(_ s: String) { if !quiet { lastLoadNote = s } }
        // 头 = magic(5) + 编码版本(1) + schema(4) + 总账标记(1) + 两个行数(8) = 19 字节
        guard d.count >= 19 else { note("文件太短（\(d.count) 字节）"); return nil }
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
        func need(_ n: Int) -> Bool { p + n <= b.count }
        func u16() -> Int {
            let v = Int(b[p]) | (Int(b[p + 1]) << 8)
            p += 2
            return v
        }
        func i32() -> Int {
            let v = UInt32(b[p]) | (UInt32(b[p + 1]) << 8)
                | (UInt32(b[p + 2]) << 16) | (UInt32(b[p + 3]) << 24)
            p += 4
            return Int(Int32(bitPattern: v))
        }
        func str(_ n: Int) -> String {
            let s = String(decoding: b[p..<(p + n)], as: UTF8.self)
            p += n
            return s
        }
        guard need(13) else { note("头部不完整"); return nil }
        let sch = i32()
        let ready = b[p] != 0
        p += 1
        let rowCount = i32()
        let sceneCount = i32()
        guard rowCount >= 0, rowCount < 400_000 else { note("厂牌行数异常 \(rowCount)"); return nil }
        guard sceneCount >= 0, sceneCount < 400_000 else { note("场景行数异常 \(sceneCount)"); return nil }
        var rows = [String: Row](minimumCapacity: rowCount)
        for _ in 0..<rowCount {
            guard need(2) else { note("厂牌记录被截断"); return nil }
            let idLen = u16()
            guard need(idLen + 4) else { note("厂牌记录被截断"); return nil }
            let id = str(idLen)
            let sLen = u16()
            guard need(sLen + 2) else { note("厂牌记录被截断"); return nil }
            let s = str(sLen)
            let lLen = u16()
            guard need(lLen) else { note("厂牌记录被截断"); return nil }
            rows[id] = Row(strict: s, loose: str(lLen))
        }
        var scenes = [String: WesternScene.Info](minimumCapacity: sceneCount)
        for _ in 0..<sceneCount {
            guard need(2) else { note("场景记录被截断"); return nil }
            let tLen = u16()
            guard need(tLen + 1) else { note("场景记录被截断"); return nil }
            let title = str(tLen)
            let hasDate = b[p] != 0
            p += 1
            guard need(2) else { note("场景记录被截断"); return nil }
            let dLen = u16()
            guard need(dLen + 2) else { note("场景记录被截断"); return nil }
            var date: String? = nil
            if hasDate {
                let raw = str(dLen)
                date = raw.isEmpty ? nil : raw
            } else {
                p += dLen
            }
            guard need(2) else { note("场景记录被截断"); return nil }
            let bLen = u16()
            guard need(bLen + 1) else { note("场景记录被截断"); return nil }
            let brand = str(bLen)
            let sample = b[p] != 0
            p += 1
            guard need(2) else { note("场景记录被截断"); return nil }
            let nTok = u16()
            var toks: [String] = []
            toks.reserveCapacity(nTok)
            var broken = false
            for _ in 0..<nTok {
                guard need(2) else { broken = true; break }
                let n = u16()
                guard need(n) else { broken = true; break }
                toks.append(str(n))
            }
            if broken { note("场景记录被截断"); return nil }
            scenes[title] = WesternScene.Info(tokens: toks, date: date,
                                              brand: brand,
                                              sample: sample)
        }
        return Raw(schema: sch, catalogReady: ready, rows: rows, scenes: scenes)
    }

    // MARK: - 写

    /// 把内容编成字节（存盘与往返自检共用这一段）。
    static func encode(rows: [String: Row], scenes: [String: WesternScene.Info],
                       catalogReady: Bool) -> Data {
        var d = Data()
        d.append(contentsOf: magic)
        d.append(formatVersion)
        appendI32(&d, schema)
        d.append(catalogReady ? 1 : 0)
        appendI32(&d, rows.count)
        appendI32(&d, scenes.count)
        for (id, r) in rows {
            appendStr(&d, id)
            appendStr(&d, r.strict)
            appendStr(&d, r.loose)
        }
        for (title, info) in scenes {
            appendStr(&d, title)
            if let date = info.date, !date.isEmpty {
                d.append(1)
                appendStr(&d, date)
            } else {
                d.append(0)
                appendStr(&d, "")
            }
            appendStr(&d, info.brand)
            d.append(info.sample ? 1 : 0)
            let toks = info.tokens
            appendU16(&d, min(toks.count, 200))
            for t in toks.prefix(200) { appendStr(&d, t) }
        }
        return d
    }

    /// 4.466：**「这份缓存最多到过多少行」记进 UserDefaults，不再只看盘上那个文件头。**
    ///
    /// 12-19 那份 4.465 报告又出现了老戏：`这次读 读到厂牌 0 行 · 场景 3333 条`，
    /// 可同一行后面写着 `上次存 已存厂牌 22919 行（970KB · 回读校验通过）`。
    /// 4.462 那道「盘上那份比这次大 4 倍就不动它」没拦住，因为它是**只看盘上文件头**：
    /// 只要盘上那份先被清成 0 行（或者压根没写成功过），守卫就以为「盘上本来就没有」，
    /// 空快照照样写下去；再加上两次异步存盘同时读文件头、各自都判定「可以写」，
    /// 谁后落盘谁赢 —— 0 行那份赢了，下一次开机又得从头算 2.5 万条厂牌。
    ///
    /// 现在两道一起上：
    /// · 写盘整段加锁（两次异步存盘不再抢着写）；
    /// · 「见过的最好记录」落进 UserDefaults，盘上文件没了也记得 ——
    ///   本次这份不到历史最好记录的四分之一（或厂牌直接是 0 行）就一律不覆盖。
    private static let saveLock = NSLock()
    private static let bestRowsKey = "nv.studio.bestRows"

    private static var bestRowsEver: Int {
        let remembered = UserDefaults.standard.integer(forKey: bestRowsKey)
        let onDisk = headerCounts(from: primaryURL)?.rows ?? 0
        return max(remembered, onDisk)
    }

    private static func noteBestRows(_ n: Int) {
        guard n > 0 else { return }
        let old = UserDefaults.standard.integer(forKey: bestRowsKey)
        if n > old { UserDefaults.standard.set(n, forKey: bestRowsKey) }
    }

    static func save(rows: [String: Row], scenes: [String: WesternScene.Info],
                     catalogReady: Bool) {
        guard !rows.isEmpty || !scenes.isEmpty else {
            lastSaveNote = "这一轮没有可写的解析结果"
            return
        }
        saveLock.lock()
        defer { saveLock.unlock() }
        // 4.462：**不许用一份小得离谱的快照盖掉盘上那份好的。**
        //
        // 12-18 那份 4.461 报告：
        //   `厂牌缓存落盘：这次读 读到厂牌 0 行 · 场景 2 条 · 4ms`
        //   `上次存 已存厂牌 22900 行 · 场景 4360 条（970KB · 回读校验通过）`
        // 盘上那份 970KB 的好文件被一份「0 行 + 2 条场景」盖了 —— 覆盖源是自检压测收尾
        // 的 `restoreAfterStress`：那一次快照里 `studioRows` 恰好是空的，`scenes` 只有两条，
        // 而这里的老守卫只要求「两个都不全空」，于是照写不误。
        // 结果就是下一次开机又得把 2.5 万条厂牌从头算一遍 —— `等预热 80919ms` 的老路。
        //
        // 现在写之前看两处：盘上那份的 19 字节文件头 + UserDefaults 里记着的历史最好成绩。
        // 任何一处说「以前比这份全得多」，就不动它（4.466）。
        let curHeader = headerCounts(from: primaryURL) ?? headerCounts(from: fallbackURL)
        let best = bestRowsEver
        if best > 500 && rows.count * 4 < best {
            lastSaveNote = "跳过覆盖（以前存过 厂牌 \(best) 行；这次只有 \(rows.count) 行 / \(scenes.count) 条）"
            return
        }
        if rows.isEmpty {
            lastSaveNote = "跳过覆盖（这次厂牌是 0 行 / 场景 \(scenes.count) 条，不拿空表盖盘上那份）"
            return
        }
        if let cur = curHeader {
            let rowsShrunk = cur.rows > 500 && rows.count * 4 < cur.rows
            let scenesShrunk = cur.scenes > 500 && scenes.count * 4 < cur.scenes
            if rowsShrunk || scenesShrunk {
                lastSaveNote = "跳过覆盖（盘上那份更全：厂牌 \(cur.rows) 行 / 场景 \(cur.scenes) 条，"
                    + "这次只有 \(rows.count) 行 / \(scenes.count) 条）"
                return
            }
        }
        let d = encode(rows: rows, scenes: scenes, catalogReady: catalogReady)
        var wrote: URL?
        for target in [primaryURL, fallbackURL].compactMap({ $0 }) {
            if (try? d.write(to: target, options: .atomic)) != nil { wrote = target; break }
        }
        guard let url = wrote else {
            lastSaveNote = "两个位置都写不进去"
            return
        }
        lastSavedRows = rows.count
        lastSavedScenes = scenes.count
        lastSavedBytes = d.count
        if let back = readBinary(from: url), back.rows.count == rows.count,
           back.scenes.count == scenes.count, back.schema == schema {
            noteBestRows(rows.count)
            lastSaveNote = "已存厂牌 \(rows.count) 行 · 场景 \(scenes.count) 条"
                + "（\(d.count / 1024)KB · 回读校验通过）"
        } else {
            lastSaveNote = "存了但回读校验没过（\(rows.count) 行 / \(scenes.count) 条）"
        }
    }

    /// 落盘往返自检：编成字节 → 解回来 → 逐字段比对。
    ///
    /// 为什么要它：真写盘要等阶段二跑完，而模拟器上阶段二常常跑不完 —— 「格式对不对」
    /// 不该等到那一天才知道。4.423 那次 `PropertyListEncoder` 存不下 `UInt64`、
    /// `try?` 把错误吞掉，就是这么静默失败了几十版，报告里只留一句「从磁盘读回：否」。
    /// 这段不碰真文件，自检里跑一次就能当场结案。
    static func selfTest() -> String {
        var rows: [String: Row] = [:]
        rows["probe:blacked"] = Row(strict: "Vixen", loose: "Blacked")
        rows["probe:deeper"] = Row(strict: "", loose: "Deeper")
        rows["probe:none"] = Row(strict: "", loose: "")
        var scenes: [String: WesternScene.Info] = [:]
        scenes["Blacked 26 10 05 Jessi Rae 4K"] = WesternScene.Info(
            tokens: ["blacked", "jessi", "rae"], date: "20261005", brand: "blacked", sample: false)
        scenes["deeper.19.03.30.nicole.aniston"] = WesternScene.Info(
            tokens: ["deeper", "nicole", "aniston"], date: "20190330", brand: "deeper", sample: true)

        let data = encode(rows: rows, scenes: scenes, catalogReady: true)
        guard let back = decode(data, quiet: true) else {
            return "不通（解不回来 · \(data.count) 字节）"
        }
        guard back.schema == schema, back.catalogReady else { return "不通（表头对不上）" }
        guard back.rows.count == rows.count, back.scenes.count == scenes.count else {
            return "不通（行数 \(back.rows.count)/\(rows.count) · 场景 \(back.scenes.count)/\(scenes.count)）"
        }
        for (id, r) in rows {
            guard let got = back.rows[id], got.strict == r.strict, got.loose == r.loose else {
                return "不通（\(id) 内容不一致）"
            }
        }
        for (title, info) in scenes {
            guard let got = back.scenes[title], got.date == info.date,
                  got.brand == info.brand, got.sample == info.sample,
                  got.tokens == info.tokens else {
                return "不通（\(title) 内容不一致）"
            }
        }
        return "通（\(rows.count) 行 / \(scenes.count) 条 · \(data.count) 字节）"
    }

    /// 后台存一份（两三万行的编码不该占着预热那条线程）。
    ///
    /// 优先级压到 `.background`：这份缓存是「下次开机快一点」，
    /// 不该跟手指抢 CPU（两万行厂牌 + 上万个片名词表，编码本身要一两秒）。
    static func saveAsync(rows: [String: Row], scenes: [String: WesternScene.Info],
                          catalogReady: Bool) {
        DispatchQueue.global(qos: .background).async {
            save(rows: rows, scenes: scenes, catalogReady: catalogReady)
        }
    }

    /// 只删文件，不动说明文字（读盘时发现版本对不上就用这个）。
    private static func removeFiles() {
        for u in [primaryURL, fallbackURL].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: u)
        }
    }

    /// 删掉盘上这份缓存（压测收尾用）。
    static func wipe() {
        removeFiles()
        lastLoadNote = "压测后已清空"
        lastSaveNote = "压测后已清空"
        lastLoadedRows = 0
        lastLoadedScenes = 0
        lastSavedRows = 0
        lastSavedScenes = 0
        lastSavedBytes = 0
    }

    // MARK: - 编码小工具

    private static func appendU16(_ d: inout Data, _ v: Int) {
        let x = UInt16(clamping: v)
        d.append(UInt8(x & 0xFF))
        d.append(UInt8((x >> 8) & 0xFF))
    }

    private static func appendI32(_ d: inout Data, _ v: Int) {
        let x = UInt32(bitPattern: Int32(clamping: v))
        d.append(UInt8(x & 0xFF))
        d.append(UInt8((x >> 8) & 0xFF))
        d.append(UInt8((x >> 16) & 0xFF))
        d.append(UInt8((x >> 24) & 0xFF))
    }

    private static func appendStr(_ d: inout Data, _ s: String) {
        let bytes = Array(s.utf8)
        let n = min(bytes.count, 65_535)
        appendU16(&d, n)
        d.append(contentsOf: bytes[0..<n])
    }
}
