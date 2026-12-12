import CoreLocation
import SwiftUI
import UIKit

// MARK: - OnboardingView（首次安装引导，srv 2026-12-12）
//
// iOS 激活式多步引导，替换原单页权限引导：
// 免责声明（滚动到底 + 手输同意语，禁止粘贴，不可跳过）
// → 定位（始终允许，后台保活）→ 通知 → 面容 ID
// → Apple ID 登录（可选，稍后跳过）→ 完成汇总。
// 真实授权复用 PermissionCenter（通知 / 面容 ID）与
// LocationKeepAlive.requestAlwaysAuthorization（定位），
// 登录复用 AccountSignInSheet，不另写一套。拒绝不阻断
// 继续，状态诚实呈现 + 可去系统设置。首启由
// ContentRootView 以 fullScreenCover 呈现（判定与完成
// 标记语义不变）；设置里重看以 sheet 呈现同一视图，
// 流程照常、已授权项显示已授权、不重置完成标记。
// 纯逻辑（步骤 / 免责门禁 / 定位映射）在
// Core/OnboardingFlow.swift。

struct OnboardingView: View {
    @ObservedObject var center: PermissionCenter
    let accountViewModel: AccountViewModel?
    let onFinish: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var step: OnboardingStep = .disclaimer
    @State private var disclaimerScrolledToBottom = false
    @State private var disclaimerBottomY: CGFloat =
        .greatestFiniteMagnitude
    @State private var disclaimerViewportHeight: CGFloat = 0
    @State private var disclaimerInput = ""
    @State private var locationRawValue: Int =
        Int(LocationKeepAlive.shared.authorizationStatus.rawValue)
    @State private var showSignIn = false

    private var phrase: String { LS("onboarding.disclaimer.phrase") }

