import SwiftUI
import UIKit

// MARK: - 权限 UI（srv 2026-12-10）
//
// 首启引导 sheet 与设置「权限」检测区共用同一行组件与
// PermissionCenter：名称 / 用途 / 状态（已授权 / 未授权 /
// 未请求 / 受限 / 不可用 / 无法确认），回前台刷新状态。
// 点按：未请求 → 触发系统请求；已拒绝 / 受限 → 打开系统
// 设置本 App 页（文案「去系统设置开启」，不假装能再弹）；
// 已授权 → 系统设置管理；无法确认（Face ID / 本地网络无
// 状态 API）→ 再次触发检测，行下说明诚实交代；不可用
// 不可点。文案走 LS() 新键（清单见汇报，待补 xcstrings）。

/// PermissionCenter 环境注入（ContentRootView 接线；
/// 未注入时设置区不呈现，不造假状态）。
private struct PermissionCenterKey: EnvironmentKey {
    static let defaultValue: PermissionCenter? = nil
}

extension EnvironmentValues {
    var permissionCenter: PermissionCenter? {
        get { self[PermissionCenterKey.self] }
        set { self[PermissionCenterKey.self] = newValue }
    }
}

/// 单项权限行（引导与设置共用）。
struct PermissionRowView: View {
    @ObservedObject var center: PermissionCenter
    let permission: AppPermission

    private var status: PermissionStatus { center.status(for: permission) }
    private var isWorking: Bool { center.working.contains(permission) }

    var body: some View {
        rowBody.settingsSearchAnchor(permission.titleKey)
    }

    private var rowBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                handleTap()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: permission.systemImage)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 29, height: 29)
                        .background(permission.iconColor)
                        .clipShape(
                            RoundedRectangle(
                                cornerRadius: 7, style: .continuous
                            )
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(permission.title)
                            .font(AppFont.body())
                            .foregroundStyle(AppColors.label)
                        Text(permission.purpose)
                            .font(.system(size: 13))
                            .foregroundStyle(AppColors.secondaryLabel)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        if isWorking {
                            ProgressView()
                        } else {
                            Text(status.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(status.color)
                            if let actionTitle {
                                Text(actionTitle)
                                    .font(.system(size: 13))
                                    .foregroundStyle(AppColors.accent)
                            }
                        }
                    }
                }
                .padding(.init(top: 9, leading: 14, bottom: 9, trailing: 14))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(
                isWorking
                    || PermissionDecision.tapAction(for: status) == .none
            )
            if status == .unknown, let detail = permission.unknownDetail {
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(AppColors.secondaryLabel)
                    .padding(
                        .init(top: 0, leading: 53, bottom: 9, trailing: 14)
                    )
            }
        }
    }

    /// 行尾动作说明（点按会发生什么，如实标注）。
    private var actionTitle: String? {
        switch PermissionDecision.tapAction(for: status) {
        case .request:
            return status == .unknown
                ? LS("permission.action.retrigger")
                : LS("permission.action.request")
        case .openSettings:
            return status == .authorized
                ? LS("permission.action.openSettings.manage")
                : LS("permission.action.openSettings.enable")
        case .none:
            return nil
        }
    }

    private func handleTap() {
        switch PermissionDecision.tapAction(for: status) {
        case .request:
            Task { await center.request(permission) }
        case .openSettings:
            // 已拒绝后系统不再弹窗：打开系统设置本 App 页，
            // 回前台由 refresh 读新状态。
            guard let url = URL(
                string: UIApplication.openSettingsURLString
            ) else { return }
            Task { await UIApplication.shared.open(url) }
        case .none:
            break
        }
    }
}

