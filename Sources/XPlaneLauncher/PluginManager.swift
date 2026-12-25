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

import AppKit
import Foundation
import Observation

@MainActor
@Observable
class PluginManager {
    // Model typealiases for view compatibility
    typealias Plugin = XPlaneLauncher.Plugin
    typealias Aircraft = XPlaneLauncher.Aircraft
    typealias LuaScript = XPlaneLauncher.LuaScript
    typealias Scenery = XPlaneLauncher.Scenery
    typealias SceneryGroup = XPlaneLauncher.SceneryGroup
    typealias LaunchScript = XPlaneLauncher.LaunchScript
    typealias ScriptEnvVar = XPlaneLauncher.ScriptEnvVar

    // Injected / shared domain services
    private let pathService = PathService.shared
    private let symlinkService = SymlinkService.shared
    private let sceneryService = SceneryService.shared
    private let settingsStore = LauncherSettingsStore.shared
    private let launchService = LaunchService.shared

    private let defaults = UserDefaults.standard
    private var isLoading = true

    // MARK: - Paths

    var xPlanePath: URL? {
        didSet {
            guard !isLoading else { return }
            savePath()
            scanPlugins()
            scanScenery()
            scanAircraft()
            scanLuaScripts()
        }
    }

    var launcherDataFolder: URL? {
        didSet {
            guard !isLoading else { return }
            savePath()
            ensureLauncherDataDirectories()
            repairStaleLinks()
            scanPlugins()
            scanScenery()
            scanAircraft()
            scanLuaScripts()
        }
    }

    var pluginsDataFolder: URL? {
        launcherDataFolder.map { pathService.dataFolder(.plugins, in: $0) }
    }

    var sceneryDataFolder: URL? {
        launcherDataFolder.map { pathService.dataFolder(.scenery, in: $0) }
    }

    var aircraftDataFolder: URL? {
        launcherDataFolder.map { pathService.dataFolder(.aircraft, in: $0) }
    }

    var luaScriptsDataFolder: URL? {
        launcherDataFolder.map { pathService.dataFolder(.luaScripts, in: $0) }
    }

    var flyWithLuaModulesFolder: URL? {
        xPlanePath.map { pathService.flyWithLuaModulesFolder(for: $0) }
    }

    var flyWithLuaScriptsFolder: URL? {
        guard let xPlanePath = xPlanePath else { return nil }
        return pathService.flyWithLuaScriptsFolder(for: xPlanePath)
    }

    var cslPath: URL? {
        guard let xPlanePath = xPlanePath else { return nil }
        return pathService.cslFolder(for: xPlanePath)
    }

    // MARK: - App Preferences

    var enableCSLSupport: Bool = false {
        didSet {
            guard !isLoading else { return }
            defaults.set(enableCSLSupport, forKey: .enableCSLSupport)
        }
    }

    var enableCSLXP12Lights: Bool = false {
        didSet {
            guard !isLoading else { return }
            defaults.set(enableCSLXP12Lights, forKey: .enableCSLXP12Lights)
        }
    }

    var enableNavdataSupport: Bool = false {
        didSet {
            guard !isLoading else { return }
            defaults.set(enableNavdataSupport, forKey: .enableNavdataSupport)
        }
    }

    var hasCompletedWelcome: Bool = false {
        didSet {
            guard !isLoading else { return }
            defaults.set(hasCompletedWelcome, forKey: .hasCompletedWelcome)
        }
    }

    var isConfigured: Bool {
        xPlanePath != nil
    }

    // MARK: - Addon State

    var plugins: [Plugin] = []
    var scenery: [Scenery] = []
    /// False after a failed scan: `scenery` then does not reflect what is on disk
    /// and must not be written to scenery_packs.ini.
    private var isSceneryListReliable = true
    /// scenery_packs.ini as `scenery` last matched it. Different content on disk
    /// means that X-Plane, an installer or an editor has changed it since.
    private var lastSeenSceneryIni: Data?
    var aircraft: [Aircraft] = []
    var luaScripts: [LuaScript] = []

    var scriptEnvironment: [ScriptEnvVar] = [] {
        didSet {
            saveScriptEnvironment()
        }
    }
    var sceneryGroups: [SceneryGroup] = [] {
        didSet {
            saveSceneryGroups()
        }
    }

    /// Aircraft grouping folders the user has opened. Collapsed is the default,
    /// so a large fleet stays scannable; the choice is remembered per group.
    var expandedAircraftGroups: Set<String> = [] {
        didSet {
            guard !isLoading else { return }
            defaults.set(Array(expandedAircraftGroups).sorted(), forKey: .expandedAircraftGroups)
        }
    }

    func isAircraftGroupExpanded(_ group: String) -> Bool {
        expandedAircraftGroups.contains(group)
    }

