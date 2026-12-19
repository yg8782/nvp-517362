import Foundation
import UIKit
import AVFoundation
import CoreGraphics
import CoreImage
import ImageIO

/// 115 条目的「视频画面封面」。
///
/// 为什么需要这一层：115 里那几格（欧美TVB 中文合集、卡卡中文字幕、Lada·LTX 合集、
/// 索菲娅专题）的条目是**网盘文件**，本地没有海报；站上片单里能按 pickcode 对上的
/// 只是其中一部分。对不上的那些，以前就一直是一张占位卡 ——
/// 用户看到的「99% 没封面」就是这么来的。
///
/// 现在的规矩：站上/厂商那边都拿不到图，就从**这条视频自己的画面**里截一帧。
/// 一次最多两张、失败只试一次，截到的存本地，之后断网也有图。
///
/// 2026-11-28：截到了不等于能看。用户截图上「LTXDA 合集」那一格，黑卡和
/// 「黑底一行字」的卡挨着正常卡排在一起 —— 那些都是截帧截在了黑场 / 字幕卡 / 片尾。
/// 现在改成：**截到的这一帧先打分，黑场、纯色、黑底字幕一律不算数，换几个时间点重截**；
/// 以前存下的黑帧（文件小得可疑的那种）也会在下次读到时作废、重新截。
enum CloudFrameCover {

