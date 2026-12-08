// JITServiceImpl.swift — LiveStore Phase 3 Wave 4：JIT 服务实现。
//
// 逐字对应 base（5620f55 / bba2709）的 JIT 启用流
// （`LCUtilsExtensions.askForJIT` 与 `LCBootstrap.checkJITEnabled`），
// 只做边界适配：
// - JIT 状态检查走 C helper `LiveStoreJITEnabled()`（`Runtime/JITCheck.c`，
//   csops + CS_DEBUGGED，与 base 完全一致的判定）；`LCIgnoreJITOnLaunch`
//   在 Swift 侧先判断。
// - 启用流按配置的 `LCJITEnablerType`（App Group suite）走，不按调用方
//   传的 `JITTool` 重新选型；调用方传的 tool 只做一致性校验。
// - TrollStore：宿主旁存在 `_TrollStore` 目录时直接放行（与 base 相同）。
//
// D-10 衍生决定：base 的 `.SideStore`（4）方式——打开
// `sidestore://enable-jit` 让内置 SideStore 应用启用 JIT——在新架构中
// 取消（新 App 没有内置 SideStore 应用可跳转）。配置值仍为 4 时抛明确
// 错误，请用户在设置里改选其他方式；Phase 3 完成报告里请用户确认。
// `.StikJITLC` / `.StosDebugLC`（Wave L L3 block (f) 已落地）：按 URL
// scheme 在客人里找 StikDebug / StosDebug 工具客人（须为共享应用，
// 与 base 相同），在本 App 自己的 LiveProcess 多任务舞台里启动它，
// 经 `launchAppUrlScheme` 键把 enable-jit URL 交给它打开。统一 App
// 只有一个实例，绝不拼 base 的 `<freeScheme>://open-url?url=…`
// 跳转到另一个 LiveContainer。
//
// 已知缺口（Wave L / Phase 7 时补，不静默）：
// - StikJIT 的 `script-data` 与 StosDebug 的 `appName`：协议方法只有
//   bundleID，取不到 guest 记录的 `jitLaunchScriptJs` 与显示名；
//   本波 script 省略（base 里可选），appName 暂用 bundleID 代替。
// - `.builtIn`（内置 debugserver JIT）需要回环网络，Phase 4 落地。
// - 启用成功只表示“启用请求已发出”（服务器已联系 / 工具已打开），
//   与 base 的 `askForJIT` 语义相同；JIT 是否真正生效由下次
//   `jitStatus` 的 `isEnabled` 判断。
import Foundation
import UIKit

/// JIT 启用方式；raw 值与 base `LCJITEnablerType` 完全一致。
public enum JITEnabler: Int, Sendable, CaseIterable {
    case sideJITServer = 0
    case stikJIT = 1
    case jitStreamerEBLegacy = 2
    case stikJITLC = 3
    /// 已取消（D-10 衍生）：新架构无内置 SideStore 应用可跳转。
    case sideStore = 4
    case stosDebug = 5
    case stosDebugLC = 6

    /// 显示名，与 base `JITEnablerType.displayName` 一致（`.sideStore` 除外）。
    public var displayName: String {
        switch self {
        case .sideJITServer: return "SideJITServer/JITStreamer 2.0"
        case .stikJIT: return "StikDebug"
        case .jitStreamerEBLegacy: return "JitStreamer-EB (Relaunch)"
        case .stikJITLC: return "StikDebug (Another LiveStore/Multitask)"
        case .sideStore: return "LiveStore"
        case .stosDebug: return "StosDebug"
        case .stosDebugLC: return "StosDebug (Another LiveStore/Multitask)"
        }
    }

    /// 对应的 `JITTool` 形态；`.sideStore` 无对应形态（已取消）。
    public var tool: JITTool? {
        switch self {
        case .sideJITServer, .jitStreamerEBLegacy: return .remoteServer
        case .stikJIT, .stikJITLC, .stosDebug, .stosDebugLC: return .onDevice
        case .sideStore: return nil
        }
    }
}

/// JitStreamer-EB 的 `/mount` 响应（base `Shared.JITStreamerEBMountResponse`）。
private struct JITStreamerEBMountResponse: Codable {
    let ok: Bool
    let mounting: Bool
    let error: String?
}

/// JIT 服务实现。见文件头注释：启用流逐字对应 base `askForJIT`。
public final class JITServiceImpl: JITService, @unchecked Sendable {

    /// 工具客人启动接线点（L3 block (f)）：把工具客人（bundleID）在
    /// 多任务舞台里启动，并经 `launchAppUrlScheme` 递 enable-jit URL。
    /// DI 接 `MultitaskServiceImpl.openAppOnStage(bundleID:launchURLScheme:)`；
    /// 注入只为测试（记录启动的工具与 URL），不改变启用逻辑。
    public typealias ToolGuestLauncher = @Sendable (_ toolBundleID: String, _ enableJITURLString: String) async throws -> Void