/// 设置页「权限」检测区：三项真实权限 + 脚注（客应用权限
/// 不在此列，运行时由系统按需弹窗）。出现与回前台刷新。
struct PermissionSettingsSection: View {
    @Environment(\.permissionCenter) private var center
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        if let center {
            AppSectionTitle(LS("permission.section.title"), centered: true)
            AppGroupCard {
                ForEach(
                    Array(AppPermission.allCases.enumerated()),
                    id: \.element
                ) { index, permission in
                    PermissionRowView(center: center, permission: permission)
                    if index < AppPermission.allCases.count - 1 {
                        Divider()
                            .padding(.leading, 53)
                    }
                }
            }
            .padding(.top, 8)
            AppFootnote(LS("permission.section.footnote"))
            .task { await center.refresh() }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    Task { await center.refresh() }
                }
            }
        }
    }
}

/// 首启权限引导：说明 + 清单逐项触发系统弹窗；跳过 / 拒绝
/// 不阻塞，完成或跳过都落完成标记（调用方 onFinish）。
struct PermissionOnboardingView: View {
    @ObservedObject var center: PermissionCenter
    let onFinish: () -> Void
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(LS("permission.onboarding.title"))
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(AppColors.label)
                .padding(.top, 24)
            Text(LS("permission.onboarding.body"))
                .font(AppFont.body())
                .foregroundStyle(AppColors.secondaryLabel)
                .padding(.top, 8)
            AppGroupCard {
                ForEach(
                    Array(AppPermission.allCases.enumerated()),
                    id: \.element
                ) { index, permission in
                    PermissionRowView(center: center, permission: permission)
                    if index < AppPermission.allCases.count - 1 {
                        Divider()
                            .padding(.leading, 53)
                    }
                }
            }
            .padding(.top, 16)
            Spacer()
            Button {
                onFinish()
            } label: {
                Text(LS("common.done"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(AppColors.accent)
                    .clipShape(
                        RoundedRectangle(
                            cornerRadius: 14, style: .continuous
                        )
                    )
            }
            .buttonStyle(.plain)
            Button {
                onFinish()
            } label: {
                Text(LS("permission.onboarding.skip"))
                    .font(.system(size: 17))
                    .foregroundStyle(AppColors.accent)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.plain)
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 20)
        .background(AppColors.pageBackground)
        .task { await center.refresh() }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await center.refresh() }
            }
        }
    }
}

// MARK: - 展示映射

private extension AppPermission {
    var titleKey: String {
        switch self {
        case .notifications: return "permission.notifications.title"
        case .faceID: return "permission.faceID.title"
        case .localNetwork: return "permission.localNetwork.title"
        }
    }

    var title: String { LS(titleKey) }

    var purpose: String {
        switch self {
        case .notifications: return LS("permission.notifications.purpose")
        case .faceID: return LS("permission.faceID.purpose")
        case .localNetwork: return LS("permission.localNetwork.purpose")
        }
    }

    /// 无状态 API 且已触发未得出结论时的诚实说明。
    var unknownDetail: String? {
        switch self {
        case .notifications:
            return nil
        case .faceID:
            return LS("permission.faceID.unknown.detail")
        case .localNetwork:
            return LS("permission.localNetwork.unknown.detail")
        }
    }

    var systemImage: String {
        switch self {
        case .notifications: return "bell.badge.fill"
        case .faceID: return "faceid"
        case .localNetwork: return "network"
        }
    }

    var iconColor: Color {
        switch self {
        case .notifications: return .red
        case .faceID: return .green
        case .localNetwork: return .blue
        }
    }
}

private extension PermissionStatus {
    var title: String {
        switch self {
        case .authorized: return LS("permission.status.authorized")
        case .denied: return LS("permission.status.denied")
        case .notDetermined: return LS("permission.status.notDetermined")
        case .restricted: return LS("permission.status.restricted")
        case .unavailable: return LS("permission.status.unavailable")
        case .unknown: return LS("permission.status.unknown")
        }
    }

    var color: Color {
        switch self {
        case .authorized: return AppColors.success
        case .denied, .restricted: return AppColors.danger
        case .notDetermined, .unknown: return AppColors.warning
        case .unavailable: return AppColors.secondaryLabel
        }
    }
}
