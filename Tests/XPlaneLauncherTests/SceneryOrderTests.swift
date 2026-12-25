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
final class SceneryOrderTests: XCTestCase {

    private let fm = FileManager.default
    private let names = ["A", "B", "C", "D", "E", "F", "G", "H"]
    private var tempDir: URL!
    private var dataFolder: URL!
    private var iniURL: URL!
    private var backupFolder: URL!
    private var manager: PluginManager!

    override func setUp() async throws {
        try await super.setUp()
        clearDefaults()
        tempDir = fm.temporaryDirectory.appendingPathComponent("XLauncher_OrderTests_\(UUID().uuidString)")
        dataFolder = tempDir.appendingPathComponent("Data")
        let xPlane = tempDir.appendingPathComponent("XPlane")
        let customScenery = PathService.shared.customSceneryFolder(for: xPlane)
        iniURL = PathService.shared.sceneryPacksIniURL(for: xPlane)
        backupFolder = PathService.shared.sceneryBackupFolder(in: dataFolder)

        for name in names {
            try fm.createDirectory(at: customScenery.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        for folder in [
            dataFolder!,
            PathService.shared.pluginsTargetFolder(for: xPlane),
            PathService.shared.aircraftTargetFolder(for: xPlane),
            PathService.shared.flyWithLuaScriptsFolder(for: xPlane)
        ] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try writeIni(names)

        manager = PluginManager()
        manager.launcherDataFolder = dataFolder
        manager.xPlanePath = xPlane
    }

    override func tearDown() async throws {
        try? fm.removeItem(at: tempDir)
        clearDefaults()
        try await super.tearDown()
    }

    private func clearDefaults() {
        for key in [UserDefaultsKey.sceneryGroups, .xPlanePath, .launcherDataFolder] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private func writeIni(_ order: [String]) throws {
        let lines = order.map { "SCENERY_PACK Custom Scenery/\($0)/\n" }.joined()
        try "I\n1000 Version\nSCENERY\n\n\(lines)".write(to: iniURL, atomically: true, encoding: .utf8)
    }

    private func orderOnDisk() throws -> [String] {
        try String(contentsOf: iniURL, encoding: .utf8)
            .components(separatedBy: .newlines)
            .filter { $0.hasPrefix("SCENERY_PACK") }
            .compactMap { $0.split(separator: "/").last.map(String.init) }
    }

    private func items(_ names: [String]) -> [Scenery] {
        names.compactMap { name in manager.scenery.first { $0.folderName == name } }
    }

    private func backups() -> [URL] {
        (try? fm.contentsOfDirectory(at: backupFolder, includingPropertiesForKeys: nil)) ?? []
    }

    /// Not valid UTF-8, so reading the file fails.
    private let unreadable = Data([0x49, 0x0A, 0xFF, 0xFE, 0xC3, 0x28])

    func testMovingSelectionKeepsListOrder() throws {
        manager.moveScenery(items: items(["D", "A", "C", "B"]), relativeTo: items(["G"])[0])
        XCTAssertEqual(try orderOnDisk(), ["E", "F", "G", "A", "B", "C", "D", "H"])
    }

    func testMovingSelectionToGroupKeepsListOrder() throws {
        let group = SceneryGroup(name: "Group", childFolderNames: ["G"])
        manager.sceneryGroups = [group]
        manager.moveSceneryToGroup(items: items(["D", "A", "C", "B"]), group: group)
        XCTAssertEqual(try orderOnDisk(), ["E", "F", "G", "A", "B", "C", "D", "H"])
        XCTAssertEqual(manager.sceneryGroups[0].childFolderNames, ["G", "A", "B", "C", "D"])
    }

    func testReorderBacksUpPreviousFile() throws {
        let before = try Data(contentsOf: iniURL)
        manager.moveScenery(items: items(["A"]), relativeTo: items(["C"])[0])
        XCTAssertEqual(backups().count, 1)
        XCTAssertEqual(try backups().first.map { try Data(contentsOf: $0) }, before)
    }

    func testToggleCreatesNoBackup() throws {
        manager.toggleScenery(items(["B"])[0])
        XCTAssertEqual(try orderOnDisk(), names)
        XCTAssertTrue(backups().isEmpty)
    }

    func testBackupsAreLimitedToTheNewest() throws {
        for _ in 0..<(SceneryService.maxIniBackups + 5) {
            manager.moveScenery(items: [manager.scenery[0]], relativeTo: manager.scenery[1])
        }
        XCTAssertEqual(backups().count, SceneryService.maxIniBackups)
    }

    func testUnreadableIniIsNeverOverwritten() throws {
        try unreadable.write(to: iniURL)
        // The file broke after the last scan.
        manager.toggleScenery(items(["B"])[0])
        XCTAssertEqual(try Data(contentsOf: iniURL), unreadable)
        XCTAssertNotNil(manager.lastErrorMessage)
    }

    func testFailedScanBlocksSavingUntilTheNextSuccessfulScan() throws {
        try unreadable.write(to: iniURL)
        manager.scanScenery()

        // Readable again, but the list in memory never saw this order.
        let external = Array(names.reversed())
        try writeIni(external)
        manager.saveSceneryOrder()
        XCTAssertEqual(try orderOnDisk(), external)

        manager.scanScenery()
        manager.saveSceneryOrder()
        XCTAssertEqual(try orderOnDisk(), external)
    }

    // MARK: - Changes from outside

    private var reversed: [String] { names.reversed() }

    func testToggleKeepsExternalOrder() throws {
        let item = items(["B"])[0]
        try writeIni(reversed)
        manager.toggleScenery(item)
        XCTAssertEqual(try orderOnDisk(), reversed)
        XCTAssertTrue(try String(contentsOf: iniURL, encoding: .utf8).contains("SCENERY_PACK_DISABLED Custom Scenery/B/"))
        XCTAssertEqual(manager.scenery.filter { !$0.isEnabled }.map(\.folderName), ["B"])
    }

    func testToggleAppliesTheRequestedStateNotTheOpposite() throws {
        let item = items(["B"])[0]
        try String(contentsOf: iniURL, encoding: .utf8)
            .replacingOccurrences(of: "SCENERY_PACK Custom Scenery/B/", with: "SCENERY_PACK_DISABLED Custom Scenery/B/")
            .write(to: iniURL, atomically: true, encoding: .utf8)
        manager.toggleScenery(item)
        XCTAssertFalse(items(["B"])[0].isEnabled)
    }

    func testToggleGroupKeepsExternalOrder() throws {
        let group = SceneryGroup(name: "Group", childFolderNames: ["A", "D", "H"])
        manager.sceneryGroups = [group]
        try writeIni(reversed)
        manager.toggleGroup(group, isEnabled: false)
        XCTAssertEqual(try orderOnDisk(), reversed)
        XCTAssertEqual(manager.scenery.filter { !$0.isEnabled }.map(\.folderName), ["H", "D", "A"])
    }

    func testMoveIsAppliedToTheExternalOrder() throws {
        let ids = Set(items(["A"]).map(\.id)), anchor = items(["G"])[0].id
        try writeIni(reversed)
        manager.moveScenery(ids: ids, before: anchor)
        XCTAssertEqual(try orderOnDisk(), ["H", "A", "G", "F", "E", "D", "C", "B"])
    }

    func testMoveToTheEnd() throws {
        manager.moveScenery(ids: Set(items(["C", "A"]).map(\.id)), before: nil)
        XCTAssertEqual(try orderOnDisk(), ["B", "D", "E", "F", "G", "H", "A", "C"])
    }

    func testMoveWithinScatteredGroupLeavesOtherPacksInPlace() throws {
        let group = SceneryGroup(name: "Group", childFolderNames: ["A", "D", "H"])
        manager.sceneryGroups = [group]
        manager.moveSceneryWithinGroup(group, ids: Set(items(["H"]).map(\.id)), before: items(["A"])[0].id)
        XCTAssertEqual(try orderOnDisk(), ["H", "B", "C", "A", "E", "F", "G", "D"])
    }

    func testRefreshAdoptsOrderKeepsIdsAndBacksUp() throws {
        let ids = Dictionary(uniqueKeysWithValues: manager.scenery.map { ($0.folderName, $0.id) })
        let before = try Data(contentsOf: iniURL)
        try writeIni(reversed)
        manager.refreshSceneryIfChanged()
        XCTAssertEqual(manager.scenery.map(\.folderName), reversed)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: manager.scenery.map { ($0.folderName, $0.id) }), ids)
        XCTAssertEqual(try backups().map { try Data(contentsOf: $0) }, [before])

        manager.refreshSceneryIfChanged()
        XCTAssertEqual(backups().count, 1)
    }

    func testMissingOrEmptyIniDoesNotDiscardTheKnownOrder() throws {
        try writeIni(reversed)
        manager.refreshSceneryIfChanged()

        try fm.removeItem(at: iniURL)
        manager.refreshSceneryIfChanged()
        XCTAssertEqual(manager.scenery.map(\.folderName), reversed)

        try Data().write(to: iniURL)
        manager.toggleScenery(items(["B"])[0])
        XCTAssertEqual(try orderOnDisk(), reversed)
    }

    func testActionRecoversOnceTheFileIsReadableAgain() throws {
        let item = items(["B"])[0]
        try unreadable.write(to: iniURL)
        manager.toggleScenery(item)
        XCTAssertTrue(items(["B"])[0].isEnabled)

        try writeIni(reversed)
        manager.toggleScenery(item)
        XCTAssertEqual(try orderOnDisk(), reversed)
        XCTAssertFalse(items(["B"])[0].isEnabled)
    }

    func testDeleteKeepsExternalOrder() throws {
        let pack = PathService.shared.dataFolder(.scenery, in: dataFolder).appendingPathComponent("Managed")
        try fm.createDirectory(at: pack, withIntermediateDirectories: true)
        manager.scanScenery()
        let item = items(["Managed"])[0]
        try writeIni(reversed + ["Managed"])
        manager.deleteScenery(item)
        XCTAssertEqual(try orderOnDisk(), reversed)
    }

    func testRescanLeavesCorrectLinksUntouched() throws {
        let pack = PathService.shared.dataFolder(.scenery, in: dataFolder).appendingPathComponent("Managed")
        try fm.createDirectory(at: pack, withIntermediateDirectories: true)
        manager.scanScenery()
        let link = iniURL.deletingLastPathComponent().appendingPathComponent("Managed").path
        let inode = try fm.attributesOfItem(atPath: link)[.systemFileNumber] as? Int
        manager.scanScenery()
        XCTAssertNotNil(inode)
        XCTAssertEqual(try fm.attributesOfItem(atPath: link)[.systemFileNumber] as? Int, inode)
    }
}