    static var dir: URL? {
        guard let c = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        // ⚠️ 2026-11-28 第二版：目录名带 v2。
        //
        // 上一版（402）只在「文件小于 22KB」时才把旧帧作废 —— 判据错了。
        // 用户截图里那两张卡（暗房间、黑底日文片名）都在 60~120KB，
        // 全部躲过体检，留在缓存里继续显示：这就是他装上 402 之后
        // 「跟原来一样」的唯一原因 —— 图根本没重截过。
        //
        // 换目录是最干脆的作废：升级后第一次进主屏，所有旧帧一律看不见，
        // 卡片重新排队去截。不需要用户清缓存，也不用他去点任何东西。
        let d = c.appendingPathComponent("nv-cloud-frames-v2", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func file(for pickcode: String) -> URL? {
        let name = pickcode.filter { $0.isLetter || $0.isNumber }
        guard !name.isEmpty, let d = dir else { return nil }
        return d.appendingPathComponent(name + ".jpg")
    }

    /// 已经截好的那一帧（没有就 nil）。
    ///
    /// 顺手做一次**极便宜**的体检：720 宽的 JPEG，一张正常的画面起码四五十 KB；
    /// 纯黑 / 黑底一行字的帧压出来只有十来个 KB。小于这个坎的直接删掉当不存在，
    /// 卡片会重新排队去截 —— 不然这种黑帧一旦存下来就是永久的黑卡。
    ///
    /// 结果缓存 20 秒：一屏一千多张卡每帧都会问一次，不缓存就是每帧上千次系统调用
    /// （`localCoverExistsCached` 那边专门为此加过一层，这里同理）。
    /// 截到新图时会 invalidate 掉对应条目，不会卡住新图。
    static func existing(_ pickcode: String) -> URL? {
        let now = Date()
        lock.lock()
        if let m = memo[pickcode], m.until > now {
            lock.unlock()
            return m.url
        }
        lock.unlock()

        let r = checkOnDisk(pickcode)

        lock.lock()
        if memo.count > 4000 { memo.removeAll() }
        memo[pickcode] = (r, now.addingTimeInterval(20))
        lock.unlock()
        return r
    }

    /// 把本地存下的所有抽帧删干净（设置页那颗「全部重截」用）。
    /// 只删缓存里的封面帧，不碰片单、不碰收藏、不碰 115。
    static func clearAll() {
        if let d = dir {
            try? FileManager.default.removeItem(at: d)
            _ = dir   // 目录没了再建回来
        }
        lock.lock()
        memo.removeAll()
        lock.unlock()
    }

    /// 截到新图 / 删掉旧图之后调一下，让 `existing` 立刻看到新状态。
    static func invalidate(_ pickcode: String) {
        lock.lock()
        memo.removeValue(forKey: pickcode)
        lock.unlock()
    }

    private static let lock = NSLock()
    private static var memo: [String: (url: URL?, until: Date)] = [:]

    private static func checkOnDisk(_ pickcode: String) -> URL? {
        guard let f = file(for: pickcode) else { return nil }
        let path = f.path
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? nil
        if let n = size, n < minBytes {
            try? FileManager.default.removeItem(at: f)
            return nil
        }
        // 弱帧只顶一天：刚存的那张可能偏暗，隔天让卡片再截一次，
        // 截到好的就替掉，还是不行就又是弱帧，用户看不出差别。
        if let age = weakAge(pickcode), age > 24 * 3600 {
            try? FileManager.default.removeItem(at: f)
            return nil
        }
        return f
    }

    /// 一帧的最低可用分。低于它就算「这不是封面」，宁可留占位卡也不存。
    /// 上一版是 20（几乎不拦），按新打分尺度抬到 52。
    private static let minScore = 52.0

    /// 够好的分：到这个数就不再多拉码流了。
    private static let strongScore = 100.0

    /// 低于这个字节数的旧帧一律当黑帧。720×720 的正常画面再怎么压也不会这么小。
    private static let minBytes = 22_000

    /// 从 115 那条流里截一帧。
    ///
    /// 从 115 那条流里截一帧，多点取最优。
    ///
    /// 老版本只截一个时间点（时长不明时还是盲截 90 秒），截到片头厂标、
    /// 黑场、标题卡、叠化帧都照样存 —— 存下来就再也不会重截。
    /// 这一版：多点候选取分数最高的一帧，过不了最低分就不存（宁可留占位卡）。
    /// 截帧要的那条流。
    ///
    /// ⚠️ 4.364/414 修的一处硬伤（「封面一直不显示」的真正原因）：
    /// 以前这里拿的是 `directPlayURL` —— **115 裸地址**。115 的分片只认「签清单的那个人」，
    /// 截帧用的是系统的解码器，它带的 UA / 身份跟当初取地址的不是同一个，分片一律 403，
    /// 解码器一帧都出不来。所以这一格几百条卡片，截帧从来没成功过一次，
    /// 每天白跑三次之后就那样空着（用户看到的就是一片黑底白字）。
    ///
    /// 播放早就不这么干了：它走 `playURL` → 本机中转，中转带着原封不动的身份去取。
    /// 截帧现在也走同一条，并且**优先要低码流**（480/720）：
    /// 一张 760px 的缩略图，从 4K 原档里拉一帧要几秒，低码流半秒就够。
    private static func frameStreamURL(_ pickcode: String) async -> URL? {
        await frameStreamURLDetail(pickcode).url
    }

    /// 跟上面同一条路，但把「断在哪一步」一起带回来。
    ///
    /// 为什么要带这句：4.366 的自检只报了「失败 25」，没人知道是没取到流、
    /// 流取到了解不出画面、还是解出来了画面不过关 —— 三种修法完全不同。
    /// 现在这条记录会直接出现在自检那一行里。
    static func frameStreamURLDetail(_ pickcode: String) async -> (url: URL?, why: String) {
        // ① 轻码流（中转）：截一张 760px 的图，480/720 完全够，还快十几倍
        let light = await Cloud115.shared.speechStreamURLDetail(pickcode: pickcode)
        if let u = light.url { return (u, light.trace) }
        // ② 退到正常播放那条（也是中转，只是码率高）：慢一点，但一定能拿到画面
        if let full = try? await Cloud115.shared.playURL(pickcode: pickcode) {
            return (full, "轻码流没取到（\(light.trace)）→ 改走播放那条")
        }
        return (nil, "轻码流和播放两条都没取到（\(light.trace)）")
    }

    /// 一次截帧的结果。step 是「断在哪一步」，detail 是那句话。
    struct GrabReport {
        var url: URL?
        var step: String = ""
        var detail: String = ""
        var ok: Bool { url != nil }
    }

    static func grab(_ pickcode: String) async -> URL? {
        await grabReport(pickcode).url
    }

    static func grabReport(_ pickcode: String) async -> GrabReport {
        guard let dest = file(for: pickcode) else {
            return GrabReport(url: nil, step: "缓存目录", detail: "目录建不出来")
        }

        // 已经截过的：先验一遍画面。以前的版本只判「文件在不在」，
        // 一张黑帧存下来就永远是黑卡 —— 用户截图里那几张黑封面就是这么留下的。
        if FileManager.default.fileExists(atPath: dest.path) {
            // 428 之前存下的帧可能是 4K 原尺寸：先缩一版（一次一张，不扫目录），再验画面
            shrinkIfHuge(dest)
            if let d = try? Data(contentsOf: dest),
               let img = UIImage(data: d),
               let cg = img.cgImage,
               frameScore(cg) >= minScore {
                return GrabReport(url: dest, step: "已有", detail: "")
            }
            try? FileManager.default.removeItem(at: dest)
            invalidate(pickcode)
        }

        let (maybeURL, why) = await frameStreamURLDetail(pickcode)
        guard let url = maybeURL else {
            return GrabReport(url: nil, step: "取流", detail: why)
        }
        // 流式清单（m3u8）和直链 mp4 是两条完全不同的取帧路：
        // 清单只能用播放器解（抽帧接口对 HLS 一帧都交不出来），直链用抽帧接口最省。
        let streamed = isStreamPlaylist(url)
        var loadNote = ""
        var dur: Double = 0
        var session: HLSFrameSession? = nil
        var directAsset: AVAsset? = nil

        if streamed {
            // 清单里每个分片多长都写着，先算总时长，省一次网络解析
            dur = await playlistDuration(url) ?? 0
            let opened = await HLSFrameSession.openDetailed(url: url, budget: 12)
            session = opened.session
            if session == nil {
                // 4.476：本机中转那条 AVPlayer 起不来（4.466 真机报告里那一批），
                // 直接拿 115 上游清单地址 + 身份头（Cookie / UA / Referer）再试一次。
                var why = opened.why
                if let raw = await Cloud115.shared.rawStreamWithHeaders(pickcode: pickcode) {
                    let second = await HLSFrameSession.openDetailed(url: raw.url, budget: 12,
                                                                    headers: raw.headers)
                    session = second.session
                    if session == nil { why += " → 直连也起不来：\(second.why)" }
                }
                if session == nil {
                    loadNote = "播放器起不来（\(why)）"
                }
            }
        } else {
            let asset = AVURLAsset(url: url)
            directAsset = asset
            do {
                dur = try await asset.load(.duration).seconds
            } catch {
                dur = 0
                loadNote = "时长读不出来（\(Self.errText(error))）"
            }
        }

        // ⚠️ 上一版是「第一枪过关就用」。问题在于第一枪永远在同一个位置，
        // 那一秒要是暗场/标题卡/叠化，整条片子就只剩这一张 —— 用户一屏看下去
        // 全是暗卡就是这么来的。这一版不留「第一枪」，一律跑多点取最优，
        // 但分够高就提前收手（strongScore），不多拉码流。
        var best: (cg: CGImage, score: Double)? = nil
        var firstFail = ""
        // 「精确帧」在流式资源上有时整条都交不出图。第一枪拿不到就不再试精确，
        // 后面统一放宽 —— 不然一张卡要连做十几次精确 seek，比不截还慢。
        var exactBroken = false
        // 一张卡最多在这儿耗 28 秒：一屏上千张卡，不能让一张卡把整屏拖死
        let hardDeadline = Date().addingTimeInterval(28)
        for t in candidateTimes(duration: dur) {
            if Date() > hardDeadline { break }
            var img: CGImage? = nil
            if let live = session {
                img = await live.frame(at: t, tolerance: 0, budget: 5)
                if img == nil {
                    if !exactBroken {
                        exactBroken = true
                        if firstFail.isEmpty { firstFail = "\(Int(t))s 精确帧拿不到" }
                    }
                    img = await live.frame(at: t, tolerance: 3, budget: 5)
                }
            } else if let asset = directAsset {
                let at = CMTime(seconds: max(0.5, t), preferredTimescale: 600)
                if !exactBroken {
                    img = await shotOnce(asset: asset, at: at, tolerance: .zero)
                }
                if img == nil {
                    if !exactBroken {
                        exactBroken = true
                        if firstFail.isEmpty { firstFail = "\(Int(t))s 精确帧拿不到" }
                    }
                    img = await shotOnce(asset: asset, at: at,
                                         tolerance: CMTime(seconds: 3, preferredTimescale: 600))
                }
            }
            guard let cg = img else {
                if firstFail.isEmpty { firstFail = "\(Int(t))s 拿不到帧" }
                continue
            }
            let s = frameScore(cg)
            if best == nil || s > best!.score { best = (cg, s) }
            if s >= strongScore { break }
        }
        // 本机兜底那一路要用同一把「一次只开一个播放器」的门，必须先把这个会话收掉，
        // 不然就变成自己等自己。所有出口都在下面，收在这里最稳。
        session?.close()
        session = nil
        if best == nil, streamed {
            // 兜底一：少数清单其实是「整段文件挂了个清单壳」，抽帧接口还能救一次。
            // 只试一次、位置在 20%，别在这儿再耗一轮。
            let asset = AVURLAsset(url: url)
            let at = CMTime(seconds: max(0.5, dur * 0.2), preferredTimescale: 600)
            if let cg = await shotOnce(asset: asset, at: at,
                                       tolerance: CMTime(seconds: 5, preferredTimescale: 600)) {
                let s = frameScore(cg)
                if s > 0 { best = (cg, s) }
            }
        }

        if best == nil {
            // ② 流式地址一帧都交不出来：改成「把开头几段拉到本地，再从本地文件截」。
            //    系统解码器在流地址上做精确 seek 本来就容易失手；本地文件没有这个问题。
            //    只在流式那一路彻底失败时才走，正常卡片一张都不用多下。
            let local = await localSegmentFrame(url)
            if let cg = local.img {
                if let u = save(presentable(cg), to: dest, pickcode: pickcode, weak: false) {
                    return GrabReport(url: u, step: "存下·本地分片", detail: "")
                }
                return GrabReport(url: nil, step: "写盘", detail: "图存不进缓存目录")
            }
            var d = "六个时间点一个都没解出画面"
            if !firstFail.isEmpty { d += "：\(firstFail)" }
            else if !loadNote.isEmpty { d += "：\(loadNote)" }
            d += "；本地分片也没成：\(local.note)"
            return GrabReport(url: nil, step: "解码", detail: d)
        }
        guard let pick = best else {
            return GrabReport(url: nil, step: "解码", detail: "六个时间点一个都没解出画面")
        }
        if pick.score >= minScore {
            if let u = save(presentable(pick.cg), to: dest, pickcode: pickcode, weak: false) {
                return GrabReport(url: u, step: "存下", detail: "")
            }
            return GrabReport(url: nil, step: "写盘", detail: "图存不进缓存目录")
        }
        // 一个都没过线：如果这几帧里有一帧「虽然暗/淡，但确实是画面」
        // （不是黑场、不是纯色、不是糊成一团），就先把它存下来顶着。
        //
        // 为什么要退这一步：门槛 52 是照用户截图里那三张坏卡反推的，
        // 但真人片大量是室内暖光、夜戏、暗调打的镜头，整条片子挑不出一个
        // 「亮堂堂」的时间点是常事。全按 52 卡住的结果就是他一整片黑卡 ——
        // 没图比错图强，可一张自己的画面总比一块黑强。
        // 这种帧标成 weak，隔一天判过期重截，等截到更好的自动换掉。
        let pickStats = stats(pick.cg)
        guard let s = pickStats, usableWeak(s) else {
            var d = "画面不过关（\(Int(pick.score)) 分"
            if let pickStats = pickStats {
                d += String(format: "，亮度 %.0f 层次 %.0f 细节 %.1f",
                            pickStats.mean, pickStats.sd, pickStats.edge)
            }
            d += "）"
            return GrabReport(url: nil, step: "画面不过关", detail: d)
        }
        if let u = save(presentable(pick.cg), to: dest, pickcode: pickcode, weak: true) {
            return GrabReport(url: u, step: "存下·弱帧", detail: "")
        }
        return GrabReport(url: nil, step: "写盘", detail: "图存不进缓存目录")
    }

    /// 自检专用：拿一条现成的流，把「解码」这一段单独走一遍并报出结果。
    /// 只试前三个时间点、每个最多两次（精确 + ±3 秒），十几秒内出结论。
    static func probeFrames(url: URL) async -> String {
        var out: [String] = []
        var dur: Double = 0
        let streamed = isStreamPlaylist(url)
        if streamed {
            dur = await playlistDuration(url) ?? 0
            if dur <= 0 {
                dur = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
            }
            out.append("走播放器解码")
        } else {
            dur = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
        }
        out.append(dur > 0 ? String(format: "时长 %.0f 秒", dur) : "时长读不出来")
        let times = Array(candidateTimes(duration: dur).prefix(3))
        var got = 0

        if streamed {
            guard let live = await HLSFrameSession.open(url: url, budget: 12) else {
                out.append("播放器起不来（AVPlayer 没就绪）")
                return out.joined(separator: " · ")
            }
            defer { live.close() }
            for t in times {
                if let cg = await live.frame(at: t, tolerance: 0, budget: 6) {
                    got += 1
                    out.append("\(Int(t))s ✓ \(Int(frameScore(cg))) 分")
                } else if let cg = await live.frame(at: t, tolerance: 3, budget: 6) {
                    got += 1
                    out.append("\(Int(t))s ✓ 放宽后 \(Int(frameScore(cg))) 分")
                } else {
                    out.append("\(Int(t))s ✕ 拿不到帧")
                }
                if got > 0 { break }
            }
            return out.joined(separator: " · ")
        }

        let asset = AVURLAsset(url: url)
        for t in times {
            let at = CMTime(seconds: max(0.5, t), preferredTimescale: 600)
            if let cg = await shotOnce(asset: asset, at: at, tolerance: .zero) {
                got += 1
                out.append("\(Int(t))s ✓ \(Int(frameScore(cg))) 分")
            } else if let cg = await shotOnce(asset: asset, at: at,
                                              tolerance: CMTime(seconds: 3, preferredTimescale: 600)) {
                got += 1
                out.append("\(Int(t))s ✓ 放宽后 \(Int(frameScore(cg))) 分")
            } else {
                out.append("\(Int(t))s ✕ 拿不到帧")
            }
            if got > 0 { break }
        }
        return out.joined(separator: " · ")
    }

    /// 最后一道兜底：把**目标位置那一段**分片拉到本地，再用播放器从本地文件截一帧。
    ///
    /// 上一版是把清单开头四段直接首尾相接，它有三个硬伤：
    ///   · 拼的常常是片头 logo 那几秒；
    ///   · 清单要是 AES-128 加密的，拼起来就是一堆密文；
    ///   · fMP4 的 init 段里 moov 常常写着「时长 0」，于是拿不到时长就直接放弃。
    /// 用户那行「拼出来的片段读不出时长（160213 字节）」就是这三条撞一起的样子。
    ///
    /// 这一版：按 EXTINF 算出目标时间落在哪一段，只下 init + 那一段（+ 下一段），
    /// 然后用播放器解本地文件（不靠 moov 里那个时长），加密的直接认输 ——
    /// 加密那条只有在线播放器那一路能解。
    private static func localSegmentFrame(_ url: URL) async -> (img: CGImage?, note: String) {
        guard !url.isFileURL else { return (nil, "已经是本地地址") }
        guard url.host == "127.0.0.1" || url.host == "localhost" else {
            return (nil, "不是本机中转地址（\(url.host ?? "?")），拉分片带不上 115 身份")
        }
        guard let list = await loadMediaList(url) else { return (nil, "本机清单取不到") }
        guard !list.segments.isEmpty else { return (nil, "清单里没有分片") }
        if list.encrypted {
            return (nil, "清单是 AES 加密的，分片拼成本地文件解不开")
        }

        let total = list.total > 0 ? list.total : list.segments.reduce(0) { $0 + $1.duration }
        let target = total > 20 ? total * 0.2 : 0
        var idx = 0
        for (i, s) in list.segments.enumerated() where s.start <= target { idx = i }

        var body = Data()
        if let initSeg = list.initSeg {
            guard let d = await fetchData(initSeg, cap: 4 << 20) else { return (nil, "init 段取不到") }
            body.append(d)
        }
        var picked = [idx]
        if idx + 1 < list.segments.count { picked.append(idx + 1) }
        for i in picked {
            guard let d = await fetchData(list.segments[i].url, cap: 24 << 20) else { continue }
            if body.count + d.count > 40 << 20 { break }
            body.append(d)
        }
        guard body.count > 20_000 else { return (nil, "分片太小（\(body.count) 字节）") }

        let ext = list.initSeg == nil ? "ts" : "mp4"
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("nvframe-\(UUID().uuidString).\(ext)")
        guard (try? body.write(to: tmp, options: .atomic)) != nil else { return (nil, "临时文件写不进") }
        defer { try? FileManager.default.removeItem(at: tmp) }

        let segStart = list.segments[idx].start
        let segDur = max(list.segments[idx].duration, 1)
        let local = min(max(target - segStart, 0.3), segDur * 0.8)
        // 4.476：本地文件先走系统抽帧接口 —— 不依赖播放器起播，少一层出错。
        for off in [local, segDur * 0.5, 0.3] {
            if let cg = await localImageGen(url: tmp, at: off),
               frameScore(cg) >= minScore {
                return (cg, "")
            }
        }
        let opened = await HLSFrameSession.openDetailed(url: tmp, budget: 8)
        guard let s = opened.session else {
            return (nil, "本地片段播放器起不来（\(body.count) 字节 · \(opened.why)）")
        }
        defer { s.close() }

        for off in [local, segDur * 0.5, 0.3] {
            if let cg = await s.frame(at: off, tolerance: 1.5, budget: 6),
               frameScore(cg) >= minScore {
                return (cg, "")
            }
        }
        return (nil, "本地片段 \(Int(segDur)) 秒，里面没截到合格画面")
    }

    /// 本地文件的系统抽帧（不经过 AVPlayer 起播）。
    private static func localImageGen(url: URL, at seconds: Double) async -> CGImage? {
        await Task.detached(priority: .utility) { () -> CGImage? in
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.requestedTimeToleranceBefore = CMTime(seconds: 1.5, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter = CMTime(seconds: 1.5, preferredTimescale: 600)
            let t = CMTime(seconds: max(0.1, seconds), preferredTimescale: 600)
            return try? gen.copyCGImage(at: t, actualTime: nil)
        }.value
    }

    /// 一条清单拆开以后的样子。
    private struct MediaList {
        var segments: [(url: URL, start: Double, duration: Double)] = []
        var initSeg: URL? = nil
        var total: Double = 0
        var encrypted = false
        var isMaster = false
        var variants: [(url: URL, bandwidth: Int)] = []
    }

    /// 这条地址是不是流式清单。本机中转发出来的一定是清单；115 的转码档地址里也带 .m3u8。
    private static func isStreamPlaylist(_ url: URL) -> Bool {
        if url.isFileURL { return false }
        if url.absoluteString.lowercased().contains(".m3u8") { return true }
        return url.host == "127.0.0.1" || url.host == "localhost"
    }

    private static func parsePlaylist(_ text: String, base: URL) -> MediaList {
        var m = MediaList()
        m.isMaster = HLSLadder.isMaster(text)
        if m.isMaster {
            m.variants = HLSLadder.variants(in: text, base: base)
                .map { (url: $0.url, bandwidth: $0.bandwidth) }
            return m
        }
        var cursor: Double = 0
        var pending: Double = 0
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXT-X-MAP") {
                if let uri = HLSLadder.attribute("URI", in: line),
                   let u = HLSLadder.resolve(uri, base: base) {
                    m.initSeg = u
                }
                continue
            }
            if line.hasPrefix("#EXT-X-KEY") {
                let method = (HLSLadder.attribute("METHOD", in: line) ?? "").uppercased()
                if !method.isEmpty, method != "NONE" { m.encrypted = true }
                continue
            }
            if line.hasPrefix("#EXTINF") {
                let body = line.replacingOccurrences(of: "#EXTINF:", with: "")
                let head = body.split(separator: ",").first.map(String.init) ?? body
                pending = Double(head.trimmingCharacters(in: .whitespaces)) ?? 0
                continue
            }
            if line.hasPrefix("#") { continue }
            guard let u = HLSLadder.resolve(line, base: base) else { continue }
            m.segments.append((u, cursor, max(pending, 0)))
            cursor += max(pending, 0)
            pending = 0
        }
        m.total = cursor
        return m
    }

    /// 主清单往下走一层拿到媒体清单（只跟一层，别在畸形的清单上绕圈）。
    private static func loadMediaList(_ url: URL, depth: Int = 0) async -> MediaList? {
        guard let text = await fetchText(url) else { return nil }
        let m = parsePlaylist(text, base: url)
        if m.isMaster {
            guard depth < 2 else { return nil }
            // 只要一帧：挑码率最低那档，拉得快、解得出就行
            let pick = m.variants.min { $0.bandwidth < $1.bandwidth } ?? m.variants.first
            guard let v = pick?.url else { return nil }
            return await loadMediaList(v, depth: depth + 1)
        }
        return m
    }

    private static func playlistDuration(_ url: URL) async -> Double? {
        guard let m = await loadMediaList(url), m.total > 0 else { return nil }
        return m.total
    }

    private static func fetchText(_ url: URL) async -> String? {
        guard let d = await fetchData(url, cap: 2 << 20) else { return nil }
        let t = String(decoding: d, as: UTF8.self)
        return t.contains("#EXTM3U") ? t : nil
    }

    private static func fetchData(_ url: URL, cap: Int) async -> Data? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        guard let (d, resp) = try? await URLSession.shared.data(for: req) else { return nil }
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
        guard d.count <= cap else { return nil }
        return d
    }

