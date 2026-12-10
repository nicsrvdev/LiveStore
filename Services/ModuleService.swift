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
// 文件夹沿用原版 LC 约定（LCTweaksView / TweakLoader）：
// 文件夹就是 Tweaks 根目录下的普通子目录，客人
// `LCAppInfo.plist` 的 `LCTweakFolder` 存文件夹名（每客人
// 至多一个，客人长按设置里同一入口），启动时 TweakLoader
// 递归加载该子目录；目录名加 `.disabled` 后缀即禁用。
// 全局模块 = 根目录顶层模块，加载进该根对应的全部客人；
// 文件夹内模块只加载进指定了该文件夹的客人。私有根对应
// 私有客人、共享根对应共享客人（LCBootstrap 按
// isSharedBundle 选根），跨根指定不会被加载，故指定 /
// 移动都限定同根。
//
// 列表口径与 TweakSigner 一致：全局列表只看两个根目录的
// 顶层 `.dylib` 文件与 `.framework` 目录（含 `.disabled`
// 变体）；文件夹列表递归看子目录内模块（与 TweakLoader
// 递归加载同口径）；符号链接（TweakLoader.dylib）与
// 宿主内部保活模块 CZFKeepAlive.dylib 不列出（后者由
// CZFHostKeepAlive 部署 / 回收，用户删除只会下次启动重现）。
// 已签名判定用与 TweakSigner 决定是否重签同一函数
// `checkCodeSignature`（真实 Mach-O 签名有效性），不做
// 存在性假标记。模块页签名逐个模块签 + 签后复查（见
// signModules）：此前整目录批量签走 CodeSignKit entitled
// 形态，签名不报错但 AMFI/library validation 拒绝，复查
// 永远未签名且 UI 报「签名完成 0/1」；底层文件签名已改
// 与客人同一裸签形态（SideSignAdapterImpl.signFiles）。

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
    /// 是否为 .disabled 禁用变体（不加载；位于 .disabled
    /// 子目录内同样记禁用，与 TweakLoader 跳过口径一致）。
    public let isDisabled: Bool
    /// 实际签名的 Mach-O（.dylib 本身 / .framework 可执行文件）。
    public let signableURL: URL
    /// 所属文件夹名；nil 表示根目录全局模块。
    public let folderName: String?
}

/// 模块文件夹（Tweaks 根目录下的子目录，见文件头约定）。
public struct ModuleFolder: Identifiable, Equatable, Sendable {
    /// 文件夹路径（唯一标识；同名文件夹可分别存在于
    /// 私有 / 共享根，互不相干）。
    public var id: String { url.path }
    /// 文件夹 URL（含 .disabled 后缀时为实际目录）。
    public let url: URL
    /// 显示 / 指定用名称（已剥 .disabled 后缀，与客人
    /// `LCTweakFolder` 存的值一致）。
    public let name: String
    /// 是否位于共享（App Group）Tweaks 根目录。
    public let isShared: Bool
    /// 是否为 .disabled 禁用变体（指定了它的客人也不会加载）。
    public let isDisabled: Bool
    /// 文件夹内模块（递归，含禁用变体，按名称排序）。
    public let modules: [ModuleEntry]
}

/// 模块服务错误（文案为英文键，待补 xcstrings）。
public enum ModuleServiceError: LocalizedError, Sendable {
    case unsupportedFile(String)
    case signingBridgeNotWired
    case signingFailed
    case invalidFolderName
    case folderAlreadyExists(String)
    case nameCollision(String)
    case crossRootMove

