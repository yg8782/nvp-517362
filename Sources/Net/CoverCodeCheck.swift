import UIKit
import Vision
import CoreImage

/// 用系统自带的文字识别，核对一张封面上印的番号到底是不是这一部。
///
/// 为什么要有这一层：DMM 没上架的那批（DLDSS / START / CHUC 这类无码破解），
/// 片商官网本身就不挂图，只能从「官方包装图」的镜像源按番号取。
/// 那家是拿地址里的 slug 直出图的，偶尔会把隔壁番号那张给你 —— 实测
/// `KING-346` 取回来的是 `SVIS-016` 的封面、`START-619` 取回来的是别的片的。
/// 用户的口径一直是「宁缺勿错配」，所以图上认不出是本片的一律当没有，
/// 显示「封面待出」，绝不拿一张不相干的图糊上去。
///
/// 认的是「图上印的那串番号」，不是拿片名猜：
/// 官方包装图的左下角一定印着 `<厂牌>-<编号>`，识别它、跟目标番号对比，
/// 对得上才用。整个过程在本机跑，不上网、不碰任何账号。
enum CoverCodeCheck {

    /// 已经认过的番号（对 / 不对）。OCR 一张要几十毫秒到几百毫秒，
    /// 卡片滚来滚去会反复问同一部，认一次就记住。
    private static var cache: [String: Bool] = [:]
    private static let lock = NSLock()

    /// 清掉记忆（换封面版本 / 用户手动重刷时调）
    static func reset() {
        lock.lock(); cache.removeAll(); lock.unlock()
    }

    /// 这张图上的番号是不是这个。
    static func matches(image: UIImage, code: String) -> Bool {
        let key = canonical(code)
        guard !key.isEmpty else { return false }
        lock.lock(); let hit = cache[key]; lock.unlock()
        if let hit { return hit }
        var ok = matches(text: readText(image), code: key)
        if !ok {
            // 整张缩进去认不出来的时候，按「番号印在图上哪个位置」裁出来再认一遍。
            //
            // 包装图上那串番号只有十来个像素高，整张图按 1000 宽喂进去，
            // 遇上深色背景 + 小字（DAHLIA 那批 DLDSS 就是：黑底白字、还贴在
            // 一堆版权小字中间）经常整段漏掉 —— 图本身完全对得上，却因为没认出来
            // 被当成「不是本片」丢掉，卡片就一直是「封面待出」。
            // 实测 DLDSS-504 / DLDSS-500 两张官方包装图就是这么被漏掉的。
            //
            // 裁的位置按各家片的排版来：左下角品番栏、整条下沿、左上角黑带。
            // 先灰度 + 拉对比，白字压在深底上这一步最管用。
            let spots: [(CGRect, CGFloat)] = [
                (CGRect(x: 0, y: 0.78, width: 0.55, height: 0.22), 1500),
                (CGRect(x: 0, y: 0.72, width: 1.00, height: 0.28), 2000),
                (CGRect(x: 0, y: 0.00, width: 0.60, height: 0.16), 1500)
            ]
            for (box, width) in spots {
                guard let piece = crop(image, box: box) else { continue }
                let boosted = boost(piece)
                if matches(text: readText(boosted, width: width), code: key)
                    || matches(text: readText(piece, width: width), code: key) {
                    ok = true
                    break
                }
            }
        }
        lock.lock(); cache[key] = ok; lock.unlock()
        return ok
    }

    /// 按比例裁一块（box 用 0…1 的比例写，跟图片尺寸无关）
    private static func crop(_ img: UIImage, box: CGRect) -> UIImage? {
        guard let cg = img.cgImage else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let rect = CGRect(x: (box.origin.x * w).rounded(),
                          y: (box.origin.y * h).rounded(),
                          width: (box.width * w).rounded(),
                          height: (box.height * h).rounded())
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard rect.width >= 40, rect.height >= 16,
              let sub = cg.cropping(to: rect) else { return nil }
        return UIImage(cgImage: sub, scale: 1, orientation: .up)
    }

    /// 灰度 + 拉对比：小字压在深色底上，这一步比单纯放大有效
    private static func boost(_ img: UIImage) -> UIImage {
        guard let ci = CIImage(image: img),
              let f = CIFilter(name: "CIColorControls") else { return img }
        f.setValue(ci, forKey: kCIInputImageKey)
        f.setValue(0.0, forKey: kCIInputSaturationKey)
        f.setValue(1.9, forKey: kCIInputContrastKey)
        f.setValue(0.02, forKey: kCIInputBrightnessKey)
        guard let out = f.outputImage,
              let cg = ctx.createCGImage(out, from: out.extent) else { return img }
        return UIImage(cgImage: cg, scale: 1, orientation: .up)
    }

