// AppGroupEntitlementDiagnosticTests.swift — 诊断判别文案组装
//
// 覆盖 entitled 空 / 非空两态：宿主签名缺 application-groups 时
// 诊断串为 entitled=[none]，展示必须明确是「无 / None」；有
// 授权时逐行列出全部 group（裸值 / team 后缀形原样）。解析
// 失败（无 entitled 段 / 截断）按空处理，不编造授权。

import Foundation
import XCTest

@testable import LiveStore

final class AppGroupEntitlementDiagnosticTests: XCTestCase {

    private let base = "group.com.nicsrvdev.livestore"
    private var suffixed: String { base + ".ABCDE12345" }

    // MARK: - entitled 非空

    func testParsesSingleEntitledIdentifier() {
        let diagnostic = "group=\(suffixed) entitled=[\(suffixed)] "
            + "container=/private/var/mobile/Containers/Shared/AppGroup/X "
            + "writable=yes"
        XCTAssertEqual(
            AppGroupEntitlementDiagnostic.entitledIdentifiers(
                fromDiagnostic: diagnostic
            ),
            [suffixed]
        )
        XCTAssertEqual(
            AppGroupEntitlementDiagnostic.displayText(
                fromDiagnostic: diagnostic, noneText: "无"
            ),
            suffixed
        )
    }

    func testParsesMultipleEntitledIdentifiersInOrder() {
        let diagnostic = "group=\(base) entitled=[\(base),\(suffixed)] "
            + "container=none writable=no"
        XCTAssertEqual(
            AppGroupEntitlementDiagnostic.entitledIdentifiers(
                fromDiagnostic: diagnostic
            ),
            [base, suffixed]
        )
        // 多个授权逐行列出，截图可逐个判别。
        XCTAssertEqual(
            AppGroupEntitlementDiagnostic.displayText(
                entitledIdentifiers: [base, suffixed], noneText: "None"
            ),
            "\(base)\n\(suffixed)"
        )
    }

    // MARK: - entitled 空

    func testEmptyEntitledShowsNoneText() {
        let diagnostic = "group=\(base) entitled=[none] "
            + "container=none writable=no"
        XCTAssertEqual(
            AppGroupEntitlementDiagnostic.entitledIdentifiers(
                fromDiagnostic: diagnostic
            ),
            []
        )
        XCTAssertEqual(
            AppGroupEntitlementDiagnostic.displayText(
                fromDiagnostic: diagnostic, noneText: "无"
            ),
            "无"
        )
        XCTAssertEqual(
            AppGroupEntitlementDiagnostic.displayText(
                entitledIdentifiers: [], noneText: "None"
            ),
            "None"
        )
    }

    // MARK: - 解析失败按空处理

    func testMalformedDiagnosticParsesAsEmpty() {
        for diagnostic in [
            "",
            "group=\(base)",
            "group=\(base) entitled=[\(base)",
            "group=\(base) entitled=[] container=none writable=no",
        ] {
            XCTAssertEqual(
                AppGroupEntitlementDiagnostic.entitledIdentifiers(
                    fromDiagnostic: diagnostic
                ),
                [],
                "诊断串 \(diagnostic) 应解析为空"
            )
            XCTAssertEqual(
                AppGroupEntitlementDiagnostic.displayText(
                    fromDiagnostic: diagnostic, noneText: "无"
                ),
                "无"
            )
        }
    }

    /// 真实诊断串自洽：解析结果与展示文案口径一致（空显无、
    /// 非空含每个 entitled），不预设本机签名形态。
    func testRealDiagnosticDisplayIsConsistent() {
        let diagnostic = Configuration.appGroupDiagnostic
        let entitled = AppGroupEntitlementDiagnostic.entitledIdentifiers(
            fromDiagnostic: diagnostic
        )
        let text = AppGroupEntitlementDiagnostic.displayText(
            fromDiagnostic: diagnostic, noneText: "无"
        )
        if entitled.isEmpty {
            XCTAssertEqual(text, "无")
            XCTAssertTrue(diagnostic.contains("entitled=[none]"))
        } else {
            for identifier in entitled {
                XCTAssertTrue(text.contains(identifier))
                XCTAssertTrue(diagnostic.contains(identifier))
            }
        }
    }
}
