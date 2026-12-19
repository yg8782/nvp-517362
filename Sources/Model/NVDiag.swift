import Foundation
import UIKit
import ImageIO

// MARK: - 阶段归因

/// 卡顿探针只知道「卡了 7.3 秒、当时在 Jasna 区」。
/// 但 Jasna 里还有筛选、去重、剪枝、算封面地址五六步，到底是哪一步按住了主线程？
/// 以前得靠人从别的数字倒推（4.369 那次就是猜了一轮才猜对）。
///
/// 这里在关键路径上打一个极轻的点：只写一个字符串 + 一个时间戳，加一把锁，
/// 不落盘、不建对象。卡顿发生时探针把「最后进入的阶段」和「已经在这个阶段里
/// 待了多久」一起记下来 —— 报告里就直接写「卡在『去重·欧美』已 6800ms」。
enum NVStage {

    private static let lock = NSLock()
    private static var spotName = "-"
    private static var spotSince: CFAbsoluteTime = 0
    private static var lastThrottle: CFAbsoluteTime = 0

    // MARK: - 4.462：阶段时间线（卡顿到底卡在哪一步，别再靠倒推）
    //
    // 12-18 的 4.461 报告里有两条 30 秒级的卡顿：
    //   `30094ms@85.4s（压测） ← 列表·其它·已 30532ms`
    //   `29883ms@39.6s（Sophia Locke） ← 自检·等下一区·已 26882ms`
    // 可「等下一区」那段代码只有一句 500ms 的 sleep —— 29 秒的卡不可能发生在它里面，
    // 只是那个名字设上去以后一直没被换掉，后面所有的卡都算在它头上。
    // 光有「最后进入的阶段」不够，得知道**卡之前那几步是什么顺序**。
    //
    // 这里留最近 60 次阶段切换（时刻 + 名字），卡顿报告里把该时刻前后几条列出来。
    private static var timeline: [(t: CFAbsoluteTime, name: String)] = []
    private static let timelineCap = 60

    private static func appendTimeline(_ name: String, at t: CFAbsoluteTime) {
        // 锁已经在调用方拿了
        timeline.append((t, name))
        if timeline.count > timelineCap { timeline.removeFirst(timeline.count - timelineCap) }
    }

    /// 某个时刻前后的阶段切换（报告用）。
    /// - Parameters:
    ///   - at: 卡顿发生的时刻（相对自检开始的秒数，和 `NVStallHit.at` 同一套）
    ///   - startedAt: 自检开始时刻（绝对时间），用来把 `at` 换成绝对时间
    static func timelineNear(_ at: Double, startedAt: CFAbsoluteTime, before: Int = 4, after: Int = 2) -> [String] {
        let abs = at > 0 ? startedAt + at : CFAbsoluteTimeGetCurrent()
        lock.lock()
        var pre: [String] = []
        var post: [String] = []
        for e in timeline {
            let rel = e.t - startedAt
            if e.t <= abs {
                pre.append(String(format: "%.1fs %@", rel, e.name))
            } else if post.count < after {
                post.append(String(format: "%.1fs %@", rel, e.name))
            }
        }
        lock.unlock()
        let head = pre.suffix(before)
        return Array(head) + post
    }

    /// 进入一个新阶段（每进一个贵函数调一次，随便调，便宜）
    static func enter(_ name: String) {
        lock.lock()
        let now = CFAbsoluteTimeGetCurrent()
        spotName = name
        spotSince = now
        lastThrottle = now
        appendTimeline(name, at: now)
        lock.unlock()
    }

    /// 循环里用：100ms 内只更新一次名字，别让打点自己变成开销。
    /// 名字里带上进度（8000/24745），卡在循环中段也看得出走到哪了。
    static func tick(_ name: String) {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        if now - lastThrottle > 0.1 {
            spotName = name
            spotSince = now
            lastThrottle = now
        }
        lock.unlock()
    }

    /// 卡顿探针醒来时调这里：拿到「卡在什么阶段 + 在这个阶段里待了多久」
    static func current() -> (name: String, heldMS: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard spotSince > 0 else { return ("-", 0) }
        return (spotName, (CFAbsoluteTimeGetCurrent() - spotSince) * 1000)
    }

