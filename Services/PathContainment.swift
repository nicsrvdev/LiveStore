// PathContainment.swift — LiveStore Phase 8 P8-012
//
// 路径包含判定（S4 防逃逸共用）：断言目标路径位于指定目录之下。
//
// 不能直接用 standardizedFileURL.path 做前缀比较：真机上已存在的
// 目录标准化会把 /var 解析成 /private/var，而尚不存在的子路径保持
// /var，两边不对称会误杀合法路径（P8-010 解压 Payload/、P8-012
// 容器应用落盘路径均因此被拒）。这里两边都先解析已存在部分的
// 符号链接、再拼回未存在的尾段后比较；已存在部分含符号链接逃逸
// 时解析结果落在目录外，仍被拒绝。

import Foundation

/// 路径包含判定工具。
enum PathContainment {

    /// `path` 是否位于 `directory` 之下。
    ///
    /// - Parameter allowEqual: 为 true 时 `path == directory` 也算
    ///   包含；默认 false（必须严格在目录之下，与原前缀断言一致）。
    static func isPath(_ path: URL, under directory: URL, allowEqual: Bool = false) -> Bool {
        let directoryPath = resolvedPath(for: directory)
        let candidatePath = resolvedPath(for: path)
        if candidatePath == directoryPath {
            return allowEqual
        }
        let prefix = directoryPath == "/" ? "/" : directoryPath + "/"
        return candidatePath.hasPrefix(prefix)
    }

    /// 解析路径中已存在部分的符号链接，未存在的尾段原样拼回。
    ///
    /// 先标准化折叠 `.`/`..` 词法片段，再逐级上溯到已存在的祖先
    /// 解析符号链接，最后拼回尾段并再次标准化（尾段中的 `..` 已在
    /// 第一步折叠，不会借尾段逃逸）。
    static func resolvedPath(for url: URL) -> String {
        var existing = url.standardizedFileURL
        var tail: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path) {
            let component = existing.lastPathComponent
            guard !component.isEmpty, component != "/" else { break }
            tail.insert(component, at: 0)
            let parent = existing.deletingLastPathComponent()
            guard parent.path != existing.path else { break }
            existing = parent
        }
        var resolved = existing.resolvingSymlinksInPath().standardizedFileURL
        for component in tail {
            resolved.appendPathComponent(component)
        }
        return resolved.standardizedFileURL.path
    }
}
