import SwiftUI
import UIKit

// MARK: - AccountSignInSheet（Apple ID 登录 + 双重验证，Phase 7 Wave 1b）
//
// 登录 sheet：Apple ID / 密码表单 → AccountViewModel.signIn；
// 需要双重验证时 TwoFactorBridge 发布请求，本 sheet 内切换为验证码
// 输入（受信任设备 / 短信 / 语音按请求枚举渲染），响应经桥恢复
// 登录流程。取消（按钮或关 sheet）以 .cancel 恢复，不挂死。
// 密码只存在于本 sheet 的状态，提交后即清空，绝不落盘。

struct AccountSignInSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var viewModel: AccountViewModel
    @ObservedObject private var bridge: TwoFactorBridge

    private let onSignedIn: () -> Void

    @State private var appleID: String
    @State private var password = ""
    @State private var code = ""
    @State private var isSigningIn = false
    @State private var errorMessage: String?
    @State private var signInTask: Task<Void, Never>?

    @MainActor
    init(viewModel: AccountViewModel, onSignedIn: @escaping () -> Void) {
        self.viewModel = viewModel
        self.bridge = viewModel.twoFactorBridge
        self.onSignedIn = onSignedIn
        _appleID = State(initialValue: viewModel.snapshot.accountEmail ?? "")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let request = bridge.pendingRequest {
                        twoFactorContent(request: request)
                    } else {
                        signInForm
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(AppFont.small())
                            .foregroundStyle(AppColors.danger)
                    }
                }
                .padding(16)
            }
            .background(AppColors.pageBackground)
            .navigationTitle(
                bridge.pendingRequest == nil
                    ? LS("account.signin.title")
                    : LS("account.2fa.title")
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LS("common.cancel")) {
                        cancelAndDismiss()
                    }
                }
            }
            .interactiveDismissDisabled(isSigningIn)
        }
    }

    // MARK: - 登录表单

    private var signInForm: some View {
        VStack(alignment: .leading, spacing: 16) {
            AppGroupCard {
                TextField(LS("account.signin.appleid"), text: $appleID)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(isSigningIn)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                Divider().padding(.leading, 14)
                // SwiftUI SecureField 无智能标点开关（只有
                // textInputAutocapitalization / autocorrectionDisabled），
                // 智能引号/破折号会改掉密码字符，故用 UIKit 字段
                // 与 SideStore AuthenticationViewController 对齐（P8-008）。
                PlainPasswordField(
                    placeholder: LS("account.signin.password"),
                    text: $password,
                    isEnabled: !isSigningIn
                )
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
            }
            Button {
                startSignIn()
            } label: {
                HStack {
                    Spacer()
                    if isSigningIn {
                        ProgressView()
                    } else {
                        Text(LS("account.signin.button"))
                            .font(.system(size: 16, weight: .semibold))
                    }
                    Spacer()
                }
                .frame(minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isSigningIn || appleID.isEmpty || password.isEmpty)
            AppFootnote(LS("account.signin.footnote"))
        }
    }

    // MARK: - 双重验证

    @ViewBuilder
    private func twoFactorContent(request: AccountVerificationRequest) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if let error = request.error, !error.isEmpty {
                Text(error)
                    .font(AppFont.small())
                    .foregroundStyle(AppColors.danger)
            }
            switch request {
            case .selectDeliveryMethod(let preferredMode, let phoneNumbers):
                Text(LS("account.2fa.select.detail"))
                    .font(AppFont.secondary())
                    .foregroundStyle(AppColors.secondaryLabel)
                AppGroupCard {
                    AppListRow(
                        title: LS("account.2fa.trusted"),
                        trailing: .check(preferredMode == .trustedDevice),
                        showsDivider: !phoneNumbers.isEmpty
                    ) {
                        bridge.respond(.requestTrustedDevice)
                    }
                    ForEach(Array(phoneNumbers.enumerated()), id: \.element.id) { index, phone in
                        AppListRow(
                            title: LS("account.2fa.sms.to")
                                .replacingOccurrences(of: "%@", with: phone.number),
                            trailing: .check(preferredMode == .sms && index == 0),
                            showsDivider: true
                        ) {
                            bridge.respond(.requestSMS(phoneID: phone.id))
                        }
                        AppListRow(
                            title: LS("account.2fa.voice.to")
                                .replacingOccurrences(of: "%@", with: phone.number),
                            trailing: .check(preferredMode == .voice && index == 0),
                            showsDivider: index < phoneNumbers.count - 1
                        ) {
                            bridge.respond(.requestVoice(phoneID: phone.id))
                        }
                    }
                }
            case .trustedDevice:
                codeEntry(detail: LS("account.2fa.code.detail.trusted"))
            case .sms(let phoneNumbers, let activeID, _):
                codeEntry(detail: LS("account.2fa.code.detail.sms"))
                phoneSwitchRows(phoneNumbers: phoneNumbers, activeID: activeID, isVoice: false)
            case .voice(let phoneNumbers, let activeID, _):
                codeEntry(detail: LS("account.2fa.code.detail.voice"))
                phoneSwitchRows(phoneNumbers: phoneNumbers, activeID: activeID, isVoice: true)
            }
        }
    }

    private func codeEntry(detail: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(detail)
                .font(AppFont.secondary())
                .foregroundStyle(AppColors.secondaryLabel)
            AppGroupCard {
                TextField(LS("account.2fa.code.placeholder"), text: $code)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
            }
            Button {
                let submitted = code.trimmingCharacters(in: .whitespacesAndNewlines)
                code = ""
                bridge.respond(.verificationCode(submitted))
            } label: {
                HStack {
                    Spacer()
                    Text(LS("account.2fa.submit"))
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                }
                .frame(minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    /// 短信 / 语音之间切换或换号码重发。
    private func phoneSwitchRows(
        phoneNumbers: [AccountTrustedPhoneNumber],
        activeID: String,
        isVoice: Bool
    ) -> some View {
        AppGroupCard {
            ForEach(Array(phoneNumbers.enumerated()), id: \.element.id) { index, phone in
                AppListRow(
                    title: LS(isVoice ? "account.2fa.sms.to" : "account.2fa.voice.to")
                        .replacingOccurrences(of: "%@", with: phone.number),
                    style: .link,
                    trailing: .none,
                    showsDivider: index < phoneNumbers.count - 1
                ) {
                    code = ""
                    if isVoice {
                        bridge.respond(.requestSMS(phoneID: phone.id))
                    } else {
                        bridge.respond(.requestVoice(phoneID: phone.id))
                    }
                }
            }
            if phoneNumbers.isEmpty {
                AppListRow(
                    title: LS(isVoice ? "account.2fa.resend.voice" : "account.2fa.resend.sms"),
                    style: .link,
                    trailing: .none
                ) {
                    code = ""
                    if isVoice {
                        bridge.respond(.requestVoice(phoneID: activeID))
                    } else {
                        bridge.respond(.requestSMS(phoneID: activeID))
                    }
                }
            }
        }
    }

    // MARK: - 动作

    private func startSignIn() {
        errorMessage = nil
        isSigningIn = true
        let submittedPassword = password
        password = ""
        signInTask = Task { @MainActor in
            let success = await viewModel.signIn(
                appleID: appleID,
                password: submittedPassword
            )
            isSigningIn = false
            if success {
                onSignedIn()
                dismiss()
            } else {
                errorMessage = viewModel.errorMessage
                viewModel.errorMessage = nil
            }
        }
    }

    private func cancelAndDismiss() {
        // 先以 .cancel 恢复挂起的 2FA 等待，登录流程明确报错结束；
        // 再取消任务并关 sheet，不留挂死状态。
        bridge.cancelPending()
        signInTask?.cancel()
        dismiss()
    }
}

// MARK: - PlainPasswordField（关智能标点的密码框，P8-008）
//
// UITextField 包装：自动大写/自动纠正/拼写检查/智能引号/
// 智能破折号/智能插入删除全关（与 SideStore
// AuthenticationViewController.swift 密码框同设置），避免系统
// 把密码里的引号、连字符等悄悄替换导致登录失败。SwiftUI
// SecureField 没有 smartQuotes/smartDashes/smartInsertDelete
// 对应修饰符，故必须走 UIKit。

private struct PlainPasswordField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let isEnabled: Bool

    final class Coordinator: NSObject, UITextFieldDelegate {
        var textBinding: Binding<String>

        init(text: Binding<String>) {
            textBinding = text
        }

        @objc func editingChanged(_ field: UITextField) {
            textBinding.wrappedValue = field.text ?? ""
        }

        func textFieldDidEndEditing(_ field: UITextField) {
            // 自动填充等路径可能不发 editingChanged，失焦时再同步一次。
            textBinding.wrappedValue = field.text ?? ""
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            field.resignFirstResponder()
            return true
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.isSecureTextEntry = true
        field.textContentType = .password
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.borderStyle = .none
        field.backgroundColor = .clear
        field.font = .preferredFont(forTextStyle: .body)
        field.textColor = .label
        field.delegate = context.coordinator
        field.addTarget(
            context.coordinator,
            action: #selector(Coordinator.editingChanged(_:)),
            for: .editingChanged
        )
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.textBinding = $text
        if field.text != text {
            field.text = text
        }
        field.placeholder = placeholder
        field.isEnabled = isEnabled
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: UITextField,
        context: Context
    ) -> CGSize? {
        CGSize(
            width: proposal.width ?? uiView.intrinsicContentSize.width,
            height: 44
        )
    }
}

// MARK: - AccountSectionView（账户页主体，Wave 1b）
//
// AccountViewModel 快照驱动：未登录显示登录行（会话过期先提示需
// 重新登录）；已登录显示名称 + 邮箱 + 团队名 / ID + 证书数，
// 多团队可切换，退出登录走确认框。错误以 alert 明确呈现。

struct AccountSectionView: View {
    @ObservedObject var viewModel: AccountViewModel
    let certCount: Int?
    let onSignedIn: () -> Void

    @State private var showSignIn = false
    @State private var showSignOutConfirm = false
    /// 进行中的账户动作（行内 spinner，P8-013）：
    /// switch:<团队ID> / signOut。
    @State private var busyAction: String?

    var body: some View {
        Group {
            if viewModel.snapshot.isSignedIn {
                signedInContent(snapshot: viewModel.snapshot)
            } else {
                signedOutContent(snapshot: viewModel.snapshot)
            }
        }
        .appSheet(isPresented: $showSignIn) {
            AccountSignInSheet(viewModel: viewModel, onSignedIn: onSignedIn)
        }
        .appConfirmationDialog(
            title: LS("cat.account.signout.confirm.title"),
            isPresented: $showSignOutConfirm,
            message: LS("cat.account.signout.confirm.message"),
            actions: [
                AppAlertAction(title: LS("cat.account.signout"), role: .destructive) {
                    Task {
                        busyAction = "signOut"
                        await viewModel.signOut()
                        busyAction = nil
                    }
                },
                AppAlertAction(title: LS("common.cancel"), role: .cancel),
            ]
        )
        .appAlert(
            title: LS("account.signin.error.title"),
            isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            ),
            message: viewModel.errorMessage
        )
    }

    private func signedInContent(snapshot: SigningCenterSnapshot) -> some View {
        Group {
            AppGroupCard {
                AppListRow(
                    title: LS("cat.account.name"),
                    style: .keyValue,
                    trailing: .value(snapshot.accountName ?? "—"),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.account.email"),
                    style: .keyValue,
                    trailing: .value(snapshot.accountEmail ?? "—"),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.account.team.name"),
                    style: .keyValue,
                    trailing: .value(snapshot.teamName ?? "—"),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.account.team"),
                    style: .keyValue,
                    trailing: .value(snapshot.teamIdentifier ?? "—"),
                    showsDivider: certCount != nil
                )
                if let certCount {
                    AppListRow(
                        title: LS("cat.account.certificates"),
                        style: .keyValue,
                        trailing: .value(LS("cert.list.count").replacingOccurrences(of: "%lld", with: "\(certCount)"))
                    )
                }
            }
            if snapshot.teams.count > 1 {
                AppSectionTitle(LS("cat.account.switch.team"))
                AppGroupCard {
                    ForEach(Array(snapshot.teams.enumerated()), id: \.element.id) { index, team in
                        AppListRow(
                            title: team.name,
                            subtitle: team.isFree
                                ? "\(team.identifier) · \(LS("cat.account.team.free"))"
                                : team.identifier,
                            trailing: .check(team.identifier == snapshot.teamIdentifier),
                            isDisabled: busyAction != nil,
                            isBusy: busyAction == "switch:\(team.identifier)",
                            showsDivider: index < snapshot.teams.count - 1
                        ) {
                            Task {
                                busyAction = "switch:\(team.identifier)"
                                await viewModel.switchTeam(teamIdentifier: team.identifier)
                                busyAction = nil
                            }
                        }
                    }
                }
            }
            AppGroupCard {
                AppListRow(
                    title: LS("cat.account.signout"),
                    style: .danger,
                    trailing: .none,
                    isDisabled: busyAction != nil,
                    isBusy: busyAction == "signOut"
                ) {
                    showSignOutConfirm = true
                }
            }
            .padding(.top, 12)
        }
    }

    private func signedOutContent(snapshot: SigningCenterSnapshot) -> some View {
        Group {
            if snapshot.needsVerification {
                AppFootnote(LS("cat.account.expired.detail"))
            }
            AppGroupCard {
                AppListRow(title: LS("cat.account.signin"), style: .link, trailing: .chevron) {
                    showSignIn = true
                }
            }
            .padding(.top, snapshot.needsVerification ? 12 : 0)
            if let certCount {
                AppGroupCard {
                    AppListRow(
                        title: LS("cat.account.certificates"),
                        style: .keyValue,
                        trailing: .value(LS("cert.list.count").replacingOccurrences(of: "%lld", with: "\(certCount)"))
                    )
                }
                .padding(.top, 12)
            }
        }
    }
}
