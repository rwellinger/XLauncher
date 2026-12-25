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
            "skunkcrafts_updater_whitelist.txt": "plugin.xpl|12345\nskunkcrafts_updater.cfg|999\nGTN.ini|-1\nzero.ini|0\nmax.ini|4294967295\n",
            "plugin.xpl": "new",
            "GTN.ini": "vendor", "zero.ini": "vendor", "max.ini": "vendor",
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
        for name in ["GTN.ini", "zero.ini"] { try write("mine", to: name) }

        try await update()

        XCTAssertEqual(try read("plugin.xpl"), "new")
        XCTAssertEqual(try read("GTN.ini"), "mine")
        XCTAssertEqual(try read("zero.ini"), "mine")
        // Not there yet, so it is delivered.
        XCTAssertEqual(try read("max.ini"), "vendor")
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

    func testNewerProtocolIsRefused() async throws {
        DepotStub.files["skunkcrafts_updater.cfg"] = "version|2.0\nprotocol|2\n"
        do {
            _ = try await service.checkAddonStatus(folderURL: addon, config: config)
            XCTFail("Unsupported protocol must be reported")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("protocol 2"), error.localizedDescription)
        }
    }

    func testMergedConfigKeepsBetaDepotAndLineEndings() {
        let merged = service.mergedConfig(
            local: "# note\r\nversion=1\r\nmodule|beta\r\n",
            remote: "version|2\nmodule|stable\nzone|custom\nname|N\n",
            keepsDepot: true
        )
        XCTAssertEqual(merged, "# note\r\nversion=2\r\nmodule|beta\r\nname|N\r\n")
    }
}