    private static let ctx = CIContext(options: nil)

    /// 番号归一：`SSIS-001` / `ssis001` / `SSIS_001_4K` 都收成 `SSIS-001`。
    /// 这里自带一份，是因为 `CoverNet` 在工程里是 private 作用域，跨文件取不到。
    static func canonical(_ raw: String) -> String {
        var s = raw.uppercased().replacingOccurrences(of: "_", with: "-")
        for junk in ["-UNCENSORED", "-LEAK", "-UC", "-4K", "-1080P", "-C"] {
            if s.hasSuffix(junk) { s = String(s.dropLast(junk.count)) }
        }
        var letters = "", digits = ""
        var seenDigit = false
        for ch in s {
            if ch.isLetter {
                if !seenDigit { letters.append(ch) }
            } else if ch.isNumber {
                seenDigit = true
                digits.append(ch)
            }
        }
        guard !letters.isEmpty, !digits.isEmpty, letters.count <= 8, digits.count <= 6
        else { return "" }
        return letters + "-" + digits
    }

    /// 图上有没有印着这个番号（也认 `IRO-64` 对 `IRO-064` 这种少一位零的写法）
    static func matches(text raw: String, code: String) -> Bool {
        let flat = normalize(raw)
        let target = normalize(code)
        guard !target.isEmpty else { return false }
        if flat.contains(target) { return true }

        let parts = code.uppercased().split(separator: "-")
        guard parts.count == 2 else { return false }
        let head = normalize(String(parts[0]))
        var digits = String(parts[1])
        while digits.count > 1, digits.hasPrefix("0") { digits.removeFirst() }
        guard !head.isEmpty, !digits.isEmpty else { return false }

        // 逐个「字母 + 数字」的整块比对：只有紧挨着出现的那串才算，
        // 免得图上分别有 `START` 和 `570` 两个不相干的地方也被当成本片。
        let ns = raw.uppercased() as NSString
        guard let re = reCode else { return false }
        for m in re.matches(in: raw.uppercased(), range: NSRange(location: 0, length: ns.length)) {
            let h = normalize(ns.substring(with: m.range(at: 1)))
            var d = ns.substring(with: m.range(at: 2))
            while d.count > 1, d.hasPrefix("0") { d.removeFirst() }
            if h == head, d == digits { return true }
            // 字母那截只错一个字符也算：OCR 常把 `DLDSS` 认成 `DLDS5` / `DLOSS`
            // （白字压在深底上，S 和 5、D 和 O 最容易串）。数字那截必须一位不差 ——
            // 换一部片就是换号码，号码对不上的一律不认，宁缺勿错配。
            if d == digits, h.count >= 2, head.count >= 2,
               abs(h.count - head.count) <= 1, editDistance(h, head) <= 1 { return true }
        }
        return false
    }

    /// 两串差几个字符（只用来兜 OCR 的单个字母误读）
    private static func editDistance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i]
            for j in 1...y.count {
                cur.append(min(prev[j] + 1, cur[j - 1] + 1,
                               prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1)))
            }
            prev = cur
        }
        return prev[y.count]
    }

    private static let reCode: NSRegularExpression? =
        try? NSRegularExpression(pattern: "([A-Z]{2,8})[\\s\\-_·]*([0-9]{2,5})")

    /// 图上读出来的全部文字；认不出返回空串。
    static func readText(_ image: UIImage, width: CGFloat = 1000) -> String {
        let big = enlarge(image, width: width)
        guard let cg = big.cgImage else { return "" }
        let req = VNRecognizeTextRequest()
        // .accurate 才认得出封面左下角那行小字；.fast 基本全漏。
        req.recognitionLevel = .accurate
        // 番号是字母数字，别让语言模型去「猜词」，猜了就变成别的厂牌名了。
        req.usesLanguageCorrection = false
        req.recognitionLanguages = ["en-US", "ja-JP", "zh-Hans"]
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do { try handler.perform([req]) } catch { return "" }
        return (req.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ")
    }

    /// 800×538 那种图上番号只有十来个像素高，原尺寸直接喂进去经常整段漏掉。
    private static func enlarge(_ img: UIImage, width: CGFloat) -> UIImage {
        guard img.size.width > 0, img.size.width < width else { return img }
        let scale = width / img.size.width
        let size = CGSize(width: width, height: (img.size.height * scale).rounded())
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1
        fmt.opaque = true
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            img.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    static func normalize(_ s: String) -> String {
        var out = ""
        for u in s.uppercased().unicodeScalars {
            let v = u.value
            if (v >= 48 && v <= 57) || (v >= 65 && v <= 90) { out.unicodeScalars.append(u) }
        }
        return out
    }
}