    func toggleAircraftGroup(_ group: String) {
        if expandedAircraftGroups.contains(group) {
            expandedAircraftGroups.remove(group)
        } else {
            expandedAircraftGroups.insert(group)
        }
    }

    /// Shell scripts run before X-Plane starts.
    var launchScripts: [LaunchScript] = [] {
        didSet {
            guard !isLoading else { return }
            settingsStore.saveLaunchScripts(launchScripts)
        }
    }
    var lastErrorMessage: String? = nil

    // MARK: - Initialization

    init() {
        if let defaultFolder = PathService.defaultLauncherDataFolder {
            self.launcherDataFolder = defaultFolder
        }

        if let savedDataPath = defaults.string(forKey: .launcherDataFolder) {
            let url = URL(fileURLWithPath: savedDataPath)
            if pathService.isDirectory(at: url) {
                self.launcherDataFolder = url
            }
        }

        ensureLauncherDataDirectories()

        if let savedPath = defaults.string(forKey: .xPlanePath) {
            let url = URL(fileURLWithPath: savedPath)
            if pathService.isDirectory(at: url) {
                self.xPlanePath = url
            }
        }

        scanPlugins()
        scanScenery()
        scanAircraft()
        scanLuaScripts()

        migrateGroupedAircraft()

        if let saved = defaults.object(forKey: .expandedAircraftGroups) as? [String] {
            self.expandedAircraftGroups = Set(saved)
        }

        // Has to run before the two loads below: it fills both on the first start
        // after an update from a version that had profiles.
        do {
            try settingsStore.migrateLegacyProfiles()
        } catch {
            ConsoleLogger.shared.log("Could not read launch scripts from the old profiles: \(error.localizedDescription)", category: .launch, level: .error)
        }
        self.launchScripts = settingsStore.loadLaunchScripts()
        self.scriptEnvironment = settingsStore.loadScriptEnvironment()
        self.sceneryGroups = settingsStore.loadSceneryGroups()
        self.enableCSLSupport = defaults.bool(forKey: .enableCSLSupport)
        self.enableCSLXP12Lights = defaults.bool(forKey: .enableCSLXP12Lights)
        self.enableNavdataSupport = defaults.bool(forKey: .enableNavdataSupport)
        self.hasCompletedWelcome = defaults.bool(forKey: .hasCompletedWelcome)

        isLoading = false
    }

    // MARK: - Directory & Persistence Helpers

    func ensureLauncherDataDirectories() {
        guard let dataFolder = launcherDataFolder else { return }
        pathService.ensureDirectories(for: dataFolder)
    }

    func savePath() {
        if let path = xPlanePath {
            defaults.set(path.path, forKey: .xPlanePath)
        }
        if let path = launcherDataFolder {
            defaults.set(path.path, forKey: .launcherDataFolder)
        } else {
            defaults.removeObject(forKey: .launcherDataFolder)
        }
    }

    func saveScriptEnvironment() {
        settingsStore.saveScriptEnvironment(scriptEnvironment)
    }

    func saveSceneryGroups() {
        settingsStore.saveSceneryGroups(sceneryGroups)
    }

    // MARK: - Link Repair

    /// Repoints add-on links that broke because their source folder moved, so a
    /// changed central data folder keeps the current selection working instead of
    /// leaving every enabled add-on dangling.
    func repairStaleLinks() {
        guard let xPlanePath = xPlanePath else { return }

        if let dataFolder = pluginsDataFolder {
            symlinkService.repairStaleLinks(
                in: pathService.pluginsTargetFolder(for: xPlanePath),
                using: symlinkService.linkSources(in: dataFolder)
            )
        }

        if let dataFolder = aircraftDataFolder {
            symlinkService.repairStaleAircraftLinks(
                in: pathService.aircraftTargetFolder(for: xPlanePath),
                using: symlinkService.aircraftLinkSources(in: dataFolder)
            )
        }

        if let dataFolder = sceneryDataFolder {
            symlinkService.repairStaleLinks(
                in: pathService.customSceneryFolder(for: xPlanePath),
                using: symlinkService.linkSources(in: dataFolder)
            )
        }

        if let dataFolder = luaScriptsDataFolder, let targetFolder = flyWithLuaScriptsFolder, let modulesFolder = flyWithLuaModulesFolder {
            let sources = symlinkService.luaLinkSources(in: dataFolder)
            symlinkService.repairStaleLinks(in: targetFolder, using: sources.scripts)
            symlinkService.repairStaleLinks(in: modulesFolder, using: sources.modules)
        }
    }

    // MARK: - Migration

