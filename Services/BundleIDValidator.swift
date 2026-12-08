// BundleIDValidator.swift — LiveStore Phase 2 Wave 3
//
// Bundle ID 校验（审计 S4 修复）。
// 所有由 Bundle ID 派生的文件系统路径都必须先经过这里，再由调用方做
// 应用目录前缀断言。白名单为 ^[A-Za-z0-9.-]+$，非空，不含 "/" 与 ".."。
// 不复用旧版 sanitizeNonACSII()——它只过滤非 ASCII 字符，
// "com/example" 这类含 "/" 的输入能原样通过，是 S4 的原洞。

import Foundation

/// Bundle ID 白名单校验器。
public enum BundleIDValidator {

    /// 允许的字符：字母、数字、点、连字符。
    private static let allowedCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-")

    /// 校验一个 Bundle ID 是否可安全用作路径成分。
    ///
    /// - Parameter bundleID: 待校验的 Bundle ID。
    /// - Throws: 为空、含白名单外字符、或含 ".." 时抛出 `AppError.validation`。
    public static func validate(_ bundleID: String) throws {
        guard !bundleID.isEmpty else {
            throw AppError.validation(reason: LocalizedText.string("bundleid.error.empty"))
        }
        guard bundleID.unicodeScalars.allSatisfy({ allowedCharacters.contains($0) }) else {
            throw AppError.validation(reason: LocalizedText.string("bundleid.error.invalidCharacters", bundleID))
        }
        guard !bundleID.contains("..") else {
            throw AppError.validation(reason: LocalizedText.string("bundleid.error.pathTraversal", bundleID))
        }
        // 点号分隔的每一段都不能为空："."、".com"、"com." 都不是合法 Bundle ID；
        // 单个 "." 作路径成分还是当前目录，绝不能用作安装路径。
        guard !bundleID.hasPrefix("."), !bundleID.hasSuffix(".") else {
            throw AppError.validation(reason: NSLocalizedString("error.bundleid.empty.label", comment: ""))
        }
    }

    /// 返回可安全用作路径成分的 Bundle ID。
    ///
    /// 先校验，校验通过后直接返回 Bundle ID 本身——白名单已保证它不含
    /// 任何路径分隔符或穿越片段，无需再做字符替换。
    ///
    /// - Parameter bundleID: 待校验的 Bundle ID。
    /// - Returns: 与输入相同的 Bundle ID。
    /// - Throws: 校验失败时抛出 `AppError.validation`。
    public static func sanitizedPathComponent(for bundleID: String) throws -> String {
        try validate(bundleID)
        return bundleID
    }
}