    private let configuration: Configuration
    private let paths: RuntimePaths
    private let session: URLSession
    /// 打开 URL 的接线点；默认走 `UIApplication.shared.open`。
    /// 注入只为测试（记录打开的 URL、模拟工具未安装），不改变启用逻辑。
    private let openURL: @Sendable (URL) async -> Bool
    private let toolGuestLauncher: ToolGuestLauncher?

    public init(
        configuration: Configuration,
        paths: RuntimePaths = .standard,
        session: URLSession = .shared,
        openURL: (@Sendable (URL) async -> Bool)? = nil,
        toolGuestLauncher: ToolGuestLauncher? = nil
    ) {
        self.configuration = configuration
        self.paths = paths
        self.session = session
        self.openURL = openURL ?? Self.openWithSharedApplication
        self.toolGuestLauncher = toolGuestLauncher
    }

    @MainActor
    private static func openWithSharedApplication(_ url: URL) async -> Bool {
        await UIApplication.shared.open(url)
    }

    // MARK: - JITService

    public func enableJIT(bundleID: String, tool: JITTool) async throws {
        // TrollStore 安装：与 base 相同，直接放行，无需 JIT。
        if isTrollStoreInstalled() {
            return
        }
        let enabler = try configuredEnabler()
        guard enabler != .sideStore else {
            throw AppError.validation(reason: LocalizedText.string("jit.error.sideStoreMethodRemoved"))
        }
        switch tool {
        case .unspecified:
            break
        case .disabled:
            throw AppError.validation(reason: LocalizedText.string("jit.error.disabled"))
        case .builtIn:
            throw AppError.runtime(reason: LocalizedText.string("jit.error.builtInNeedsLoopback"))
        default:
            guard let mapped = enabler.tool, mapped == tool else {
                throw AppError.validation(reason: LocalizedText.string("jit.error.methodMismatch", tool.rawValue, enabler.displayName))
            }
        }
        switch enabler {
        case .sideJITServer:
            try await enableViaSideJITServer()
        case .jitStreamerEBLegacy:
            try await enableViaJITStreamerEB()
        case .stikJIT:
            try await openOrThrow(urlString: stikJITURLString(), notInstalled: LocalizedText.string("jit.error.toolNotInstalled", "StikDebug"))
        case .stosDebug:
            try await openOrThrow(urlString: stosDebugURLString(bundleID: bundleID), notInstalled: LocalizedText.string("jit.error.toolNotInstalled", "StosDebug"))
        case .stikJITLC:
            try await enableViaToolGuest(scheme: "stikjit", toolName: "StikDebug", enableJITURLString: stikJITURLString())
        case .stosDebugLC:
            try await enableViaToolGuest(scheme: "stosdebug", toolName: "StosDebug", enableJITURLString: stosDebugURLString(bundleID: bundleID))
        case .sideStore:
            throw AppError.validation(reason: LocalizedText.string("jit.error.sideStoreMethodRemoved"))
        }
    }

    public func jitStatus(bundleID: String) async throws -> JITStatus {
        let isEnabled: Bool
        if configuration.lcIgnoreJITOnLaunch {
            isEnabled = false
        } else {
            isEnabled = LiveStoreJITEnabled()
        }
        let enabler = try configuredEnabler()
        let tool = enabler.tool ?? .unspecified
        let serverAddress: String? = (tool == .remoteServer && !configuration.lcSideJITServerAddress.isEmpty)
            ? configuration.lcSideJITServerAddress
            : nil
        return JITStatus(isEnabled: isEnabled, tool: tool, serverAddress: serverAddress)
    }

    public func disableJIT(bundleID: String) async throws {
        // JIT 是进程级标志（调试器附加即生效，进程退出即失效），无法按应用
        // 单独关闭；本方法仅为协议占位，不做任何事。调用方（RuntimeService）
        // 只对已知 guest 调用，不对 bundleID 再校验。
        return
    }

    // MARK: - 内部

    private func isTrollStoreInstalled() -> Bool {
        FileManager.default.fileExists(atPath: "\(Bundle.main.bundlePath)/../_TrollStore")
    }

    private func configuredEnabler() throws -> JITEnabler {
        guard let enabler = JITEnabler(rawValue: configuration.lcJITEnablerType) else {
            throw AppError.validation(reason: LocalizedText.string("jit.error.unknownMethod", configuration.lcJITEnablerType))
        }
        return enabler
    }

    private func hostBundleID() throws -> String {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else {
            throw AppError.runtime(reason: LocalizedText.string("jit.error.hostBundleIDUnavailable"))
        }
        return bundleID
    }