    /// Aircraft inside a grouping folder used to be managed as a single add-on
    /// named after the group. They are now managed individually, so installations
    /// that link the whole group have to be carried over.
    ///
    /// Idempotent: once migrated there is no group symlink left to replace, so a
    /// later launch finds nothing to do.
    private func migrateGroupedAircraft() {
        let groups = Dictionary(grouping: aircraft.compactMap { item -> (String, String)? in
            guard let group = item.groupName else { return nil }
            return (group, item.folderName)
        }, by: { $0.0 }).mapValues { $0.map(\.1) }

        guard !groups.isEmpty else { return }

        migrateGroupSymlinks(groups: groups)
    }

    /// Replaces a symlink pointing at a whole grouping folder with a real folder
    /// holding one link per aircraft, preserving what is currently enabled.
    private func migrateGroupSymlinks(groups: [String: [String]]) {
        guard let xPlanePath = xPlanePath, let dataFolder = aircraftDataFolder else { return }

        let targetFolder = pathService.aircraftTargetFolder(for: xPlanePath)
        var didRelink = false

        for (group, members) in groups {
            let groupLink = targetFolder.appendingPathComponent(group)
            // Only a link we own, pointing at this group in the data folder.
            guard symlinkService.isManagedSymlink(at: groupLink),
                  symlinkService.linkDestination(at: groupLink)?.standardizedFileURL
                    == dataFolder.appendingPathComponent(group).standardizedFileURL else { continue }

            do {
                try symlinkService.removeManagedLink(at: groupLink)
                for member in members {
                    try symlinkService.setAircraftEnabled(
                        folderName: member,
                        enabled: true,
                        dataFolder: dataFolder,
                        targetFolder: targetFolder
                    )
                }
                didRelink = true
            } catch {
                self.lastErrorMessage = "Failed to migrate aircraft group '\(group)': \(error.localizedDescription)"
            }
        }

        if didRelink {
            scanAircraft()
        }
    }

    // MARK: - Scanning

    func scanPlugins() {
        guard let xPlanePath = xPlanePath,
              let pluginsURL = pluginsDataFolder else {
            plugins = []
            return
        }

        let targetFolder = pathService.pluginsTargetFolder(for: xPlanePath)
        do {
            self.plugins = try symlinkService.scanPlugins(dataFolder: pluginsURL, targetFolder: targetFolder)
            ConsoleLogger.shared.log("Scanned \(self.plugins.count) plugins (\(self.plugins.filter { $0.isEnabled }.count) enabled)", category: .plugins)
        } catch {
            self.lastErrorMessage = "Error scanning plugins: \(error.localizedDescription)"
            ConsoleLogger.shared.log("Error scanning plugins: \(error.localizedDescription)", category: .plugins, level: .error)
        }
    }

    func scanAircraft() {
        guard let xPlanePath = xPlanePath,
              let aircraftFolder = aircraftDataFolder else {
            aircraft = []
            return
        }

        let targetFolder = pathService.aircraftTargetFolder(for: xPlanePath)
        do {
            self.aircraft = try symlinkService.scanAircraft(dataFolder: aircraftFolder, targetFolder: targetFolder)
            ConsoleLogger.shared.log("Scanned \(self.aircraft.count) aircraft (\(self.aircraft.filter { $0.isEnabled }.count) enabled)", category: .aircraft)
        } catch {
            self.lastErrorMessage = "Error scanning aircraft: \(error.localizedDescription)"
            ConsoleLogger.shared.log("Error scanning aircraft: \(error.localizedDescription)", category: .aircraft, level: .error)
        }
    }

    func scanLuaScripts() {
        guard let luaScriptsFolder = luaScriptsDataFolder else {
            luaScripts = []
            return
        }

        let targetFolder = flyWithLuaScriptsFolder
        do {
            self.luaScripts = try symlinkService.scanLuaScripts(dataFolder: luaScriptsFolder, targetFolder: targetFolder, modulesFolder: flyWithLuaModulesFolder)
            ConsoleLogger.shared.log("Scanned \(self.luaScripts.count) Lua scripts (\(self.luaScripts.filter { $0.isEnabled }.count) enabled)", category: .lua)
        } catch {
            self.lastErrorMessage = "Error scanning Lua scripts: \(error.localizedDescription)"
            ConsoleLogger.shared.log("Error scanning Lua scripts: \(error.localizedDescription)", category: .lua, level: .error)
        }
    }