    private static func errText(_ error: Error) -> String {
        let ns = error as NSError
        let code = ns.code
        var s = "\(ns.domain) \(code)"
        if let u = ns.userInfo[NSLocalizedDescriptionKey] as? String, !u.isEmpty { s += " \(u)" }
        return s
    }

    /// 弱帧的底线：只拦「根本不是画面」的（黑场、白场、纯色、糊成一片），
    /// 亮度低、对比平都放行 —— 那是片子的调性，不是坏帧。
    private static func usableWeak(_ s: FrameStats) -> Bool {
        if s.mean < 20 { return false }          // 黑场
        if s.darkRatio > 0.86 { return false }   // 几乎全黑
        if s.brightRatio > 0.72 { return false } // 过曝 / 白场
        if s.sd < 7 { return false }             // 一片平，纯色
        if s.edge < 1.8 { return false }         // 糊掉 / 叠化
        return true
    }

    /// 取哪几个时间点。
    ///
    /// 顺序就是试的顺序：先 20%（大多已经进正片了，也躲开放片头的片商 logo），
    /// 再 35% / 50% / 65%，最后才回头试 12% 和 80%。
    /// 时长读不出来（115 直链刚生成、moov 还没解析完）就走绝对时间点：
    /// 这类合集里多是成品长片，五分钟往后基本都在正片里。
    private static func candidateTimes(duration: Double) -> [Double] {
        guard duration.isFinite, duration > 12 else {
            return [300, 600, 900, 1200, 420, 1800]
        }
        let tail = max(2.0, duration - 3)
        let ratio: [Double] = [0.20, 0.35, 0.50, 0.65, 0.12, 0.80]
        return ratio.map { min(max(2.0, duration * $0), tail) }
    }

