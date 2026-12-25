//
//  Copyright (c) 2026 thWelly
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.
//

import XCTest
@testable import XPlaneLauncher

@MainActor
final class NavdataManagerTests: XCTestCase {

    private var xPlane: URL!
    private let fm = FileManager.default

    override func setUp() async throws {
        try await super.setUp()
        xPlane = fm.temporaryDirectory.appendingPathComponent("XLauncher_NavdataTests_\(UUID().uuidString)")
        try write("old", to: "Custom Data/earth_fix.dat")
        try write("old", to: "Custom Data/CIFP/LSZH.dat")
    }

    override func tearDown() async throws {
        try? fm.removeItem(at: xPlane)
        try await super.tearDown()
    }

    private func write(_ content: String, to path: String) throws {
        let url = xPlane.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    private func baseItem() throws -> DetectedNavdataItem {
        try XCTUnwrap(NavdataScanner().scanAddons(xPlaneURL: xPlane).first)
    }

    func testBackupOfCustomDataLeavesOutBackups() throws {
        try write("other", to: "Custom Data/Backup_Data/Other_1/file.dat")

        XCTAssertEqual(try NavdataManager.createBackup(for: try baseItem(), xPlaneURL: xPlane), 2)

        let backup = try XCTUnwrap(NavdataScanner().scanBackups(xPlaneURL: xPlane).first)
        XCTAssertEqual(Set(backup.verification.files.map(\.relative_path)), ["earth_fix.dat", "CIFP/LSZH.dat"])
    }

    func testBackupOfLinkedAddonWithSlashInItsNameIsFound() throws {
        let definition = NavdataAddonDefinition(id: "x", name: "X-Plane GNS430, FF757/767", formatKey: "x", relativeTargetPath: "Custom Data/GNS430")
        // The add-on is linked into X-Plane from the central data folder.
        try write("old", to: "Central/GNS430/a.dat")
        try fm.createSymbolicLink(
            at: xPlane.appendingPathComponent("Custom Data/GNS430"),
            withDestinationURL: xPlane.appendingPathComponent("Central/GNS430")
        )
        let item = DetectedNavdataItem(
            definition: definition,
            targetURL: xPlane.appendingPathComponent(definition.relativeTargetPath),
            isInstalled: true,
            isUpdateAvailable: true
        )

        XCTAssertEqual(try NavdataManager.createBackup(for: item, xPlaneURL: xPlane), 1)
        XCTAssertEqual(NavdataScanner().scanBackups(xPlaneURL: xPlane).map(\.verification.provider_name), [definition.name])
    }

    func testRestoreBringsBackTheOldFiles() async throws {
        _ = try NavdataManager.createBackup(for: try baseItem(), xPlaneURL: xPlane)
        try write("new", to: "Custom Data/earth_fix.dat")

        let manager = NavdataManager(authManager: NavigraphAuthManager(), xPlaneURL: xPlane)
        manager.scanAndRefresh()
        await manager.waitForScan()
        XCTAssertFalse(manager.isScanning)
        XCTAssertEqual(manager.backups.count, 1)

        try await manager.restoreBackup(try XCTUnwrap(manager.backups.first))
        await manager.waitForScan()
        XCTAssertEqual(try String(contentsOf: xPlane.appendingPathComponent("Custom Data/earth_fix.dat"), encoding: .utf8), "old")
        XCTAssertTrue(manager.backups.isEmpty)
    }

    func testRescanKeepsRowsBeingUpdated() async throws {
        let manager = NavdataManager(authManager: NavigraphAuthManager(), xPlaneURL: xPlane)
        manager.scanAndRefresh()
        await manager.waitForScan()
        manager.addons[0].isUpdating = true
        manager.addons[0].progress = 0.4

        manager.scanAndRefresh()
        manager.scanAndRefresh()
        await manager.waitForScan()
        XCTAssertEqual(manager.addons.first?.progress, 0.4)
        XCTAssertFalse(manager.isScanning)
    }

    func testClearingTheFolderDropsAScanInFlight() async throws {
        let manager = NavdataManager(authManager: NavigraphAuthManager(), xPlaneURL: xPlane)
        manager.scanAndRefresh()
        manager.xPlaneURL = nil
        await manager.waitForScan()
        XCTAssertTrue(manager.addons.isEmpty)
        XCTAssertFalse(manager.isScanning)
    }
}