    func scanScenery() {
        guard let xPlanePath = xPlanePath else {
            scenery = []
            return
        }

        let customSceneryURL = pathService.customSceneryFolder(for: xPlanePath)
        let iniURL = pathService.sceneryPacksIniURL(for: xPlanePath)
        // Taken before the scan: a change in between is then noticed later on
        // instead of being missed.
        lastSeenSceneryIni = try? sceneryService.readIniData(at: iniURL)
        do {
            // Packs keep their id across scans, so that a selection or a drag in
            // progress still refers to the same rows.
            var knownIds = Dictionary(scenery.map { ($0.folderName, $0.id) }, uniquingKeysWith: { first, _ in first })
            self.scenery = try sceneryService.scanScenery(
                customSceneryFolder: customSceneryURL,
                managedSceneryFolder: sceneryDataFolder,
                iniURL: iniURL
            ).map { item in
                guard let id = knownIds.removeValue(forKey: item.folderName) else { return item }
                return Scenery(
                    id: id,
                    name: item.name,
                    isEnabled: item.isEnabled,
                    folderName: item.folderName,
                    isManaged: item.isManaged,
                    iniLine: item.iniLine
                )
            }
            isSceneryListReliable = true
            ConsoleLogger.shared.log("Scanned \(self.scenery.count) scenery packs (\(self.scenery.filter { $0.isEnabled }.count) enabled)", category: .scenery)
        } catch {
            isSceneryListReliable = false
            self.lastErrorMessage = "Error scanning Custom Scenery: \(error.localizedDescription)"
            ConsoleLogger.shared.log("Error scanning Custom Scenery: \(error.localizedDescription)", category: .scenery, level: .error)
        }
    }

    /// Picks up changes other programs made to scenery_packs.ini. Every operation
    /// that ends in `saveSceneryOrder` has to call this first and stop when it
    /// returns false, because saving writes the whole list back.
    @discardableResult
    func syncScenery() -> Bool {
        guard isSceneryListReliable else {
            scanScenery()
            return isSceneryListReliable
        }
        return adoptExternalSceneryChanges()
    }

    /// For when the app comes to the front. Unlike `syncScenery` this does not
    /// retry a failed scan of an unchanged file, which would repeat its alert on
    /// every activation.
    func refreshSceneryIfChanged() {
        _ = adoptExternalSceneryChanges()
    }

    private func adoptExternalSceneryChanges() -> Bool {
        guard let xPlanePath = xPlanePath else { return true }
        let iniURL = pathService.sceneryPacksIniURL(for: xPlanePath)

        let onDisk: Data?
        do {
            onDisk = try sceneryService.readIniData(at: iniURL)
        } catch {
            self.lastErrorMessage = "Error reading scenery: \(error.localizedDescription)"
            ConsoleLogger.shared.log("Error reading scenery: \(error.localizedDescription)", category: .scenery, level: .error)
            return false
        }

        // A missing or empty file carries no order worth adopting; the list in
        // memory is the better version.
        guard let onDisk, onDisk != lastSeenSceneryIni, sceneryService.hasEntries(onDisk) else {
            return isSceneryListReliable
        }

        let previous = lastSeenSceneryIni
        scanScenery()
        guard isSceneryListReliable else { return false }

        ConsoleLogger.shared.log("Reloaded scenery_packs.ini after a change outside the launcher", category: .scenery)
        if let previous, sceneryService.hasEntries(previous),
           let change = sceneryService.backUpIfOrderChanged(from: previous, to: onDisk, backupFolder: sceneryBackupFolder) {
            logSceneryOrderChange(change)
        }
        return true
    }

    private var sceneryBackupFolder: URL? {
        launcherDataFolder.map { pathService.sceneryBackupFolder(in: $0) }
    }

    func saveSceneryOrder() {
        guard let xPlanePath = xPlanePath else { return }
        guard ensureSceneryListReliable(for: "scenery_packs.ini was not changed") else { return }
        let customSceneryURL = pathService.customSceneryFolder(for: xPlanePath)
        let iniURL = pathService.sceneryPacksIniURL(for: xPlanePath)

        do {
            let change = try sceneryService.saveSceneryOrder(
                scenery: scenery,
                customSceneryFolder: customSceneryURL,
                iniURL: iniURL,
                backupFolder: sceneryBackupFolder
            )
            lastSeenSceneryIni = try sceneryService.readIniData(at: iniURL)
            if let change {
                logSceneryOrderChange(change)
            }
            ConsoleLogger.shared.log("Saved scenery_packs.ini order with \(scenery.count) packs", category: .scenery)
        } catch {
            self.lastErrorMessage = "Failed to save scenery_packs.ini: \(error.localizedDescription)"
            ConsoleLogger.shared.log("Failed to save scenery_packs.ini: \(error.localizedDescription)", category: .scenery, level: .error)
        }
    }

    private func ensureSceneryListReliable(for consequence: String) -> Bool {
        guard !isSceneryListReliable else { return true }
        let message = "The scenery list could not be read, so \(consequence). Check scenery_packs.ini and try again."
        self.lastErrorMessage = message
        ConsoleLogger.shared.log(message, category: .scenery, level: .error)
        return false
    }