    var body: some View {
        VStack(spacing: 0) {
            header
            Group {
                switch step {
                case .disclaimer: disclaimerStep
                case .permissions: permissionsStep
                case .account: accountStep
                case .summary: summaryStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 20)
        .background(AppColors.pageBackground)
        .task { await center.refresh() }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await center.refresh() }
                refreshLocationStatus()
            }
        }
        // 定位系统弹窗关闭不触发 scenePhase 变化：停留在
        // 权限步时短轮询授权态，结果即时反映到行状态。
        .task(id: step) {
            guard step == .permissions else { return }
            refreshLocationStatus()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                refreshLocationStatus()
            }
        }
        .appSheet(isPresented: $showSignIn) {
            if let accountViewModel {
                AccountSignInSheet(
                    viewModel: accountViewModel,
                    onSignedIn: {}
                )
            }
        }
    }

    // MARK: - 头部（返回 + 进度点）

    private var header: some View {
        HStack {
            if let previous = step.previous {
                Button {
                    step = previous
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .semibold))
                        Text(LS("common.back"))
                            .font(AppFont.body())
                    }
                    .foregroundStyle(AppColors.accent)
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(width: 60, height: 1)
            }
            Spacer()
            HStack(spacing: 6) {
                ForEach(0 ..< OnboardingStep.progressCount, id: \.self) {
                    index in
                    Circle()
                        .fill(
                            index == step.progressIndex
                                ? AppColors.accent
                                : AppColors.tertiaryLabel.opacity(0.4)
                        )
                        .frame(width: 7, height: 7)
                }
            }
            Spacer()
            Color.clear.frame(width: 60, height: 1)
        }
        .padding(.top, 16)
        .padding(.bottom, 8)
    }

    // MARK: - 免责步

    private var disclaimerStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            stepTitle(LS("onboarding.disclaimer.title"))
            ScrollView {
                Text(LS("onboarding.disclaimer.body"))
                    .font(AppFont.body())
                    .foregroundStyle(AppColors.label)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                Color.clear
                    .frame(height: 1)
                    .background(
                        GeometryReader { geometry in
                            Color.clear.preference(
                                key: DisclaimerBottomKey.self,
                                value: geometry.frame(
                                    in: .named("disclaimerScroll")
                                ).minY
                            )
                        }
                    )
            }
            .modifier(DisclaimerScrollGateModifier(
                scrolledToBottom: $disclaimerScrolledToBottom
            ))
            .scrollDismissesKeyboard(.interactively)
            .coordinateSpace(name: "disclaimerScroll")
            .background(AppColors.groupBackground)
            .clipShape(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                GeometryReader { geometry in
                    Color.clear
                        .onPreferenceChange(
                            DisclaimerBottomKey.self
                        ) { bottomY in
                            disclaimerBottomY = bottomY
                            updateDisclaimerScrollState()
                        }
                        .onChange(of: geometry.size.height) { _, height in
                            // 键盘弹起会缩短视口：哨兵位置不变
                            // 时 preference 不再触发，必须在
                            // 视口高度变化时重新判定（真机
                            // 2026-12-12：已滚到底仍不放行）。
                            disclaimerViewportHeight = height
                            updateDisclaimerScrollState()
                        }
                        .onAppear {
                            disclaimerViewportHeight =
                                geometry.size.height
                            updateDisclaimerScrollState()
                        }
                }
            )
            .padding(.top, 16)
            if !disclaimerScrolledToBottom {
                Text(LS("onboarding.disclaimer.scroll.hint"))
                    .font(AppFont.small())
                    .foregroundStyle(AppColors.warning)
                    .padding(.top, 10)
            }
            NoPasteTextField(
                text: $disclaimerInput,
                placeholder: LocalizedText.string(
                    "onboarding.disclaimer.input.hint", phrase
                )
            )
            .frame(height: 48)
            .padding(.horizontal, 14)
            .background(AppColors.groupBackground)
            .clipShape(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .padding(.top, 12)
            primaryButton(
                title: LS("onboarding.continue"),
                isEnabled: OnboardingDisclaimerGate.canContinue(
                    scrolledToBottom: disclaimerScrolledToBottom,
                    input: disclaimerInput,
                    phrase: phrase
                )
            ) {
                advance()
            }
            .padding(.top, 16)
            .padding(.bottom, 16)
        }
    }

    /// 免责滚动到底判定：哨兵进入视口（含容差）即放行，
    /// 一旦放行不回退。哨兵位置与视口高度任一变化都重判。
    private func updateDisclaimerScrollState() {
        guard disclaimerViewportHeight > 0 else { return }
        if disclaimerBottomY <= disclaimerViewportHeight + 24 {
            disclaimerScrolledToBottom = true
        }
    }

    // MARK: - 权限步（定位 / 通知 / 面容 ID / 本地网络同页）

    private var locationStatus: PermissionStatus {
        OnboardingLocationDecision.status(
            authorizationRawValue: locationRawValue
        )
    }

    /// 四项权限同一页逐行请求（srv 2026-12-12：本地网络是
    /// 续签核心权限，与通知等权限一起、不单独一步）。通知 /
    /// 面容 ID / 本地网络复用设置权限区的 PermissionRowView
    /// （点按请求 / 已拒绝去系统设置）；定位行同形态自绘，
    /// 走 LocationKeepAlive 始终允许请求。拒绝不阻断继续。
    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            stepTitle(LS("onboarding.permissions.title"))
            Text(LS("onboarding.permissions.body"))
                .font(AppFont.body())
                .foregroundStyle(AppColors.secondaryLabel)
                .padding(.top, 8)
            AppGroupCard {
                locationRow
                Divider().padding(.leading, 53)
                PermissionRowView(center: center, permission: .notifications)
                Divider().padding(.leading, 53)
                PermissionRowView(center: center, permission: .faceID)
                Divider().padding(.leading, 53)
                PermissionRowView(center: center, permission: .localNetwork)
            }
            .padding(.top, 16)
            Spacer()
            primaryButton(title: LS("onboarding.continue")) {
                advance()
            }
            .padding(.bottom, 16)
        }
        .onAppear { refreshLocationStatus() }
    }

    private var locationRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                switch OnboardingLocationDecision.tapAction(
                    authorizationRawValue: locationRawValue
                ) {
                case .request:
                    LocationKeepAlive.shared.requestAlwaysAuthorization()
                case .openSettings:
                    openSystemSettings()
                case .none:
                    break
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "location.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 29, height: 29)
                        .background(Color.blue)
                        .clipShape(
                            RoundedRectangle(
                                cornerRadius: 7, style: .continuous
                            )
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(LS("onboarding.location.title"))
                            .font(AppFont.body())
                            .foregroundStyle(AppColors.label)
                        Text(LS("onboarding.location.purpose"))
                            .font(.system(size: 13))
                            .foregroundStyle(AppColors.secondaryLabel)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(statusTitle(locationStatus))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(statusColor(locationStatus))
                        if locationStatus != .authorized {
                            Text(actionTitle(
                                for: locationStatus,
                                requestTitle: LS(
                                    "onboarding.location.request"
                                )
                            ))
                            .font(.system(size: 13))
                            .foregroundStyle(AppColors.accent)
                        }
                    }
                }
                .padding(.init(top: 9, leading: 14, bottom: 9, trailing: 14))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(locationStatus == .authorized)
            if locationRawValue
                == Int(CLAuthorizationStatus.authorizedWhenInUse.rawValue)
            {
                Text(LS("onboarding.location.whenInUse.detail"))
                    .font(.system(size: 13))
                    .foregroundStyle(AppColors.secondaryLabel)
                    .padding(
                        .init(top: 0, leading: 53, bottom: 9, trailing: 14)
                    )
            }
        }
    }

    private func refreshLocationStatus() {
        locationRawValue =
            Int(LocationKeepAlive.shared.authorizationStatus.rawValue)
    }

    private func actionTitle(
        for status: PermissionStatus,
        requestTitle: String?
    ) -> String {
        switch PermissionDecision.tapAction(for: status) {
        case .request:
            return requestTitle ?? LS("permission.action.request")
        case .openSettings:
            return LS("permission.action.openSettings.enable")
        case .none:
            return LS("permission.action.request")
        }
    }

    // MARK: - 账户步

    private var accountStep: some View {
        VStack(spacing: 0) {
            Spacer()
            Image(systemName: "person.crop.circle.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 72, height: 72)
                .background(Color(red: 0.039, green: 0.518, blue: 1.0))
                .clipShape(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
            Text(LS("onboarding.account.title"))
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(AppColors.label)
                .padding(.top, 20)
            Text(LS("onboarding.account.purpose"))
                .font(AppFont.body())
                .foregroundStyle(AppColors.secondaryLabel)
                .multilineTextAlignment(.center)
                .padding(.top, 10)
            if let accountViewModel,
               accountViewModel.snapshot.isSignedIn
            {
                Text(LocalizedText.string(
                    "onboarding.account.signedIn",
                    accountViewModel.snapshot.accountName ?? ""
                ))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(AppColors.success)
                .padding(.top, 18)
            }
            Spacer()
            if accountViewModel != nil,
               accountViewModel?.snapshot.isSignedIn != true
            {
                secondaryButton(title: LS("cat.account.signin")) {
                    showSignIn = true
                }
                .padding(.bottom, 10)
                primaryButton(title: LS("onboarding.account.later")) {
                    advance()
                }
                .padding(.bottom, 16)
            } else {
                primaryButton(title: LS("onboarding.continue")) {
                    advance()
                }
                .padding(.bottom, 16)
            }
        }
    }

    // MARK: - 汇总步

    private var summaryStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            stepTitle(LS("onboarding.summary.title"))
            AppGroupCard {
                summaryRow(
                    title: LS("onboarding.disclaimer.title"),
                    value: LS("onboarding.summary.agreed"),
                    color: AppColors.success,
                    showsDivider: true
                )
                summaryRow(
                    title: LS("onboarding.location.title"),
                    value: statusTitle(locationStatus),
                    color: statusColor(locationStatus),
                    showsDivider: true
                )
                summaryRow(
                    title: LS("permission.notifications.title"),
                    value: statusTitle(center.status(for: .notifications)),
                    color: statusColor(center.status(for: .notifications)),
                    showsDivider: true
                )
                summaryRow(
                    title: LS("permission.faceID.title"),
                    value: statusTitle(center.status(for: .faceID)),
                    color: statusColor(center.status(for: .faceID)),
                    showsDivider: true
                )
                summaryRow(
                    title: LS("permission.localNetwork.title"),
                    value: statusTitle(center.status(for: .localNetwork)),
                    color: statusColor(center.status(for: .localNetwork)),
                    showsDivider: true
                )
                summaryRow(
                    title: LS("onboarding.account.title"),
                    value: accountSummaryValue,
                    color: accountViewModel?.snapshot.isSignedIn == true
                        ? AppColors.success
                        : AppColors.secondaryLabel,
                    showsDivider: false
                )
            }
            .padding(.top, 16)
            Spacer()
            primaryButton(title: LS("onboarding.finish")) {
                onFinish()
            }
            .padding(.bottom, 16)
        }
        .onAppear { refreshLocationStatus() }
    }

    private var accountSummaryValue: String {
        guard let accountViewModel,
              accountViewModel.snapshot.isSignedIn
        else {
            return LS("onboarding.account.notSignedIn")
        }
        return accountViewModel.snapshot.accountName
            ?? LS("onboarding.account.signedIn.generic")
    }

    private func summaryRow(
        title: String,
        value: String,
        color: Color,
        showsDivider: Bool
    ) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(AppFont.body())
                    .foregroundStyle(AppColors.label)
                Spacer()
                Text(value)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(color)
            }
            .padding(.init(top: 12, leading: 14, bottom: 12, trailing: 14))
            if showsDivider {
                Divider().padding(.leading, 14)
            }
        }
    }

    // MARK: - 共用件

    private func stepTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 28, weight: .bold))
            .foregroundStyle(AppColors.label)
            .padding(.top, 12)
    }

    private func primaryButton(
        title: String,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(
                    isEnabled
                        ? AppColors.accent
                        : AppColors.tertiaryLabel.opacity(0.5)
                )
                .clipShape(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }

    private func secondaryButton(
        title: String,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(AppColors.accent)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(AppColors.insetBackground)
                .clipShape(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }

    private func advance() {
        if let next = step.next {
            withAnimation(.easeInOut(duration: 0.25)) {
                step = next
            }
        }
    }

    private func openSystemSettings() {
        guard let url = URL(
            string: UIApplication.openSettingsURLString
        ) else { return }
        Task { await UIApplication.shared.open(url) }
    }

    private func statusTitle(_ status: PermissionStatus) -> String {
        switch status {
        case .authorized: return LS("permission.status.authorized")
        case .denied: return LS("permission.status.denied")
        case .notDetermined: return LS("permission.status.notDetermined")
        case .restricted: return LS("permission.status.restricted")
        case .unavailable: return LS("permission.status.unavailable")
        case .unknown: return LS("permission.status.unknown")
        }
    }

    private func statusColor(_ status: PermissionStatus) -> Color {
        switch status {
        case .authorized: return AppColors.success
        case .denied, .restricted: return AppColors.danger
        case .notDetermined, .unknown: return AppColors.warning
        case .unavailable: return AppColors.secondaryLabel
        }
    }
}

/// 免责滚动到底判定（iOS 18+ 主路径）：直接读滚动几何，
/// 内容底进入视口即放行。哨兵 preference 在真机上不可靠
/// （2026-12-12 两次已滚到底仍不放行），保留作 17.5 回退。
private struct DisclaimerScrollGateModifier: ViewModifier {
    @Binding var scrolledToBottom: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(
                for: Bool.self
            ) { geometry in
                geometry.contentOffset.y
                    + geometry.containerSize.height
                    >= geometry.contentSize.height - 24
            } action: { _, reachedBottom in
                if reachedBottom {
                    scrolledToBottom = true
                }
            }
        } else {
            content
        }
    }
}

