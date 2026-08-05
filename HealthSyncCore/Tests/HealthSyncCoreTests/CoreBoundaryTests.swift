import Foundation
import XCTest
@testable import HealthSyncCore

/// `HealthSyncCore` 只能依賴 Foundation。
///
/// 這條界線是資料正確性的前提：CI 不 build App target，寫在 App 端的邏輯沒有測試網，
/// 所以會影響資料的判斷都必須留在 Core，而 Core 一旦 import 了平台框架就再也回不去。
final class CoreBoundaryTests: XCTestCase {
    private static let forbiddenImports = ["HealthKit", "UIKit", "SwiftUI", "AppKit", "WatchKit"]

    func testCoreDoesNotImportPlatformFrameworks() throws {
        var offenders: [String] = []

        for file in try Self.coreSourceFiles() {
            let contents = try String(contentsOf: file, encoding: .utf8)
            for line in contents.split(separator: "\n", omittingEmptySubsequences: false) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("import ") else { continue }
                let module = trimmed.dropFirst("import ".count).trimmingCharacters(in: .whitespaces)
                if Self.forbiddenImports.contains(module) {
                    offenders.append("\(file.lastPathComponent): \(trimmed)")
                }
            }
        }

        XCTAssertEqual(offenders, [], "Core 不得依賴平台框架")
    }

    func testTheScanActuallySeesTheSourceFiles() throws {
        let files = try Self.coreSourceFiles()
        XCTAssertGreaterThan(files.count, 5, "掃不到檔案的話上面那條測試永遠會過")
        XCTAssertTrue(files.contains { $0.lastPathComponent == "HealthSampleSource.swift" })
    }

    private static func coreSourceFiles() throws -> [URL] {
        // .../HealthSyncCore/Tests/HealthSyncCoreTests/CoreBoundaryTests.swift
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/HealthSyncCore", isDirectory: true)

        guard let enumerator = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil) else {
            return []
        }
        return enumerator.compactMap { $0 as? URL }.filter {
            // 開頭是點的略過：某些檔案系統會留下 `._` 副本。
            $0.pathExtension == "swift" && !$0.lastPathComponent.hasPrefix(".")
        }
    }
}
