// LocalizedTextTests.swift — 下层本地化入口测试（Wave 6a P4）
//
// 覆盖：位置占位符格式化与参数顺序（en/zh 语序可不同）、
// %lld 整数参数、无参数时字面 % 不被误解析、缺键回退 key 本身、
// 经真实 .bundle 查 Localizable 表的端到端解析。

import Foundation
import XCTest

@testable import LiveStore

final class LocalizedTextTests: XCTestCase {

    // MARK: - 格式化 / 参数顺序

    func testPositionalPlaceholdersFollowTemplateOrder() {
        // 同一组参数，两种语序模板都按位置取参，不按出现顺序。
        XCTAssertEqual(
            LocalizedText.format(
                template: "%1$@ updated to %2$@", arguments: ["App", "2.0"]
            ),
            "App updated to 2.0"
        )
        XCTAssertEqual(
            LocalizedText.format(
                template: "已更新到 %2$@：%1$@", arguments: ["App", "2.0"]
            ),
            "已更新到 2.0：App"
        )
    }

    func testIntegerAndStringArguments() {
        XCTAssertEqual(
            LocalizedText.format(
                template: "%1$lld app(s) failed: %2$@",
                arguments: [3, "com.example.app"]
            ),
            "3 app(s) failed: com.example.app"
        )
        XCTAssertEqual(
            LocalizedText.format(
                template: "iOS %1$@ or later; this device is on %2$lld.%3$lld.%4$lld.",
                arguments: ["17.0", 26, 1, 0]
            ),
            "iOS 17.0 or later; this device is on 26.1.0."
        )
    }

    func testRepeatedPositionalPlaceholderReusesArgument() {
        // Runtime 文案（如 jit.error.toolNotInContainer）同一参数出现两次，
        // 位置占位符 %1$@ 重复使用应两次都填同一参数。
        XCTAssertEqual(
            LocalizedText.format(
                template: "%1$@ is not installed; install %1$@ first",
                arguments: ["StikDebug"]
            ),
            "StikDebug is not installed; install StikDebug first"
        )
    }

    func testNoArgumentsReturnsTemplateVerbatim() {
        // 无参数时不走 String(format:)，模板里的字面 % 原样保留。
        XCTAssertEqual(
            LocalizedText.format(template: "100% done", arguments: []),
            "100% done"
        )
    }

    // MARK: - 缺键回退

    func testMissingKeyFallsBackToKeyItself() {
        // 与 LS() / NSLocalizedString 一致：缺键返回 key，不崩溃、不返回空串。
        XCTAssertEqual(
            LocalizedText.string("localizedtext.test.missing.key"),
            "localizedtext.test.missing.key"
        )
        // 带参数的缺键同样回退 key 本身（key 无占位符，不做格式化）。
        XCTAssertEqual(
            LocalizedText.string("localizedtext.test.missing.key", "arg", 1),
            "localizedtext.test.missing.key"
        )
    }

    // MARK: - 经 bundle 查表

    func testResolveLooksUpLocalizableTableAndFormats() throws {
        let bundle = try makeTestBundle(strings: [
            "test.greeting": "Hello %1$@, %2$lld apps",
            "test.plain": "Plain text",
        ])
        XCTAssertEqual(
            LocalizedText.resolve(
                key: "test.greeting", bundle: bundle, arguments: ["srv", 2]
            ),
            "Hello srv, 2 apps"
        )
        XCTAssertEqual(
            LocalizedText.resolve(key: "test.plain", bundle: bundle, arguments: []),
            "Plain text"
        )
        XCTAssertEqual(
            LocalizedText.resolve(
                key: "test.absent", bundle: bundle, arguments: ["x"]
            ),
            "test.absent"
        )
    }

    // MARK: - 辅助

    /// 在临时目录造一个带 Localizable.strings 的 .bundle。
    /// en / zh-Hans / Base 三处放同一份，断言不依赖测试机语言。
    private func makeTestBundle(strings: [String: String]) throws -> Bundle {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalizedTextTests-\(UUID().uuidString).bundle")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let body = strings
            .map { "\"\($0.key)\" = \"\($0.value)\";" }
            .joined(separator: "\n")
        for lproj in ["en.lproj", "zh-Hans.lproj", "Base.lproj"] {
            let dir = root.appendingPathComponent(lproj)
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true
            )
            try body.write(
                to: dir.appendingPathComponent("Localizable.strings"),
                atomically: true, encoding: .utf8
            )
        }
        let bundle = try XCTUnwrap(Bundle(path: root.path))
        return bundle
    }
}
