import UIKit
import Vision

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
        let ok = matches(text: readText(image), code: key)
        lock.lock(); cache[key] = ok; lock.unlock()
        return ok
    }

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
        }
        return false
    }

    private static let reCode: NSRegularExpression? =
        try? NSRegularExpression(pattern: "([A-Z]{2,8})[\\s\\-_·]*([0-9]{2,5})")

    /// 图上读出来的全部文字；认不出返回空串。
    static func readText(_ image: UIImage) -> String {
        let big = enlarge(image, width: 1000)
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
