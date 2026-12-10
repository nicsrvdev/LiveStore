// SigningErrorMappingTests.swift — 底层错误映射判别测试
//
// 2026-12-10 15:06 真机蜂窝统一续签刷新记录只有
// 「签名失败：签名失败，请重试。」：兜底映射把底层原文
// 吞掉且双重前缀。本组断言：非 LocalizedError 底层错误
// （门户 profile 解析的 DecodingError 为已证实可达类）
// 映射后原文进记录文案、无双重前缀；其余分支语义不变。

import Foundation
import XCTest

@testable import LiveStore

final class SigningErrorMappingTests: XCTestCase {

    /// profile 解析失败形态：DecodingError 不是
    /// LocalizedError，旧映射落兜底整句、原文丢失。
    func testDecodingErrorKeepsOriginalDetailWithoutDoublePrefix() {
        let error = DecodingError.dataCorrupted(
            DecodingError.Context(
                codingPath: [],
                debugDescription: "Missing required key 'Name'"
            )
        )
        let mapped = SigningErrorMapping.appError(for: error)
        XCTAssertEqual(mapped.code, "signing")
        XCTAssertTrue(
            mapped.message.contains("DecodingError"),
            "实际：\(mapped.message)"
        )
        XCTAssertTrue(
            mapped.message.contains("Missing required key 'Name'"),
            "实际：\(mapped.message)"
        )
        // 双重前缀回归：模板「签名失败：」只出现一次，
        // reason 不再自带整句「签名失败，请重试。」。
        XCTAssertFalse(
            mapped.message.contains("签名失败：签名失败"),
            "实际：\(mapped.message)"
        )
        XCTAssertFalse(
            mapped.message.contains("Signing failed: Signing failed"),
            "实际：\(mapped.message)"
        )
    }

    func testUnderlyingDetailExtractsDecodingContext() {
        let error = DecodingError.typeMismatch(
            String.self,
            DecodingError.Context(
                codingPath: [],
                debugDescription: "Expected key 'UUID' to be of type String"
            )
        )
        let detail = SigningErrorMapping.underlyingDetail(error)
        XCTAssertTrue(detail.contains("DecodingError"), "实际：\(detail)")
        XCTAssertTrue(detail.contains("typeMismatch"), "实际：\(detail)")
        XCTAssertTrue(
            detail.contains("Expected key 'UUID'"),
            "实际：\(detail)"
        )
    }

    func testUnderlyingDetailIncludesDomainAndCode() {
        let error = NSError(
            domain: "NSURLErrorDomain",
            code: -1001,
            userInfo: [NSLocalizedDescriptionKey: "The request timed out."]
        )
        let detail = SigningErrorMapping.underlyingDetail(error)
        XCTAssertTrue(
            detail.contains("domain=NSURLErrorDomain"),
            "实际：\(detail)"
        )
        XCTAssertTrue(detail.contains("code=-1001"), "实际：\(detail)")
        XCTAssertTrue(
            detail.contains("The request timed out."),
            "实际：\(detail)"
        )
    }

    func testUnderlyingDetailTruncatesLongOriginal() {
        let long = String(repeating: "x", count: 1000)
        let detail = SigningErrorMapping.underlyingDetail(
            DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: [], debugDescription: long
                )
            )
        )
        XCTAssertLessThanOrEqual(
            detail.count, SigningErrorMapping.detailLimit + 1
        )
        XCTAssertTrue(detail.hasSuffix("…"), "实际：\(detail)")
    }

    func testFailedRetryReasonCarriesDetail() {
        let mapped = SigningErrorMapping.failedRetryAppError(
            detail: "resolveAppID returned nil for com.example.app"
        )
        XCTAssertTrue(
            mapped.message.contains("resolveAppID returned nil"),
            "实际：\(mapped.message)"
        )
        XCTAssertFalse(
            mapped.message.contains("签名失败：签名失败"),
            "实际：\(mapped.message)"
        )
    }

    func testAppErrorPassesThroughUnchanged() {
        let original = AppError.network(reason: "boom")
        let mapped = SigningErrorMapping.appError(for: original)
        XCTAssertEqual(mapped.code, "network")
        XCTAssertEqual(mapped.message, original.message)
    }

    func testLocalizedErrorDescriptionPassesThrough() {
        struct Described: LocalizedError {
            var errorDescription: String? { "custom failure" }
        }
        let mapped = SigningErrorMapping.appError(for: Described())
        XCTAssertEqual(mapped.code, "signing")
        XCTAssertTrue(
            mapped.message.contains("custom failure"),
            "实际：\(mapped.message)"
        )
    }

    /// 描述为 nil 的 LocalizedError（如 CancellationError
    /// 形态）同样落兜底并保留原文，不吞成无信息整句。
    func testNilDescriptionLocalizedErrorKeepsDetail() {
        struct Silent: LocalizedError {
            var errorDescription: String? { nil }
        }
        let mapped = SigningErrorMapping.appError(for: Silent())
        XCTAssertTrue(
            mapped.message.contains("Silent"),
            "实际：\(mapped.message)"
        )
        XCTAssertFalse(
            mapped.message.contains("签名失败：签名失败"),
            "实际：\(mapped.message)"
        )
    }
}