    /// 单次取帧。用 iOS 16 的 `image(at:)`，它能直接把错误交回来 ——
    /// 以前的老回调把 error 丢了，于是自检只能看到「没图」，看不见为什么没图。
    private static func shotOnce(asset: AVAsset, at: CMTime, tolerance: CMTime) async -> CGImage? {
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 720, height: 720)
        gen.requestedTimeToleranceBefore = tolerance
        gen.requestedTimeToleranceAfter = tolerance
        if #available(iOS 16.0, *) {
            do {
                let r = try await gen.image(at: at)
                return r.image
            } catch {
                return nil
            }
        }
        return await withCheckedContinuation { cont in
            gen.generateCGImagesAsynchronously(forTimes: [NSValue(time: at)]) { _, img, _, _, _ in
                cont.resume(returning: img)
            }
        }
    }

    /// 过关但偏暗的帧，存之前提一点亮度和对比。
    ///
    /// 为什么需要这一步：4K 那批多是 HDR 转出来的（bt2020 / HLG），
    /// 系统截帧不解 HDR，拿到手就是灰蒙蒙一片 —— 用户截图里那两张
    /// 「暗得像没开灯」的卡，一部分就是这个原因，不是片子本身黑。
    /// 只有在亮度确实偏低（< 78）时才动，正常帧一个像素都不改。
    private static func presentable(_ cg: CGImage) -> CGImage {
        guard let s = stats(cg), s.mean < 78 else { return cg }
        let ci = CIImage(cgImage: cg)
        guard let f = CIFilter(name: "CIColorControls") else { return cg }
        f.setValue(ci, forKey: kCIInputImageKey)
        f.setValue(1.12, forKey: kCIInputContrastKey)
        f.setValue(0.06, forKey: kCIInputBrightnessKey)
        f.setValue(1.08, forKey: kCIInputSaturationKey)
        guard let out = f.outputImage,
              let outCG = CIContext(options: nil).createCGImage(out, from: ci.extent) else { return cg }
        // 提亮以后要是反而把暗部拉花了，就退回原帧
        guard let after = stats(outCG), after.darkRatio < s.darkRatio + 0.05 else { return cg }
        return outCG
    }

    private static func save(_ cg: CGImage, to dest: URL, pickcode: String, weak: Bool = false) -> URL? {
        // 4.379/429：以前存的是解码器给的原尺寸 —— 4K 那批就是 3840×2160，
        // 一张两三兆。卡片只按 560~760px 解，盘上留着 4K 等于每次进专区
        // 都要把几千万像素重新啃一遍（428 报告里 Sophia 那一屏卡五秒就是这么来的）。
        // 现在按最长边 760 存，卡片和详情页都够，一个像素的观感差别都没有。
        let img = UIImage(cgImage: capped(cg, maxPixel: frameMaxPixel))
        guard let data = img.jpegData(compressionQuality: 0.86) else { return nil }
        do {
            try data.write(to: dest, options: .atomic)
            markWeak(pickcode, weak)
            invalidate(pickcode)
            return dest
        } catch {
            return nil
        }
    }

    /// 截帧文件的最长边。卡片要 560、详情页 760，留 760 刚好。
    private static let frameMaxPixel = 760

    /// 缩到最长边不超过 `maxPixel`；本来就不超的原样返回（不做无意义的重编码）。
    private static func capped(_ cg: CGImage, maxPixel: Int) -> CGImage {
        let side = max(cg.width, cg.height)
        guard side > maxPixel, side > 0 else { return cg }
        let s = Double(maxPixel) / Double(side)
        let w = max(1, Int((Double(cg.width) * s).rounded()))
        let h = max(1, Int((Double(cg.height) * s).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return cg }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? cg
    }

    /// 旧帧（早期版本存的 4K）在「已有」这条路上顺手缩一版覆盖掉。
    /// 不批量扫目录：一次一张，谁被看到谁缩，不会为了修历史把界面拖住。
    private static func shrinkIfHuge(_ url: URL) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int,
              let h = p[kCGImagePropertyPixelHeight] as? Int,
              max(w, h) > frameMaxPixel * 3 / 2,
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: frameMaxPixel
              ] as CFDictionary),
              let data = UIImage(cgImage: cg).jpegData(compressionQuality: 0.86)
        else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// 弱帧（勉强能看的那张）记一笔：隔一天判过期，让卡片再截一次。
    /// 截到好帧就自动顶掉，用户什么都不用点。
    private static let weakKey = "nv.cloudframe.weak"

    private static func markWeak(_ pickcode: String, _ on: Bool) {
        var m = (UserDefaults.standard.dictionary(forKey: weakKey) as? [String: Double]) ?? [:]
        if on { m[pickcode] = Date().timeIntervalSince1970 } else { m.removeValue(forKey: pickcode) }
        if m.count > 8000 {
            // 只留最近的，别让这个表无限长
            let keep = m.sorted { $0.value > $1.value }.prefix(6000)
            m = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        UserDefaults.standard.set(m, forKey: weakKey)
    }

    private static func weakAge(_ pickcode: String) -> Double? {
        guard let t = (UserDefaults.standard.dictionary(forKey: weakKey) as? [String: Double])?[pickcode]
        else { return nil }
        return Date().timeIntervalSince1970 - t
    }

    /// 一帧画面的体检结果。
    struct FrameStats {
        var mean: Double = 0        // 平均亮度 0~255
        var sd: Double = 0          // 亮度标准差（层次）
        var sat: Double = 0         // 平均饱和度
        var darkRatio: Double = 0   // 近黑像素占比
        var brightRatio: Double = 0 // 近白像素占比
        var edge: Double = 0        // 相邻像素亮度差（糊不糊）
    }

    /// 一帧的体检。缩到 32×32 读像素，只算几个便宜的数。
    static func stats(_ cg: CGImage) -> FrameStats? {
        let w = 32, h = 32
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let drew: Bool = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress,
                                      width: w, height: h,
                                      bitsPerComponent: 8,
                                      bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drew else { return nil }

        var luma = [Double](repeating: 0, count: w * h)
        var lumaSum = 0.0
        var lumaSqSum = 0.0
        var satSum = 0.0
        var dark = 0.0
        var bright = 0.0
        let n = Double(w * h)
        for i in 0..<(w * h) {
            let r = Double(buf[i * 4])
            let g = Double(buf[i * 4 + 1])
            let b = Double(buf[i * 4 + 2])
            let l = 0.299 * r + 0.587 * g + 0.114 * b
            luma[i] = l
            lumaSum += l
            lumaSqSum += l * l
            let mx = max(r, max(g, b))
            let mn = min(r, min(g, b))
            satSum += mx > 1 ? (mx - mn) / mx : 0
            if l < 30 { dark += 1 }
            if l > 205 { bright += 1 }
        }

        // 糊不糊：横竖两个方向相邻像素的亮度差。转场叠化、镜头虚焦、压缩糊掉的帧
        // 这个数会很低；正常有景深的画面明显更高。这一项是这一版新加的，
        // 上一版光看亮度和标准差，糊成一团的帧照样能过。
        var edgeSum = 0.0
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                if x + 1 < w { edgeSum += abs(luma[i] - luma[i + 1]) }
                if y + 1 < h { edgeSum += abs(luma[i] - luma[i + w]) }
            }
        }

        let mean = lumaSum / n
        let variance = max(0, lumaSqSum / n - mean * mean)
        var s = FrameStats()
        s.mean = mean
        s.sd = variance.squareRoot()
        s.sat = satSum / n
        s.darkRatio = dark / n
        s.brightRatio = bright / n
        s.edge = edgeSum / n
        return s
    }

    /// 这一帧能不能当封面。
    ///
    /// 上一版（402）的线太松：平均亮度 > 30 就算过、暗像素占比放到 80%、
    /// 也完全不看糊不糊。结果「暗房间」「黑底日文片名」「叠化重影」三类全过关，
    /// 存下来就是用户截图里那几张卡 —— 所以那一版在他机器上等于没改。
    ///
    /// 这一版按他截图里的三张坏卡反推门槛：
    ///   · 平均亮度 < 44 或 > 230        → 黑场 / 白场 / 暗得看不见，直接 0
    ///   · 暗像素占比 > 58%              → 黑底字幕卡、夜戏空镜，直接 0
    ///   · 亮像素占比 > 40%              → 白墙 / 雪景 / 过曝，直接 0
    ///   · 标准差 < 11                   → 一片平，没画面
    ///   · 邻像素差 < 3.2                → 糊掉 / 叠化 / 虚焦
    /// 过线的再按「饱和度 + 层次 + 细节 + 亮度居中」打分，分越高越像一张能看的封面。
    static func frameScore(_ cg: CGImage) -> Double {
        guard let s = stats(cg) else { return 0 }
        return score(s)
    }

    static func score(_ s: FrameStats) -> Double {
        if s.mean < 44 || s.mean > 230 { return 0 }
        if s.darkRatio > 0.58 { return 0 }
        if s.brightRatio > 0.40 { return 0 }
        if s.sd < 11 { return 0 }
        if s.edge < 3.2 { return 0 }
        var v = s.sat * 55 + min(s.sd, 55) * 1.1 + s.edge * 3.0
        if s.mean > 62 && s.mean < 190 { v += 12 }
        return v
    }
}