    private func logSceneryOrderChange(_ change: SceneryService.OrderChange) {
        let log = ConsoleLogger.shared
        log.log("scenery_packs.ini order changed (backup: \(change.backupURL?.path ?? "none"))", category: .scenery)
        log.log("  - Before: \(change.previous.joined(separator: " | "))", category: .scenery)
        log.log("  - After: \(change.current.joined(separator: " | "))", category: .scenery)
        if let backupError = change.backupError {
            log.log("Could not back up scenery_packs.ini: \(backupError)", category: .scenery, level: .error)
        }
    }

    // MARK: - Toggles

    func togglePlugin(_ plugin: Plugin) {
        guard let xPlanePath = xPlanePath,
              let pluginsFolder = pluginsDataFolder else { return }

        let targetFolder = pathService.pluginsTargetFolder(for: xPlanePath)
        let newEnabled = !plugin.isEnabled
        do {
            try symlinkService.setPluginEnabled(folderName: plugin.folderName, enabled: newEnabled, dataFolder: pluginsFolder, targetFolder: targetFolder)
            if let index = plugins.firstIndex(where: { $0.id == plugin.id }) {
                plugins[index].isEnabled = newEnabled
                ConsoleLogger.shared.log("\(newEnabled ? "Enabled" : "Disabled") plugin '\(plugin.name)'", category: .plugins)
            }
        } catch {
            self.lastErrorMessage = "Failed to \(plugin.isEnabled ? "disable" : "enable") plugin '\(plugin.name)': \(error.localizedDescription)"
            ConsoleLogger.shared.log("Failed to \(plugin.isEnabled ? "disable" : "enable") plugin '\(plugin.name)': \(error.localizedDescription)", category: .plugins, level: .error)
        }
    }

    func toggleAircraft(_ item: Aircraft) {
        guard let xPlanePath = xPlanePath,
              let aircraftFolder = aircraftDataFolder else { return }

        let targetFolder = pathService.aircraftTargetFolder(for: xPlanePath)
        let newEnabled = !item.isEnabled

        do {
            try symlinkService.setAircraftEnabled(folderName: item.folderName, enabled: newEnabled, dataFolder: aircraftFolder, targetFolder: targetFolder)
            if let index = aircraft.firstIndex(where: { $0.id == item.id }) {
                aircraft[index].isEnabled = newEnabled
                ConsoleLogger.shared.log("\(newEnabled ? "Enabled" : "Disabled") aircraft '\(item.name)'", category: .aircraft)
            }
        } catch {
            self.lastErrorMessage = "Failed to \(item.isEnabled ? "disable" : "enable") aircraft '\(item.name)': \(error.localizedDescription)"
            ConsoleLogger.shared.log("Failed to \(item.isEnabled ? "disable" : "enable") aircraft '\(item.name)': \(error.localizedDescription)", category: .aircraft, level: .error)
        }
    }

    /// Enables or disables every aircraft inside a grouping folder at once.
    func setAircraftGroupEnabled(_ group: String, isEnabled: Bool) {
        for item in aircraft where item.groupName == group && item.isEnabled != isEnabled {
            toggleAircraft(item)
        }
    }

    func toggleLuaScript(_ item: LuaScript) {
        guard let targetFolder = flyWithLuaScriptsFolder,
              let modulesFolder = flyWithLuaModulesFolder,
              let sourceRoot = luaScriptsDataFolder else { return }

        let newEnabled = !item.isEnabled

        do {
            try symlinkService.setLuaScriptEnabled(item: item, enabled: newEnabled, dataFolder: sourceRoot, targetFolder: targetFolder, modulesFolder: modulesFolder)
            if let index = luaScripts.firstIndex(where: { $0.id == item.id }) {
                luaScripts[index].isEnabled = newEnabled
                ConsoleLogger.shared.log("\(newEnabled ? "Enabled" : "Disabled") Lua script '\(item.name)'", category: .lua)
            }
        } catch {
            self.lastErrorMessage = "Failed to \(item.isEnabled ? "disable" : "enable") Lua script '\(item.name)': \(error.localizedDescription)"
            ConsoleLogger.shared.log("Failed to \(item.isEnabled ? "disable" : "enable") Lua script '\(item.name)': \(error.localizedDescription)", category: .lua, level: .error)
        }
    }