    static func reset() {
        lock.lock()
        spotName = "-"
        spotSince = 0
        lastThrottle = 0
        backgroundName = "-"
        lock.unlock()
    }

    /// 4.467：**一段活干完就把名字摘掉。**
    ///
    /// 以前打点只 `enter` 不 `leave`，最后一次写上去的名字会一直挂着 ——
    /// `computeFiltered` 收尾那句 `mark("其它")` 于是成了「常驻名字」，
    /// 之后不管是谁按住主线程（布局、解码、建库、压测插片）全算在「列表·其它」头上。
    ///
    /// 12-19 那份 4.466 报告里 `30155ms@63.2s（压测） ← 列表·其它·已 30355ms`
    /// 就是这么来的：列表那一下只有一百多毫秒，三十秒是别的活在跑。
    /// 摘掉以后报告会老实写「没在某个阶段里」，而不是给一个假凶手。
    static func leave() {
        lock.lock()
        spotName = "-"
        spotSince = 0
        lock.unlock()
    }

    /// 只在自检开跑时清一次。**`reset()` 不清它** —— 自检收尾会 `reset()` 一次，
    /// 而报告是在那之后生成的，清早了报告里就只剩一条 `-.`
    static func clearTimeline() {
        lock.lock()
        timeline.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    // MARK: - 后台在干什么（4.374/424）
    //
    // 主线程卡住的时候，报告里以前只说得出「卡在哪个阶段」。
    // 423 有两条卡顿写着「这一段本身没耗时，是别的活按住的主线程」——
    // 知道被按住了，但不知道被谁按住。后台那条预热是 .background，
    // 可在这台双核机上它照样能吃掉一半 CPU。
    // 现在后台每跑一块就报一次名字，卡顿那一刻它跑到哪，报告里直接写出来。
    private static var backgroundName = "-"

    static func background(_ name: String) {
        lock.lock()
        backgroundName = name
        lock.unlock()
    }

    static func backgroundNow() -> String {
        lock.lock(); defer { lock.unlock() }
        return backgroundName
    }
}

// MARK: - 封面几何（不用截图，按布局常量 + 图片头像素算）

/// 「封面裁掉了 / 留了黑边 / 糊」这三件事，以前只能靠人眼看截图。
/// 其实它们都是纯几何：卡片框是固定比例（代码里定死），图片的真实像素在磁盘缓存里
/// （读文件头就有，不用解码）。两者一比，裁掉多少、会不会糊，全是数字。
enum NVLayoutProbe {

    struct Zone {
        var boxAR: CGFloat = 2.0 / 3.0
        /// 这一区里有几张卡按「官网原图」的比例摆框（4.390 起混合区是逐张判的）
        var mixedBox = 0
        var sampled = 0
        var withImage = 0
        var noCache = 0
        var crops: [Double] = []
        var worstLabel = ""
        var worstCrop = 0.0
        var over20 = 0
        var wholeFit = 0          // 图比例≈框比例，整张铺进去不裁
        var small480 = 0          // 图宽 < 480px：大卡上会糊
        var small360 = 0
        var imgARSum = 0.0
        /// 这里的图是从哪来的：本地文件（封面库 / 视频截帧）/ 只在网图缓存里
        var fromFile = 0
        var fromCache = 0
        /// 本地封面文件体积（4.379/429）：一屏卡几秒到底是「图太大在解码」
        /// 还是「代码在算」，看这两个数就能分开。没有它，下一轮还是只能猜。
        var bytesSum = 0
        var maxBytes = 0
        var bigFiles = 0
        /// 视频截帧（16:9 画面）。它塞进竖框按定义就要裁两侧，单列出来，
        /// 不跟「封面选得不对」混在一起报警。
        var frames = 0
        var frameCrops: [Double] = []
    }

