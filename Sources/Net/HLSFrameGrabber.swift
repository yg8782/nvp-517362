import Foundation
import AVFoundation
import CoreImage
import UIKit

/// 从 HLS 清单里取一帧画面。
///
/// 为什么要另起一层：`AVAssetImageGenerator` **解不了流式清单**（m3u8）。
/// 清单里每个分片多长它读得出来（所以自检能看到「时长 2605 秒」），
/// 真去要那一帧却一帧都交不出来 —— 4.367 自检里「六个时间点一个都没解出画面」
/// 就是这个样子：不是流坏了，是用错了工具。分片要是 AES-128 加密的，
/// 把分片拼成本地文件也一样白拼（表现就是「拼出来的片段读不出时长」）。
///
/// 这一层改用播放器自己解：AVPlayer 原生支持 HLS，密钥它自己去取、init 段它自己拼。
/// 它只跟本机中转（127.0.0.1）说话，115 那头要的身份由中转原样补上，
/// 所以不存在「分片 403」那回事。
///
/// 老机型（3GB）上播放器是重家伙：同一时间只开一个会话，取完立刻收，
/// 排队那边同时最多两张卡在等这一格。
/// 一次只让一个会话活着：三个播放器一起抢解码器，A10X 直接给你演卡顿。
private actor HLSFrameGate {
    static let shared = HLSFrameGate()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { c in waiters.append(c) }
    }

    func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            let c = waiters.removeFirst()
            c.resume()
        }
    }
}

final class HLSFrameSession {

    private let item: AVPlayerItem
    private let output: AVPlayerItemVideoOutput
    private let player: AVPlayer
    private var closed = false

    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    private init(url: URL, headers: [String: String]? = nil) {
        // 4.476：可以把 HTTP 头带进去 —— 本机中转那条 AVPlayer 起不来时，
        // 拿 115 上游地址直连再试一次，身份头（Cookie / UA / Referer）得原样带上。
        let asset: AVURLAsset
        if let headers, !headers.isEmpty {
            asset = AVURLAsset(url: url,
                               options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        } else {
            asset = AVURLAsset(url: url)
        }
        item = AVPlayerItem(asset: asset)
        // 只要一帧，别为了后面三分钟提前缓冲：老机型上这条直接决定内存峰值
        item.preferredForwardBufferDuration = 1.5
        output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
        ])
        item.add(output)
        player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false
    }

    /// 开一个会话（拿不到门就等）。返回 nil = 这条流连播放器都起不来。
    static func open(url: URL, budget: TimeInterval = 10,
                     headers: [String: String]? = nil) async -> HLSFrameSession? {
        await openDetailed(url: url, budget: budget, headers: headers).session
    }

    /// 4.476：跟上面一样，但把「起不来的原因」一起带回去。
    ///
    /// 4.466 的真机报告写「播放器起不来（AVPlayer 没就绪）」—— 只有这么一句，
    /// 到底是 ATS 拦了、清单 404、还是解码器被别的播放器占着，光看这句话分不出来。
    /// 现在把 AVPlayerItem 的报错原文带进诊断，下一份报告一眼就能定位。
    static func openDetailed(url: URL, budget: TimeInterval = 10,
                             headers: [String: String]? = nil)
        async -> (session: HLSFrameSession?, why: String) {
        await HLSFrameGate.shared.acquire()
        let s = HLSFrameSession(url: url, headers: headers)
        let r = await s.waitReady(budget: budget)
        if !r.ok {
            s.close()
            return (nil, r.why)
        }
        return (s, "")
    }

    /// 单次取帧（自己开会话、自己收）。
    static func grabOnce(url: URL,
                        at seconds: Double,
                        tolerance: Double,
                        budget: TimeInterval = 8) async -> CGImage? {
        guard let s = await open(url: url, budget: budget) else { return nil }
        defer { s.close() }
        return await s.frame(at: seconds, tolerance: tolerance, budget: budget)
    }

    private func waitReady(budget: TimeInterval) async -> (ok: Bool, why: String) {
        let start = Date()
        while item.status != .readyToPlay {
            if item.status == .failed {
                return (false, Self.errLine(item.error))
            }
            if Date().timeIntervalSince(start) > budget { break }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        if item.status == .failed { return (false, Self.errLine(item.error)) }
        // 播放器不真的往前走一下，视频输出不会解出第一帧。
        // 只放 120 毫秒：够它把第一个分片解出来，又不至于把位置推走。
        player.play()
        try? await Task.sleep(nanoseconds: 120_000_000)
        player.pause()
        return (true, "")
    }

    private static func errLine(_ error: Error?) -> String {
        guard let e = error as NSError? else { return "AVPlayerItem 失败（没给原因）" }
        let msg = e.localizedDescription
        if e.code != 0 { return "\(msg)（\(e.domain) \(e.code)）" }
        return msg
    }

    /// 定位到某一秒取一帧。
    /// tolerance = 0 是精确帧；流上精确帧有时整条都交不出来，调用方要自己放宽一次。
    func frame(at seconds: Double, tolerance: Double, budget: TimeInterval = 8) async -> CGImage? {
        guard !closed, item.status != .failed else { return nil }
        let t = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        let tol = CMTime(seconds: max(0, tolerance), preferredTimescale: 600)
        _ = await player.seek(to: t, toleranceBefore: tol, toleranceAfter: tol)

        player.play()
        defer { player.pause() }

        let deadline = Date().addingTimeInterval(budget)
        while Date() < deadline {
            // 两个时间都问一遍：item 的时间有时候比播放器慢半拍，
            // 只问一个会漏掉刚解出来的那一帧。
            for now in [item.currentTime(), player.currentTime()] {
                if output.hasNewPixelBuffer(forItemTime: now),
                   let pb = output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: nil),
                   let cg = Self.image(from: pb) {
                    return cg
                }
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        return nil
    }

    func close() {
        guard !closed else { return }
        closed = true
        player.pause()
        item.remove(output)
        player.replaceCurrentItem(with: nil)
        Task { await HLSFrameGate.shared.release() }
    }

    deinit {
        if !closed {
            player.pause()
            player.replaceCurrentItem(with: nil)
            // 门是全局的：这个会话没人收就漏在这儿，后面所有截帧都会干等
            Task { await HLSFrameGate.shared.release() }
        }
    }

    /// 像素缓冲 → CGImage，顺手缩到最长边 720（卡片就那么大，不占内存）。
    private static func image(from pb: CVPixelBuffer) -> CGImage? {
        let ci = CIImage(cvPixelBuffer: pb)
        let w = ci.extent.width
        let h = ci.extent.height
        guard w >= 4, h >= 4, w.isFinite, h.isFinite else { return nil }
        let scale = min(1, 720 / max(w, h))
        let out = scale < 0.99
            ? ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            : ci
        return ciContext.createCGImage(out, from: out.extent)
    }
}