    func toggleScenery(_ item: Scenery) {
        guard item.isToggleable, syncScenery() else { return }
        guard let index = scenery.firstIndex(where: { $0.id == item.id }) else { return }

        var newItem = scenery[index]
        let wasEnabled = newItem.isEnabled
        // The sync may already have brought the state the user asked for.
        guard wasEnabled == item.isEnabled else { return }

        if !wasEnabled {
            if let xPlanePath = xPlanePath, let sceneryFolder = sceneryDataFolder {
                let customScenery = pathService.customSceneryFolder(for: xPlanePath)
                do {
                    try sceneryService.linkScenery(folderName: newItem.folderName, managedSceneryFolder: sceneryFolder, customSceneryFolder: customScenery)
                    newItem.isManaged = true
                } catch {
                    self.lastErrorMessage = "Failed to enable scenery '\(newItem.name)': \(error.localizedDescription)"
                    ConsoleLogger.shared.log("Failed to enable scenery '\(newItem.name)': \(error.localizedDescription)", category: .scenery, level: .error)
                    return
                }
            }
            newItem.isEnabled = true
            ConsoleLogger.shared.log("Enabled scenery '\(newItem.name)'", category: .scenery)
        } else {
            newItem.isEnabled = false
            ConsoleLogger.shared.log("Disabled scenery '\(newItem.name)'", category: .scenery)
        }

        scenery[index] = newItem
        saveSceneryOrder()
    }

    // MARK: - Scenery Grouping & Reordering

    func createGroup(name: String, with items: [Scenery]) {
        guard syncScenery() else { return }
        let result = sceneryService.createGroup(name: name, items: items, existingGroups: sceneryGroups, existingScenery: scenery)
        self.sceneryGroups = result.groups
        self.scenery = result.scenery
        saveSceneryOrder()
    }

    func deleteGroup(_ group: SceneryGroup) {
        self.sceneryGroups = sceneryService.deleteGroup(group: group, existingGroups: sceneryGroups)
    }

    func toggleGroup(_ group: SceneryGroup, isEnabled: Bool) {
        for folderName in group.childFolderNames {
            if let index = scenery.firstIndex(where: { $0.folderName == folderName }) {
                let item = scenery[index]
                if item.isEnabled != isEnabled {
                    toggleScenery(item)
                }
            }
        }
    }

    func renameGroup(_ group: SceneryGroup, newName: String) {
        if let index = sceneryGroups.firstIndex(where: { $0.id == group.id }) {
            sceneryGroups[index].name = newName
        }
    }

    /// Moves packs in front of `anchorId`, or to the end for `nil`. Takes ids
    /// instead of offsets because the sync may shift every position.
    func moveScenery(ids: Set<UUID>, before anchorId: UUID?) {
        guard syncScenery(), let reordered = reorder(scenery, moving: ids, before: anchorId) else { return }
        scenery = reordered
        saveSceneryOrder()
    }

    /// Reorders packs within their group. The members trade places among
    /// themselves, so packs outside the group stay where they are.
    func moveSceneryWithinGroup(_ group: SceneryGroup, ids: Set<UUID>, before anchorId: UUID?) {
        guard syncScenery() else { return }
        let slots = scenery.indices.filter { group.childFolderNames.contains(scenery[$0].folderName) }
        guard let reordered = reorder(slots.map { scenery[$0] }, moving: ids, before: anchorId) else { return }

        var newScenery = scenery
        for (slot, item) in zip(slots, reordered) {
            newScenery[slot] = item
        }
        scenery = newScenery
        saveSceneryOrder()
    }

    /// `nil` when there is nothing to move or the anchor no longer exists.
    private func reorder(_ list: [Scenery], moving ids: Set<UUID>, before anchorId: UUID?) -> [Scenery]? {
        let moving = list.filter { ids.contains($0.id) }
        var result = list.filter { !ids.contains($0.id) }
        guard !moving.isEmpty else { return nil }

        var insertAt = result.count
        if let anchorId {
            guard let index = result.firstIndex(where: { $0.id == anchorId }) else { return nil }
            insertAt = index
        }
        result.insert(contentsOf: moving, at: insertAt)
        return result
    }

    func moveSceneryToGroup(items: [Scenery], group: SceneryGroup) {
        guard syncScenery() else { return }
        let currentMembers = scenery.filter { group.childFolderNames.contains($0.folderName) }
        let itemFolders = Set(items.map { $0.folderName })
        // Callers collect a multi-selection from a Set, so its order is random.
        let items = scenery.filter { itemFolders.contains($0.folderName) }
        guard !items.isEmpty else { return }

        for (idx, _) in sceneryGroups.enumerated() {
            sceneryGroups[idx].childFolderNames.removeAll(where: { itemFolders.contains($0) })
        }

        if let index = sceneryGroups.firstIndex(where: { $0.id == group.id }) {
            sceneryGroups[index].childFolderNames.append(contentsOf: items.map { $0.folderName })

            var newScenery = scenery
            newScenery.removeAll(where: { itemFolders.contains($0.folderName) })

            var insertAt = newScenery.count
            if let lastMember = currentMembers.last,
               let targetIndex = newScenery.firstIndex(where: { $0.id == lastMember.id }) {
                insertAt = targetIndex + 1
            } else if let firstItem = items.first,
                      let originalIndex = scenery.firstIndex(where: { $0.id == firstItem.id }) {
                insertAt = min(originalIndex, newScenery.count)
            }

            newScenery.insert(contentsOf: items, at: insertAt)
            self.scenery = newScenery
            saveSceneryOrder()
        }
    }

