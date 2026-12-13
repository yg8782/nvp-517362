import Foundation
import UIKit

/// 没有官方海报时的品牌占位卡。
///
/// 以前这一档是从 115 里抓一帧视频当封面：要拿登录态去调播放接口（一次开 App
/// 最多 90 次），抽出来的帧又糊、比例又乱，一屏里掺着官方海报、listing 图、
/// 视频截图三种东西，看着就是参差不齐。
///
/// 现在不碰 115 了：抓不到官方图就画一张同风格的卡——暗黑金底、片商名、
/// 片名、日期。整齐、能一眼认出是哪部片，也不会把 A 片的图贴到 B 片上。
enum CoverPlaceholder {

    /// 卡片尺寸跟站点那批封面一致（2:3），客户端存盘时还会再缩一次
    static let size = CGSize(width: 480, height: 720)

    // MARK: - 认出别家画的占位图

    /// 片商官网 / 图床在「图还没印出来」时回的那张图 —— 认出来，别当封面用。
    ///
    /// 4.434：用户那屏 LTXDA 合集整片是「灰色圆角方框 + 白色文档图标 + NOW PRINTING」。
    /// 那不是我们画的卡（我们的是暗黑金底），是 DMM 的占位图，800×538、十五 KB、
    /// 平均亮度 182、**整张零饱和度**，从两条路进来的：
    ///   1. 补图脚本只看「宽 ≥ 640」就收，把它当官图存进了包里；
    ///   2. 装图时 `isBlank` 白底判据要求 mean > 218，它 182 —— 漏过去了，
    ///      还进了本机官图库，优先级最高，把真封面全压住了。
    ///
    /// 判据只认这种「灰白 + 一点颜色都没有」的板子：真海报再素也有脸色、唇色、
    /// 字幕框，16×16 采样下来饱和度不会低到 0.02 以下。全库 3601 张实测只命中那 13 张，
    /// 最接近的一张（白底棚拍）是 0.039，离阈值还远，不会误伤。
    static func isStubSheet(_ img: UIImage) -> Bool {
        guard let cg = img.cgImage, let buf = sample16(cg) else { return false }
        var lo = 255, hi = 0, sum = 0, bright = 0, total = 0
        var satSum = 0.0
        for i in stride(from: 0, to: buf.count, by: 4) {
            let r = Int(buf[i]), g = Int(buf[i + 1]), b = Int(buf[i + 2])
            let l = (r * 3 + g * 6 + b) / 10
            lo = min(lo, l); hi = max(hi, l)
            sum += l
            if l > 90 { bright += 1 }
            let mx = max(r, max(g, b)), mn = min(r, min(g, b))
            satSum += mx > 0 ? Double(mx - mn) / Double(mx) : 0
            total += 1
        }
        guard total > 0 else { return false }
        let mean = Double(sum) / Double(total)
        let brightRatio = Double(bright) / Double(total)
        let meanSat = satSum / Double(total)
        // 整张一个颜色的（纯黑块/纯白块）交给调用方原来的判据，这里只认灰白板
        if hi - lo < 12 { return false }
        return meanSat < 0.02 && brightRatio > 0.9 && mean > 165
    }

