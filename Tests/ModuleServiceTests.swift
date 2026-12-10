// ModuleServiceTests.swift — 全局模块签名结果汇总
//
// 覆盖模块页「签名完成 0/1」现场的判定逻辑：签名器不抛错
// 但签后复查仍未签名必须记失败并透传复查原因；部分成功
// 如实计数、逐个原因；无证书 / 无模块分支。签名器与复查
// 均注入假实现，不碰真证书与 Keychain。

import Foundation
import XCTest
@testable import LiveStore

final class ModuleServiceTests: XCTestCase {

    private var tempRoot: URL!
    private var paths: RuntimePaths!

    override func setUp() {
        super.setUp()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "LiveStoreModuleTests-\(UUID().uuidString)",
                isDirectory: true
            )
        paths = RuntimePaths(
            docRoot: tempRoot.appendingPathComponent(
                "Documents", isDirectory: true
            ),
            groupRoot: tempRoot.appendingPathComponent(
                "Group", isDirectory: true
            )
        )
        try! FileManager.default.createDirectory(
            at: paths.tweakPath, withIntermediateDirectories: true
        )
    }

    override func tearDown() {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        tempRoot = nil
        paths = nil
        super.tearDown()
    }

    /// 64 字节零文件：非 Mach-O，checkCodeSignature 判未签名、
    /// ARM64e fixup no-op（与 RuntimeTests 同口径）。
    private func writeDummyDylib(named name: String) throws {
        try Data(repeating: 0, count: 64).write(
            to: paths.tweakPath.appendingPathComponent(name)
        )
    }

    private struct StubError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func testSignModulesNoFiles() async {
        let outcome = await ModuleService.signModules(
            paths: paths,
            hasCertificate: { true },
            fileSigner: { _ in XCTFail("must not sign") },
            signatureChecker: { _ in nil }
        )
        XCTAssertTrue(outcome.noFiles)
        XCTAssertEqual(outcome.totalCount, 0)
        XCTAssertFalse(outcome.isFullSuccess)
    }

    func testSignModulesSkippedWithoutCertificate() async throws {
        try writeDummyDylib(named: "A.dylib")
        let outcome = await ModuleService.signModules(
            paths: paths,
            hasCertificate: { false },
            fileSigner: { _ in XCTFail("must not sign") },
            signatureChecker: { _ in nil }
        )
        XCTAssertTrue(outcome.skippedNoCertificate)
        XCTAssertEqual(outcome.signedCount, 0)
        XCTAssertEqual(outcome.totalCount, 1)
        XCTAssertFalse(outcome.isFullSuccess)
    }

    /// 签名器报成功但复查仍未签名（AMFI 拒绝签名形态的
    /// 现场）：记 0 成功 + 复查原因原文，不是「签名完成」。
    func testSignModulesRecheckFailureIsReportedWithReason() async throws {
        try writeDummyDylib(named: "FileImportFix.dylib")
        let outcome = await ModuleService.signModules(
            paths: paths,
            hasCertificate: { true },
            fileSigner: { _ in },
            signatureChecker: { _ in
                "F_CHECK_LV failed: errno 1 (Operation not permitted)"
            }
        )
        XCTAssertEqual(outcome.signedCount, 0)
        XCTAssertEqual(outcome.totalCount, 1)
        XCTAssertEqual(outcome.failures, [
            ModuleService.SignFailure(
                name: "FileImportFix.dylib",
                reason: "F_CHECK_LV failed: errno 1 (Operation not permitted)"
            )
        ])
        XCTAssertFalse(outcome.isFullSuccess)
    }

    /// 部分成功：一个签后复查通过、一个签名抛错，计数与
    /// 逐个原因如实汇总，抛错不中断其余模块。
    func testSignModulesPartialSuccess() async throws {
        try writeDummyDylib(named: "A.dylib")
        try writeDummyDylib(named: "B.dylib")
        let outcome = await ModuleService.signModules(
            paths: paths,
            hasCertificate: { true },
            fileSigner: { urls in
                if urls.first?.lastPathComponent == "B.dylib" {
                    throw StubError(message: "team mismatch: ABC vs XYZ")
                }
            },
            signatureChecker: { _ in nil }
        )
        XCTAssertEqual(outcome.signedCount, 1)
        XCTAssertEqual(outcome.totalCount, 2)
        XCTAssertEqual(outcome.failures, [
            ModuleService.SignFailure(
                name: "B.dylib", reason: "team mismatch: ABC vs XYZ"
            )
        ])
        XCTAssertFalse(outcome.isFullSuccess)
    }

    func testSignModulesFullSuccess() async throws {
        try writeDummyDylib(named: "A.dylib")
        try writeDummyDylib(named: "B.dylib")
        let outcome = await ModuleService.signModules(
            paths: paths,
            hasCertificate: { true },
            fileSigner: { _ in },
            signatureChecker: { _ in nil }
        )
        XCTAssertEqual(outcome.signedCount, 2)
        XCTAssertEqual(outcome.totalCount, 2)
        XCTAssertTrue(outcome.failures.isEmpty)
        XCTAssertTrue(outcome.isFullSuccess)
    }

    /// 列表状态判定：未签名文件 isSigned=false，signableURL
    /// 指向文件本身；内部模块不进列表。
    func testListModulesSignedStateAndInternalFilter() throws {
        try writeDummyDylib(named: "A.dylib")
        try writeDummyDylib(named: "CZFKeepAlive.dylib")
        let entries = ModuleService.listModules(paths: paths)
        XCTAssertEqual(entries.map(\.name), ["A.dylib"])
        XCTAssertEqual(entries.first?.isSigned, false)
        XCTAssertEqual(
            entries.first?.signableURL.lastPathComponent, "A.dylib"
        )
    }
}