    func moveScenery(items: [Scenery], relativeTo target: Scenery) {
        guard syncScenery(), scenery.contains(where: { $0.id == target.id }) else { return }
        let itemFolders = Set(items.filter { $0.id != target.id }.map { $0.folderName })
        // Callers collect a multi-selection from a Set, so its order is random.
        let validItems = scenery.filter { itemFolders.contains($0.folderName) }
        guard !validItems.isEmpty else { return }

        for (idx, _) in sceneryGroups.enumerated() {
            sceneryGroups[idx].childFolderNames.removeAll(where: { itemFolders.contains($0) })
        }

        if let targetGroup = sceneryGroups.first(where: { $0.childFolderNames.contains(target.folderName) }),
           let idx = sceneryGroups.firstIndex(where: { $0.id == targetGroup.id }) {
            sceneryGroups[idx].childFolderNames.append(contentsOf: validItems.map { $0.folderName })
        }

        var newScenery = scenery
        newScenery.removeAll(where: { itemFolders.contains($0.folderName) })

        if let newTargetIndex = newScenery.firstIndex(where: { $0.id == target.id }) {
            let insertIndex = min(newTargetIndex + 1, newScenery.count)
            newScenery.insert(contentsOf: validItems, at: insertIndex)
            self.scenery = newScenery
            saveSceneryOrder()
        }
    }

    func removeFromGroup(_ sceneryItem: Scenery) {
        for (idx, group) in sceneryGroups.enumerated() {
            if group.childFolderNames.contains(sceneryItem.folderName) {
                sceneryGroups[idx].childFolderNames.removeAll(where: { $0 == sceneryItem.folderName })
            }
        }
    }

    // MARK: - Add-on Deletion

    func deletePlugin(_ plugin: Plugin) {
        guard let dataFolder = pluginsDataFolder else { return }
        do {
            if let xPlanePath = xPlanePath {
                let targetFolder = pathService.pluginsTargetFolder(for: xPlanePath)
                try? symlinkService.setPluginEnabled(folderName: plugin.folderName, enabled: false, dataFolder: dataFolder, targetFolder: targetFolder)
            }

            let cleanName = try PathSecurity.sanitizePathComponent(plugin.folderName)
            let sourceURL = try PathSecurity.validateSubpath(relativePath: cleanName, within: dataFolder)
            if FileManager.default.fileExists(atPath: sourceURL.path) {
                try FileManager.default.removeItem(at: sourceURL)
            }

            scanPlugins()
            ConsoleLogger.shared.log("Deleted plugin '\(plugin.name)'", category: .plugins)
        } catch {
            self.lastErrorMessage = "Failed to delete plugin '\(plugin.name)': \(error.localizedDescription)"
            ConsoleLogger.shared.log("Failed to delete plugin '\(plugin.name)': \(error.localizedDescription)", category: .plugins, level: .error)
        }
    }