    /// 这一格卡片的框比例 —— 跟 `RootView` 里 `euZone` / `japanWideZone` 那两段
    /// 是同一套规则。改了那边要顺手改这边，否则报告里的比例是假的。
    static func boxAspect(_ cat: VaultCategory, section: HomeSection) -> CGFloat {
        guard section == .home else { return 2.0 / 3.0 }
        switch cat {
        case .jasna, .ltx, .ltxLadaPack, .missav,
             .cloudLada, .cloudLtx, .cloud4k, .cloudOther:
            return CoverStore.officialWideAspect            // 800×538（4.388 起不裁右半）
        case .eutvb, .eutvbPack, .western, .eu4k, .kakaSub,
             .melissa, .jessi:
            return VGScene.portraitAspect                   // 640×724
        case .cloud115:
            // 4.372/422：115 库原来落进 default 的 2:3。实测这一格缓存里的图
            // 平均 0.884（官网竖版主图那一档），2:3 框把它左右各切掉一截，
            // 421 报告里「平均裁掉 25% · 裁超 20% 的 15 张」就是这条。
            return VGScene.portraitAspect
        case .sophia:
            // 4.418：Sophia 那一格的卡框在 4.404 就改成官网那一档了
            // （`SophiaSpecialView.card` 用的是 `CoverStore.officialWideAspect` = 800×538），
            // 可这把尺子还停在老值 16:9 上 —— 于是 4.418 的自检又报
            // 「框 1.778 · 图平均 1.486 · 平均裁 16%」，屏幕上其实一个像素没裁。
            // 尺子跟视图对齐，别再让假告警带着人去改本来对的东西。
            return CoverStore.officialWideAspect
        default:
            return 2.0 / 3.0
        }
    }

    /// 铺满模式：图要盖住框，多出来的那边被裁。返回裁掉的比例。
    static func cropRatio(imgAR: CGFloat, boxAR: CGFloat) -> Double {
        guard imgAR > 0, boxAR > 0 else { return 0 }
        if imgAR > boxAR { return max(0, 1 - Double(boxAR / imgAR)) }  // 图更宽 → 左右裁
        return max(0, 1 - Double(imgAR / boxAR))                       // 图更瘦 → 上下裁
    }

    /// 取一个区的样本。`limit` 跟报告里「封面地址 60/60」那一行用同一个数，
    /// 两份数字能对上。
    @MainActor
    static func sample(category: VaultCategory, section: HomeSection,
                       list: [VideoItem],
                       coverURL: (VideoItem) -> URL?,
                       limit: Int = 60) -> Zone {

        var z = Zone()
        z.boxAR = boxAspect(category, section: section)

        for it in list.prefix(limit) {
            z.sampled += 1
            guard let url = coverURL(it) else { continue }
            // 4.373/423：**本地文件也要读。**
            // 以前这里只问 `ImageStore.cachedPixelSize`（网图缓存那张表），
            // 可封面库里那批（`CoverStore` 存好的竖版）和视频截帧存下来的是**本地文件**，
            // 在这张表里永远查不到 —— 于是 Jasna / MissAV / Sophia 全都报
            // 「磁盘里一张封面都没有」，LTXDA 报「缓存里没有 47」。
            // 屏幕上明明有图的卡，报告说没图，整栏数字就没法用。
            let px: CGSize?
            if url.isFileURL {
                px = Self.pixelSizeOfFile(url, capped: 4096)
                if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                   let num = attrs[.size] as? NSNumber {
                    let n = num.intValue
                    z.bytesSum += n
                    if n > z.maxBytes { z.maxBytes = n }
                    if n > 400 * 1024 { z.bigFiles += 1 }
                }
            } else {
                px = ImageStore.shared.cachedPixelSize(url)
            }
            guard let px, px.width > 8, px.height > 8 else {
                z.noCache += 1
                continue
            }
            z.withImage += 1
            if url.isFileURL { z.fromFile += 1 } else { z.fromCache += 1 }
            let rawAR = px.width / px.height

            // 4.390：框不再一律「一区一个比例」。
            // 竖框区（欧美TVB / 115 库）里混着那批被错标成「欧美大厂」的日系破解片，
            // 它们的封面走的是官网 800×538 原图，卡片框现在也按 800×538 摆 ——
            // 探针必须按**这一张卡自己的框**去算，否则又报「平均裁掉 17%」这种假数。
            // （421~422 那几轮报的 42% / 17% 里，有一半就是这么来的：
            //   探针以为渲染层会裁右半，可 home 的卡片早就不裁了。）
            let itemBox: CGFloat = {
                guard abs(z.boxAR - CoverStore.officialWideAspect) > 0.05,
                      CoverStore.prefersVendorPoster(it) else { return z.boxAR }
                return CoverStore.officialWideAspect
            }()
            if itemBox != z.boxAR { z.mixedBox += 1 }
            let imgAR: CGFloat = rawAR

            // 视频截帧：16:9 的画面塞进竖框，按定义就要裁两侧。它是「没有封面」时的兜底，
            // 不是封面选错了 —— 单独记一笔，别把它算进「裁超 20%」的告警里。
            if px.width > px.height, rawAR > 1.66, rawAR < 1.90 {
                z.frames += 1
                z.frameCrops.append(cropRatio(imgAR: rawAR, boxAR: itemBox))
                continue
            }
            // 「图平均」只算封面本身，把截帧排除（16:9 拉进来会把平均数带偏）
            z.imgARSum += Double(imgAR)

            // 框按这张图的比例摆的：比例差不多就是「整张铺进去、一个像素都不裁」
            let near = abs(imgAR - itemBox) / itemBox < 0.10
            if near {
                z.wholeFit += 1
                z.crops.append(0)
                continue
            }
            let c = cropRatio(imgAR: imgAR, boxAR: itemBox)
            z.crops.append(c)
            if c > 0.20 { z.over20 += 1 }
            if c > z.worstCrop {
                z.worstCrop = c
                z.worstLabel = it.code.isEmpty ? String(it.displayTitle.prefix(18)) : it.code
            }
            if px.width < 480 { z.small480 += 1 }
            if px.width < 360 { z.small360 += 1 }
        }
        return z
    }

