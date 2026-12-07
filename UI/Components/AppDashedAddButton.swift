import SwiftUI

// MARK: - AppDashedAddButton（虚线添加按钮）
//
// 原型：COMPONENT_GUIDELINES §4.4，类名 `.addsrc`。
// 全宽 46pt，圆角 14pt，蓝色虚线边框（rgba(0,122,255,.5)）+
// 浅蓝底（rgba(0,122,255,.07)），字 15.5/600 主色。
// 仅源屏「+ 添加软件源」。「添加类」操作统一用此虚线按钮；
// 不要用实心 pill 做添加入口。

struct AppDashedAddButton: View {
    let title: String
    var isEnabled: Bool = true
    /// 禁用原因说明（门控说明）。禁用时必须传入。
    var gateNote: String? = nil
    let action: () -> Void

    init(title: String, isEnabled: Bool = true, gateNote: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.isEnabled = isEnabled
        self.gateNote = gateNote
        self.action = action
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: action) {
                Text(title)
                    .font(AppFont.bodySmallSemibold())
                    .foregroundStyle(isEnabled ? AppColors.accent : AppColors.tertiaryLabel)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(isEnabled ? AppColors.dashedAddBackground : AppColors.insetBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                AppColors.accent.opacity(isEnabled ? 0.5 : 0.3),
                                style: StrokeStyle(lineWidth: 1, dash: [6, 4])
                            )
                    )
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            if !isEnabled, let gateNote {
                Text(gateNote)
                    .font(AppFont.small())
                    .foregroundStyle(AppColors.secondaryLabel)
            }
        }
    }
}
