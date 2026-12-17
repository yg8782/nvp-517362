import Foundation
import UIKit

/// 磁力库「设备抓 → 送回中转站 → 所有端合并」这一层。
///
/// 为什么要有这一层：磁力库那份 `nv-magnets.json` 是机房 IP 去抓的，那家论坛给机房
/// 回 403，它抓一天停一天；真正抓得到当天新帖的只有设备自己（家宽 + 真浏览器）。
/// 可以前设备抓完只并进**本机缓存** —— iPad 上抓到的，PC / 安卓看不到，
/// 换一台设备、重装一次就没了。用户问的「PC 和安卓能不能看到同一份最新的」就是这条。
///
/// 现在：设备抓完把这一批 POST 到中转站 `mg_batches` 表（跟片墙同一个站、同一把钥匙），
/// 谁读磁力库谁把最近若干批并进来。读公开、写要钥匙（跟 `xc_batches` 一个规矩）。
enum MagnetIngest {

    /// 中转站地址（跟片墙共用配置项 `xxxclub.ingest`）。
    static var url: URL? {
        let s = SiteConfig.base("xxxclub.ingest")
        guard !s.isEmpty, let u = URL(string: s) else { return nil }
        return u
    }

    private static var key: String { SiteConfig.secret("xxxclub.ingestkey") }

    /// 这一趟的结论（给状态行 / 自检用）。
    private(set) static var lastNote = ""

    /// 没送上去的落盘，下次补送。
    private static var pendingFile: URL? {
        guard let dir = FileManager.default.urls(for: .cachesDirectory,
                                                 in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("nv-mg-pending.json")
    }

    // MARK: - 上传

    /// 把设备刚抓到的那一批送回中转站。
    ///
    /// - Returns: 一句人话结论（成功 / 失败都写清楚；没配中转就返回空串）。
    @discardableResult
    static func push(_ items: [MagnetItem],
                     day: String = MagnetLibrary.todayString()) async -> String {
        guard let base = url else { return "" }
        guard !key.isEmpty else {
            lastNote = "没配中转钥匙，这趟不送"
            return lastNote
        }
        let rows = items.map { $0.jsonDict }
        guard !rows.isEmpty else { return "" }

        var all = rows
        if let old = drainPending() { all = mergeRows(old, rows) }

        let ok = await post(base: base, rows: all, day: day)
        if ok {
            clearPending()
            lastNote = "已共享 \(all.count) 条"
        } else {
            stashPending(all)
            lastNote = "中转没送上去，先存本机，下次补送（\(all.count) 条）"
        }
        return lastNote
    }

    /// 补送上回没送成功的那批（启动 / 进磁力库时顺手调一次）。
    @discardableResult
    static func retryPending() async -> String {
        guard let base = url, let rows = drainPending(), !rows.isEmpty else { return "" }
        let ok = await post(base: base, rows: rows, day: MagnetLibrary.todayString())
        if ok {
            clearPending()
            lastNote = "补送上次未送出的 \(rows.count) 条"
        } else {
            stashPending(rows)
            lastNote = ""
        }
        return lastNote
    }

    private static func post(base: URL, rows: [[String: Any]], day: String) async -> Bool {
        let u = base.appendingPathComponent("api/collections/mg_batches/records")
        var req = URLRequest(url: u, timeoutInterval: 45)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "day": day,
            "device": XxxClubIngest.deviceName,
            "n": rows.count,
            "payload": rows,
            "key": key,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return false }
        req.httpBody = data
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return code == 200 || code == 201 || code == 204
        } catch {
            return false
        }
    }

    // MARK: - 读增量

    /// 拉最近若干批，合并去重成一份「别的设备抓到的」条目。
    ///
    /// 中转站是公开读的：脏数据（手滑发错、别人乱灌）在 `isClean` 这里挡掉，
    /// 只认 id 非空 + magnet: 开头 + 有片名。
    static func recent(maxBatches: Int = 30) async -> [MagnetItem] {
        guard let base = url else { return [] }
        var comps = URLComponents(
            url: base.appendingPathComponent("api/collections/mg_batches/records"),
            resolvingAgainstBaseURL: false)
        comps?.queryItems = [
            URLQueryItem(name: "perPage", value: String(maxBatches)),
            URLQueryItem(name: "sort", value: "-created"),
            URLQueryItem(name: "fields", value: "payload"),
        ]
        guard let u = comps?.url else { return [] }
        var req = URLRequest(url: u, timeoutInterval: 20)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let raw = try? JSONSerialization.jsonObject(with: data),
              let obj = raw as? [String: Any],
              let batches = obj["items"] as? [[String: Any]] else { return [] }

        var byId: [String: MagnetItem] = [:]
        for b in batches {
            guard let arr = b["payload"] as? [[String: Any]] else { continue }
            for d in arr {
                guard let it = MagnetItem(json: d), isClean(it) else { continue }
                if byId[it.id] == nil { byId[it.id] = it }
            }
        }
        return Array(byId.values)
    }

    static func isClean(_ it: MagnetItem) -> Bool {
        guard !it.id.isEmpty else { return false }
        guard it.magnet.lowercased().hasPrefix("magnet:") else { return false }
        return !it.name.isEmpty
    }

    // MARK: - 落盘队列

    private static func drainPending() -> [[String: Any]]? {
        guard let f = pendingFile, let d = try? Data(contentsOf: f),
              let raw = try? JSONSerialization.jsonObject(with: d),
              let arr = raw as? [[String: Any]],
              !arr.isEmpty else { return nil }
        return arr
    }

    private static func stashPending(_ rows: [[String: Any]]) {
        guard let f = pendingFile, !rows.isEmpty else { return }
        let keep = rows.count > 800 ? Array(rows.suffix(800)) : rows
        guard let d = try? JSONSerialization.data(withJSONObject: keep) else { return }
        try? d.write(to: f, options: .atomic)
    }

    private static func clearPending() {
        if let f = pendingFile { try? FileManager.default.removeItem(at: f) }
    }

    private static func mergeRows(_ a: [[String: Any]],
                                  _ b: [[String: Any]]) -> [[String: Any]] {
        var byId: [String: [String: Any]] = [:]
        for r in a + b {
            guard let k = r["id"] as? String, !k.isEmpty else { continue }
            byId[k] = r
        }
        return Array(byId.values)
    }
}
