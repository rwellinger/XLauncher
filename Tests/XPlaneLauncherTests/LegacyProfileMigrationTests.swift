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

final class LegacyProfileMigrationTests: XCTestCase {

    private let store = LauncherSettingsStore.shared
    private let defaults = UserDefaults.standard
    private let selectedId = "E621E1F8-C36C-495A-93FC-0C247A3E6E5F"

    override func setUp() async throws {
        try await super.setUp()
        clearDefaults()
    }

    override func tearDown() async throws {
        clearDefaults()
        try await super.tearDown()
    }

    private func clearDefaults() {
        for key in [UserDefaultsKey.pluginProfiles, .selectedProfileId, .launchScripts, .scriptEnvVars] {
            defaults.removeObject(forKey: key)
        }
    }

    private let profiles = Data("""
    [
        {
            "id": "E621E1F8-C36C-495A-93FC-0C247A3E6E5F", "name": "Selected", "pluginFolderNames": ["A"],
            "scripts": [
                {"id": "00000000-0000-0000-0000-000000000001", "path": "/on.sh", "isEnabled": true},
                {"id": "00000000-0000-0000-0000-000000000002", "path": "/off.sh", "isEnabled": false}
            ],
            "environmentVariables": [
                {"id": "00000000-0000-0000-0000-000000000003", "key": "NETWORK", "value": "VATSIM"}
            ]
        },
        {
            "id": "E621E1F8-C36C-495A-93FC-0C247A3E6E60", "name": "Other", "pluginFolderNames": [],
            "scripts": [
                {"id": "00000000-0000-0000-0000-000000000004", "path": "/off.sh", "isEnabled": true},
                {"id": "00000000-0000-0000-0000-000000000005", "path": "/other.sh", "isEnabled": true}
            ],
            "environmentVariables": [
                {"id": "00000000-0000-0000-0000-000000000006", "key": "UNUSED", "value": "1"}
            ]
        },
        {"name": "Ancient", "pluginFolderNames": [], "shellScriptPath": "/ancient.sh"}
    ]
    """.utf8)

    private func summary() -> [String] {
        store.loadLaunchScripts().map { "\($0.path) \($0.isEnabled)" }
    }

    func testOnlySelectedProfileKeepsItsScriptsEnabled() throws {
        defaults.set(profiles, forKey: .pluginProfiles)
        defaults.set(selectedId, forKey: .selectedProfileId)
        try store.migrateLegacyProfiles()
        XCTAssertEqual(summary(), ["/on.sh true", "/off.sh false", "/other.sh false", "/ancient.sh false"])
    }

    func testNoSelectedProfileEnablesNothing() throws {
        defaults.set(profiles, forKey: .pluginProfiles)
        try store.migrateLegacyProfiles()
        XCTAssertEqual(store.loadLaunchScripts().count, 4)
        XCTAssertTrue(store.loadLaunchScripts().allSatisfy { !$0.isEnabled })
    }

    func testLegacyShellScriptOfSelectedProfileStaysEnabled() throws {
        let json = "[{\"id\": \"\(selectedId)\", \"name\": \"P\", \"pluginFolderNames\": [], \"shellScriptPath\": \"/start.sh\"}]"
        defaults.set(Data(json.utf8), forKey: .pluginProfiles)
        defaults.set(selectedId, forKey: .selectedProfileId)
        try store.migrateLegacyProfiles()
        XCTAssertEqual(summary(), ["/start.sh true"])
    }

    func testSelectedProfileVariablesOverrideGlobalOnes() throws {
        defaults.set(profiles, forKey: .pluginProfiles)
        defaults.set(selectedId, forKey: .selectedProfileId)
        store.saveScriptEnvironment([ScriptEnvVar(key: "EMAIL", value: "a@b.c"), ScriptEnvVar(key: "NETWORK", value: "IVAO")])
        try store.migrateLegacyProfiles()
        XCTAssertEqual(store.loadScriptEnvironment().map { "\($0.key)=\($0.value)" }, ["EMAIL=a@b.c", "NETWORK=VATSIM"])
    }

    func testMigrationRunsOnceAndKeepsTheOldData() throws {
        defaults.set(profiles, forKey: .pluginProfiles)
        try store.migrateLegacyProfiles()
        store.saveLaunchScripts([])
        try store.migrateLegacyProfiles()
        XCTAssertTrue(store.loadLaunchScripts().isEmpty)
        XCTAssertEqual(defaults.data(forKey: .pluginProfiles), profiles)
    }
}
