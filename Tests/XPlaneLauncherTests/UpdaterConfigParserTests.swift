//
//  Copyright (c) 2026 Jeremie Corbier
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

final class UpdaterConfigParserTests: XCTestCase {

    var tempDir: URL!
    let fm = FileManager.default

    override func setUp() async throws {
        try await super.setUp()
        tempDir = fm.temporaryDirectory.appendingPathComponent("XLauncher_UpdaterTests_\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? fm.removeItem(at: tempDir)
        try await super.tearDown()
    }

    // MARK: - SkunkCrafts Updater Tests

    func testParseSkunkCraftsConfigPipeFormat() throws {
        let configFile = tempDir.appendingPathComponent("skunkcrafts_updater.cfg")
        let content = """
        # SkunkCrafts Updater Configuration
        name|ToLiss A321
        version|1.4.1
        url|https://updates.toliss.com/a321/
        """
        try content.write(to: configFile, atomically: true, encoding: .utf8)

        let service = SkunkCraftsUpdaterService.shared
        let config = service.parseConfig(at: configFile, defaultName: "DefaultName")

        XCTAssertNotNil(config)
        XCTAssertEqual(config?.name, "ToLiss A321")
        XCTAssertEqual(config?.version, "1.4.1")
        XCTAssertEqual(config?.remoteManifestURL, "https://updates.toliss.com/a321/")
    }

    func testParseSkunkCraftsWhitelist() {
        let whitelistContent = """
        # Metadata header lines
        name|Aircraft
        version|1.0

        # Whitelisted files
        plugins/sound.xpl|0xABCD1234|102400
        liveries/texture.dds|4294967295|2048000
        documentation/manual.pdf
        """

        let service = SkunkCraftsUpdaterService.shared
        let items = service.parseWhitelist(content: whitelistContent)

        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items[0].relativePath, "plugins/sound.xpl")
        XCTAssertEqual(items[0].expectedCRC, "0xABCD1234")
        XCTAssertEqual(items[0].expectedSize, 102400)

        XCTAssertEqual(items[1].relativePath, "liveries/texture.dds")
        XCTAssertEqual(items[1].expectedCRC, "4294967295")

        XCTAssertEqual(items[2].relativePath, "documentation/manual.pdf")
        XCTAssertNil(items[2].expectedCRC)
    }

    func testSkunkCraftsIgnoreMatching() {
        let service = SkunkCraftsUpdaterService.shared
        let ignoredSet: Set<String> = [
            "preferences/settings.cfg",
            "liveries/custom",
            "*.bak"
        ]

        XCTAssertTrue(service.isIgnored(relativePath: "preferences/settings.cfg", ignoredSet: ignoredSet))
        XCTAssertTrue(service.isIgnored(relativePath: "liveries/custom/paint.png", ignoredSet: ignoredSet))
        XCTAssertTrue(service.isIgnored(relativePath: "plane.obj.bak", ignoredSet: ignoredSet))
        XCTAssertFalse(service.isIgnored(relativePath: "objects/plane.obj", ignoredSet: ignoredSet))
    }

    func testSkunkCraftsCRC32Parsing() {
        let service = SkunkCraftsUpdaterService.shared
        XCTAssertEqual(service.parseCRC32("4294967295"), UInt32(4294967295))
        XCTAssertEqual(service.parseCRC32("0xFFFFFFFF"), UInt32(0xFFFFFFFF))
        XCTAssertEqual(service.parseCRC32("0x1a2b3c4d"), UInt32(0x1a2b3c4d))
        XCTAssertNil(service.parseCRC32("invalid"))
    }

    // MARK: - X-Updater Tests

    func testParseXUpdaterSettingsIni() throws {
        let configFile = tempDir.appendingPathComponent("settings.ini")
        let content = """
        [General]
        product_name = FlightFactor 777-200ER
        product_version = 020100
        snapshot_num = 450
        update_url = https://update.x-plane.org
        user_name = pilot@flightfactor.aero
        license_key = ABCDE-12345
        productid = ff777_v2
        preferred_release_type = release
        """
        try content.write(to: configFile, atomically: true, encoding: .utf8)

        let service = XUpdaterService.shared
        let config = service.parseConfig(at: configFile, defaultName: "FF777")

        XCTAssertNotNil(config)
        XCTAssertEqual(config?.name, "FlightFactor 777-200ER")
        // 6-digit version format "020100" converts to "2.1.0"
        XCTAssertEqual(config?.version, "2.1.0")
        XCTAssertEqual(config?.snapshotNum, 450)
        XCTAssertEqual(config?.login, "pilot@flightfactor.aero")
        XCTAssertEqual(config?.licenseKey, "ABCDE-12345")
        XCTAssertEqual(config?.productId, "ff777_v2")
        XCTAssertFalse(config?.betaEnabled ?? true)
    }

