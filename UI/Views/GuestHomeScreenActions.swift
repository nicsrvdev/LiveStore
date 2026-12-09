import SafariServices
import SwiftUI
import UIKit

// MARK: - GuestHomeScreenActions（客人菜单：添加到主屏幕 / 容器切换）
//
// 对齐原版 fork LCAppBannerViewController 的 saveIcon /
// createAppClip / installMdm 与容器单选：
// - 保存应用图标：LCAppInfo.generateLiveStoreWrappedIcon
//   生成 PNG 写临时文件，UIDocumentPicker 导出；iOS 18+
//   先选样式（浅 / 深 / 原始），以下直接浅色（原版
//   promptForGeneratedIconStyle 同口径，样式选择 UI 在
//   HomeView 的 confirmationDialog）；
// - 创建 App Clip：LCAppInfo.generateWebClipConfig 生成
//   mobileconfig（web clip 描述文件），经 Safari data URL
//   安装（原版 installMdm 同款 data:application/
//   x-apple-aspen-config;base64）；
// - 容器单选：把所选容器移到 LCContainers 首位并同步
//   LCDataUUID（本应用「首个为当前」语义，启动 / 数据
//   文件夹 / 启动链接都读首个）。不用 ContainerService
//   moveApp——它把 LCContainers 收敛为单目标，会把其余
//   容器从应用列表里摘掉，单选组随之消失，与原版
//   uiSelectedContainer 只改选择、不动容器列表不一致。

/// 图标样式选择的目的（保存图标 / 创建 App Clip 共用
/// 同一个样式选择弹窗，原版同）。
enum GuestIconStylePurpose: String, Equatable {
    case saveIcon
    case createAppClip
}

/// 待选图标样式的请求（HomeView 弹窗状态）。
struct GuestIconStyleRequest: Identifiable, Equatable {
    var app: InstalledAppListItem
    var purpose: GuestIconStylePurpose
    var id: String { "\(app.id)-\(purpose.rawValue)" }
}

/// 待导出的图标文件（UIDocumentPicker sheet 状态）。
struct GuestIconExportFile: Identifiable, Equatable {
    var url: URL
    var id: String { url.path }
}

/// 待经 Safari 安装的 App Clip 描述文件 data URL
/// （fullScreenCover 状态）。
struct GuestWebClipInstall: Identifiable, Equatable {
    var url: URL
    var id: String { url.absoluteString }
}

enum GuestHomeScreenActions {

    /// 生成客人应用图标 PNG 并写入临时目录，返回文件 URL
    /// （文件名「<显示名> Icon.png」，与原版 saveIcon 同）。
    /// 调用方负责导出后清理其父目录。
    static func writeIconExportFile(
        bundlePath: URL,
        displayName: String,
        style: GeneratedIconStyle
    ) throws -> URL {
        guard let appInfo = LCAppInfo(bundlePath: bundlePath.path),
              let image = appInfo.generateLiveStoreWrappedIcon(with: style),
              let pngData = image.pngData() else {
            throw AppError.runtime(
                reason: String(localized: "Could not save the app icon")
            )
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        let safeName = displayName
            .replacingOccurrences(of: "/", with: "_")
        let fileURL = directory
            .appendingPathComponent("\(safeName) Icon.png")
        do {
            try pngData.write(to: fileURL, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return fileURL
    }

    /// 生成 App Clip 描述文件并拼 Safari 安装 data URL
    /// （原版 createAppClip + installMdm 同款）。
    /// containerFolderName 为当前容器，无容器时 nil
    /// （描述文件内启动链接不带容器参数）。
    static func webClipInstallURL(
        bundlePath: URL,
        containerFolderName: String?,
        style: GeneratedIconStyle
    ) throws -> URL {
        guard let appInfo = LCAppInfo(bundlePath: bundlePath.path),
              let profile = appInfo.generateWebClipConfig(
                  withContainerId: containerFolderName,
                  iconStyle: style
              ) else {
            throw AppError.runtime(
                reason: String(localized: "Could not create the App Clip")
            )
        }
        let data = try PropertyListSerialization.data(
            fromPropertyList: profile, format: .xml, options: 0
        )
        guard let url = URL(
            string: "data:application/x-apple-aspen-config;base64,"
                + data.base64EncodedString()
        ) else {
            throw AppError.runtime(
                reason: String(localized: "Could not create the App Clip")
            )
        }
        return url
    }

    /// 把所选容器设为当前：LCContainers 重排（所选置首、
    /// 其余顺序不变）+ LCDataUUID 同步，写回 bundle 的
    /// LCAppInfo.plist（二进制格式，与 ContainerService
    /// moveApp 写入口径一致）。所选不在列表中时抛错，
    /// 不静默无操作。
    static func selectContainer(
        bundlePath: URL,
        folderName: String
    ) throws {
        let plistURL = bundlePath
            .appendingPathComponent("LCAppInfo.plist")
        var info = (NSDictionary(contentsOf: plistURL)
            as? [String: Any]) ?? [:]
        var containers = info["LCContainers"] as? [[String: Any]] ?? []
        guard let index = containers.firstIndex(where: {
            ($0["folderName"] as? String) == folderName
        }) else {
            throw AppError.runtime(
                reason: String(localized: "Could not switch the container")
            )
        }
        let selected = containers.remove(at: index)
        containers.insert(selected, at: 0)
        info["LCContainers"] = containers
        info["LCDataUUID"] = folderName
        let data = try PropertyListSerialization.data(
            fromPropertyList: info, format: .binary, options: 0
        )
        try data.write(to: plistURL, options: .atomic)
    }
}

// MARK: - UIDocumentPicker 导出（保存应用图标）

/// 导出单个文件的文档选择器；完成 / 取消后回调，
/// 调用方清理临时目录并关闭 sheet。
struct GuestDocumentExporterView: UIViewControllerRepresentable {
    var fileURL: URL
    var onFinish: () -> Void

    func makeUIViewController(
        context: Context
    ) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forExporting: [fileURL], asCopy: true
        )
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(
        _ uiViewController: UIDocumentPickerViewController,
        context: Context
    ) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onFinish: () -> Void

        init(onFinish: @escaping () -> Void) {
            self.onFinish = onFinish
        }

        func documentPicker(
            _ controller: UIDocumentPickerViewController,
            didPickDocumentsAt urls: [URL]
        ) {
            onFinish()
        }

        func documentPickerWasCancelled(
            _ controller: UIDocumentPickerViewController
        ) {
            onFinish()
        }
    }
}

// MARK: - Safari 描述文件安装（创建 App Clip）

/// Safari 全屏页打开 mobileconfig data URL，系统弹出
/// 描述文件安装（原版 installMdm 的 SafariView 同款）。
struct GuestSafariView: UIViewControllerRepresentable {
    var url: URL

    func makeUIViewController(
        context: Context
    ) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(
        _ uiViewController: SFSafariViewController,
        context: Context
    ) {}
}
