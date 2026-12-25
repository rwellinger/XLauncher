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

final class SceneryService: Sendable {
    static let shared = SceneryService()

    private var fileManager: FileManager { FileManager.default }
    private let kXPlaneCustomSceneryFileName = "scenery_packs.ini"

    // MARK: - Filesystem Helpers

    /// Reports whether a directory entry exists, without resolving symbolic links.
    /// `FileManager.fileExists` follows links, so a link whose target moved away
    /// reads as "missing" even though the entry is still there.
    private func entryExists(at url: URL) -> Bool {
        (try? fileManager.attributesOfItem(atPath: url.path)) != nil
    }

    private func isSymlink(at url: URL) -> Bool {
        let attributes = try? fileManager.attributesOfItem(atPath: url.path)
        return (attributes?[.type] as? String) == FileAttributeType.typeSymbolicLink.rawValue
    }

    /// A real directory, or a symbolic link that is meant to point at one —
    /// including links whose target is currently unavailable.
    private func isDirectoryOrLink(at url: URL) -> Bool {
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDir) {
            return isDir.boolValue
        }
        return isSymlink(at: url)
    }

    // MARK: - Reading scenery_packs.ini

    /// The raw content of scenery_packs.ini, or `nil` when there is no such file.
    /// An existing file that cannot be read throws: treating it as empty would
    /// discard the user's whole load order on the next save.
    private func readIni(at url: URL) throws -> String? {
        guard entryExists(at: url) else { return nil }
        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw AppError.custom("\(url.lastPathComponent) exists but cannot be read (\(error.localizedDescription))")
        }
    }

    private func parseEntries(_ content: String) -> [(line: String, folderName: String, enabled: Bool)] {
        content.components(separatedBy: .newlines).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.starts(with: "SCENERY_PACK") else { return nil }
            let isEnabled = trimmed.starts(with: "SCENERY_PACK ")
            let prefix = isEnabled ? "SCENERY_PACK " : "SCENERY_PACK_DISABLED "
            guard let last = trimmed.dropFirst(prefix.count).split(separator: "/").last else { return nil }
            return (line: trimmed, folderName: String(last), enabled: isEnabled)
        }
    }

    func scanScenery(
        customSceneryFolder: URL,
        managedSceneryFolder: URL?,
        iniURL: URL?
    ) throws -> [Scenery] {
        // Ensure managed scenery packs are linked in Custom Scenery
        if let managedURL = managedSceneryFolder, fileManager.fileExists(atPath: managedURL.path) {
            if let contents = try? fileManager.contentsOfDirectory(at: managedURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for url in contents {
                    if isDirectoryOrLink(at: url) {
                        try? linkScenery(folderName: url.lastPathComponent, managedSceneryFolder: managedURL, customSceneryFolder: customSceneryFolder)
                    }
                }
            }
        }

        // 1. Read scenery_packs.ini to establish order
        var iniItems: [(line: String, folderName: String, enabled: Bool)] = []
        var foundFolderNames: Set<String> = []

        if let iniPath = iniURL, let content = try readIni(at: iniPath) {
            iniItems = parseEntries(content)
            foundFolderNames = Set(iniItems.map(\.folderName))
        }

        // 2. Scan "Custom Scenery" for items NOT in INI
        var installedButNotInIni: [Scenery] = []
        if fileManager.fileExists(atPath: customSceneryFolder.path) {
            let csContents = try fileManager.contentsOfDirectory(at: customSceneryFolder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            for url in csContents {
                if url.lastPathComponent == kXPlaneCustomSceneryFileName { continue }

                if isDirectoryOrLink(at: url) {
                    let name = url.lastPathComponent
                    if !foundFolderNames.contains(name) {
                        installedButNotInIni.append(Scenery(
                            name: name,
                            isEnabled: true,
                            folderName: name,
                            isManaged: isSymlink(at: url),
                            iniLine: "SCENERY_PACK Custom Scenery/\(name)/"
                        ))
                    }
                }
            }
        }

        // 3. Construct final list
        var finalScenery: [Scenery] = []
        finalScenery.append(contentsOf: installedButNotInIni.sorted { $0.name < $1.name })

        for item in iniItems {
            let path = customSceneryFolder.appendingPathComponent(item.folderName)
            let isSpecialIdx = item.folderName.hasPrefix("*")

            if isSpecialIdx || entryExists(at: path) {
                finalScenery.append(Scenery(
                    name: item.folderName,
                    isEnabled: item.enabled,
                    folderName: item.folderName,
                    isManaged: !isSpecialIdx && isSymlink(at: path),
                    iniLine: item.line
                ))
            }
        }

        return finalScenery
    }

    /// What a save did to the load order that was on disk before it.
    struct OrderChange: Sendable {
        let previous: [String]
        let current: [String]
        /// Set when the previous file was copied to the backup folder.
        let backupURL: URL?
        /// Set when that copy failed; the save itself still went through.
        let backupError: String?
    }

    /// Writes the load order. Returns `nil` when the sequence of entries on disk
    /// stays the same, e.g. when a pack was merely enabled or disabled.
    @discardableResult
    func saveSceneryOrder(
        scenery: [Scenery],
        customSceneryFolder: URL,
        iniURL: URL,
        backupFolder: URL? = nil
    ) throws -> OrderChange? {
        var content = "I\n1000 Version\nSCENERY\n\n"

        for item in scenery {
            let line: String
            let isSpecialIdx = item.folderName.hasPrefix("*")
            let prefix = item.isEnabled ? "SCENERY_PACK " : "SCENERY_PACK_DISABLED "

            if isSpecialIdx {
                line = "\(prefix)\(item.folderName)"
            } else {
                line = "\(prefix)Custom Scenery/\(item.folderName)/"
            }

            if isSpecialIdx {
                content += line + "\n"
            } else {
                let path = customSceneryFolder.appendingPathComponent(item.folderName)
                if entryExists(at: path) {
                    content += line + "\n"
                }
            }
        }

        guard PathSecurity.isStrictlyContained(url: iniURL, within: customSceneryFolder) else {
            throw AppError.pathNotFound(iniURL.path)
        }

        let previousContent = try readIni(at: iniURL)
        let previous = previousContent.map { parseEntries($0).map(\.folderName) } ?? []
        let current = parseEntries(content).map(\.folderName)
        let orderChanged = previousContent != nil && previous != current

        // Only changes of the sequence are backed up. Applying a profile saves once
        // per toggled pack and would otherwise push every useful backup out.
        var backupURL: URL?
        var backupError: String?
        if orderChanged, let backupFolder {
            do {
                backupURL = try backUpIni(at: iniURL, to: backupFolder)
            } catch {
                backupError = error.localizedDescription
            }
        }

        try content.write(to: iniURL, atomically: true, encoding: .utf8)

        guard orderChanged else { return nil }
        return OrderChange(previous: previous, current: current, backupURL: backupURL, backupError: backupError)
    }

    // MARK: - Backups

    static let maxIniBackups = 20
    private static let backupPrefix = "scenery_packs-"

    private func backUpIni(at iniURL: URL, to folder: URL) throws -> URL {
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let stamp = Self.backupPrefix + formatter.string(from: Date())
        var target = folder.appendingPathComponent(stamp + ".ini")
        if entryExists(at: target) {
            target = folder.appendingPathComponent("\(stamp)-\(UUID().uuidString).ini")
        }
        try fileManager.copyItem(at: iniURL, to: target)

        // The timestamp makes the name order the chronological order.
        let backups = try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(Self.backupPrefix) && $0.pathExtension == "ini" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for old in backups.dropLast(Self.maxIniBackups) {
            try? fileManager.removeItem(at: old)
        }
        return target
    }

    func linkScenery(folderName: String, managedSceneryFolder: URL, customSceneryFolder: URL) throws {
        let cleanName = try PathSecurity.sanitizePathComponent(folderName)
        let linkURL = try PathSecurity.validateSubpath(relativePath: cleanName, within: customSceneryFolder)
        let sourceURL = try PathSecurity.validateSubpath(relativePath: cleanName, within: managedSceneryFolder)

        guard fileManager.fileExists(atPath: sourceURL.path) else {
            throw AppError.pathNotFound(sourceURL.path)
        }

        if isSymlink(at: linkURL) {
            // Stale link, e.g. left behind after the central data folder moved.
            try fileManager.removeItem(at: linkURL)
        } else if entryExists(at: linkURL) {
            // A real directory lives here — never replace unmanaged user content.
            return
        }

        try fileManager.createSymbolicLink(at: linkURL, withDestinationURL: sourceURL)
    }

    func unlinkScenery(folderName: String, customSceneryFolder: URL) throws {
        let cleanName = try PathSecurity.sanitizePathComponent(folderName)
        let linkURL = try PathSecurity.validateSubpath(relativePath: cleanName, within: customSceneryFolder)
        // Only ever remove the link itself, never a real scenery directory.
        // `isSymlink` also matches stale links, which `fileExists` would miss.
        if isSymlink(at: linkURL) {
            try fileManager.removeItem(at: linkURL)
        }
    }

    func createGroup(
        name: String,
        items: [Scenery],
        existingGroups: [SceneryGroup],
        existingScenery: [Scenery]
    ) -> (groups: [SceneryGroup], scenery: [Scenery]) {
        let folderNames = items.map { $0.folderName }
        let newGroup = SceneryGroup(name: name, childFolderNames: folderNames)

        var groups = existingGroups
        for folder in folderNames {
            for (idx, _) in groups.enumerated() {
                if let i = groups[idx].childFolderNames.firstIndex(of: folder) {
                    groups[idx].childFolderNames.remove(at: i)
                }
            }
        }
        groups.append(newGroup)

        var scenery = existingScenery
        if let firstItem = items.first,
           let firstIndex = scenery.firstIndex(where: { $0.folderName == firstItem.folderName }) {
            var remaining = scenery.filter { !folderNames.contains($0.folderName) }
            let insertIndex = min(firstIndex, remaining.count)
            let movingItems = scenery.filter { folderNames.contains($0.folderName) }
            remaining.insert(contentsOf: movingItems, at: insertIndex)
            scenery = remaining
        }

        return (groups, scenery)
    }

    func deleteGroup(group: SceneryGroup, existingGroups: [SceneryGroup]) -> [SceneryGroup] {
        var groups = existingGroups
        groups.removeAll { $0.id == group.id }
        return groups
    }

    func removeFromGroup(sceneryItem: Scenery, existingGroups: [SceneryGroup]) -> [SceneryGroup] {
        var groups = existingGroups
        for (idx, _) in groups.enumerated() {
            if let i = groups[idx].childFolderNames.firstIndex(of: sceneryItem.folderName) {
                groups[idx].childFolderNames.remove(at: i)
            }
        }
        return groups
    }
}
