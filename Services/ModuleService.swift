// ModuleService.swift — 全局模块（Tweaks）管理服务
//
// 核查结论（2026-12-10）：模块后端原本就有、只是首页没接线——
// 全局 Tweaks 文件夹（私有 `RuntimePaths.tweakPath` + 共享
// `lcGroupTweakPath`，客人启动时经 LC_GLOBAL_TWEAKS_FOLDER
// 加载）、导入（开发者设置 CategoryDetailView.importModule，
// 拷到 tweakPath 根目录）、签名（TweakSigner.signTweaks，客人
// 启动 signGuest 时签客人文件夹 + 全局根目录，文件签名经
// GuestSigningBridge）。缺的是模块管理 UI 与列表 / 删除 /
// 已签名判定，本服务补齐这层，签名仍走既有 TweakSigner，
// 不另写第二套签名逻辑。
//
// 列表口径与 TweakSigner 一致：只看两个全局根目录的顶层
// `.dylib` 文件与 `.framework` 目录（含 `.disabled` 变体），
// 不进客人 tweak 子文件夹；符号链接（TweakLoader.dylib）与
// 宿主内部保活模块 CZFKeepAlive.dylib 不列出（后者由
// CZFHostKeepAlive 部署 / 回收，用户删除只会下次启动重现）。
// 已签名判定用与 TweakSigner 决定是否重签同一函数
// `checkCodeSignature`（真实 Mach-O 签名有效性），不做
// 存在性假标记。

import Foundation

/// 全局模块列表行（只读展示模型）。
public struct ModuleEntry: Identifiable, Equatable, Sendable {
    /// 文件路径（唯一标识；同名模块可分别存在于私有 / 共享根）。
    public var id: String { url.path }
    /// 模块文件（.dylib）或目录（.framework）URL。
    public let url: URL
    /// 显示名称（文件名，含 .disabled 后缀时原样显示）。
    public let name: String
    /// 大小（字节；.framework 为目录内文件总和）。
    public let sizeBytes: Int64
    /// 是否已签名（checkCodeSignature 真实判定；
    /// .framework 判定其可执行文件）。
    public let isSigned: Bool
    /// 是否位于共享（App Group）Tweaks 根目录。
    public let isShared: Bool
    /// 是否为 .disabled 禁用变体（不加载）。
    public let isDisabled: Bool
}

/// 模块服务错误（文案为英文键，待补 xcstrings）。
public enum ModuleServiceError: LocalizedError, Sendable {
    case unsupportedFile(String)
    case signingBridgeNotWired

    public var errorDescription: String? {
        switch self {
        case .unsupportedFile(let name):
            return String(
                format: String(localized: "“%@” is not a module file. Import a .dylib file."),
                name
            )
        case .signingBridgeNotWired:
            return String(localized: "The signing service is not ready yet. Try again after restarting LiveStore.")
        }
    }
}

/// 全局模块列表 / 导入 / 删除 / 签名。
public enum ModuleService {

    /// 宿主内部模块，不进用户列表（见文件头）。
    private static let internalModuleNames: Set<String> = [
        "CZFKeepAlive.dylib",
        "TweakLoader.dylib",
    ]

    /// 两个全局 Tweaks 根目录（私有在前、共享在后）；
    /// App Group 不可达时共享根回退到 Documents，与私有根
    /// 同路径，去重后只剩一个。
    static func roots(paths: RuntimePaths) -> [(url: URL, isShared: Bool)] {
        var seen: Set<String> = []
        var result: [(url: URL, isShared: Bool)] = []
        for root in [(paths.tweakPath, false), (paths.lcGroupTweakPath, true)] {
            let key = root.0.standardizedFileURL.path
            if seen.insert(key).inserted {
                result.append((url: root.0, isShared: root.1))
            }
        }
        return result
    }