    /// SideJITServer：GET `<地址>/<UDID>/<宿主 Bundle ID>`（与 base 相同）。
    /// 2xx 即认为请求已发出；响应体仅为服务器提示文本，不作判定。
    private func enableViaSideJITServer() async throws {
        let address = configuration.lcSideJITServerAddress
        let udid = configuration.lcDeviceUDID
        guard !address.isEmpty else {
            throw AppError.validation(reason: LocalizedText.string("jit.error.sideJITServerAddressMissing"))
        }
        guard !udid.isEmpty else {
            throw AppError.validation(reason: LocalizedText.string("jit.error.udidMissing"))
        }
        let urlString = "\(address)/\(udid)/\(try hostBundleID())"
        guard let url = URL(string: urlString) else {
            throw AppError.validation(reason: LocalizedText.string("jit.error.invalidAddress", "SideJITServer", address))
        }
        let (_, response) = try await session.data(from: url)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw AppError.network(reason: LocalizedText.string("jit.error.sideJITServerBadStatus"))
        }
    }

    /// JitStreamer-EB：GET `<地址>/mount`，按挂载状态打开对应页面（与 base 相同）。
    private func enableViaJITStreamerEB() async throws {
        let address = configuration.lcSideJITServerAddress.isEmpty
            ? "http://[fd00::]:9172"
            : configuration.lcSideJITServerAddress
        guard let mountURL = URL(string: "\(address)/mount") else {
            throw AppError.validation(reason: LocalizedText.string("jit.error.invalidAddress", "JitStreamer-EB", address))
        }
        let (data, _) = try await session.data(from: mountURL)
        let mount: JITStreamerEBMountResponse
        do {
            mount = try JSONDecoder().decode(JITStreamerEBMountResponse.self, from: data)
        } catch {
            throw AppError.network(reason: LocalizedText.string("jit.error.jitStreamerResponseUnparsable", error.localizedDescription))
        }
        guard mount.ok else {
            throw AppError.validation(reason: mount.error ?? LocalizedText.string("jit.error.mountDeveloperDiskImageFailed"))
        }
        let page: String
        if mount.mounting {
            page = "\(address)/mount_status"
        } else {
            page = "\(address)/launch_app/\(try hostBundleID())"
        }
        guard let url = URL(string: page) else {
            throw AppError.validation(reason: LocalizedText.string("jit.error.invalidAddress", "JitStreamer-EB", address))
        }
        guard await openURL(url) else {
            throw AppError.runtime(reason: LocalizedText.string("jit.error.browserOpenFailed"))
        }
    }

    private func stikJITURLString() -> String {
        // base：`stikjit://enable-jit?bundle-id=<宿主 Bundle ID>[&script-data=...]`；
        // script 来自 guest 记录，协议方法取不到，本波省略（base 里可选）。
        "stikjit://enable-jit?bundle-id=\(Bundle.main.bundleIdentifier ?? "")"
    }

    private func stosDebugURLString(bundleID: String) -> String {
        // base：`stosdebug://enableJIT?bundleId=<宿主 Bundle ID>&appName=<应用名>`；
        // 应用名取不到 guest 记录，本波暂用 bundleID 代替（见文件头已知缺口）。
        let host = Bundle.main.bundleIdentifier ?? ""
        let appName = bundleID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? bundleID
        return "stosdebug://enableJIT?bundleId=\(host)&appName=\(appName)"
    }

    /// StikDebug / StosDebug 的 LC 变体（base `askForJIT` 的
    /// `.StikJITLC` / `.StosDebugLC` 分支，统一 App 适配）：按 URL
    /// scheme 在客人里找工具客人，须为共享应用（与 base 相同文案），
    /// 然后在本 App 自己的多任务舞台里启动它，经
    /// `launchAppUrlScheme` 把 enable-jit URL 交给它。base 是把 URL
    /// base64 后经 `<freeScheme>://open-url` 跳到另一个
    /// LiveContainer；统一 App 只有一个实例，不拼那种跳转。
    private func enableViaToolGuest(scheme: String, toolName: String, enableJITURLString: String) async throws {
        guard let toolGuest = GuestAppRecord.scanAll(paths: paths)
            .first(where: { $0.urlSchemes.contains(scheme) }) else {
            throw AppError.validation(reason: LocalizedText.string("jit.error.toolNotInContainer", toolName))
        }
        guard toolGuest.isShared else {
            throw AppError.validation(reason: LocalizedText.string("jit.error.toolNotShared", toolName))
        }
        guard let toolGuestLauncher else {
            throw AppError.runtime(reason: LocalizedText.string("jit.error.stageNotWired", toolName))
        }
        try await toolGuestLauncher(toolGuest.id, enableJITURLString)
    }

    private func openOrThrow(urlString: String, notInstalled: String) async throws {
        guard let url = URL(string: urlString) else {
            throw AppError.validation(reason: LocalizedText.string("jit.error.toolLinkInvalid", urlString))
        }
        guard await openURL(url) else {
            throw AppError.validation(reason: notInstalled)
        }
    }
}
