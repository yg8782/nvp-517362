import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 系统分享面板。诊断报告点「发送」就走这里 —— 选 Telegram 里的 Zaka 直接发过去，
/// 不用先复制再切 App。分享面板里没有对方时，报告同时已经进了剪贴板，粘一下也行。
struct NVShareSheet: UIViewControllerRepresentable {
    let text: String

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// 专区诊断的展示页：一屏能滚完，顶上三颗按钮（复制 / 发送 / 关闭）。
struct ZoneDiagSheet: View {
    let title: String
    let text: String
    @Environment(\.dismiss) private var dismiss
    @State private var sharing = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Text("诊断 · \(title)")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(Theme.text)
                Spacer(minLength: 6)
                Button {
                    UIPasteboard.general.string = text
                    ToastHub.shared.show("诊断已复制")
                } label: {
                    Text("复制").font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(Theme.dim)
                }
                .buttonStyle(.plain)
                Button {
                    UIPasteboard.general.string = text
                    sharing = true
                } label: {
                    Text("发送").font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(Theme.gold)
                }
                .buttonStyle(.plain)
                Button {
                    dismiss()
                } label: {
                    Text("关闭").font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(Theme.dim)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)

            ScrollView {
                Text(text)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Theme.text.opacity(0.9))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .sheet(isPresented: $sharing) {
            NVShareSheet(text: text)
        }
    }
}