    /// 缩到 16×16 的 RGBA 缓冲，采样用
    static func sample16(_ cg: CGImage) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: 16 * 16 * 4)
        var ok = false
        buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress,
                                      width: 16, height: 16,
                                      bitsPerComponent: 8, bytesPerRow: 64,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            ctx.interpolationQuality = .low
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 16, height: 16))
            ok = true
        }
        return ok ? buf : nil
    }

    /// 一条片子的占位卡。studio / sceneTitle / date 都从片名里就地拆。
    static func card(title: String, studioHint: String = "", dateHint: String = "") -> UIImage {
        let studio = name(from: studioHint.isEmpty ? title : studioHint + " " + title)
        let scene = sceneTitle(title, studio: studio)
        let date = dateHint.isEmpty ? dateOf(title) : dateHint
        return draw(studio: studio, scene: scene, date: date)
    }

    // MARK: - 画

    static func draw(studio: String, scene: String, date: String) -> UIImage {
        let w = size.width, h = size.height
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1
        fmt.opaque = true
        return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            let cg = ctx.cgContext

            // 竖向渐变底（够亮，别让「纯色占位」那条判据把它当空图丢掉）
            let colors = [UIColor(red: 0.149, green: 0.129, blue: 0.102, alpha: 1).cgColor,
                          UIColor(red: 0.251, green: 0.216, blue: 0.165, alpha: 1).cgColor] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                     colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 0, y: h), options: [])
            } else {
                UIColor(red: 0.19, green: 0.17, blue: 0.14, alpha: 1).setFill()
                cg.fill(CGRect(origin: .zero, size: size))
            }

            // 斜向细纹：整张不至于太平，卡片上也有一点质感
            cg.setStrokeColor(UIColor(white: 1, alpha: 0.035).cgColor)
            cg.setLineWidth(1)
            var x = -h
            while x < w {
                cg.move(to: CGPoint(x: x, y: h))
                cg.addLine(to: CGPoint(x: x + h, y: 0))
                cg.strokePath()
                x += 26
            }

            let gold = UIColor(red: 0.92, green: 0.78, blue: 0.46, alpha: 1)
            let goldDim = UIColor(red: 0.59, green: 0.48, blue: 0.24, alpha: 1)
            let cream = UIColor(red: 0.91, green: 0.89, blue: 0.83, alpha: 1)
            let muted = UIColor(red: 0.69, green: 0.64, blue: 0.56, alpha: 1)

            // 双层细框
            goldDim.setStroke()
            let outer = UIBezierPath(rect: CGRect(x: 18, y: 18, width: w - 36, height: h - 36))
            outer.lineWidth = 2
            outer.stroke()
            UIColor(red: 0.38, green: 0.32, blue: 0.21, alpha: 1).setStroke()
            let inner = UIBezierPath(rect: CGRect(x: 24, y: 24, width: w - 48, height: h - 48))
            inner.lineWidth = 1
            inner.stroke()

            // 片商名
            let studioText = studio.uppercased()
            let studioFont = UIFont.systemFont(ofSize: 34, weight: .heavy)
            let studioAttrs: [NSAttributedString.Key: Any] = [
                .font: studioFont, .foregroundColor: gold, .kern: 1.2
            ]
            let sw = (studioText as NSString).size(withAttributes: studioAttrs).width
            (studioText as NSString).draw(at: CGPoint(x: (w - sw) / 2, y: 74), withAttributes: studioAttrs)

            gold.setFill()
            UIBezierPath(rect: CGRect(x: (w - 92) / 2, y: 122, width: 92, height: 2)).fill()

            // 片名（居中、自动换行，最多 6 行）
            if !scene.isEmpty {
                let p = NSMutableParagraphStyle()
                p.alignment = .center
                p.lineSpacing = 6
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 25, weight: .regular),
                    .foregroundColor: cream, .paragraphStyle: p
                ]
                let box = CGRect(x: 48, y: 176, width: w - 96, height: h - 320)
                let text = scene as NSString
                let rect = text.boundingRect(with: box.size, options: [.usesLineFragmentOrigin, .usesFontLeading],
                                             attributes: attrs, context: nil)
                let y = box.minY + max(0, (box.height - rect.height) / 2)
                text.draw(with: CGRect(x: box.minX, y: y, width: box.width, height: rect.height),
                          options: [.usesLineFragmentOrigin, .usesFontLeading],
                          attributes: attrs, context: nil)
            }

            // 底部：日期 + 标记
            let meta: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 17, weight: .regular), .foregroundColor: muted
            ]
            if !date.isEmpty {
                let dw = (date as NSString).size(withAttributes: meta).width
                (date as NSString).draw(at: CGPoint(x: (w - dw) / 2, y: h - 96), withAttributes: meta)
            }
            let mark = "N I G H T V A U L T"
            let markAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 14, weight: .bold), .foregroundColor: goldDim
            ]
            let mw = (mark as NSString).size(withAttributes: markAttrs).width
            (mark as NSString).draw(at: CGPoint(x: (w - mw) / 2, y: h - 66), withAttributes: markAttrs)
        }
    }

    // MARK: - 从片名拆

    /// 片商名：先查已知厂牌表，认不出就取开头第一个词
    static func name(from title: String) -> String {
        if let info = WesternStudio.identify(title, code: ""), !info.studio.isEmpty {
            return info.studio
        }
        let head = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first.map(String.init) ?? ""
        let cleaned = head.trimmingCharacters(in: .whitespaces)
        guard cleaned.count >= 3, !cleaned.allSatisfy({ $0.isNumber }) else { return "NIGHTVAULT" }
        return cleaned
    }

    /// 场景名：抹掉厂牌、日期、画质和压制组尾巴
    static func sceneTitle(_ title: String, studio: String) -> String {
        var t = title
        if let dot = t.range(of: ".", options: .backwards), t.distance(from: dot.lowerBound, to: t.endIndex) <= 5 {
            t = String(t[..<dot.lowerBound])          // 去扩展名
        }
        for junk in ["2160p", "1080p", "720p", "480p", "4K", "UHD", "MP4-WRB", "MP4-FETiSH",
                     "MP4-NBQ", "MP4-P2P", "WRB", "FETiSH", "NBQ", "P2P", "XXX", "x264", "x265"] {
            t = t.replacingOccurrences(of: junk, with: " ", options: .caseInsensitive)
        }
        t = t.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "[", with: " ")
            .replacingOccurrences(of: "]", with: " ")
            .replacingOccurrences(of: "(", with: " ")
            .replacingOccurrences(of: ")", with: " ")
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        if !studio.isEmpty, t.lowercased().hasPrefix(studio.lowercased()) {
            t = String(t.dropFirst(studio.count))
        }
        // 抹日期：2024 03 29 / 24 03 29
        t = t.replacingOccurrences(of: "\\b(20\\d{2}|\\d{2})\\s+\\d{2}\\s+\\d{2}\\b",
                                   with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return String(t.trimmingCharacters(in: CharacterSet(charactersIn: " -·|" )).prefix(96))
    }

    static func dateOf(_ title: String) -> String {
        let info = WesternScene.info(title)
        guard let d = info.date, d.count == 8 else { return "" }
        let y = d.prefix(4), m = d.dropFirst(4).prefix(2), dd = d.suffix(2)
        return "\(y)-\(m)-\(dd)"
    }
}