/// 免责滚动底哨兵位置（scroll 坐标系内 minY）。
private struct DisclaimerBottomKey: PreferenceKey {
    static var defaultValue: CGFloat = .greatestFiniteMagnitude
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = min(value, nextValue())
    }
}

// MARK: - NoPasteTextField（禁止粘贴的手输框）
//
// 免责同意语必须手输：禁用 paste 动作（长按菜单无粘贴、
// 键盘粘贴快捷键无效）。拼音候选上屏等正常输入不受影响。

private struct NoPasteTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String

    final class Field: UITextField {
        override func canPerformAction(
            _ action: Selector, withSender sender: Any?
        ) -> Bool {
            if action == #selector(UIResponderStandardEditActions.paste(_:)) {
                return false
            }
            return super.canPerformAction(action, withSender: sender)
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: NoPasteTextField

        init(_ parent: NoPasteTextField) {
            self.parent = parent
        }

        @objc func editingChanged(_ field: UITextField) {
            parent.text = field.text ?? ""
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            field.resignFirstResponder()
            return true
        }

        @objc func dismissKeyboard() {
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder),
                to: nil, from: nil, for: nil
            )
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.placeholder = placeholder
        field.font = .systemFont(ofSize: 17)
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.returnKeyType = .done
        field.delegate = context.coordinator
        // 键盘上方完成按钮：手输框必须能收起键盘
        // （真机 2026-12-12：键盘无法收起）。
        let toolbar = UIToolbar()
        toolbar.sizeToFit()
        toolbar.items = [
            UIBarButtonItem(
                barButtonSystemItem: .flexibleSpace,
                target: nil, action: nil
            ),
            UIBarButtonItem(
                barButtonSystemItem: .done,
                target: context.coordinator,
                action: #selector(Coordinator.dismissKeyboard)
            ),
        ]
        field.inputAccessoryView = toolbar
        field.addTarget(
            context.coordinator,
            action: #selector(Coordinator.editingChanged(_:)),
            for: .editingChanged
        )
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        if field.text != text {
            field.text = text
        }
        field.placeholder = placeholder
    }
}
