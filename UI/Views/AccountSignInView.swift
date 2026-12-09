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
    /// 密码明文显示开关（P8-008 可验证手段）：默认隐藏，只影响
    /// 本地字段呈现，不记录、不上传、不打日志。
    @State private var isPasswordVisible = false
    /// 字段直读把手：提交时以 UITextField.text 为准（与
    /// SideStore validate() 直读字段同语义），不只信 binding，
    /// 自动填充等漏发 editingChanged 时也不提交旧值。
    @State private var appleIDFieldHandle = PlainFieldHandle()
    @State private var passwordFieldHandle = PlainFieldHandle()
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
                // Apple ID 与密码都用 UIKit PlainField（P8-008）：
                // SwiftUI TextField/SecureField 无智能标点开关，
                // 智能引号/破折号/插入删除会悄悄改字符；两框同设置
                // （关自动大写/纠正/拼写/智能标点），与 SideStore
                // AuthenticationViewController 两框逐项对齐。
                PlainField(
                    placeholder: LS("account.signin.appleid"),
                    text: $appleID,
                    isEnabled: !isSigningIn,
                    isSecureEntry: false,
                    keyboardType: .emailAddress,
                    textContentType: .username,
                    returnKeyType: .next,
                    handle: appleIDFieldHandle,
                    onReturn: { passwordFieldHandle.focus() }
                )
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                Divider().padding(.leading, 14)
                HStack(spacing: 8) {
                    PlainField(
                        placeholder: LS("account.signin.password"),
                        text: $password,
                        isEnabled: !isSigningIn,
                        isSecureEntry: SignInFieldLogic.isSecureEntry(
                            isPasswordVisible: isPasswordVisible
                        ),
                        keyboardType: .default,
                        textContentType: .password,
                        returnKeyType: .go,
                        handle: passwordFieldHandle,
                        onReturn: {
                            let fieldPassword = passwordFieldHandle.currentText
                                ?? password
                            if !isSigningIn, !appleID.isEmpty,
                               !fieldPassword.isEmpty
                            {
                                startSignIn()
                            }
                        }
                    )
                    Button {
                        isPasswordVisible.toggle()
                    } label: {
                        Image(systemName: isPasswordVisible ? "eye.slash" : "eye")
                            .foregroundStyle(AppColors.secondaryLabel)
                            .frame(width: 36, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isSigningIn)
                    .accessibilityLabel(
                        isPasswordVisible
                            ? SignInFieldLogic.localizedOrFallback(
                                key: "account.signin.password.hide",
                                localized: LS("account.signin.password.hide"),
                                fallback: "Hide password"
                            )
                            : SignInFieldLogic.localizedOrFallback(
                                key: "account.signin.password.show",
                                localized: LS("account.signin.password.show"),
                                fallback: "Show password"
                            )
                    )
                }
                .padding(.leading, 14)
                .padding(.trailing, 6)
                .frame(minHeight: 44)
            }
            if !password.isEmpty {
                // 字符数提示（P8-008）：当前字段字符数（含首尾
                // 空白），提交时首尾空白会被去掉，错误提示里的
                // 提交长度与此不一致即说明混入了空白。只显示
                // 长度，不记录内容。
                Text(
                    SignInFieldLogic.passwordLengthHint(
                        characterCount: SignInFieldLogic.characterCount(of: password),
                        template: LS("account.signin.password.length")
                    )
                )
                .font(AppFont.small())
                .foregroundStyle(AppColors.secondaryLabel)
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
        // 提交直读字段（P8-008，与 SideStore validate() 同语义）：
        // 自动填充 / 组合输入等路径可能漏发 editingChanged，
        // binding 可能是旧值；字段 text 才是用户看到的那串。
        let submittedAppleID = appleIDFieldHandle.currentText ?? appleID
        let submittedPassword = passwordFieldHandle.currentText ?? password
        appleID = submittedAppleID
        // 本次真正进 SRP 的长度（去首尾空白后，与
        // AccountSessionService 同一规范化函数）；只留长度，
        // 失败时附在错误后供核对，内容不记录不打日志。
        let submittedPasswordLength = SignInFieldLogic.characterCount(
            of: AccountSessionService.normalizedPassword(submittedPassword)
        )
        isSigningIn = true
        isPasswordVisible = false
        password = ""
        passwordFieldHandle.resignFocus()
        appleIDFieldHandle.resignFocus()
        signInTask = Task { @MainActor in
            let success = await viewModel.signIn(
                appleID: submittedAppleID,
                password: submittedPassword
            )
            isSigningIn = false
            if success {
                onSignedIn()
                dismiss()
            } else {
                errorMessage = viewModel.errorMessage.map {
                    SignInFieldLogic.errorMessage(
                        $0,
                        submittedPasswordLength: submittedPasswordLength,
                        template: LS("account.signin.error.passwordLength")
                    )
                }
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

// MARK: - PlainField（关智能标点的输入框，P8-008）
//
// UITextField 包装：自动大写/自动纠正/拼写检查/智能引号/
// 智能破折号/智能插入删除全关（与 SideStore
// AuthenticationViewController.swift 两框同设置），避免系统把
// 引号、连字符等悄悄替换。SwiftUI TextField/SecureField 没有
// smartQuotes/smartDashes/smartInsertDelete 对应修饰符，故
// Apple ID 与密码都走 UIKit。
//
// 同步方向（P8-008 深查）：旧实现 updateUIView 无条件
// `if field.text != text { field.text = text }`——组合输入
// （marked text）期间或 binding 落后于字段（自动填充漏发
// editingChanged）时，会把字段回写成旧值，截断/吞掉字符。
// 现在按 PlainFieldSync 决策：字段领先就拉回 binding，
// 只有外部改动（清空/预填）才推入字段，组合输入期间不碰。

/// 字段直读把手：提交时读 UITextField.text（SideStore
/// validate() 同语义），并提供聚焦/失焦。只持有弱引用，
/// 不保存任何输入内容。
final class PlainFieldHandle {
    weak var field: UITextField?

    var currentText: String? {
        field?.text
    }

    func focus() {
        field?.becomeFirstResponder()
    }

    func resignFocus() {
        field?.resignFirstResponder()
    }
}

/// 字段与 binding 的同步决策（纯逻辑，可单测）。
enum PlainFieldSync {
    enum Action: Equatable {
        /// 已一致，或组合输入进行中：什么都不做。
        case none
        /// 外部改动（清空/预填）：把 binding 推入字段。
        case pushToField
        /// 字段领先（漏发 editingChanged 的自动填充/组合提交
        /// 等）：把字段拉回 binding，绝不回写旧值截断。
        case pullFromField
    }

    /// - lastSyncedText: 上一次字段与 binding 确认一致的值。
    ///   binding 仍等于它而字段不同 ⇒ 变化来自字段一侧；
    ///   binding 已偏离它 ⇒ 变化来自外部。
    static func action(
        fieldText: String,
        bindingText: String,
        lastSyncedText: String,
        hasMarkedText: Bool
    ) -> Action {
        guard fieldText != bindingText else { return .none }
        // 组合输入（中文拼音等 marked text）期间改 field.text
        // 会取消组合、吞掉未上屏字符，一律不碰，等上屏事件。
        guard !hasMarkedText else { return .none }
        return bindingText == lastSyncedText ? .pullFromField : .pushToField
    }
}

/// 登录页可验证手段的纯逻辑（P8-008）：显示/隐藏、字符数、
/// 错误附提交长度。只处理长度与开关，绝不记录密码内容。
enum SignInFieldLogic {
    /// 明文显示开关 → 字段是否密文呈现。
    static func isSecureEntry(isPasswordVisible: Bool) -> Bool {
        !isPasswordVisible
    }

    /// 字符数按用户感知字符（grapheme cluster）计：组合字符
    /// （e + U+0301）算 1，与用户数自己密码长度的口径一致。
    static func characterCount(of text: String) -> Int {
        text.count
    }

    /// 切换 isSecureTextEntry 后字段文本若被系统清空/改动，
    /// 返回应恢复的原文；未被改动返回 nil（不无谓回写、
    /// 不动光标）。已知 UIKit 行为：编辑中切换密文呈现
    /// 可能清掉文本，必须保全。
    static func textToRestoreAfterSecureToggle(
        before: String,
        after: String
    ) -> String? {
        after == before ? nil : before
    }

    /// 新 i18n 键补进 xcstrings 前 LS() 回退为 key 本身，
    /// 此时用英文兜底，保证开关无障碍标签可用（补键后走
    /// 本地化文案）。
    static func localizedOrFallback(
        key: String,
        localized: String,
        fallback: String
    ) -> String {
        localized == key ? fallback : localized
    }

    /// 密码长度提示：模板含 %lld 占位符时按模板格式化，
    /// 缺键（模板即 key、无占位符）时用英文兜底模板。
    static func passwordLengthHint(
        characterCount: Int,
        template: String
    ) -> String {
        let format = template.contains("%")
            ? template
            : "Password length: %lld characters"
        return String(format: format, characterCount)
    }

    /// 错误文案附本次提交密码长度（只长度）：模板含占位符
    /// 时按模板（%1$@ 错误、%2$lld 长度）格式化，缺键时
    /// 英文兜底拼接。
    static func errorMessage(
        _ message: String,
        submittedPasswordLength: Int,
        template: String
    ) -> String {
        guard template.contains("%") else {
            return "\(message)\nSubmitted password length: "
                + "\(submittedPasswordLength) characters"
        }
        return String(
            format: template,
            message,
            submittedPasswordLength
        )
    }
}

private struct PlainField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let isEnabled: Bool
    let isSecureEntry: Bool
    let keyboardType: UIKeyboardType
    let textContentType: UITextContentType
    let returnKeyType: UIReturnKeyType
    let handle: PlainFieldHandle
    let onReturn: () -> Void

    final class Coordinator: NSObject, UITextFieldDelegate {
        var textBinding: Binding<String>
        var onReturn: () -> Void
        /// 上一次字段与 binding 确认一致的值（同步方向判据）。
        var lastSyncedText: String
        weak var field: UITextField?

        init(text: Binding<String>, onReturn: @escaping () -> Void) {
            textBinding = text
            self.onReturn = onReturn
            lastSyncedText = text.wrappedValue
            super.init()
            // 第二通道：textDidChangeNotification（SideStore
            // 同款监听），补 editingChanged 漏发的路径。
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(textDidChange(_:)),
                name: UITextField.textDidChangeNotification,
                object: nil
            )
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        @objc func editingChanged(_ field: UITextField) {
            syncFromField(field)
        }

        @objc private func textDidChange(_ notification: Notification) {
            guard let changed = notification.object as? UITextField,
                  changed === field
            else { return }
            syncFromField(changed)
        }

        func textFieldDidEndEditing(_ field: UITextField) {
            // 自动填充等路径可能不发 editingChanged，失焦时再同步一次。
            syncFromField(field)
        }

        func textFieldDidChangeSelection(_ field: UITextField) {
            // 自动填充后用户点一下字段也会走到这里，顺手拉齐；
            // 组合输入期间不碰（syncFromField 内有守卫）。
            syncFromField(field)
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            onReturn()
            return true
        }

        /// 字段 → binding：组合输入期间不拉（marked text 未
        /// 上屏，field.text 含未定稿字符，拉走再回写会吞字）；
        /// 值未变不重复写，避免无谓的 SwiftUI 更新与回写环。
        func syncFromField(_ field: UITextField) {
            guard field.markedTextRange == nil else { return }
            let fieldText = field.text ?? ""
            lastSyncedText = fieldText
            if textBinding.wrappedValue != fieldText {
                textBinding.wrappedValue = fieldText
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onReturn: onReturn)
    }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.isSecureTextEntry = isSecureEntry
        field.textContentType = textContentType
        field.keyboardType = keyboardType
        field.returnKeyType = returnKeyType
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
        // 预填值直接进字段并记为已同步，避免首帧 updateUIView
        // 把空字段误判为「字段领先」拉回覆盖预填（Apple ID）。
        field.text = text
        context.coordinator.lastSyncedText = text
        context.coordinator.field = field
        handle.field = field
        field.addTarget(
            context.coordinator,
            action: #selector(Coordinator.editingChanged(_:)),
            for: .editingChanged
        )
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.textBinding = $text
        coordinator.onReturn = onReturn
        coordinator.field = field
        handle.field = field

        if field.isSecureTextEntry != isSecureEntry {
            // 显示/隐藏切换：保全文本与光标，系统清掉就恢复，
            // 绝不让切换本身改掉一字符（P8-008）。
            let before = field.text ?? ""
            let selection = field.selectedTextRange
            field.isSecureTextEntry = isSecureEntry
            field.font = .preferredFont(forTextStyle: .body)
            if let restore = SignInFieldLogic
                .textToRestoreAfterSecureToggle(
                    before: before,
                    after: field.text ?? ""
                )
            {
                field.text = restore
            }
            if let selection {
                field.selectedTextRange = selection
            }
        }

        switch PlainFieldSync.action(
            fieldText: field.text ?? "",
            bindingText: text,
            lastSyncedText: coordinator.lastSyncedText,
            hasMarkedText: field.markedTextRange != nil
        ) {
        case .none:
            if (field.text ?? "") == text {
                coordinator.lastSyncedText = text
            }
        case .pushToField:
            field.text = text
            coordinator.lastSyncedText = text
        case .pullFromField:
            // 字段领先：异步拉回，避免在 SwiftUI 更新周期内
            // 改 @State；执行时按字段当刻文本再判一次。
            Task { @MainActor in
                coordinator.syncFromField(field)
            }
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
        .onAppear {
            // 每次回到账户页重读证书库计数（证书页删证后
            // 返回也要一致，不留旧计数）。
            Task { await viewModel.refreshCertificateStatus() }
        }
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
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.account.certificates"),
                    style: .keyValue,
                    trailing: .value(
                        viewModel.certificateCount.map {
                            LS("cert.list.count").replacingOccurrences(
                                of: "%lld", with: "\($0)"
                            )
                        } ?? "—"
                    )
                )
            }
            // 0 张 / 无活动证书不静默：明确状态 + 一键重新
            // 加载（与登录自动同步、证书页获取行共用后端）。
            if viewModel.certificateCount == 0
                || viewModel.hasActiveCertificate == false
            {
                AppFootnote(certificateStateText)
            }
            AppGroupCard {
                AppListRow(
                    title: SignInFieldLogic.localizedOrFallback(
                        key: "cat.account.certificates.reload",
                        localized: LS("cat.account.certificates.reload"),
                        fallback: "Reload Certificate"
                    ),
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isSyncingCertificate,
                    isBusy: viewModel.isSyncingCertificate
                ) {
                    Task { await viewModel.reloadCertificate() }
                }
            }
            .padding(.top, 12)
            if let message = viewModel.certificateStatusMessage {
                AppFootnote(message)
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
            if let certCount = viewModel.certificateCount {
                AppGroupCard {
                    AppListRow(
                        title: LS("cat.account.certificates"),
                        style: .keyValue,
                        trailing: .value(LS("cert.list.count").replacingOccurrences(of: "%lld", with: "\(certCount)"))
                    )
                }
                .padding(.top, 12)
                if certCount == 0 || viewModel.hasActiveCertificate == false {
                    AppFootnote(certificateStateText)
                }
            }
        }
    }

    /// 无可用 / 无活动证书时的明确状态文案（不静默 0 张）：
    /// 说明门户已有证书的私钥不在本机、无法直接加载，
    /// 已登录时点重新加载申请新证，未登录时先登录。
    private var certificateStateText: String {
        if viewModel.certificateCount == 0 {
            return SignInFieldLogic.localizedOrFallback(
                key: "cat.account.certificates.none",
                localized: LS("cat.account.certificates.none"),
                fallback: "No certificate on this device. Portal certificates cannot be loaded directly because their private keys are not here; after signing in, Reload Certificate requests a new one for the current team and makes it active."
            )
        }
        return SignInFieldLogic.localizedOrFallback(
            key: "cat.account.certificates.noActive",
            localized: LS("cat.account.certificates.noActive"),
            fallback: "Certificates exist on this device but none is active. Reload Certificate activates a usable one or requests a new one."
        )
    }
}