    /// 报告里那一行。样本不够就说样本不够，别拿 0 冒充「没问题」——
    /// 「这一区根本没落地封面」和「封面比例正好」是两件完全不同的事。
    static func line(title: String, _ z: Zone) -> String {
        guard z.sampled > 0 else { return "\(title)：没有条目，测不了" }
        guard z.withImage > 0 else {
            return "\(title)：框 \(fmt(z.boxAR)) · 取样 \(z.sampled) 张，磁盘里一张封面都没有"
                + "（从没进过这一区，或者图全没落地）"
        }
        var s = "\(title)：框 \(fmt(z.boxAR)) · 取样 \(z.sampled) 张（有图 \(z.withImage)"
        s += z.noCache > 0 ? " · 没落地 \(z.noCache)）" : "）"
        if z.frames > 0 {
            let avgF = z.frameCrops.isEmpty ? 0 : z.frameCrops.reduce(0, +) / Double(z.frameCrops.count)
            s += "\n    其中视频截帧 \(z.frames) 张（16:9 画面进竖框，按定义要裁两侧，平均 \(pct(avgF))，属预期）"
        }
        let avg = z.crops.isEmpty ? 0 : z.crops.reduce(0, +) / Double(z.crops.count)
        s += "\n    平均裁掉 \(pct(avg))"
        if z.worstCrop > 0.05 {
            s += " · 最多 \(pct(z.worstCrop))（\(z.worstLabel)）"
        }
        if z.over20 > 0 { s += " · 裁超 20% 的 \(z.over20) 张" }
        if z.wholeFit > 0 { s += " · 整张不裁 \(z.wholeFit) 张" }
        if z.mixedBox > 0 {
            s += "\n    其中 \(z.mixedBox) 张按官网 800×538 摆框（这批是日系番号混在竖框区里，框跟图一样大）"
        }
        if z.small480 > 0 {
            s += "\n    图宽 < 480px \(z.small480) 张（大卡会糊）"
            if z.small360 > 0 { s += " · < 360px \(z.small360) 张（明显糊）" }
        }
        let covers = max(1, z.withImage - z.frames)
        if covers > 0 {
            s += "\n    框 \(fmt(z.boxAR)) vs 图平均 \(fmt(CGFloat(z.imgARSum / Double(covers))))"
        }
        // 只有真到「一张图几百上千 KB」这一档才写，别让正常的一两行小字变成噪音
        if z.maxBytes > 200 * 1024 {
            if z.bigFiles > 0 {
                s += "\n    封面文件：最大 \(mb(z.maxBytes)) · 超 400KB 的 \(z.bigFiles) 张"
                    + "（这一屏解码最贵的地方就在这几张）"
            } else {
                s += "\n    封面文件：最大 \(mb(z.maxBytes))（都不算大，不是图大拖的时间）"
            }
        }
        return s
    }