/// 截帧队列：一次最多两三条，失败过的过一阵允许再来。
/// 只给「滚到眼前、又确实没图」的卡片用，不抢播放的带宽。
///
/// 2026-11-26 修一个真 bug：以前写的是
/// `guard active < limit else { return }` —— 队列占满时**后来的请求直接被丢掉**，
/// 而且卡片那一次失败回调只来一遍，这张图就永远不会再被排上。
/// 「欧美TVB 中文合集」那种一格几百条全靠截帧的区，结果就是九成一直空着。
/// 现在改成排队：满了就挂着，位置空出来接着做。
@MainActor
final class CloudFrameQueue: ObservableObject {
    static let shared = CloudFrameQueue()

    /// 每截好一张 +1：主屏订阅它，把新图换上来。
    @Published private(set) var rev = 0
    private var done: Set<String> = []
    private var busy: Set<String> = []
    /// 失败时间。以前是一次失败就整轮不再试；115 登录态晚到、或者网络抖一下，
    /// 那一格就永久空了。现在过 10 分钟允许再来一次。
    private var failed: [String: Date] = [:]
    /// 失败原因：断在哪一步 → 次数。自检那一行直接摆出来。
    private var failSteps: [String: Int] = [:]
    /// 最近一次失败的完整说明（自检里「最近一次失败：…」那一行）
    private(set) var lastFailNote: String = ""
    /// 最近一张失败卡片的 pickcode，自检可以考虑单独探它一条
    private(set) var lastFailPick: String = ""
    private var pending: [String] = []
    private var active = 0