    public var errorDescription: String? {
        switch self {
        case .unsupportedFile(let name):
            return String(
                format: String(localized: "“%@” is not a module file. Import a .dylib file."),
                name
            )
        case .signingBridgeNotWired:
            return String(localized: "The signing service is not ready yet. Try again after restarting LiveStore.")
        case .signingFailed:
            return String(localized: "Signing failed.")
        case .invalidFolderName:
            return String(localized: "Enter a folder name without “/” that does not start with “.” or end with “.disabled”, “.dylib”, or “.framework”.")
        case .folderAlreadyExists(let name):
            return String(
                format: String(localized: "A folder named “%@” already exists."),
                name
            )
        case .nameCollision(let name):
            return String(
                format: String(localized: "“%@” already exists at the destination. Nothing was moved."),
                name
            )
        case .crossRootMove:
            return String(localized: "Modules can only move between the global folder and folders in the same location (private or shared).")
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

    /// 是否存在与私有根不同的共享根（App Group 可达）；
    /// 建文件夹时据此决定是否提供位置选择。
    public static func hasSharedRoot(
        paths: RuntimePaths = .standard
    ) -> Bool {
        roots(paths: paths).count > 1
    }

    private static func rootURL(
        isShared: Bool, paths: RuntimePaths
    ) -> URL {
        isShared ? paths.lcGroupTweakPath : paths.tweakPath
    }

    /// 扫描全局模块（两个根目录顶层，按名称排序；根目录
    /// 不存在视为空，不抛错——首次使用尚未建目录是正常状态）。
    public static func listModules(
        paths: RuntimePaths = .standard
    ) -> [ModuleEntry] {
        var entries: [ModuleEntry] = []
        for root in roots(paths: paths) {
            entries += scanModules(
                in: root.url, isShared: root.isShared,
                folderName: nil, recursive: false,
                ancestorDisabled: false
            )
        }
        return sortedByName(entries)
    }

    /// 扫描全部模块文件夹（两个根目录顶层子目录，
    /// .framework 目录是模块不是文件夹；.disabled 变体
    /// 剥后缀显示）。同名文件夹可分别存在于两根。
    public static func listFolders(
        paths: RuntimePaths = .standard
    ) -> [ModuleFolder] {
        let fm = FileManager.default
        var folders: [ModuleFolder] = []
        for root in roots(paths: paths) {
            let fileURLs = (try? fm.contentsOfDirectory(
                at: root.url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for fileURL in fileURLs {
                let rawName = fileURL.lastPathComponent
                let isDisabled = rawName.hasSuffix(".disabled")
                let name = isDisabled
                    ? String(rawName.dropLast(".disabled".count))
                    : rawName
                guard !name.isEmpty,
                      !name.hasSuffix(".framework"),
                      (try? fileURL.resourceValues(
                          forKeys: [.isDirectoryKey]
                      ))?.isDirectory == true,
                      (try? fm.attributesOfItem(
                          atPath: fileURL.path
                      ))?[.type] as? FileAttributeType == .typeDirectory
                else { continue }
                folders.append(ModuleFolder(
                    url: fileURL,
                    name: name,
                    isShared: root.isShared,
                    isDisabled: isDisabled,
                    modules: sortedByName(scanModules(
                        in: fileURL, isShared: root.isShared,
                        folderName: name, recursive: true,
                        ancestorDisabled: isDisabled
                    ))
                ))
            }
        }
        return folders.sorted {
            if $0.name != $1.name {
                return $0.name.localizedCaseInsensitiveCompare($1.name)
                    == .orderedAscending
            }
            return !$0.isShared && $1.isShared
        }
    }

    /// 全部模块 = 全局 + 各文件夹内模块，按可签文件路径
    /// 去重（签名覆盖范围；同一文件不会重复签）。
    public static func allModules(
        paths: RuntimePaths = .standard
    ) -> [ModuleEntry] {
        var seen: Set<String> = []
        var result: [ModuleEntry] = []
        let combined = listModules(paths: paths)
            + listFolders(paths: paths).flatMap(\.modules)
        for entry in combined
        where seen.insert(entry.signableURL.path).inserted {
            result.append(entry)
        }
        return result
    }

    /// 某客人实际会加载的用户模块清单（镜像 TweakLoader：
    /// 同根顶层全局模块 + `LCTweakFolder` 指定文件夹递归
    /// 模块，禁用变体不加载；文件夹已禁用 / 不存在则只剩
    /// 全局）。内部保活模块不在此列（列表口径，见文件头）。
    public static func injectionModules(
        isShared: Bool,
        tweakFolder: String?,
        paths: RuntimePaths = .standard
    ) -> [ModuleEntry] {
        let root = rootURL(isShared: isShared, paths: paths)
        var result = scanModules(
            in: root, isShared: isShared, folderName: nil,
            recursive: false, ancestorDisabled: false
        ).filter { !$0.isDisabled }
        if let tweakFolder, !tweakFolder.isEmpty {
            let folderURL = root.appendingPathComponent(
                tweakFolder, isDirectory: true
            )
            result += scanModules(
                in: folderURL, isShared: isShared,
                folderName: tweakFolder, recursive: true,
                ancestorDisabled: false
            ).filter { !$0.isDisabled }
        }
        var seen: Set<String> = []
        return result.filter { seen.insert($0.url.path).inserted }
    }

    private static func sortedByName(
        _ entries: [ModuleEntry]
    ) -> [ModuleEntry] {
        entries.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name)
                == .orderedAscending
        }
    }

    /// 扫描目录内模块；recursive 时进子目录（.framework
    /// 作为单个模块不进其内部），与 TweakLoader 递归口径
    /// 一致。目录不存在视为空。
    private static func scanModules(
        in directory: URL,
        isShared: Bool,
        folderName: String?,
        recursive: Bool,
        ancestorDisabled: Bool
    ) -> [ModuleEntry] {
        let fm = FileManager.default
        let fileURLs = (try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var entries: [ModuleEntry] = []
        for fileURL in fileURLs {
            if let entry = entry(
                for: fileURL, isShared: isShared,
                folderName: folderName,
                ancestorDisabled: ancestorDisabled,
                fileManager: fm
            ) {
                entries.append(entry)
                continue
            }
            guard recursive else { continue }
            let rawName = fileURL.lastPathComponent
            let baseName = rawName.hasSuffix(".disabled")
                ? String(rawName.dropLast(".disabled".count))
                : rawName
            guard !baseName.hasSuffix(".framework"),
                  (try? fm.attributesOfItem(
                      atPath: fileURL.path
                  ))?[.type] as? FileAttributeType == .typeDirectory
            else { continue }
            entries += scanModules(
                in: fileURL, isShared: isShared,
                folderName: folderName, recursive: true,
                ancestorDisabled: ancestorDisabled
                    || rawName.hasSuffix(".disabled")
            )
        }
        return entries
    }

    private static func entry(
        for fileURL: URL,
        isShared: Bool,
        folderName: String?,
        ancestorDisabled: Bool,
        fileManager fm: FileManager
    ) -> ModuleEntry? {
        let name = fileURL.lastPathComponent
        if internalModuleNames.contains(name) { return nil }
        let hasDisabledSuffix = name.hasSuffix(".disabled")
        let isDisabled = ancestorDisabled || hasDisabledSuffix
        let baseName = hasDisabledSuffix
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
            isDisabled: isDisabled,
            signableURL: signableURL,
            folderName: folderName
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
    /// importModule 同目的地；同名覆盖），或指定文件夹内。
    /// 只接受 .dylib（含 .dylib.disabled），其余如实抛错
    /// 不静默吞掉。返回导入后的文件名。
    @discardableResult
    public static func importModule(
        from url: URL,
        into folder: ModuleFolder? = nil,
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
        let directory = folder?.url ?? paths.tweakPath
        try fm.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        let destination = directory.appendingPathComponent(name)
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

    // MARK: - 文件夹 CRUD / 移动

    /// 校验并规范化文件夹名（纯逻辑）：去首尾空白；拒绝
    /// 空名、含路径分隔符、以 "." 开头（隐藏目录扫描不到）、
    /// 以 .disabled / .dylib / .framework 结尾（会与禁用
    /// 变体 / 模块本身混淆）。
    public static func validatedFolderName(
        _ rawName: String
    ) throws -> String {
        let name = rawName.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        let lowered = name.lowercased()
        guard !name.isEmpty,
              !name.contains("/"),
              !name.hasPrefix("."),
              !lowered.hasSuffix(".disabled"),
              !lowered.hasSuffix(".dylib"),
              !lowered.hasSuffix(".framework")
        else { throw ModuleServiceError.invalidFolderName }
        return name
    }

    /// 在指定根新建文件夹；同名（含 .disabled 变体）已
    /// 存在时抛错，不合并、不覆盖。
    @discardableResult
    public static func createFolder(
        name rawName: String,
        isShared: Bool,
        paths: RuntimePaths = .standard
    ) throws -> ModuleFolder {
        let name = try validatedFolderName(rawName)
        let fm = FileManager.default
        let root = rootURL(isShared: isShared, paths: paths)
        try fm.createDirectory(
            at: root, withIntermediateDirectories: true
        )
        for candidate in [name, name + ".disabled"] {
            if fm.fileExists(
                atPath: root.appendingPathComponent(candidate).path
            ) {
                throw ModuleServiceError.folderAlreadyExists(name)
            }
        }
        let url = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        return ModuleFolder(
            url: url, name: name, isShared: isShared,
            isDisabled: false, modules: []
        )
    }

    /// 重命名文件夹（保留 .disabled 后缀），并把同根客人
    /// `LCTweakFolder` 里的旧名同步改为新名——指定关系
    /// 不因改名断掉。目标同名已存在时抛错、什么都不动。
    public static func renameFolder(
        _ folder: ModuleFolder,
        to rawName: String,
        paths: RuntimePaths = .standard
    ) throws {
        let name = try validatedFolderName(rawName)
        guard name != folder.name else { return }
        let fm = FileManager.default
        let root = rootURL(isShared: folder.isShared, paths: paths)
        for candidate in [name, name + ".disabled"] {
            if fm.fileExists(
                atPath: root.appendingPathComponent(candidate).path
            ) {
                throw ModuleServiceError.folderAlreadyExists(name)
            }
        }
        let destination = root.appendingPathComponent(
            folder.isDisabled ? name + ".disabled" : name,
            isDirectory: true
        )
        try fm.moveItem(at: folder.url, to: destination)
        try updateGuestFolderReferences(
            from: folder.name, to: name,
            isShared: folder.isShared, paths: paths
        )
    }

    /// 删除文件夹时其中内容的去向。
    public enum FolderDeletion: Sendable {
        /// 顶层内容全部移回根目录（变为全局模块 / 文件夹），
        /// 不丢数据；同名冲突时预检抛错、什么都不动。
        case moveContentsToRoot
        /// 连同其中模块一起删除（调用方须先向用户确认）。
        case deleteContents
    }

    /// 删除文件夹，并清除同根客人对它的指定（不留悬空
    /// `LCTweakFolder`）。moveContentsToRoot 为安全默认：
    /// 先预检全部顶层条目同名冲突，无冲突才逐个移动。
    public static func deleteFolder(
        _ folder: ModuleFolder,
        disposition: FolderDeletion,
        paths: RuntimePaths = .standard
    ) throws {
        let fm = FileManager.default
        if disposition == .moveContentsToRoot {
            let root = rootURL(isShared: folder.isShared, paths: paths)
            let contents = (try? fm.contentsOfDirectory(
                at: folder.url, includingPropertiesForKeys: nil
            )) ?? []
            for item in contents {
                let destination = root.appendingPathComponent(
                    item.lastPathComponent
                )
                if fm.fileExists(atPath: destination.path) {
                    throw ModuleServiceError.nameCollision(
                        item.lastPathComponent
                    )
                }
            }
            for item in contents {
                try fm.moveItem(
                    at: item,
                    to: root.appendingPathComponent(
                        item.lastPathComponent
                    )
                )
            }
        }
        try fm.removeItem(at: folder.url)
        try updateGuestFolderReferences(
            from: folder.name, to: nil,
            isShared: folder.isShared, paths: paths
        )
    }

    /// 把模块移入同根文件夹（folder=nil 移回根目录变为
    /// 全局模块）。跨根抛错（指定 / 加载都按根，跨根移动
    /// 会让模块对原客人消失）；目的地同名抛错不覆盖。
    public static func moveModule(
        _ entry: ModuleEntry,
        to folder: ModuleFolder?,
        paths: RuntimePaths = .standard
    ) throws {
        if let folder, folder.isShared != entry.isShared {
            throw ModuleServiceError.crossRootMove
        }
        let directory = folder?.url
            ?? rootURL(isShared: entry.isShared, paths: paths)
        let destination = directory.appendingPathComponent(entry.name)
        guard destination.path != entry.url.path else { return }
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            throw ModuleServiceError.nameCollision(entry.name)
        }
        try fm.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        try fm.moveItem(at: entry.url, to: destination)
    }

    // MARK: - 文件夹指定到客人
    //
    // 指定关系只存一处：客人 `LCAppInfo.plist` 的
    // `LCTweakFolder`（原版约定）。模块页指定与客人长按
    // 设置里的文件夹选择读写同一键，天然一致。每客人至多
    // 一个文件夹：把文件夹指定给已选了别的文件夹的客人，
    // 即替换其原选择（UI 明示）。全局模块与文件夹模块
    // 并行加载（TweakLoader 先全局后文件夹），不冲突。

    /// 客人指定状态快照（纯逻辑输入）。
    public struct GuestFolderState: Equatable, Sendable {
        public let guestID: String
        public let isShared: Bool
        public let tweakFolder: String?

        public init(
            guestID: String, isShared: Bool, tweakFolder: String?
        ) {
            self.guestID = guestID
            self.isShared = isShared
            self.tweakFolder = tweakFolder
        }
    }

    /// 一次指定变更：把某客人的 `LCTweakFolder` 改为
    /// tweakFolder（nil = 取消指定）。
    public struct AssignmentChange: Equatable, Sendable {
        public let guestID: String
        public let tweakFolder: String?

        public init(guestID: String, tweakFolder: String?) {
            self.guestID = guestID
            self.tweakFolder = tweakFolder
        }
    }

    /// 计算指定变更（纯逻辑）：只动同根客人；选中的客人
    /// 写入文件夹名（替换原选择），未选中但当前指向本
    /// 文件夹的客人取消指定，其余客人（含异根同名文件夹
    /// 的指定）一概不动。
    public static func assignmentChanges(
        guests: [GuestFolderState],
        folderName: String,
        isShared: Bool,
        selectedGuestIDs: Set<String>
    ) -> [AssignmentChange] {
        guests.compactMap { guest in
            guard guest.isShared == isShared else { return nil }
            if selectedGuestIDs.contains(guest.guestID) {
                guard guest.tweakFolder != folderName else {
                    return nil
                }
                return AssignmentChange(
                    guestID: guest.guestID, tweakFolder: folderName
                )
            }
            guard guest.tweakFolder == folderName else { return nil }
            return AssignmentChange(
                guestID: guest.guestID, tweakFolder: nil
            )
        }
    }

    /// 全部客人（指定选择列表数据源，按显示名排序，
    /// 与 GuestAppRecord.scanAll 同口径）。
    public static func guests(
        paths: RuntimePaths = .standard
    ) -> [GuestAppRecord] {
        GuestAppRecord.scanAll(paths: paths)
    }

    /// 当前指定了该文件夹的同根客人 ID 集合。
    public static func assignedGuestIDs(
        folderName: String,
        isShared: Bool,
        paths: RuntimePaths = .standard
    ) -> Set<String> {
        Set(guests(paths: paths).compactMap { guest in
            guest.isShared == isShared
                && guest.tweakFolder == folderName
                ? guest.id : nil
        })
    }

    /// 把文件夹指定给所选同根客人（多选），其余同根客人
    /// 若正指向本文件夹则取消指定。逐客人读-改-写
    /// `LCAppInfo.plist` 只动 `LCTweakFolder` 一键、保留
    /// 其余键；单个写入失败不中断其余客人，最后抛首个
    /// 错误如实上报（已成功的变更不回滚，UI 重扫为准）。
    public static func setFolderAssignment(
        folderName: String,
        isShared: Bool,
        selectedGuestIDs: Set<String>,
        paths: RuntimePaths = .standard
    ) throws {
        let records = guests(paths: paths)
        let changes = assignmentChanges(
            guests: records.map {
                GuestFolderState(
                    guestID: $0.id, isShared: $0.isShared,
                    tweakFolder: $0.tweakFolder
                )
            },
            folderName: folderName, isShared: isShared,
            selectedGuestIDs: selectedGuestIDs
        )
        // 同一 Bundle ID 可私有 / 共享并存，按根区分键，
        // 避免把指定写进异根的同名客人。
        let bundlePaths = Dictionary(
            records.map {
                ("\($0.isShared)|\($0.id)", $0.bundlePath)
            },
            uniquingKeysWith: { first, _ in first }
        )
        var firstError: Error?
        for change in changes {
            guard let bundlePath = bundlePaths[
                "\(isShared)|\(change.guestID)"
            ] else { continue }
            do {
                try writeTweakFolder(
                    change.tweakFolder, bundlePath: bundlePath
                )
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if let firstError { throw firstError }
    }

    /// 改名 / 删除后同步同根客人引用：指向旧名的客人
    /// 改为新名（nil = 清除指定）。
    private static func updateGuestFolderReferences(
        from oldName: String,
        to newName: String?,
        isShared: Bool,
        paths: RuntimePaths
    ) throws {
        var firstError: Error?
        for guest in guests(paths: paths)
        where guest.isShared == isShared
            && guest.tweakFolder == oldName {
            do {
                try writeTweakFolder(
                    newName, bundlePath: guest.bundlePath
                )
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if let firstError { throw firstError }
    }

    /// 只改 `LCTweakFolder` 一键的读-改-写（保留未建模
    /// 键，原子写二进制 plist，与 GuestAppSettingsStore
    /// 同形态；nil / 空串删键）。
    static func writeTweakFolder(
        _ value: String?, bundlePath: URL
    ) throws {
        let appInfoURL = bundlePath.appendingPathComponent(
            "LCAppInfo.plist"
        )
        var appInfo = (NSDictionary(contentsOf: appInfoURL)
            as? [String: Any]) ?? [:]
        if let value, !value.isEmpty {
            appInfo["LCTweakFolder"] = value
        } else {
            appInfo.removeValue(forKey: "LCTweakFolder")
        }
        let data = try PropertyListSerialization.data(
            fromPropertyList: appInfo, format: .binary, options: 0
        )
        try data.write(to: appInfoURL, options: [.atomic])
    }

    /// 单个模块签名失败（名称 + 真实原因原文）。
    public struct SignFailure: Equatable, Sendable {
        public let name: String
        public let reason: String
        public init(name: String, reason: String) {
            self.name = name
            self.reason = reason
        }
    }

    /// 签名结果汇总（两个根目录合并，逐模块如实计数）。
    public struct SignOutcome: Equatable, Sendable {
        /// 签后复查判定已签名的模块数。
        public let signedCount: Int
        /// 本次尝试签名的模块总数。
        public let totalCount: Int
        /// 逐个失败原因（签名抛错原文，或签后复查仍未签名的
        /// checkCodeSignatureDetailed 原因）。
        public let failures: [SignFailure]
        /// 是否因无证书被跳过（证书门）。
        public let skippedNoCertificate: Bool
        /// 无可签模块。
        public let noFiles: Bool

        public init(
            signedCount: Int,
            totalCount: Int,
            failures: [SignFailure],
            skippedNoCertificate: Bool,
            noFiles: Bool
        ) {
            self.signedCount = signedCount
            self.totalCount = totalCount
            self.failures = failures
            self.skippedNoCertificate = skippedNoCertificate
            self.noFiles = noFiles
        }

        /// 全部模块签后复查均已签名才算成功；0 成功或部分
        /// 成功都不是「签名完成」。
        public var isFullSuccess: Bool {
            !noFiles && !skippedNoCertificate
                && failures.isEmpty && signedCount == totalCount
                && totalCount > 0
        }
    }

    /// 文件签名闭包（生产走 GuestSigningBridge；测试注入）。
    public typealias FileSigner = @Sendable ([URL]) async throws -> Void
    /// 签名复查：nil 表示签名有效，否则为失败原因原文。
    public typealias SignatureChecker = @Sendable (URL) -> String?

    /// 默认复查：与列表已签名判定同一真实检查，带原因。
    public static func signatureFailureReason(for url: URL) -> String? {
        var valid = false
        let reason = checkCodeSignatureDetailed(
            (url.path as NSString).utf8String, &valid
        )
        return valid ? nil : (reason as String?)
            ?? "signature check failed"
    }

    /// 签名全部模块（全局 + 各文件夹内，见 allModules）：
    /// 逐个模块签名（force 重签，确保换
    /// 证书后旧签名也被当前证书覆盖），每个签完立即复查
    /// 真实签名状态。单个失败不中断其余模块，失败原因原文
    /// 逐个汇总——签名器不抛错但复查仍未签名（如签名形态被
    /// AMFI 拒绝）同样记为失败，绝不报「签名完成」掩盖
    /// 0 成功。内部保活模块不在此列（客人启动时随全局根
    /// 目录一并签，见 RuntimeServiceImpl.signGuest）。
    public static func signModules(
        paths: RuntimePaths = .standard,
        hasCertificate: @escaping @Sendable () -> Bool = {
            LCSharedUtils.certificatePassword() != nil
        },
        fileSigner: @escaping FileSigner = ModuleService.bridgeFileSigner,
        signatureChecker: @escaping SignatureChecker = {
            ModuleService.signatureFailureReason(for: $0)
        }
    ) async -> SignOutcome {
        let entries = allModules(paths: paths)
        guard !entries.isEmpty else {
            return SignOutcome(
                signedCount: 0, totalCount: 0, failures: [],
                skippedNoCertificate: false, noFiles: true
            )
        }
        guard hasCertificate() else {
            return SignOutcome(
                signedCount: 0, totalCount: entries.count,
                failures: [], skippedNoCertificate: true,
                noFiles: false
            )
        }
        var signedCount = 0
        var failures: [SignFailure] = []
        for entry in entries {
            do {
                // 与 TweakSigner 同前置处理：arm64e slice fixup。
                LCPatchAppBundleFixupARM64eSlice(entry.signableURL)
                try await fileSigner([entry.signableURL])
                if let reason = signatureChecker(entry.signableURL) {
                    failures.append(SignFailure(
                        name: entry.name, reason: reason
                    ))
                } else {
                    signedCount += 1
                }
            } catch {
                failures.append(SignFailure(
                    name: entry.name,
                    reason: error.localizedDescription
                ))
            }
        }
        return SignOutcome(
            signedCount: signedCount,
            totalCount: entries.count,
            failures: failures,
            skippedNoCertificate: false,
            noFiles: false
        )
    }

    /// 文件签名闭包（GuestSigningBridge，与客人启动签名
    /// 同路径；桥未接线时如实抛错，不假装已签名）。
    public static func bridgeFileSigner(fileURLs: [URL]) async throws {
        guard let bridge = GuestSigningBridge.shared else {
            throw ModuleServiceError.signingBridgeNotWired
        }
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, Error>) in
            bridge.signFiles(at: fileURLs) { success, error in
                // success=false 即失败，哪怕 error 为 nil——
                // 此前 `success || error == nil` 把无错误对象的
                // 失败当成功吞掉。
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(
                        throwing: error
                            ?? ModuleServiceError.signingFailed
                    )
                }
            }
        }
    }
}
