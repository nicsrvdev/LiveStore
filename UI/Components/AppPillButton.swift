import SwiftUI

// MARK: - AppPillButton（实心 pill 主按钮）
//
// 原型：COMPONENT_GUIDELINES §4.1。
// 蓝底白字，圆角 999pt，字 14/600；
// 全部刷新：内边距 7pt 14pt；导入：高 34pt，内边距 0 16pt，含 ＋ 图标。
// 健康药丸是毛玻璃底（非实心蓝），不在本组件内。
// 禁用态（原型唯一示例：导入按钮）：底变内嵌灰、字变第三级文字、无点击，
// 须配文字说明原因（门控说明，COMPONENT_GUIDELINES §6.4）。
// 本组件用 gateNote 参数强制配说明：isEnabled == false 且 gateNote 为空时，
// 仍渲染但调用方应在 docs 中登记——自查会 grep gateNote 为空的禁用调用。
// 屏级主操作统一用此 pill；禁止出现方形主按钮或第二种蓝色。

struct AppPillButton: View {
    let title: String
    let systemImage: String?
    var isEnabled: Bool = true
    /// 禁用原因说明（门控说明）。禁用时必须传入。
    var gateNote: String? = nil
    /// 药丸与门控说明的横向对齐（P8-070）：靠右放置时传
    /// .trailing，否则长说明会把列撑宽、药丸停在列左缘
    /// （侧载页源按钮没开回环时跑到中间）。
    var alignment: HorizontalAlignment = .leading
    let action: () -> Void

    init(
        title: String,
        systemImage: String? = nil,
        isEnabled: Bool = true,
        gateNote: String? = nil,
        alignment: HorizontalAlignment = .leading,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.isEnabled = isEnabled
        self.gateNote = gateNote
        self.alignment = alignment
        self.action = action
    }

    var body: some View {
        VStack(alignment: alignment, spacing: 8) {
            Button(action: action) {
                HStack(spacing: 4) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.system(size: 14, weight: .semibold))
                    }
                    Text(title)
                        .font(AppFont.pill())
                }
                .foregroundStyle(isEnabled ? Color.white : AppColors.tertiaryLabel)
                .padding(.init(top: 7, leading: 14, bottom: 7, trailing: 14))
                .frame(minHeight: 34)
                .background(isEnabled ? AppColors.accent : AppColors.insetBackground)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            if !isEnabled, let gateNote {
                Text(gateNote)
                    .font(AppFont.small())
                    .foregroundStyle(AppColors.secondaryLabel)
                    .multilineTextAlignment(
                        alignment == .trailing ? .trailing : .leading
                    )
            }
        }
    }
}
