import Foundation

/// 随包带的离线封面：装上去就有图，断网也有，不靠任何外部站。
///
/// 为什么要有这一层：以前的链路全是「联网去取」——DMM 官方图床、自家镜像、
/// fourhoi。取得到就有，取不到卡片就是灰的；新装一台机、断网、或者那几个站
/// 在用户的网络里连不上，整面墙就没图。用户的原话是「封面能不能下载到本地
/// 写进客户端，这样没网也不丢封面」。
///
/// 所以把已经核对过的官方封面直接打进 App：`covers/<番号>.jpg`，
/// 2277 张日本片（2237 张官方高清 + 40 张只有小图的兜底）。
/// 联网时仍然会去取官网原图，取到了用那张；取不到就落到这里，永远不会是空的。
enum CoverBundle {
    /// 包内封面目录（project.yml 里以 folder 形式整体拷进 Bundle）
    static let root: URL? = Bundle.main.url(forResource: "covers", withExtension: nil)

    /// 只有小图的那批（147×200 / 480×323）。它们在包里有图，但不算「官网高清」，
    /// 联网时会继续尝试换更好的；界面上也可以据此标一句「封面待更新」。
    private static let lowSet: Set<String> = {
        guard let u = Bundle.main.url(forResource: "covers_low", withExtension: "json"),
              let d = try? Data(contentsOf: u),
              let arr = try? JSONDecoder().decode([String].self, from: d) else { return [] }
        return Set(arr.map { $0.uppercased() })
    }()

    /// 包内一共有多少张（设置页 / 自检显示用）
    static let count: Int = {
        guard let root else { return 0 }
        let n = (try? FileManager.default.contentsOfDirectory(atPath: root.path).count) ?? 0
        return n
    }()

    /// 番号的各种写法：`ADN-147` / `ADN-0147` / `ADN-00147` 是同一条片。
    ///
    /// 为什么要管：包里的文件名来自不同批次——站上片单那批写成 `ADN-663`，
    /// 115 那批扫出来的原始文件名有 `ADN-00147` 这种五位的。客户端解出来的
    /// 番号是哪种写法都有可能，只认一种就会出现「图明明在包里却查不到」，
    /// 然后白跑一趟网络。这里一次建表、两种写法都登记（第二个参数是实际文件名）。
    private static func forms(_ code: String) -> [String] {
        var out = [code]
        guard let r = code.range(of: "-", options: .backwards) else { return out }
        let head = String(code[code.startIndex..<r.lowerBound])
        let tail = String(code[r.upperBound...])
        guard !head.isEmpty, !tail.isEmpty, tail.allSatisfy({ $0.isNumber }),
              let n = Int(tail) else { return out }
        let plain = String(n)
        var seen: Set<String> = [tail]
        if plain != tail { out.append(head + "-" + plain); seen.insert(plain) }
        for w in [3, 4, 5] where w > plain.count {
            let pad = String(repeating: "0", count: w - plain.count) + plain
            if seen.insert(pad).inserted { out.append(head + "-" + pad) }
        }
        return out
    }

    /// 番号 → 包内实际文件名。一次枚举建表，之后纯内存查 ——
    /// 卡片渲染每帧都要问，走 fileExists 就是每帧上千次系统调用。
    private static let index: [String: String] = {
        guard let root else { return [:] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        var m: [String: String] = [:]
        for n in names where n.lowercased().hasSuffix(".jpg") {
            let base = String(n.dropLast(4)).uppercased()
            if m[base] == nil { m[base] = n }
        }
        // 别名：补零 / 去零 的写法都指到同一张
        for (key, name) in m {
            for v in forms(key) where m[v] == nil { m[v] = name }
        }
        return m
    }()

    static func url(forCode raw: String) -> URL? {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !code.isEmpty, let root else { return nil }
        guard let name = index[code] else { return nil }
        return root.appendingPathComponent(name)
    }

    /// 按条目取：番号可能是空的（115 库扫进来的那批要靠标题解），
    /// 所以解不出就交给上层继续走原链路。
    static func url(for item: VideoItem) -> URL? {
        let code = CoverStore.mirrorCode(for: item)
        guard !code.isEmpty, let u = url(forCode: code) else { return nil }
        return u
    }

    /// 这张是不是「只有小图」的兜底封面
    static func isLow(_ raw: String) -> Bool {
        lowSet.contains(raw.uppercased())
    }

    static func isBundled(_ raw: String) -> Bool {
        url(forCode: raw) != nil
    }
}
