import Foundation

/// 115 从「账号异常 / 要验证」恢复成正常之后，自动把卡住的那几条链路接上。
///
/// 为什么非要有这一步：115 卡在验证那阵子，它会把离线任务直接判死、把播放地址拒掉。
/// 用户在 115 App 里点完验证，115 **不会**把那些被判死的任务捡回来；
/// 而重新提交同一条磁力，它只会回「任务已存在」。于是界面上就是那句让用户最火的话：
/// 「我都验证过了，还是一部新片都没有」。
///
/// 所以这里做三件事：
///   ① 把因验证判死的记录退回「没提交过」，并删掉 115 那边那条死任务（不然会撞重复任务）
///   ② 周更立刻跑一趟（不等一天 / 6 小时那套节流）
///   ③ XXXClub 本机补片立刻补一趟（不等 6 小时）
///
/// 探测本身很轻：问一个不存在的 pickcode，115 被限时回 911、正常时回「文件不存在」。
@MainActor
enum VerifyRecovery {

    private static let kFlaggedAt = "nv.115.flaggedAt"
    private static let kCheckAt = "nv.115.flagCheckAt"
    private static let kRecoveredAt = "nv.115.recoveredAt"

    /// 上次是不是看到过「要验证」。只有「以前要验证 → 现在不要了」才算刚恢复。
    private static var wasFlagged: Bool {
        get { UserDefaults.standard.double(forKey: kFlaggedAt) > 0 }
        set {
            if newValue { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: kFlaggedAt) }
            else { UserDefaults.standard.removeObject(forKey: kFlaggedAt) }
        }
    }

    /// 最近一次真实探测的时间。10 分钟内不重复问，别把自己问成风控。
    private static var lastCheckAt: Double {
        get { UserDefaults.standard.double(forKey: kCheckAt) }
        set { UserDefaults.standard.set(newValue, forKey: kCheckAt) }
    }

    /// 最近一次自动接上的时间（界面上用来判断「这条提示还要不要挂」）。
    static var recoveredAt: Double { UserDefaults.standard.double(forKey: kRecoveredAt) }

    /// 这一趟做了什么（人话，给状态行 / 提示用）。
    private(set) static var lastNote = ""

    /// 主动记一笔「现在被 115 限着」。播放 / 下载那边撞上 911 时调一下，
    /// 这样即使用户没打开过相关页面，恢复时也能认出来。
    /// （取流那条链不在主线程，所以这个方法不隔离；UserDefaults 本身线程安全。）
    nonisolated static func noteFlagged() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "nv.115.flaggedAt")
    }

    /// 启动 / 回前台调一次。真恢复时返回做了什么，没恢复返回空串。
    @discardableResult
    static func checkAndRecover() async -> String {
        lastNote = ""
        guard Cloud115.shared.isLoggedIn else { return "" }
        // 借票的那台（客户端）自己没有登录态，这里不用管
        let now = Date().timeIntervalSince1970
        guard now - lastCheckAt >= 600 else { return "" }
        lastCheckAt = now

        let flagged = await Cloud115.shared.accountFlagged()
        if flagged {
            wasFlagged = true
            return ""
        }
        // 以前也没被限过 —— 没什么可接的
        guard wasFlagged else { return "" }
        wasFlagged = false

        var lines: [String] = ["115 的验证过了，接着把卡住的补上"]

        // ① + ② 周更：先复活被判死的记录，再马上跑一趟
        let weekly = await StudioWeekly.shared.recoverAfterVerify()
        if !weekly.isEmpty { lines.append(weekly) }

        // ③ XXXClub：清掉 6 小时节流，立刻用本机补一趟
        let xc = await XxxClub.shared.recoverAfterVerify()
        if !xc.isEmpty { lines.append(xc) }

        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: kRecoveredAt)
        lastNote = lines.joined(separator: " · ")
        ToastHub.shared.show("115 验证过了，正在补新片…")
        return lastNote
    }
}
