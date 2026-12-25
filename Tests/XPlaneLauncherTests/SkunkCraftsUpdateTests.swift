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

/// Serves a depot from memory; every path not listed answers with 404.
private final class DepotStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var files: [String: String] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let body = Self.files[String(url.path.dropFirst("/depot/".count))]
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class SkunkCraftsUpdateTests: XCTestCase {

    private var addon: URL!
    private let fm = FileManager.default
    private let config = SkunkCraftsConfig(name: "Test", version: "1.0b6", remoteManifestURL: "https://depot.invalid/depot/", baseURL: nil)

    private var service: SkunkCraftsUpdaterService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DepotStub.self]
        return SkunkCraftsUpdaterService(configuration: configuration)
    }

    override func setUp() async throws {
        try await super.setUp()
        addon = fm.temporaryDirectory.appendingPathComponent("XLauncher_SkunkTests_\(UUID().uuidString)")
        try fm.createDirectory(at: addon, withIntermediateDirectories: true)
        try write("name|Test\nversion|1.0b6\nmodule|https://depot.invalid/depot/\nliveries|false\n", to: "skunkcrafts_updater.cfg")
        DepotStub.files = [
            "skunkcrafts_updater.cfg": "name|Test\nversion|1.0\nmodule|https://new.invalid/\nliveries|true\n",
            "skunkcrafts_updater_whitelist.txt": "plugin.xpl|12345\nskunkcrafts_updater.cfg|999\nGTN.ini|-1\nnew.ini|-1\nempty.txt|0\n",
            "plugin.xpl": "new",
            "GTN.ini": "vendor", "new.ini": "vendor", "empty.txt": "",
        ]
    }

    override func tearDown() async throws {
        DepotStub.files = [:]
        try? fm.removeItem(at: addon)
        try await super.tearDown()
    }

    private func write(_ content: String, to name: String) throws {
        try content.write(to: addon.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func read(_ name: String) throws -> String {
        try String(contentsOf: addon.appendingPathComponent(name), encoding: .utf8)
    }

    private func update() async throws {
        try await service.downloadAndApplyUpdates(for: addon, config: config) { _, _ in }
    }

    func testInstallOnceFilesKeepTheUsersContent() async throws {
        for name in ["GTN.ini", "empty.txt"] { try write("mine", to: name) }

        try await update()

        XCTAssertEqual(try read("plugin.xpl"), "new")
        XCTAssertEqual(try read("GTN.ini"), "mine")
        // Not there yet, so it is delivered.
        XCTAssertEqual(try read("new.ini"), "vendor")
        // 0 is the ordinary checksum of an empty file.
        XCTAssertEqual(try read("empty.txt"), "")
    }

    func testInstallOnceFilesDoNotCountAsModified() async throws {
        let item = SkunkCraftsFileItem(relativePath: "GTN.ini", expectedCRC: "-1", expectedSize: nil)
        let url = addon.appendingPathComponent("GTN.ini")
        XCTAssertEqual(service.localState(of: item, at: url), .missing)
        try write("mine", to: "GTN.ini")
        XCTAssertEqual(service.localState(of: item, at: url), .intact)
    }

    func testUpdateRecordsVersionAndKeepsLocalSettings() async throws {
        try await update()
        XCTAssertEqual(try read("skunkcrafts_updater.cfg"), "name|Test\nversion|1.0\nmodule|https://new.invalid/\nliveries|false\n")
    }

    func testFailedDownloadKeepsTheInstalledVersion() async throws {
        DepotStub.files["plugin.xpl"] = nil
        do {
            try await update()
            XCTFail("An incomplete update must not succeed")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("plugin.xpl"), error.localizedDescription)
        }
        XCTAssertTrue(try read("skunkcrafts_updater.cfg").contains("version|1.0b6"))
    }

    func testMissingFileListKeepsTheInstalledVersion() async throws {
        DepotStub.files["skunkcrafts_updater_whitelist.txt"] = nil
        do {
            try await update()
            XCTFail("Without a file list there is nothing to install")
        } catch {}
        XCTAssertTrue(try read("skunkcrafts_updater.cfg").contains("version|1.0b6"))
    }

    func testReleaseAfterBetaIsOffered() async throws {
        let result = try await service.checkAddonStatus(folderURL: addon, config: config)
        XCTAssertTrue(result.isUpdateAvailable)
        XCTAssertEqual(result.latestVersion, "1.0")
    }

    func testUnreachableDepotIsNotReportedAsUpToDate() async throws {
        DepotStub.files = [:]
        do {
            _ = try await service.checkAddonStatus(folderURL: addon, config: config)
            XCTFail("A failed check must not look like a successful one")
        } catch {}
    }

    private func assertUpdateFails(_ expected: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        do {
            try await update()
            XCTFail("The update must fail", file: file, line: line)
        } catch {
            XCTAssertTrue(expected.isEmpty || error.localizedDescription.contains(expected), error.localizedDescription, file: file, line: line)
        }
        XCTAssertTrue(try read("skunkcrafts_updater.cfg").contains("version|1.0b6"), file: file, line: line)
    }

    func testLockedDepotIsLeftAlone() async throws {
        DepotStub.files["skunkcrafts_updater.cfg"] = "name|Test\nversion|1.0\nlocked|true\n"
        try await assertUpdateFails("publishing")
        XCTAssertFalse(fm.fileExists(atPath: addon.appendingPathComponent("plugin.xpl").path))
    }

    func testObsoleteFilesAreRemoved() async throws {
        try fm.createDirectory(at: addon.appendingPathComponent("folder"), withIntermediateDirectories: true)
        for name in ["old.png", "mine.png", "folder/old.obj", "skunkcrafts_updater_ignore.txt"] { try write("old.png", to: name) }
        let outside = addon.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString)")
        try "x".write(to: outside, atomically: true, encoding: .utf8)
        defer { try? fm.removeItem(at: outside) }
        // Folders, published files in another case, the user's own files and
        // paths outside the add-on must all survive.
        DepotStub.files["skunkcrafts_updater_blacklist.txt"] =
            "old.png\nfolder\nfolder/old.obj\nPlugin.xpl\nskunkcrafts_updater_ignore.txt\nskunkcrafts_updater.cfg\n../\(outside.lastPathComponent)\nmissing\n"

        let before = try await service.checkAddonStatus(folderURL: addon, config: config)
        XCTAssertTrue(before.statusMessage.contains("6 modified"), before.statusMessage)

        try await update()

        XCTAssertFalse(fm.fileExists(atPath: addon.appendingPathComponent("old.png").path))
        XCTAssertFalse(fm.fileExists(atPath: addon.appendingPathComponent("folder/old.obj").path))
        for name in ["mine.png", "folder", "plugin.xpl", "skunkcrafts_updater_ignore.txt", "skunkcrafts_updater.cfg"] {
            XCTAssertTrue(fm.fileExists(atPath: addon.appendingPathComponent(name).path), name)
        }
        XCTAssertTrue(fm.fileExists(atPath: outside.path))
    }

    func testObsoleteFilesStayWhenTheUpdateFails() async throws {
        try write("x", to: "old.png")
        DepotStub.files["skunkcrafts_updater_blacklist.txt"] = "old.png\n"
        DepotStub.files["plugin.xpl"] = nil
        try await assertUpdateFails("plugin.xpl")
        XCTAssertTrue(fm.fileExists(atPath: addon.appendingPathComponent("old.png").path))
    }

    func testDownloadOfWrongSizeIsRejected() async throws {
        DepotStub.files["skunkcrafts_updater_sizeslist.txt"] = "plugin.xpl|4\nGTN.ini|-1\n"
        try await assertUpdateFails("plugin.xpl")
        XCTAssertFalse(fm.fileExists(atPath: addon.appendingPathComponent("plugin.xpl").path))

        DepotStub.files["skunkcrafts_updater_sizeslist.txt"] = "plugin.xpl|3\nGTN.ini|-1\n"
        try await update()
        XCTAssertEqual(try read("plugin.xpl"), "new")
    }

    func testOutdatedListIsRejected() async throws {
        DepotStub.files["skunkcrafts_updater_sizeslist.txt"] = "plugin.xpl|3\n"
        DepotStub.files["skunkcrafts_updater_blacklist.txt"] = ""
        func publish(whitelist: UInt32) {
            let sizes = FileChecksum.crc32(of: Data("plugin.xpl|3\n".utf8))
            DepotStub.files["skunkcrafts_updater.cfg"] = "name|Test\nversion|1.0\nlists|\(whitelist);\(sizes);0\n"
        }
        publish(whitelist: 1)
        try await assertUpdateFails("outdated")

        publish(whitelist: FileChecksum.crc32(of: Data(DepotStub.files["skunkcrafts_updater_whitelist.txt"]!.utf8)))
        try await update()
        XCTAssertTrue(try read("skunkcrafts_updater.cfg").contains("version|1.0\n"))
    }

    func testManifestReplacesTheListsInProtocol2() async throws {
        DepotStub.files["skunkcrafts_updater.cfg"] = "name|Test\nversion|1.0\nprotocol|2\n"
        DepotStub.files["skunkcrafts_updater_whitelist.txt"] = nil
        try await assertUpdateFails("")

        DepotStub.files["skunkcrafts_updater_manifest.txt"] = "plugin.xpl|12345|4\nGTN.ini|-1|-1\n"
        try await assertUpdateFails("plugin.xpl")

        DepotStub.files["skunkcrafts_updater_manifest.txt"] = "plugin.xpl|12345|3\nGTN.ini|-1|-1\n"
        try await update()
        XCTAssertEqual(try read("plugin.xpl"), "new")
        XCTAssertEqual(try read("GTN.ini"), "vendor")
    }

    func testLiveriesAreSkippedWhenSwitchedOff() async throws {
        DepotStub.files["skunkcrafts_updater_whitelist.txt"]! += "liveries/a.png|1\n"
        // Not on the server: downloading it would fail the update.
        try await update()
        XCTAssertFalse(fm.fileExists(atPath: addon.appendingPathComponent("liveries").path))
    }

    func testMergedConfigKeepsBetaDepotAndLineEndings() {
        let merged = service.mergedConfig(
            local: "# note\r\nversion=1\r\nmodule|beta\r\n",
            remote: "version|2\nmodule|stable\nzone|custom\nname|N\nchannel.beta|https://x\nlists|1;2;3\n",
            keepsDepot: true
        )
        XCTAssertEqual(merged, "# note\r\nversion=2\r\nmodule|beta\r\nname|N\r\n")
    }
}
