// PairingFileStore.swift — LiveStore Phase 7 Wave 1a
//
// 配对文件存储（宿主边界层新写，D-17 只调 minimuxer API、不改 fork）：
// - 内容含私钥，存宿主沙盒 Application Support（不放 App Group，
//   客人应用读不到），落盘带
//   completeUntilFirstUserAuthentication（P8-068：原
//   NSFileProtectionComplete 锁屏不可读，锁屏续签 core 起不来、
//   注入报空详情 ProfileInstall；与账号会话/证书 Keychain
//   AfterFirstUnlock 同口径），目录同级保护。
// - `save` 先经 `PairingFileParser.parse` 校验（preferred 取
//   `Configuration.preferredPairingProtocol`，String? 原始值
//   rppairing/lockdown 映射到 `PairingProtocol`，nil/unknown/非法
//   一律 nil 即按内容判定），校验不过抛错且不落盘、不覆盖旧文件。
// - 存储的是导入的原始内容（校验只做门禁，不改写内容）；
//   core 启动时以同一 preferred 重新解析。
// 状态：Implemented（未真机验收）。

import Foundation
import MinimuxerCommon

/// 配对文件存储：校验 + 落盘 + 读取 + 删除。
public final class PairingFileStore: @unchecked Sendable {

    /// 存储目录（宿主沙盒 Application Support/LiveStore，测试可注入临时目录）。
    public let directory: URL

    private let configuration: Configuration
    private let logger = UnifiedLogger.shared
    private let lock = NSLock()

    /// 配对文件落盘路径。
    public var fileURL: URL {
        directory.appendingPathComponent("pairing.plist", isDirectory: false)
    }

    /// - Parameters:
    ///   - directory: 存储目录；nil 用宿主沙盒 Application Support/LiveStore。
    ///   - configuration: preferred 配对协议来源。
    public init(directory: URL? = nil, configuration: Configuration) {
        self.directory = directory ?? Self.defaultDirectory()
        self.configuration = configuration
    }

    /// 宿主沙盒 Application Support/LiveStore（非 App Group）。
    private static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).last ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("LiveStore", isDirectory: true)
    }

    /// 配置的 preferred 配对协议：`Configuration.preferredPairingProtocol`
    /// 是 String?（原始值 rppairing/lockdown/unknown）；unknown、nil
    /// 与非法值一律映射为 nil（按配对文件内容判定）。
    public var preferredProtocol: PairingProtocol? {
        guard let raw = configuration.preferredPairingProtocol,
              let parsed = PairingProtocol(rawValue: raw),
              parsed != .unknown else {
            return nil
        }
        return parsed
    }

    /// 是否已有已存配对文件。
    public var hasPairingFile: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    /// 校验并保存配对文件内容（原子写 + 首次解锁后可读保护）。
    ///
    /// - Throws: 校验失败抛 `AppError.validation`（含解析器原因，
    ///   英文原文——下层本地化通道 Wave 6 统一）；落盘失败抛
    ///   `AppError.storage`。失败时不覆盖已有文件。
    public func save(content: String) throws {
        do {
            _ = try PairingFileParser.parse(content: content, preferred: preferredProtocol)
        } catch {
            throw AppError.validation(
                reason: "Invalid pairing file: \(error.localizedDescription)"
            )
        }
        guard let data = content.data(using: .utf8) else {
            throw AppError.validation(reason: "Pairing file content is not valid UTF-8.")
        }
        try lock.withLock {
            let fm = FileManager.default
            do {
                try fm.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [
                        .protectionKey: FileProtectionType
                            .completeUntilFirstUserAuthentication,
                    ]
                )
                try data.write(to: fileURL, options: [
                    .atomic,
                    .completeFileProtectionUntilFirstUserAuthentication,
                ])
            } catch {
                throw AppError.storage(
                    reason: "Could not save the pairing file: \(error.localizedDescription)"
                )
            }
        }
        logger.info("配对文件已保存（首次解锁后可读保护，宿主沙盒）", category: .network)
    }

    /// 从文件 URL 读入并保存（安全作用域访问按需开启）。
    ///
    /// 配对文件须为文本 plist：minimuxer core 以内容字符串启动，
    /// 非 UTF-8 内容明确抛错，不静默转码。
    public func save(contentsOf url: URL) throws {
        try save(content: Self.readContent(from: url))
    }

    /// 从文件 URL 读入配对文件内容（安全作用域访问按需开启；
    /// 非 UTF-8 明确抛错，见 `save(contentsOf:)`）。
    public static func readContent(from url: URL) throws -> String {
        let didStartAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw AppError.storage(
                reason: "Could not read the pairing file: \(error.localizedDescription)"
            )
        }
        guard let content = String(data: data, encoding: .utf8) else {
            throw AppError.validation(
                reason: "The pairing file is not a UTF-8 text plist."
            )
        }
        return content
    }

    /// 读取已存配对文件内容；无文件返回 nil。文件存在但读不出时
    /// 记警告并返回 nil（健康检查据此如实报未配对，不伪造）。
    public func load() -> String? {
        lock.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                return nil
            }
            do {
                let content = try String(
                    contentsOf: fileURL, encoding: .utf8
                )
                healProtectionIfNeeded()
                return content
            } catch {
                logger.warning(
                    "已存配对文件读取失败：\(error.localizedDescription)",
                    category: .network
                )
                return nil
            }
        }
    }

    /// 存量文件保护自愈（P8-068）：旧版以 Complete 落盘，
    /// 首次解锁读到时顺手降为 completeUntilFirstUser-
    /// Authentication（目录 + 文件），之后锁屏可读；失败不
    /// 阻断本次读取，下次再试。与 Keychain 条目自愈同模式。
    private func healProtectionIfNeeded() {
        let fm = FileManager.default
        for url in [directory, fileURL] {
            let current = (try? fm.attributesOfItem(
                atPath: url.path
            ))?[.protectionKey] as? FileProtectionType
            guard current == .complete else { continue }
            try? fm.setAttributes(
                [.protectionKey: FileProtectionType
                    .completeUntilFirstUserAuthentication],
                ofItemAtPath: url.path
            )
            logger.info(
                "配对文件保护已自愈为首次解锁后可读：\(url.lastPathComponent)",
                category: .network
            )
        }
    }

    /// 删除已存配对文件；无文件时为无操作成功。
    ///
    /// - Throws: 删除失败抛 `AppError.storage`。
    public func delete() throws {
        try lock.withLock {
            let fm = FileManager.default
            guard fm.fileExists(atPath: fileURL.path) else { return }
            do {
                try fm.removeItem(at: fileURL)
            } catch {
                throw AppError.storage(
                    reason: "Could not delete the pairing file: \(error.localizedDescription)"
                )
            }
        }
        logger.info("配对文件已删除", category: .network)
    }
}