    func deleteAircraft(_ item: Aircraft) {
        guard let dataFolder = aircraftDataFolder else { return }
        do {
            if let xPlanePath = xPlanePath {
                let targetFolder = pathService.aircraftTargetFolder(for: xPlanePath)
                try? symlinkService.setAircraftEnabled(folderName: item.folderName, enabled: false, dataFolder: dataFolder, targetFolder: targetFolder)
            }

            // A grouped aircraft's folder name is a relative path ("Heli/AW109SP"),
            // so it has to go through validateSubpath rather than being treated as
            // a single component.
            let sourceURL = try PathSecurity.validateSubpath(relativePath: item.folderName, within: dataFolder)
            if FileManager.default.fileExists(atPath: sourceURL.path) {
                try FileManager.default.removeItem(at: sourceURL)
            }

            // Drop the grouping folder once its last aircraft is gone, mirroring
            // what SymlinkService does on the installation side.
            let groupURL = sourceURL.deletingLastPathComponent()
            if groupURL.standardizedFileURL != dataFolder.standardizedFileURL,
               let remaining = try? FileManager.default.contentsOfDirectory(at: groupURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]),
               remaining.isEmpty {
                try? FileManager.default.removeItem(at: groupURL)
            }

            scanAircraft()
            ConsoleLogger.shared.log("Deleted aircraft '\(item.name)'", category: .aircraft)
        } catch {
            self.lastErrorMessage = "Failed to delete aircraft '\(item.name)': \(error.localizedDescription)"
            ConsoleLogger.shared.log("Failed to delete aircraft '\(item.name)': \(error.localizedDescription)", category: .aircraft, level: .error)
        }
    }

    func deleteLuaScript(_ item: LuaScript) {
        guard let dataFolder = luaScriptsDataFolder else { return }
        do {
            if let targetFolder = flyWithLuaScriptsFolder, let modulesFolder = flyWithLuaModulesFolder {
                try? symlinkService.setLuaScriptEnabled(item: item, enabled: false, dataFolder: dataFolder, targetFolder: targetFolder, modulesFolder: modulesFolder)
            }

            let cleanName = try PathSecurity.sanitizePathComponent(item.folderName)
            let sourceURL = try PathSecurity.validateSubpath(relativePath: cleanName, within: dataFolder)
            if FileManager.default.fileExists(atPath: sourceURL.path) {
                try FileManager.default.removeItem(at: sourceURL)
            }

            scanLuaScripts()
            ConsoleLogger.shared.log("Deleted Lua script '\(item.name)'", category: .lua)
        } catch {
            self.lastErrorMessage = "Failed to delete Lua script '\(item.name)': \(error.localizedDescription)"
            ConsoleLogger.shared.log("Failed to delete Lua script '\(item.name)': \(error.localizedDescription)", category: .lua, level: .error)
        }
    }

    func deleteScenery(_ item: Scenery) {
        guard item.isManaged else {
            self.lastErrorMessage = "Cannot delete unmanaged scenery '\(item.name)'."
            return
        }
        guard let dataFolder = sceneryDataFolder, syncScenery() else { return }

        do {
            if let xPlanePath = xPlanePath {
                let customScenery = pathService.customSceneryFolder(for: xPlanePath)
                try? sceneryService.unlinkScenery(folderName: item.folderName, customSceneryFolder: customScenery)
            }

            let cleanName = try PathSecurity.sanitizePathComponent(item.folderName)
            let sourceURL = try PathSecurity.validateSubpath(relativePath: cleanName, within: dataFolder)
            if FileManager.default.fileExists(atPath: sourceURL.path) {
                try FileManager.default.removeItem(at: sourceURL)
            }

            removeFromGroup(item)
            scenery.removeAll { $0.id == item.id }
            saveSceneryOrder()
            scanScenery()
            ConsoleLogger.shared.log("Deleted scenery '\(item.name)'", category: .scenery)
        } catch {
            self.lastErrorMessage = "Failed to delete scenery '\(item.name)': \(error.localizedDescription)"
            ConsoleLogger.shared.log("Failed to delete scenery '\(item.name)': \(error.localizedDescription)", category: .scenery, level: .error)
        }
    }

    // MARK: - Script Management

    func addScript(name: String, path: String) {
        launchScripts.append(LaunchScript(path: path, isEnabled: true))
        ConsoleLogger.shared.log("Added launch script '\(name)'", category: .launch)
    }

    func deleteScript(_ script: LaunchScript) {
        let name = URL(fileURLWithPath: script.path).lastPathComponent
        launchScripts.removeAll { $0.id == script.id }
        ConsoleLogger.shared.log("Removed launch script '\(name)'", category: .launch)
    }

    func toggleScript(_ script: LaunchScript) {
        guard let index = launchScripts.firstIndex(where: { $0.id == script.id }) else { return }
        launchScripts[index].isEnabled.toggle()
        let name = URL(fileURLWithPath: script.path).lastPathComponent
        ConsoleLogger.shared.log("\(launchScripts[index].isEnabled ? "Enabled" : "Disabled") launch script '\(name)'", category: .launch)
    }

    // MARK: - Launch & Execution

    func launchXPlane() {
        guard let xPlanePath = xPlanePath else { return }

        ConsoleLogger.shared.log("Initiating launch sequence", category: .launch)

        for script in launchScripts where script.isEnabled {
            do {
                try launchService.executeShellScript(
                    at: script.path,
                    environment: scriptEnvironment
                )
            } catch {
                let err = AppError.scriptExecutionFailed(path: script.path, underlyingError: error.localizedDescription).localizedDescription
                self.lastErrorMessage = err
                ConsoleLogger.shared.log("Launch script failed: \(err)", category: .launch, level: .error)
            }
        }

        launchService.launchXPlane(
            at: xPlanePath,
            onSuccess: {
                NSApp.terminate(nil)
            },
            onFailure: { [weak self] error in
                self?.lastErrorMessage = "Failed to launch X-Plane: \(error.localizedDescription)"
            }
        )
    }
}