    /// 扫描全局模块（按名称排序；根目录不存在视为空，
    /// 不抛错——首次使用尚未建目录是正常状态）。
    public static func listModules(
        paths: RuntimePaths = .standard
    ) -> [ModuleEntry] {
        let fm = FileManager.default
        var entries: [ModuleEntry] = []
        for root in roots(paths: paths) {
            let fileURLs = (try? fm.contentsOfDirectory(
                at: root.url,
                includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for fileURL in fileURLs {
                guard let entry = entry(
                    for: fileURL, isShared: root.isShared, fileManager: fm
                ) else { continue }
                entries.append(entry)
            }
        }
        return entries.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private static func entry(
        for fileURL: URL,
        isShared: Bool,
        fileManager fm: FileManager
    ) -> ModuleEntry? {
        let name = fileURL.lastPathComponent
        if internalModuleNames.contains(name) { return nil }
        let isDisabled = name.hasSuffix(".disabled")
        let baseName = isDisabled
            ? String(name.dropLast(".disabled".count))
            : name
        let attributes = try? fm.attributesOfItem(atPath: fileURL.path)
        let fileType = attributes?[.type] as? FileAttributeType
        // 与 TweakSigner 同口径：只认普通文件与目录，
        // 符号链接（TweakLoader）跳过。
        guard fileType == .typeRegular || fileType == .typeDirectory
        else { return nil }

        let signableURL: URL
        let sizeBytes: Int64
        if fileType == .typeDirectory {
            guard baseName.hasSuffix(".framework"),
                  let executableURL = Bundle(url: fileURL)?.executableURL
            else { return nil }
            signableURL = executableURL.absoluteURL.standardizedFileURL
            sizeBytes = directorySize(at: fileURL, fileManager: fm)
        } else {
            guard baseName.hasSuffix(".dylib") else { return nil }
            signableURL = fileURL
            sizeBytes = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        }
        return ModuleEntry(
            url: fileURL,
            name: name,
            sizeBytes: sizeBytes,
            isSigned: checkCodeSignature(
                (signableURL.path as NSString).utf8String
            ),
            isShared: isShared,
            isDisabled: isDisabled
        )
    }

    private static func directorySize(
        at url: URL, fileManager fm: FileManager
    ) -> Int64 {
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(
                forKeys: [.fileSizeKey, .isRegularFileKey]
            )
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    /// 导入模块文件到私有 Tweaks 根目录（与开发者设置
    /// importModule 同目的地；同名覆盖）。只接受 .dylib
    /// （含 .dylib.disabled），其余如实抛错不静默吞掉。
    /// 返回导入后的文件名。
    @discardableResult
    public static func importModule(
        from url: URL,
        paths: RuntimePaths = .standard
    ) throws -> String {
        let name = url.lastPathComponent
        let baseName = name.hasSuffix(".disabled")
            ? String(name.dropLast(".disabled".count))
            : name
        guard baseName.hasSuffix(".dylib") else {
            throw ModuleServiceError.unsupportedFile(name)
        }
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        try fm.createDirectory(
            at: paths.tweakPath, withIntermediateDirectories: true
        )
        let destination = paths.tweakPath.appendingPathComponent(name)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.copyItem(at: url, to: destination)
        return name
    }

    /// 删除模块文件 / .framework 目录。
    public static func deleteModule(_ entry: ModuleEntry) throws {
        try FileManager.default.removeItem(at: entry.url)
    }

    /// 签名结果汇总（两个根目录合并）。
    public struct SignOutcome: Equatable, Sendable {
        /// 实际签名的文件数（TweakSigner 计数，含内部模块）。
        public let signedCount: Int
        /// 是否因无证书被跳过（TweakSigner 证书门）。
        public let skippedNoCertificate: Bool
        /// 两个根目录均无可签文件。
        public let noFiles: Bool
    }

    /// 签名全部全局模块：对两个根目录各跑一次既有
    /// TweakSigner.signTweaks（force 重签，确保换证书后
    /// 旧签名也被当前证书覆盖；客人 tweak 子文件夹不在
    /// 顶层扫描内，不受影响）。文件签名经
    /// GuestSigningBridge，与客人启动签名同路径。
    public static func signModules(
        paths: RuntimePaths = .standard
    ) async throws -> SignOutcome {
        let fm = FileManager.default
        var signedCount = 0
        var skippedNoCertificate = false
        var sawFiles = false
        for root in roots(paths: paths) {
            // signTweaks 对不存在的目录抛错（base 行为）；
            // 全局根目录首次使用可能未建，先建好再签，
            // 空目录返回 .noFiles 如实反馈。
            try fm.createDirectory(
                at: root.url, withIntermediateDirectories: true
            )
            let outcome = try await TweakSigner.signTweaks(
                tweakFolderURL: root.url,
                force: true,
                fileSigner: bridgeFileSigner
            )
            switch outcome {
            case .signed(let count):
                signedCount += count
                sawFiles = true
            case .alreadySigned:
                sawFiles = true
            case .noFiles, .skippedFolderMissing:
                break
            case .skippedNoCertificate:
                skippedNoCertificate = true
            }
        }
        return SignOutcome(
            signedCount: signedCount,
            skippedNoCertificate: skippedNoCertificate,
            noFiles: !sawFiles && !skippedNoCertificate
        )
    }

    /// TweakSigner 文件签名闭包（GuestSigningBridge，
    /// 与 RuntimeServiceImpl.bridgeFileSigner 同实现；
    /// 桥未接线时如实抛错，不假装已签名）。
    private static func bridgeFileSigner(fileURLs: [URL]) async throws {
        guard let bridge = GuestSigningBridge.shared else {
            throw ModuleServiceError.signingBridgeNotWired
        }
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, Error>) in
            bridge.signFiles(at: fileURLs) { success, error in
                if success || error == nil {
                    continuation.resume()
                } else {
                    continuation.resume(
                        throwing: error
                            ?? ModuleServiceError.signingBridgeNotWired
                    )
                }
            }
        }
    }
}
