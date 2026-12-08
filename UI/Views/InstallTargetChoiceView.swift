import SwiftUI

// MARK: - InstallTargetChoiceView（D-11 安装目标选择 sheet）
//
// 文件 / 链接导入与深链暂存请求共用的选择 sheet：ID 签名
// 侧载（占用侧载名额、需续签）或装进容器（不占用名额、
// 在容器内运行）。判定是否弹本 sheet 在
// `InstallTargetPolicy`；本视图只呈现两个真实选项与取消，
// 取消即放弃安装。

struct InstallTargetChoiceView: View {
    /// 来源说明（文件名或链接主机），帮助用户确认装的是什么。
    let sourceDescription: String
    let onChoose: (InstallationTarget) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LS("install.target.title"))
                .font(AppFont.title2())
                .foregroundStyle(AppColors.label)
            Text(sourceDescription)
                .font(AppFont.secondary())
                .foregroundStyle(AppColors.secondaryLabel)
                .lineLimit(2)
            AppGroupCard {
                choiceRow(
                    icon: "person.crop.circle.badge.checkmark",
                    color: Color(red: 1.0, green: 0.584, blue: 0.0),
                    titleKey: "install.target.sideloaded.title",
                    detailKey: "install.target.sideloaded.detail"
                ) {
                    onChoose(.sideloaded)
                }
                Divider().padding(.leading, 53)
                choiceRow(
                    icon: "shippingbox.fill",
                    color: AppColors.accent,
                    titleKey: "install.target.guest.title",
                    detailKey: "install.target.guest.detail"
                ) {
                    onChoose(.guest)
                }
            }
            Button(action: onCancel) {
                Text(LS("common.cancel"))
                    .font(AppFont.body())
                    .foregroundStyle(AppColors.accent)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(.init(top: 20, leading: 16, bottom: 16, trailing: 16))
        .background(AppColors.pageBackground)
    }

    private func choiceRow(
        icon: String,
        color: Color,
        titleKey: String,
        detailKey: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 29, height: 29)
                    .background(color)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(LS(titleKey))
                        .font(AppFont.body())
                        .foregroundStyle(AppColors.label)
                    Text(LS(detailKey))
                        .font(AppFont.small())
                        .foregroundStyle(AppColors.secondaryLabel)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
            }
            .padding(.init(top: 9, leading: 14, bottom: 9, trailing: 14))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 待选择目标的安装来源（文件 / 链接入口本地暂存，sheet
/// 呈现用；深链走 `PendingInstallCenter` 队列）。
struct PendingTargetChoice: Identifiable, Equatable {
    let id = UUID()
    let sourceURL: URL

    /// sheet 里的来源说明：文件名或完整链接。
    var sourceDescription: String {
        sourceURL.isFileURL ? sourceURL.lastPathComponent : sourceURL.absoluteString
    }
}