    /// 同一部片一天最多试几次。
    /// 4K 那批拉一条流要几秒到十几秒，一进专区就几十张一起要；
    /// 用户一天点开十次专区不能变成十轮拉流（费流量、费电、还卡）。
    /// 试满这一天就先放着，第二天自动再来。
    private static let triesKey = "nv.cloudframe.tries"
    private var tries: [String: Int] = [:]
    private var triesReady = false
    /// 截帧规则版本。抬一格，以前那些「试满三次、以后都别试了」的记录就作废一次。
    /// 4.364/414：截帧从 115 裸地址换成中转低码流（以前分片一律 403，从没成功过），
    /// 老库里的失败计数全是那次 403 留下的，必须清掉，不然这一格要等到第二天才重试。
    private static let triesVersion = "2026-11-30-hls-player"
    private static let triesVersionKey = "nv.cloudframe.tries.v"
    private var maxTriesPerDay: Int { 4 }

    private var dayIndex: Int { Int(Date().timeIntervalSince1970 / 86400) }

    private func ensureTries() {
        guard !triesReady else { return }
        triesReady = true
        if UserDefaults.standard.string(forKey: CloudFrameQueue.triesVersionKey)
            != CloudFrameQueue.triesVersion {
            UserDefaults.standard.set(CloudFrameQueue.triesVersion,
                                      forKey: CloudFrameQueue.triesVersionKey)
            UserDefaults.standard.removeObject(forKey: CloudFrameQueue.triesKey)
        }
        if let raw = UserDefaults.standard.dictionary(forKey: CloudFrameQueue.triesKey) {
            var m: [String: Int] = [:]
            for (k, v) in raw {
                if let n = v as? Int { m[k] = n }
                else if let n = v as? NSNumber { m[k] = n.intValue }
            }
            tries = m
        }
    }

