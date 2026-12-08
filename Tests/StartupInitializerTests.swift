// StartupInitializerTests.swift — LiveStore final-decision audit fix (P1-3 + P1-4)
//
// StartupInitializer tests. Fixtures live under a temporary directory; the
// real Documents folder and the real App Group are never touched.
// Database uses the in-memory store.

import Foundation
import XCTest
@testable import LiveStore

final class StartupInitializerTests: XCTestCase {

    private var tempRoot: URL!
    private var paths: RuntimePaths!

    override func setUp() {
        super.setUp()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveStoreStartupTests-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        paths = RuntimePaths(
            docRoot: tempRoot.appendingPathComponent("Documents", isDirectory: true),
            groupRoot: tempRoot.appendingPathComponent("Group", isDirectory: true)
        )
        try! FileManager.default.createDirectory(at: paths.docRoot, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: paths.groupRoot!, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        tempRoot = nil
        paths = nil
        super.tearDown()
    }

    func testStartupInitializationAppliesDefaultStepsAndCreatesDirectories() async throws {
        let stack = try DatabaseStack(inMemory: true)
        let runner = MigrationRunner(stack: stack)
        let initializer = StartupInitializer(migrationRunner: runner, runtimePaths: paths)
        let applied = await initializer.run()
        XCTAssertEqual(applied, [1, 2])
        XCTAssertEqual(try runner.appliedVersions(), [1, 2])
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.lcGroupBundlePath.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.lcGroupDataPath.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.lcGroupTweakPath.path))
    }

    func testStartupInitializationIsIdempotent() async throws {
        let stack = try DatabaseStack(inMemory: true)
        let runner = MigrationRunner(stack: stack)
        let initializer = StartupInitializer(migrationRunner: runner, runtimePaths: paths)
        let firstRun = await initializer.run()
        XCTAssertEqual(firstRun, [1, 2])
        let secondRun = await initializer.run()
        XCTAssertEqual(secondRun, [])
        XCTAssertEqual(try runner.appliedVersions(), [1, 2])
    }

    func testStartupInitializationWithoutDatabaseStillCreatesDirectories() async {
        let initializer = StartupInitializer(migrationRunner: nil, runtimePaths: paths)
        let applied = await initializer.run()
        XCTAssertEqual(applied, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.lcGroupBundlePath.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.lcGroupDataPath.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.lcGroupTweakPath.path))
    }
}
