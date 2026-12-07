// SecureArchive.swift — LiveStore Phase 2 Wave 3
//
// 安全解压（审计 S3 修复）。归档解压只走这里：
// 逐条目校验（绝对路径、".." 穿越、符号链接、非常规文件）后再写入，
// 目标路径经标准化后断言仍在目标目录内。
// 校验分两遍：先验证全部条目，全部通过后才开始写盘——
// 任一条目被拒都会在写盘前中止整个解压，不会留下半解压的目录。

import Foundation
import SideSign

/// 经安全校验的归档解压。
public enum SecureArchive {

    /// 解压一个归档文件到目标目录。
    ///
    /// - Parameters:
    ///   - archiveURL: 本地归档文件 URL。
    ///   - destinationURL: 解压目标目录（不存在时创建）。
    /// - Throws: 任一条目非法时抛出 `AppError.validation` 并中止；
    ///   归档损坏或读写失败时抛出 `AppError.validation` / `AppError.storage`。
    public static func extract(archiveURL: URL, to destinationURL: URL) async throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: archiveURL.path) else {
            throw AppError.storage(reason: "归档文件不存在：\(archiveURL.lastPathComponent)")
        }
        do {
            try fileManager.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        } catch {
            throw AppError.storage(reason: "无法创建解压目录：\(error.localizedDescription)")
        }

        let reader: Archive.Reader
        do {
            reader = try Archive.Reader.open(at: archiveURL)
        } catch let error as Archive.Error {
            throw mapArchiveError(error, archiveURL: archiveURL)
        } catch {
            throw AppError.storage(reason: "无法打开归档：\(error.localizedDescription)")
        }

        let entries: [Archive.Entry]
        do {
            entries = try reader.entries()
        } catch {
            throw AppError.storage(reason: "无法读取归档条目：\(error.localizedDescription)")
        }

        // 第一遍：验证全部条目并算出各自的目标路径，任一非法即中止（尚未写盘）。
        let basePath = destinationURL.standardizedFileURL.path
        var destinations: [URL] = []
        destinations.reserveCapacity(entries.count)
        for entry in entries {
            destinations.append(try validatedDestination(for: entry, basePath: basePath, destinationURL: destinationURL))
        }

        // 第二遍：按同一顺序逐条写出。
        guard !entries.isEmpty else { return }
        do {
            try reader.goToFirstFile()
            for index in entries.indices {
                try reader.extractCurrentFile(to: destinations[index])
                if index < entries.count - 1 {
                    guard reader.goToNextFile() else {
                        throw AppError.validation(reason: "归档条目遍历不一致：\(archiveURL.lastPathComponent)")
                    }
                }
            }
        } catch let error as AppError {
            throw error
        } catch let error as Archive.Error {
            throw mapArchiveError(error, archiveURL: archiveURL)
        } catch {
            throw AppError.storage(reason: "解压归档失败：\(error.localizedDescription)")
        }
    }

    /// 校验单一条目并算出其目标路径。
    private static func validatedDestination(
        for entry: Archive.Entry,
        basePath: String,
        destinationURL: URL
    ) throws -> URL {
        let filename = entry.filename
        guard !filename.isEmpty else {
            throw AppError.validation(reason: "归档中存在空路径条目，已拒绝解压")
        }
        guard !filename.hasPrefix("/") else {
            throw AppError.validation(reason: "归档条目为绝对路径，已拒绝：\(filename)")
        }
        for component in filename.split(separator: "/", omittingEmptySubsequences: false) {
            guard component != ".." else {
                throw AppError.validation(reason: "归档条目含路径穿越片段，已拒绝：\(filename)")
            }
        }
        // 外部属性高 16 位为 Unix 文件模式：只接受常规文件与目录。
        // 模式为 0 的条目（创建方未写 Unix 模式）按常规文件处理，
        // 由 isDirectory（以 "/" 结尾）区分目录。
        let mode = (entry.externalAttributes >> 16) & 0o170000
        if mode == 0o120000 {
            throw AppError.validation(reason: "归档条目为符号链接，已拒绝：\(filename)")
        }
        if mode != 0 && mode != 0o100000 && mode != 0o040000 {
            throw AppError.validation(reason: "归档条目不是常规文件或目录，已拒绝：\(filename)")
        }
        let destination = destinationURL.appendingPathComponent(filename)
        let standardized = destination.standardizedFileURL.path
        guard standardized == basePath || standardized.hasPrefix(basePath + "/") else {
            throw AppError.validation(reason: "归档条目超出解压目录，已拒绝：\(filename)")
        }
        return destination
    }

    /// 把底层归档错误映射为 `AppError`。
    private static func mapArchiveError(_ error: Archive.Error, archiveURL: URL) -> AppError {
        switch error {
        case .corruptArchive:
            return .validation(reason: "归档文件已损坏：\(archiveURL.lastPathComponent)")
        case .fileNotFound:
            return .storage(reason: "归档文件不存在：\(archiveURL.lastPathComponent)")
        case .readFailed:
            return .storage(reason: "读取归档失败：\(archiveURL.lastPathComponent)")
        case .writeFailed:
            return .storage(reason: "写入归档失败：\(archiveURL.lastPathComponent)")
        case .missingAppBundle:
            return .validation(reason: "归档中未找到应用包")
        }
    }
}