    private func triesToday(_ pc: String) -> Int {
        ensureTries()
        return tries["\(pc)|\(dayIndex)"] ?? 0
    }

    private func noteTry(_ pc: String) {
        ensureTries()
        tries["\(pc)|\(dayIndex)", default: 0] += 1
        if tries.count > 4000 {
            // 只留今天的，别让这张表跟着片子数一直涨
            let keep = "|\(dayIndex)"
            tries = tries.filter { $0.key.hasSuffix(keep) }
        }
        UserDefaults.standard.set(tries, forKey: CloudFrameQueue.triesKey)
    }

    /// 4.368：截帧改成「开播放器解」以后，每一格比以前重得多。
    /// 3GB 老机型同时开三个播放器会跟播放页抢解码器，压到 2；大内存机型 4 封顶。
    /// 真正卡的是一把「一次只开一个播放器」的门，这里只是别让一堆任务干等着。
    private var limit: Int { NVDevice.compact ? 2 : 4 }

    /// 自检要看这几个数
    private(set) var okCount = 0
    private(set) var failCount = 0

    var statsLine: String {
        var s = "截帧：已存 \(done.count) · 排队 \(pending.count) · 进行中 \(active) · 失败 \(failCount)"
        if !failSteps.isEmpty {
            let parts = failSteps.sorted { $0.value > $1.value }
                .prefix(4)
                .map { "\($0.key) \($0.value)" }
            s += "（" + parts.joined(separator: " · ") + "）"
        }
        if !lastFailNote.isEmpty {
            s += "\n  最近一次失败：\(lastFailNote)"
        }
        return s
    }