    func testXUpdaterResolveLocalFilePNGDDSAndCaseInsensitivity() throws {
        let service = XUpdaterService.shared
        let texturesDir = tempDir.appendingPathComponent("objects")
        try fm.createDirectory(at: texturesDir, withIntermediateDirectories: true)

        // Create texture.dds on disk
        let ddsFile = texturesDir.appendingPathComponent("fuselage.dds")
        try "DDS DATA".write(to: ddsFile, atomically: true, encoding: .utf8)

        // Manifest requests objects/fuselage.png (PNG <-> DDS equivalence)
        let resolved = service.resolveLocalFile(itemPath: "objects/fuselage.png", in: tempDir)
        XCTAssertTrue(resolved.exists)
        XCTAssertEqual(resolved.actualURL?.lastPathComponent, "fuselage.dds")
    }

    private func record(_ content: String, in name: String, manifestPaths: [String] = []) throws -> String {
        let url = tempDir.appendingPathComponent(name)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
        try XUpdaterService.shared.recordInstalledRelease(in: tempDir, snapshotNum: 451, version: "2.1.3", manifestPaths: manifestPaths)
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testXUpdaterRecordsVersionInItsOriginalFormat() throws {
        let content = "[General]\r\n; version = 1\r\nproduct_version = 020100\r\nsnapshot_num = 450\r\nuser_name = pilot\r\n"
        XCTAssertEqual(
            try record(content, in: "settings.ini"),
            "[General]\r\n; version = 1\r\nproduct_version = 020103\r\nsnapshot_num = 451\r\nuser_name = pilot\r\n"
        )

        let config = XUpdaterService.shared.parseConfig(at: tempDir.appendingPathComponent("settings.ini"), defaultName: "X")
        XCTAssertEqual(config?.version, "2.1.3")
        XCTAssertEqual(config?.snapshotNum, 451)
    }

    func testXUpdaterRecordsVersionInJSON() throws {
        _ = try record(#"{"name": "X", "version": "2.1.0", "snapshot": 450}"#, in: "x-updater.json")
        let config = XUpdaterService.shared.parseConfig(at: tempDir.appendingPathComponent("x-updater.json"), defaultName: "D")
        XCTAssertEqual(config?.name, "X")
        XCTAssertEqual(config?.version, "2.1.3")
        XCTAssertEqual(config?.snapshotNum, 451)
    }

    func testXUpdaterLeavesForeignAndShippedSettingsAlone() throws {
        let foreign = "volume=3\nversion=7\n"
        XCTAssertEqual(try record(foreign, in: "settings.ini"), foreign)
        // Nothing usable was there, so the updater's own file is created.
        XCTAssertEqual(
            try String(contentsOf: tempDir.appendingPathComponent(".xupdater/settings.ini"), encoding: .utf8),
            "version=2.1.3\nsnapshot_num=451\n"
        )

        let shipped = "version=1\nsnapshot_num=1\n"
        XCTAssertEqual(try record(shipped, in: "x-updater.cfg", manifestPaths: ["X-Updater.cfg"]), shipped)
    }

    // MARK: - CSL Index Parser Tests

    func testCSLIndexParser() {
        let indexContent = """
        0 Comment line
        11%B737_Package%150000000%Reserve%2026-08-01%12:00
        10%B737_Package/xsb_aircraft.txt%4096%a1b2c3d4e5f6%2026-08-01%12:00
        10%B737_Package/objects/b738.obj%1024000%098f6bcd4621d373cade4e832627b4f6%2026-08-01%12:00
        11%A320_Package%200000000%Reserve%2026-08-01%12:00
        10%A320_Package/xsb_aircraft.txt%2048%e5f6a1b2c3d4%2026-08-01%12:00
        """

        let packages = CSLIndexParser.parseIndex(content: indexContent)

        XCTAssertEqual(packages.count, 2)
        XCTAssertEqual(packages[0].name, "A320_Package")
        XCTAssertEqual(packages[0].headerSize, 200000000)
        XCTAssertEqual(packages[0].files.count, 1)

        XCTAssertEqual(packages[1].name, "B737_Package")
        XCTAssertEqual(packages[1].headerSize, 150000000)
        XCTAssertEqual(packages[1].files.count, 2)
        XCTAssertEqual(packages[1].files[0].path, "B737_Package/xsb_aircraft.txt")
        XCTAssertEqual(packages[1].files[1].md5, "098f6bcd4621d373cade4e832627b4f6")
    }

    func testCSLPackageConfigParsing() {
        let iniContent = """
        [x-csl-package]
        ; not change
        remoteDir="."
        localDir="Resources/plugins/IVAO_CSL/CSL"

        [folders]
        ; additional folders prefixes
        PilotUI="Resources/plugins/ivao_pilot/PilotUI/data"
        Resources="Resources/plugins/IVAO_CSL"
        """

        let config = CSLPackageConfig.parse(content: iniContent)
        XCTAssertEqual(config.remoteDir, ".")
        XCTAssertEqual(config.localDir, "Resources/plugins/IVAO_CSL/CSL")
        XCTAssertEqual(config.folders["PilotUI"], "Resources/plugins/ivao_pilot/PilotUI/data")
        XCTAssertEqual(config.folders["Resources"], "Resources/plugins/IVAO_CSL")
    }

    func testAltitudeDestinationResolution() {
        let iniContent = """
        [x-csl-package]
        remoteDir="."
        localDir="Resources/plugins/IVAO_CSL/CSL"

        [folders]
        PilotUI="Resources/plugins/ivao_pilot/PilotUI/data"
        Resources="Resources/plugins/IVAO_CSL"
        """
        let config = CSLPackageConfig.parse(content: iniContent)

        let fakeXPlane = tempDir.appendingPathComponent("X-Plane")
        let fakeCSL = fakeXPlane.appendingPathComponent("Resources/plugins/IVAO_CSL/CSL")

        // 1. ALTITUDE/PilotUI/mtlList.xml -> <fakeXPlane>/Resources/plugins/ivao_pilot/PilotUI/data/mtlList.xml
        let mtlURL = CSLUpdaterService.resolveDestinationURL(
            fileItemPath: "ALTITUDE/PilotUI/mtlList.xml",
            packageName: "ALTITUDE",
            config: config,
            cslBaseFolder: fakeCSL,
            xPlaneBaseFolder: fakeXPlane
        )
        XCTAssertNotNil(mtlURL)
        XCTAssertTrue(mtlURL?.path.hasSuffix("Resources/plugins/ivao_pilot/PilotUI/data/mtlList.xml") ?? false)

        // 2. ALTITUDE/Resources/Doc8643.txt -> <fakeXPlane>/Resources/plugins/IVAO_CSL/Doc8643.txt
        let docURL = CSLUpdaterService.resolveDestinationURL(
            fileItemPath: "ALTITUDE/Resources/Doc8643.txt",
            packageName: "ALTITUDE",
            config: config,
            cslBaseFolder: fakeCSL,
            xPlaneBaseFolder: fakeXPlane
        )
        XCTAssertNotNil(docURL)
        XCTAssertTrue(docURL?.path.hasSuffix("Resources/plugins/IVAO_CSL/Doc8643.txt") ?? false)

        // 3. Regular model: B738/xsb_aircraft.txt -> <fakeCSL>/B738/xsb_aircraft.txt
        let cslModelURL = CSLUpdaterService.resolveDestinationURL(
            fileItemPath: "B738/xsb_aircraft.txt",
            packageName: "B738",
            config: nil,
            cslBaseFolder: fakeCSL,
            xPlaneBaseFolder: fakeXPlane
        )
        XCTAssertNotNil(cslModelURL)
        XCTAssertTrue(cslModelURL?.path.hasSuffix("Resources/plugins/IVAO_CSL/CSL/B738/xsb_aircraft.txt") ?? false)
    }

    func testAltitudeFilesIndexParsing() {
        let altitudeIndex = """
        0 X-CSL-Package index file; Version: ver.10-08-2026.19:27; Created: 10.08.2026 19:27:35;
        11%ALTITUDE%1049562%Reserve%29-07-2024%22:41:43
        10%ALTITUDE/Resources/Doc8643.txt%334474%0f82f77d9d19f87f3d6ae35814fc0d40%13.04.2024%20:42:38
        10%ALTITUDE/Resources/Contrail/Contrail.obj%189%31d0d5e4548de2dce43ff38313cc578f%16.10.2023%18:26:34
        10%ALTITUDE/PilotUI/mtlList.xml%687921%c3323fee685c09396031e59baab6725f%10.08.2026%19:27:30
        """

        let packages = CSLIndexParser.parseIndex(content: altitudeIndex)
        XCTAssertEqual(packages.count, 1)
        XCTAssertEqual(packages[0].name, "ALTITUDE")
        XCTAssertEqual(packages[0].files.count, 3)
        XCTAssertEqual(packages[0].files[2].path, "ALTITUDE/PilotUI/mtlList.xml")
        XCTAssertEqual(packages[0].files[2].sizeBytes, 687921)
    }

    func testAltitudeDestinationResolutionWhenDisabledInCentralFolder() throws {
        let iniContent = """
        [x-csl-package]
        remoteDir="."
        localDir="Resources/plugins/IVAO_CSL/CSL"

        [folders]
        PilotUI="Resources/plugins/ivao_pilot/PilotUI/data"
        Resources="Resources/plugins/IVAO_CSL"
        """
        let config = CSLPackageConfig.parse(content: iniContent)

        let fakeXPlane = tempDir.appendingPathComponent("X-Plane")
        let fakeCSL = fakeXPlane.appendingPathComponent("Resources/plugins/IVAO_CSL/CSL")
        let fakeCentral = tempDir.appendingPathComponent("CentralData")
        let fakeCentralIvaoPilot = fakeCentral.appendingPathComponent("Plugins/ivao_pilot/PilotUI/data")
        try fm.createDirectory(at: fakeCentralIvaoPilot, withIntermediateDirectories: true)

        // ivao_pilot is NOT present in fakeXPlane/Resources/plugins, only in fakeCentral/Plugins/ivao_pilot
        let mtlURL = CSLUpdaterService.resolveDestinationURL(
            fileItemPath: "ALTITUDE/PilotUI/mtlList.xml",
            packageName: "ALTITUDE",
            config: config,
            cslBaseFolder: fakeCSL,
            xPlaneBaseFolder: fakeXPlane,
            launcherDataFolder: fakeCentral
        )
        XCTAssertNotNil(mtlURL)
        XCTAssertEqual(mtlURL?.path, fakeCentralIvaoPilot.appendingPathComponent("mtlList.xml").path)
    }

    func testCSLLightsUpdaterDeduplication() throws {
        let pkgDir = tempDir.appendingPathComponent("TestPackage")
        try fm.createDirectory(at: pkgDir, withIntermediateDirectories: true)

        let xsbFile = pkgDir.appendingPathComponent("xsb_aircraft.txt")
        let xsbContent = """
        OBJ8_AIRCRAFT AFR_CRJ2
        ICAO CRJ2
        OBJ8 AIRCRAFT YES TestPackage/CRJ2.obj

        OBJ8_AIRCRAFT DLH_CRJ2
        ICAO CRJ2
        OBJ8 AIRCRAFT YES TestPackage/CRJ2.obj

        OBJ8_AIRCRAFT BAW_CRJ2
        ICAO CRJ2
        OBJ8 AIRCRAFT YES TestPackage/CRJ2.obj
        """
        try xsbContent.write(to: xsbFile, atomically: true, encoding: .utf8)

        let objFile = pkgDir.appendingPathComponent("CRJ2.obj")
        let objContent = """
        I
        800
        OBJ
        ANIM_begin
        ANIM_hide 0 0 libxplanemp/controls/landing_lites_on
        LIGHT_NAMED airplane_landing 1.0 2.0 3.0
        ANIM_end
        """
        try objContent.write(to: objFile, atomically: true, encoding: .utf8)

        var loggedMessages: [String] = []
        CSLLightsUpdater.shared.processPackage(packageURL: pkgDir, flashingBeacons: true) { msg in
            loggedMessages.append(msg)
        }

        // Even though xsb_aircraft.txt has 3 entries referencing CRJ2.obj, it should only be converted once
        XCTAssertEqual(loggedMessages.count, 1)
        XCTAssertEqual(loggedMessages.first, "[XP12 Lights] Converted CRJ2.obj (CRJ2)")
        XCTAssertTrue(fm.fileExists(atPath: pkgDir.appendingPathComponent("CRJ2.bak").path))
    }

    // MARK: - Version Comparison Tests

    func testVersionComparator() {
        XCTAssertTrue(VersionComparator.isNewer("1.14", than: "1.13"))
        XCTAssertFalse(VersionComparator.isNewer("1.13", than: "1.14"))
        XCTAssertFalse(VersionComparator.isNewer("1.14", than: "1.14"))

        XCTAssertTrue(VersionComparator.isNewer("1.10", than: "1.9"))
        XCTAssertFalse(VersionComparator.isNewer("1.9", than: "1.10"))

        XCTAssertTrue(VersionComparator.isNewer("v1.14", than: "1.13"))
        XCTAssertFalse(VersionComparator.isNewer("v1.13", than: "1.14"))

        XCTAssertTrue(VersionComparator.isNewer("2.0.0", than: "1.9.9"))
        XCTAssertTrue(VersionComparator.isNewer("2.0.0", than: "2.0.0-beta"))
        XCTAssertTrue(VersionComparator.isNewer("2.0.0-beta.2", than: "2.0.0-beta.1"))

        XCTAssertTrue(VersionComparator.isNewer("snapshot 2", than: "snapshot 1"))
        XCTAssertFalse(VersionComparator.isNewer("snapshot 1", than: "snapshot 2"))

        XCTAssertEqual(VersionComparator.compare("1.14", "1.13"), .orderedDescending)
        XCTAssertEqual(VersionComparator.compare("1.13", "1.14"), .orderedAscending)
        XCTAssertEqual(VersionComparator.compare("1.14", "1.14"), .orderedSame)
    }

    func testVersionComparatorHandlesAddonStyleSuffixes() {
        // Oldest to newest; every later entry must be newer than every earlier one.
        let ordered = [
            ["1.0a2", "1.0b5", "1.0b6", "1.0-rc1", "1.0", "1.0.1", "1.0.1.2"],
            ["12.1", "12.1r1", "12.1r2", "12.1r10", "12.2"],
            ["1.0", "1.0a", "1.0b", "1.1"],
            ["v1.12.1", "1.12.2b1", "v1.12.2"],
            ["2025.9.30", "2025.10.1"],
            ["20251001120000123456789", "20251001120000123456790"],
        ]
        for versions in ordered {
            for older in versions.indices {
                for newer in versions.indices where newer > older {
                    XCTAssertTrue(VersionComparator.isNewer(versions[newer], than: versions[older]), "\(versions[newer]) > \(versions[older])")
                    XCTAssertFalse(VersionComparator.isNewer(versions[older], than: versions[newer]), "\(versions[older]) < \(versions[newer])")
                }
            }
        }

        for (a, b) in [("1.0", "1.0.0"), ("V1.0", "1.0"), ("1.0R1", "1.0.0r1"), ("1.0-beta.2", "1.0b2"), ("1.0+5", "1.0+6")] {
            XCTAssertEqual(VersionComparator.compare(a, b), .orderedSame, "\(a) == \(b)")
        }
    }

    func testSkunkCraftsNewerLocalVersionNotDowngraded() async throws {
        let addonDir = tempDir.appendingPathComponent("BetterPushBack")
        try fm.createDirectory(at: addonDir, withIntermediateDirectories: true)

        let cfgFile = addonDir.appendingPathComponent("skunkcrafts_updater.cfg")
        let cfgContent = """
        zone|custom
        module|http://127.0.0.1:9/invalid
        name|BetterPushBack
        version|1.14
        """
        try cfgContent.write(to: cfgFile, atomically: true, encoding: .utf8)

        // When local version is 1.14 and remote is 1.13, it should never report an update available (downgrade)
        let config = SkunkCraftsConfig(name: "BetterPushBack", version: "1.14", remoteManifestURL: "http://127.0.0.1:9/invalid", baseURL: "http://127.0.0.1:9/invalid")
        XCTAssertFalse(VersionComparator.isNewer("1.13", than: "1.14"))
        XCTAssertTrue(VersionComparator.isNewer("1.14", than: "1.13"))
    }
}