    /// 本地文件里的像素尺寸（只读文件头，不解整张图）。
    ///
    /// `capped` 只是个保险：万一有人塞进来一张巨图，也别让 ImageIO 去读全身。
    static func pixelSizeOfFile(_ url: URL, capped: Int = 4096) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(src) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= capped, h <= capped else { return nil }
        return CGSize(width: w, height: h)
    }

    static func fmt(_ v: CGFloat) -> String { String(format: "%.3f", Double(v)) }
    static func pct(_ v: Double) -> String { String(format: "%.0f%%", v * 100) }
    static func mb(_ bytes: Int) -> String {
        bytes >= 1024 * 1024
            ? String(format: "%.1fMB", Double(bytes) / 1048576)
            : String(format: "%.0fKB", Double(bytes) / 1024)
    }

    /// 给 JSON 用
    static func dict(_ z: Zone) -> [String: Any] {
        var d: [String: Any] = [
            "boxAR": Double(z.boxAR),
            "sampled": z.sampled,
            "withImage": z.withImage,
            "noCache": z.noCache,
            "avgCrop": z.crops.isEmpty ? 0 : z.crops.reduce(0, +) / Double(z.crops.count),
            "worstCrop": z.worstCrop,
            "over20": z.over20,
            "wholeFit": z.wholeFit,
            "small480": z.small480,
            "small360": z.small360,
            "fromFile": z.fromFile,
            "fromCache": z.fromCache,
            "frames": z.frames,
            "bytesSum": z.bytesSum,
            "maxBytes": z.maxBytes,
            "bigFiles": z.bigFiles
        ]
        if !z.worstLabel.isEmpty { d["worstLabel"] = z.worstLabel }
        return d
    }
}

// MARK: - 主因判断

/// 报告最上面的那几行结论。
///
/// 以前一份报告二十几行数字，是哪一步慢、是哪一层退回了兜底，都得我自己对着历史推。
/// 这里把「能一眼认定」的几条规则写成判断，报告自己把主因排出来：
/// 位图表建全没有、预热跑完没有、这一区的耗时里最大那段占几成、
/// 卡顿卡在哪个阶段、有多少卡根本拿不到封面地址。
enum NVVerdict {

