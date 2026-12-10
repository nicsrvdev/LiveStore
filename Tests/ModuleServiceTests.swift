// ModuleServiceTests.swift — 全局模块签名结果汇总
//
// 覆盖模块页「签名完成 0/1」现场的判定逻辑：签名器不抛错
// 但签后复查仍未签名必须记失败并透传复查原因；部分成功
// 如实计数、逐个原因；无证书 / 无模块分支。签名器与复查
// 均注入假实现，不碰真证书与 Keychain。
// 另覆盖模块文件夹（srv 2026-12-10）：文件夹 CRUD /
// 模块移动 / 指定映射 / 注入清单组装纯逻辑与临时目录
// 集成（客人以伪造 .app + LCAppInfo.plist 呈现）。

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

    // MARK: - 模块文件夹

    private func writeDummyDylib(
        named name: String, in directory: URL
    ) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        try Data(repeating: 0, count: 64).write(
            to: directory.appendingPathComponent(name)
        )
    }

    /// 伪造客人 .app（Info.plist + LCAppInfo.plist），
    /// 供 scanAll / 指定写入集成测试。
    @discardableResult
    private func writeGuest(
        id: String,
        name: String,
        isShared: Bool,
        tweakFolder: String?
    ) throws -> URL {
        let root = isShared
            ? paths.lcGroupBundlePath : paths.bundlePath
        let bundle = root.appendingPathComponent(
            name + ".app", isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: bundle, withIntermediateDirectories: true
        )
        let info: [String: Any] = [
            "CFBundleIdentifier": id,
            "CFBundleDisplayName": name,
        ]
        try PropertyListSerialization.data(
            fromPropertyList: info, format: .binary, options: 0
        ).write(to: bundle.appendingPathComponent("Info.plist"))
        var appInfo: [String: Any] = [
            "LCBundleIdentifier": id,
            "keepMe": 7,
        ]
        if let tweakFolder {
            appInfo["LCTweakFolder"] = tweakFolder
        }
        try PropertyListSerialization.data(
            fromPropertyList: appInfo, format: .binary, options: 0
        ).write(to: bundle.appendingPathComponent("LCAppInfo.plist"))
        return bundle
    }

    private func readAppInfo(bundle: URL) -> [String: Any] {
        NSDictionary(
            contentsOf: bundle.appendingPathComponent("LCAppInfo.plist")
        ) as? [String: Any] ?? [:]
    }

    func testValidatedFolderName() throws {
        XCTAssertEqual(
            try ModuleService.validatedFolderName("  My Tweaks "),
            "My Tweaks"
        )
        for invalid in [
            "", "   ", "a/b", ".hidden", "Foo.disabled",
            "Foo.dylib", "Foo.framework",
        ] {
            XCTAssertThrowsError(
                try ModuleService.validatedFolderName(invalid),
                "should reject \(invalid)"
            )
        }
    }

    /// 建文件夹 / 移入移出 / 全局与文件夹列表互斥 /
    /// 同名与跨根移动拒绝。
    func testFolderCreateMoveModuleInAndOut() throws {
        try writeDummyDylib(named: "A.dylib")
        let folder = try ModuleService.createFolder(
            name: "Games", isShared: false, paths: paths
        )
        XCTAssertThrowsError(try ModuleService.createFolder(
            name: "Games", isShared: false, paths: paths
        ))
        // 同名文件夹在共享根是另一个文件夹，允许。
        _ = try ModuleService.createFolder(
            name: "Games", isShared: true, paths: paths
        )

        let global = ModuleService.listModules(paths: paths)
        XCTAssertEqual(global.map(\.name), ["A.dylib"])
        try ModuleService.moveModule(
            global[0], to: folder, paths: paths
        )
        XCTAssertTrue(ModuleService.listModules(paths: paths).isEmpty)
        let folders = ModuleService.listFolders(paths: paths)
        let privateFolder = folders.first { !$0.isShared }
        XCTAssertEqual(privateFolder?.name, "Games")
        XCTAssertEqual(
            privateFolder?.modules.map(\.name), ["A.dylib"]
        )
        XCTAssertEqual(
            privateFolder?.modules.first?.folderName, "Games"
        )

        // 跨根移动拒绝（私有模块 → 共享文件夹）。
        let sharedFolder = folders.first { $0.isShared }
        XCTAssertThrowsError(try ModuleService.moveModule(
            privateFolder!.modules[0], to: sharedFolder, paths: paths
        ))

        // 移回全局。
        try ModuleService.moveModule(
            privateFolder!.modules[0], to: nil, paths: paths
        )
        XCTAssertEqual(
            ModuleService.listModules(paths: paths).map(\.name),
            ["A.dylib"]
        )

        // 目的地同名拒绝且不覆盖。
        try writeDummyDylib(named: "A.dylib", in: folder.url)
        let entry = ModuleService.listModules(paths: paths)[0]
        XCTAssertThrowsError(try ModuleService.moveModule(
            entry, to: folder, paths: paths
        ))
        XCTAssertEqual(
            ModuleService.listModules(paths: paths).map(\.name),
            ["A.dylib"]
        )
    }

    /// .framework 目录不是文件夹；.disabled 文件夹剥后缀
    /// 显示且其中模块记禁用。
    func testListFoldersExcludesFrameworkAndStripsDisabled() throws {
        try FileManager.default.createDirectory(
            at: paths.tweakPath.appendingPathComponent(
                "Sub.framework", isDirectory: true
            ),
            withIntermediateDirectories: true
        )
        let disabled = paths.tweakPath.appendingPathComponent(
            "Old.disabled", isDirectory: true
        )
        try writeDummyDylib(named: "B.dylib", in: disabled)
        let folders = ModuleService.listFolders(paths: paths)
        XCTAssertEqual(folders.map(\.name), ["Old"])
        XCTAssertEqual(folders.first?.isDisabled, true)
        XCTAssertEqual(folders.first?.modules.map(\.name), ["B.dylib"])
        XCTAssertEqual(folders.first?.modules.first?.isDisabled, true)
    }

    /// 重命名同步客人指定；删除（移回全局）不丢模块、
    /// 清除指定；删除连同内容；移回同名冲突预检不动。
    func testRenameAndDeleteFolderSyncAssignments() throws {
        let guest = try writeGuest(
            id: "com.example.a", name: "A",
            isShared: false, tweakFolder: "Games"
        )
        let folder = try ModuleService.createFolder(
            name: "Games", isShared: false, paths: paths
        )
        try writeDummyDylib(named: "A.dylib", in: folder.url)

        try ModuleService.renameFolder(
            folder, to: "Play", paths: paths
        )
        XCTAssertEqual(
            readAppInfo(bundle: guest)["LCTweakFolder"] as? String,
            "Play"
        )
        XCTAssertEqual(readAppInfo(bundle: guest)["keepMe"] as? Int, 7)
        let renamed = ModuleService.listFolders(paths: paths)[0]
        XCTAssertEqual(renamed.name, "Play")
        XCTAssertEqual(renamed.modules.map(\.name), ["A.dylib"])

        // 移回全局与根目录同名冲突：预检抛错，文件夹完好。
        try writeDummyDylib(named: "A.dylib")
        XCTAssertThrowsError(try ModuleService.deleteFolder(
            renamed, disposition: .moveContentsToRoot, paths: paths
        ))
        XCTAssertEqual(
            ModuleService.listFolders(paths: paths).count, 1
        )
        try FileManager.default.removeItem(
            at: paths.tweakPath.appendingPathComponent("A.dylib")
        )

        try ModuleService.deleteFolder(
            renamed, disposition: .moveContentsToRoot, paths: paths
        )
        XCTAssertTrue(ModuleService.listFolders(paths: paths).isEmpty)
        XCTAssertEqual(
            ModuleService.listModules(paths: paths).map(\.name),
            ["A.dylib"]
        )
        XCTAssertNil(readAppInfo(bundle: guest)["LCTweakFolder"])

        // 连同内容删除。
        let folder2 = try ModuleService.createFolder(
            name: "Trash", isShared: false, paths: paths
        )
        try writeDummyDylib(named: "C.dylib", in: folder2.url)
        try ModuleService.deleteFolder(
            folder2, disposition: .deleteContents, paths: paths
        )
        XCTAssertTrue(ModuleService.listFolders(paths: paths).isEmpty)
        XCTAssertEqual(
            ModuleService.listModules(paths: paths).map(\.name),
            ["A.dylib"]
        )
    }

    /// 指定映射纯逻辑：选中替换、未选中清除、异根不动、
    /// 已指定不重复变更。
    func testAssignmentChangesPureLogic() {
        let guests = [
            ModuleService.GuestFolderState(
                guestID: "a", isShared: false, tweakFolder: "Other"
            ),
            ModuleService.GuestFolderState(
                guestID: "b", isShared: false, tweakFolder: "Games"
            ),
            ModuleService.GuestFolderState(
                guestID: "c", isShared: false, tweakFolder: "Games"
            ),
            ModuleService.GuestFolderState(
                guestID: "d", isShared: true, tweakFolder: "Games"
            ),
            ModuleService.GuestFolderState(
                guestID: "e", isShared: false, tweakFolder: nil
            ),
        ]
        let changes = ModuleService.assignmentChanges(
            guests: guests, folderName: "Games",
            isShared: false, selectedGuestIDs: ["a", "c"]
        )
        XCTAssertEqual(changes, [
            ModuleService.AssignmentChange(
                guestID: "a", tweakFolder: "Games"
            ),
            ModuleService.AssignmentChange(
                guestID: "b", tweakFolder: nil
            ),
        ])
    }

    /// 指定集成：多选写入、取消清除、异根同名指定不动、
    /// 其余 plist 键保留。
    func testSetFolderAssignmentIntegration() throws {
        let guestA = try writeGuest(
            id: "com.example.a", name: "A",
            isShared: false, tweakFolder: "Other"
        )
        let guestB = try writeGuest(
            id: "com.example.b", name: "B",
            isShared: false, tweakFolder: "Games"
        )
        let guestShared = try writeGuest(
            id: "com.example.s", name: "S",
            isShared: true, tweakFolder: "Games"
        )
        _ = try ModuleService.createFolder(
            name: "Games", isShared: false, paths: paths
        )

        try ModuleService.setFolderAssignment(
            folderName: "Games", isShared: false,
            selectedGuestIDs: ["com.example.a"], paths: paths
        )
        XCTAssertEqual(
            readAppInfo(bundle: guestA)["LCTweakFolder"] as? String,
            "Games"
        )
        XCTAssertNil(readAppInfo(bundle: guestB)["LCTweakFolder"])
        XCTAssertEqual(
            readAppInfo(bundle: guestShared)["LCTweakFolder"]
                as? String,
            "Games"
        )
        XCTAssertEqual(
            readAppInfo(bundle: guestA)["keepMe"] as? Int, 7
        )
        XCTAssertEqual(
            ModuleService.assignedGuestIDs(
                folderName: "Games", isShared: false, paths: paths
            ),
            ["com.example.a"]
        )

        // 全部取消指定。
        try ModuleService.setFolderAssignment(
            folderName: "Games", isShared: false,
            selectedGuestIDs: [], paths: paths
        )
        XCTAssertNil(readAppInfo(bundle: guestA)["LCTweakFolder"])
        XCTAssertTrue(ModuleService.assignedGuestIDs(
            folderName: "Games", isShared: false, paths: paths
        ).isEmpty)
    }

    /// 注入清单：全局（非禁用）+ 指定文件夹递归（非
    /// 禁用）；未指定只有全局；文件夹禁用只有全局；
    /// 别的文件夹模块不进清单。
    func testInjectionModulesManifest() throws {
        try writeDummyDylib(named: "Global.dylib")
        try writeDummyDylib(named: "Off.dylib.disabled")
        let folder = try ModuleService.createFolder(
            name: "Games", isShared: false, paths: paths
        )
        try writeDummyDylib(named: "InFolder.dylib", in: folder.url)
        try writeDummyDylib(
            named: "Nested.dylib",
            in: folder.url.appendingPathComponent(
                "Sub", isDirectory: true
            )
        )
        try writeDummyDylib(
            named: "FolderOff.dylib.disabled", in: folder.url
        )
        let other = try ModuleService.createFolder(
            name: "Other", isShared: false, paths: paths
        )
        try writeDummyDylib(named: "Other.dylib", in: other.url)

        let assigned = ModuleService.injectionModules(
            isShared: false, tweakFolder: "Games", paths: paths
        )
        XCTAssertEqual(
            Set(assigned.map(\.name)),
            ["Global.dylib", "InFolder.dylib", "Nested.dylib"]
        )
        let unassigned = ModuleService.injectionModules(
            isShared: false, tweakFolder: nil, paths: paths
        )
        XCTAssertEqual(unassigned.map(\.name), ["Global.dylib"])

        // 文件夹改 .disabled 后指定不再加载其中模块。
        try FileManager.default.moveItem(
            at: folder.url,
            to: paths.tweakPath.appendingPathComponent(
                "Games.disabled", isDirectory: true
            )
        )
        let disabled = ModuleService.injectionModules(
            isShared: false, tweakFolder: "Games", paths: paths
        )
        XCTAssertEqual(disabled.map(\.name), ["Global.dylib"])
    }

    /// 签名覆盖文件夹内模块（全局 + 文件夹合计计数）。
    func testSignModulesCoversFolderModules() async throws {
        try writeDummyDylib(named: "Global.dylib")
        let folder = try ModuleService.createFolder(
            name: "Games", isShared: false, paths: paths
        )
        try writeDummyDylib(named: "InFolder.dylib", in: folder.url)
        final class NameBox: @unchecked Sendable {
            var names: [String] = []
        }
        let signed = NameBox()
        let outcome = await ModuleService.signModules(
            paths: paths,
            hasCertificate: { true },
            fileSigner: { urls in
                signed.names += urls.map(\.lastPathComponent)
            },
            signatureChecker: { _ in nil }
        )
        XCTAssertEqual(outcome.totalCount, 2)
        XCTAssertEqual(outcome.signedCount, 2)
        XCTAssertEqual(
            Set(signed.names), ["Global.dylib", "InFolder.dylib"]
        )
        XCTAssertTrue(outcome.isFullSuccess)
    }
}