    /// 自检用：拿最近一张失败的卡，把整条路重探一遍，把断点写清楚。
    /// 只探一条，不碰队列里的活。
    func probeLastFailure() async -> String {
        let pc = lastFailPick
        guard pc.count >= 8 else { return "这次还没失败过卡片" }
        let stream = await CloudFrameCover.frameStreamURLDetail(pc)
        var out = stream.url == nil ? "取流 ✕ \(stream.why)" : "取流 ✓ \(stream.why)"
        guard let u = stream.url else { return out }
        out += "\n  " + (await CloudFrameCover.probeFrames(url: u))
        return out
    }

    /// 设置页那颗「115 封面全部重截」用：清掉已存/失败记录，卡片会重新排队。
    func resetAll() {
        done.removeAll()
        failed.removeAll()
        failSteps.removeAll()
        lastFailNote = ""
        lastFailPick = ""
        pending.removeAll()
        okCount = 0
        failCount = 0
        tries.removeAll()
        triesReady = true
        UserDefaults.standard.removeObject(forKey: CloudFrameQueue.triesKey)
        rev &+= 1
    }

    func request(_ pickcode: String) {
        let pc = pickcode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard pc.count >= 8, pc.count <= 40 else { return }
        guard !done.contains(pc), !busy.contains(pc) else { return }
        // 失败 2 分钟后允许再试。以前是 10 分钟：115 登录态刚恢复、或者网络抖一下，
        // 那一格就要空十分钟，用户看到的就是「合集区封面一直不显示」。
        if let t = failed[pc], Date().timeIntervalSince(t) < 120 { return }
        if triesToday(pc) >= maxTriesPerDay { return }
        guard !pending.contains(pc) else { return }
        guard pending.count < 600 else { return }
        pending.append(pc)
        pump()
    }

    private func pump() {
        while active < limit, !pending.isEmpty {
            let pc = pending.removeFirst()
            if done.contains(pc) || busy.contains(pc) { continue }
            busy.insert(pc)
            active += 1
            self.noteTry(pc)
            Task { [weak self] in
                let r = await CloudFrameCover.grabReport(pc)
                guard let self else { return }
                self.active -= 1
                self.busy.remove(pc)
                if let url = r.url {
                    _ = url
                    self.done.insert(pc)
                    self.okCount += 1
                    self.rev &+= 1
                } else {
                    self.failed[pc] = Date()
                    self.failCount += 1
                    self.failSteps[r.step, default: 0] += 1
                    self.lastFailPick = pc
                    let d = r.detail.isEmpty ? r.step : "\(r.step) · \(r.detail)"
                    self.lastFailNote = d.count > 220 ? String(d.prefix(220)) + "…" : d
                }
                self.pump()
            }
        }
    }
}
