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

import Foundation

/// Loads and saves the launcher settings that are stored as JSON.
final class LauncherSettingsStore: Sendable {
    static let shared = LauncherSettingsStore()

    // MARK: - Launch Scripts

    func loadLaunchScripts() -> [LaunchScript] {
        guard let data = UserDefaults.standard.data(forKey: .launchScripts),
              let scripts = try? JSONDecoder().decode([LaunchScript].self, from: data) else {
            return []
        }
        return scripts
    }

    func saveLaunchScripts(_ scripts: [LaunchScript]) {
        if let data = try? JSONEncoder().encode(scripts) {
            UserDefaults.standard.set(data, forKey: .launchScripts)
        }
    }

    // MARK: - Script Environment

    func loadScriptEnvironment() -> [ScriptEnvVar] {
        guard let data = UserDefaults.standard.data(forKey: .scriptEnvVars),
              let envData = try? JSONDecoder().decode([ScriptEnvVar].self, from: data) else {
            return []
        }
        return envData
    }

    func saveScriptEnvironment(_ env: [ScriptEnvVar]) {
        if let data = try? JSONEncoder().encode(env) {
            UserDefaults.standard.set(data, forKey: .scriptEnvVars)
        }
    }

    // MARK: - Scenery Groups

    func loadSceneryGroups() -> [SceneryGroup] {
        guard let data = UserDefaults.standard.data(forKey: .sceneryGroups),
              let groups = try? JSONDecoder().decode([SceneryGroup].self, from: data) else {
            return []
        }
        return groups
    }

    func saveSceneryGroups(_ groups: [SceneryGroup]) {
        if let data = try? JSONEncoder().encode(groups) {
            UserDefaults.standard.set(data, forKey: .sceneryGroups)
        }
    }

    // MARK: - Migration

    /// What is still needed from the profiles of earlier versions. Everything is
    /// optional so that no variant of the old format can make decoding fail.
    private struct LegacyProfile: Decodable {
        let id: UUID?
        let scripts: [LaunchScript]?
        let shellScriptPath: String?
        let environmentVariables: [ScriptEnvVar]?

        var allScripts: [LaunchScript] {
            if let scripts, !scripts.isEmpty { return scripts }
            guard let shellScriptPath, !shellScriptPath.isEmpty else { return [] }
            return [LaunchScript(path: shellScriptPath, isEnabled: true)]
        }
    }

    /// Earlier versions kept launch scripts and part of their environment inside
    /// profiles. The selected profile's scripts and variables are carried over as
    /// they were. Scripts of other profiles arrive disabled, so that nothing runs
    /// that did not run before. The old profile data is left in place.
    ///
    /// Runs once: afterwards `launchScripts` exists, even if it is empty.
    func migrateLegacyProfiles() throws {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: .launchScripts) == nil,
              let data = defaults.data(forKey: .pluginProfiles) else { return }

        let profiles = try JSONDecoder().decode([LegacyProfile].self, from: data)
        let selectedId = defaults.string(forKey: .selectedProfileId).flatMap(UUID.init(uuidString:))
        let selected = profiles.first { $0.id != nil && $0.id == selectedId }

        var scripts = selected?.allScripts ?? []
        var knownPaths = Set(scripts.map(\.path))
        for script in profiles.flatMap(\.allScripts) where knownPaths.insert(script.path).inserted {
            scripts.append(LaunchScript(path: script.path, isEnabled: false))
        }

        // Profile variables used to win over global ones with the same key.
        let profileVariables = selected?.environmentVariables ?? []
        if !profileVariables.isEmpty {
            let overridden = Set(profileVariables.map(\.key))
            saveScriptEnvironment(loadScriptEnvironment().filter { !overridden.contains($0.key) } + profileVariables)
        }
        saveLaunchScripts(scripts)
    }
}