    static func lines(maskRows: Int, maskNonZero: Int = -1, maskTotal: Int, warmFinished: Bool, maskComplete: Bool,
                      catalogReady: Bool,
                      stalls: [NVStallHit],
                      zoneTops: [(title: String, seg: String, ms: Double, total: Double)],
                      coverNil: Int,
                      coverNilSynthetic: Int = 0,
                      coldPrep: Bool = false,
                      coldNote: String = "") -> [String] {

        var out: [String] = []
        var n = 0
        func add(_ s: String) { n += 1; out.append("  \(n). " + s) }

        // 0. 开量时预热还没跑完 —— 这一条必须排第一。
        // 冷缓存下量出来的「去重·解析 913ms」不是界面的真实耗时，
        // 425 就是拿这种数字当结论的，等于对着影子修机器。
        if coldPrep {
            // 4.378/428：426 报告里这句写的是「开量时预热还没跑完」，可实际只等了 2.75 秒
            // （阶段二压根没在跑，逃逸出去的）。427 又把警告整个撤了，其实那轮阶段二
            // 被拉闸停掉、缓存一样是空的。现在按「有没有真跑完」判，原因照实写。
            add("阶段二（厂牌/欧美解析）没跑完（\(coldNote.isEmpty ? "原因没记下来" : coldNote)）"
                + " ——「去重 / 去重·解析」这两行是冷缓存，别拿它们判界面快慢；列表和切区照旧可参考")
        }

        // 0.5 4.420：表**行数对、位全是 0** —— 这一条必须最先喊。
        //    4.419 的报告就是「1432/1432 建全了」，可各专区清一色 0 条：
        //    行数只说明字典里有几个键，说明不了每条到底带没带专区。
        if maskRows > 0, maskNonZero == 0 {
            add("位图表 \(maskRows) 条**全是 0 位** —— 表在、内容空（读回了一张坏表）"
                + "；这一版的读盘校验会把它判成坏表重算，看到这句说明校验没生效")
        }

        // 1. 位图表：这一条是切区慢的总开关。表没建全，每个区都在逐条现算，
        //    界面上的表现是「切过去先卡两三秒，之后才顺」。
        if maskTotal > 0 {
            let cover = Double(maskRows) / Double(maskTotal)
            let miss = maskTotal - maskRows
            if maskRows >= maskTotal {
                add("位图表 \(maskRows)/\(maskTotal) 条 —— 建全了，切区走查表，正常")
            } else if cover >= 0.95 {
                // 4.377/427：426 报告写「24776/24781 —— 建全了」，两个数对不上却说建全，
                // 读报告的人只能当成 bug。差几条就是差几条，说清这几条走的是哪条路。
                add("位图表 \(maskRows)/\(maskTotal) 条 —— 差 \(miss) 条（\(Int(cover * 100))%），"
                    + "这几条切区时现算，其余都走查表")
            } else if cover >= 0.30 {
                add("位图表只有 \(maskRows)/\(maskTotal) 条（\(Int(cover * 100))%）—— 没建完，"
                    + "没建到的那部分区还在逐条现算")
            } else {
                add("位图表几乎空的（\(maskRows)/\(maskTotal)）—— 这就是切区慢的总根："
                    + "每个区都在逐条把 14 个专区重算一遍")
            }
        }
        // 4.372/422：这两条以前只报一个 `warmFinished`，报告里就出现了
        // 「位图表 24740/24745 建全了」+「预热没跑完」自相矛盾的两行 ——
        // 建全和「这一轮结束」本来是两件事，现在分开说。
        if !maskComplete {
            add("位图表没建全（maskComplete=false）—— 缺的那些条目每切一次区都在现算 14 个专区")
        } else if !warmFinished {
            add("这一轮预热还没收尾 —— 表是全的，缺的只是厂牌/欧美场景那层缓存（只影响欧美区去重）")
        }
        if !catalogReady {
            add("官网总账还没就绪 —— 「欧美TVB」那一位没进表，该区仍走兜底匹配")
        }

        // 2. 每区耗时里最大那一段占几成
        for t in zoneTops where t.total > 250 {
            let share = t.total > 0 ? t.ms / t.total : 0
            if share >= 0.45 && t.ms >= 200 {
                add("\(t.title) 列表 \(Int(t.total.rounded()))ms 里 \(Int(share * 100))% 花在「\(t.seg)」"
                    + "（\(Int(t.ms.rounded()))ms）")
            }
        }

        // 3. 卡顿卡在哪个阶段
        if let worst = stalls.max(by: { $0.ms < $1.ms }), worst.ms > 800 {
            var s = "最长一次卡顿 \(Int(worst.ms.rounded()))ms（\(worst.zone.isEmpty ? "未知区" : worst.zone)）"
            if worst.stage != "-" && !worst.stage.isEmpty {
                s += " 卡在「\(worst.stage)」"
                if worst.heldMS > 300 { s += "，进这一步已经 \(Int(worst.heldMS.rounded()))ms" }
            } else {
                s += " · 没有阶段打点，说明卡在没埋点的那段（数据层以外）"
            }
            add(s)
        }

        // 4. 封面地址
        //
        // 4.405：把「自检自己造的样本」从真缺口里摘出来。
        // 云端模拟器没有 115 登录，索菲娅那 6 部、LTXDA/中文合集复制出来的那批，
        // 片名在世上不存在，官方本来就没图 —— 它们拿不到地址不是缺陷。
        // 以前混成一个数（「6 张」），看着像又一次没修好。
        let realNil = max(0, coverNil - coverNilSynthetic)
        if realNil > 0 {
            var s = "\(realNil) 张卡拿不到封面地址 —— 不是取图失败，是连地址都没算出来（片单/官网对不上）"
            if coverNilSynthetic > 0 {
                s += "\n     另有 \(coverNilSynthetic) 张是自检自造的样本（片名世上不存在、官方没图），不算缺口"
            }
            add(s)
        } else if coverNilSynthetic > 0 {
            add("拿不到封面地址的 \(coverNilSynthetic) 张全是自检自造的样本（官方没这几部片），真片 0 张缺口")
        }

        if out.isEmpty { add("这一轮没发现异常项") }
        return out
    }
}
