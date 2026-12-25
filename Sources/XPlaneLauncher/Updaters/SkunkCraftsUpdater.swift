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

struct SkunkCraftsConfig: Sendable {
    var name: String
    var version: String?
    var remoteManifestURL: String?
    var baseURL: String?
}

struct SkunkCraftsFileItem: Sendable {
    let relativePath: String
    let expectedCRC: String?
    let expectedSize: Int64?
}

final class SkunkCraftsUpdaterService: Sendable {
    static let shared = SkunkCraftsUpdaterService()
    private var fileManager: FileManager { .default }
    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 300
        session = URLSession(configuration: configuration)
    }

    // MARK: - Config Detection & Parsing

    private let skunkcraftsFiles = [
        "skunkcrafts_updater.cfg",
        "skunkcrafts_updater_beta.cfg",
        "skunkcrafts_updater.json",
        "skunkcrafts_updater_config.txt"
    ]

    func matchConfig(in folderURL: URL, entries: Set<String>) -> URL? {
        for name in skunkcraftsFiles where entries.contains(name) {
            return folderURL.appendingPathComponent(name)
        }
        return nil
    }

    func findConfig(in folderURL: URL) -> URL? {
        let entries = (try? fileManager.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: nil, options: []))?
            .map(\.lastPathComponent) ?? []
        return matchConfig(in: folderURL, entries: Set(entries))
    }

    func parseConfig(at url: URL, defaultName: String) -> SkunkCraftsConfig? {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }

        var name = defaultName
        var version: String? = nil
        var remoteURL: String? = nil
        var baseURL: String? = nil

        let lines = content.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }

            let parts = trimmed.components(separatedBy: "|")
            if parts.count >= 2 {
                let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
                let val = parts[1].trimmingCharacters(in: .whitespaces)
                if key == "name" { name = val }
                else if key == "version" || key == "build" { version = val }
                else if key == "url" || key == "manifest_url" || key == "base_url" || key == "module" {
                    if key == "base_url" || key == "module" { baseURL = val; remoteURL = val }
                    else { remoteURL = val }
                }
            } else {
                let eqParts = trimmed.components(separatedBy: "=")
                if eqParts.count >= 2 {
                    let key = eqParts[0].trimmingCharacters(in: .whitespaces).lowercased()
                    let val = eqParts[1].trimmingCharacters(in: .whitespaces)
                    if key == "name" { name = val }
                    else if key == "version" || key == "build" { version = val }
                    else if key == "url" || key == "manifest_url" || key == "base_url" || key == "module" {
                        if key == "base_url" || key == "module" { baseURL = val; remoteURL = val }
                        else { remoteURL = val }
                    }
                }
            }
        }

        return SkunkCraftsConfig(name: name, version: version, remoteManifestURL: remoteURL, baseURL: baseURL)
    }

    // MARK: - Ignore & Blacklist Parsing

    func parseIgnoreFile(in folderURL: URL) -> Set<String> {
        let ignoreFileURL = folderURL.appendingPathComponent("skunkcrafts_updater_ignore.txt")
        guard let content = try? String(contentsOf: ignoreFileURL, encoding: .utf8) else {
            return []
        }
        return parseBlacklist(content: content)
    }

    func parseBlacklist(content: String) -> Set<String> {
        var paths = Set<String>()
        let lines = content.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let normalized = trimmed.replacingOccurrences(of: "\\", with: "/")
            paths.insert(normalized)
        }
        return paths
    }

    func isIgnored(relativePath: String, ignoredSet: Set<String>) -> Bool {
        let normalizedPath = relativePath.replacingOccurrences(of: "\\", with: "/")
        for ignoreEntry in ignoredSet {
            if normalizedPath == ignoreEntry || normalizedPath.hasPrefix(ignoreEntry + "/") {
                return true
            }
            if ignoreEntry.hasPrefix("*") {
                let suffix = ignoreEntry.dropFirst()
                if normalizedPath.hasSuffix(suffix) {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Manifest & Whitelist Parsing

    func parseWhitelist(content: String) -> [SkunkCraftsFileItem] {
        var items: [SkunkCraftsFileItem] = []
        let metadataKeys: Set<String> = ["name", "version", "build", "url", "manifest_url", "base_url", "module", "disabled", "locked", "zone", "liveries"]
        let lines = content.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let parts = trimmed.components(separatedBy: "|")
            if parts.count >= 2 {
                let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
                if metadataKeys.contains(key) {
                    continue
                }
                let rawPath = parts[0].trimmingCharacters(in: .whitespaces)
                let path = rawPath.hasPrefix("/") ? String(rawPath.dropFirst()) : rawPath
                let crc = parts[1].trimmingCharacters(in: .whitespaces)
                let size = parts.count >= 3 ? Int64(parts[2].trimmingCharacters(in: .whitespaces)) : nil
                items.append(SkunkCraftsFileItem(relativePath: path, expectedCRC: crc, expectedSize: size))
            } else if parts.count == 1 && parts[0].contains(".") {
                let rawPath = parts[0].trimmingCharacters(in: .whitespaces)
                let path = rawPath.hasPrefix("/") ? String(rawPath.dropFirst()) : rawPath
                items.append(SkunkCraftsFileItem(relativePath: path, expectedCRC: nil, expectedSize: nil))
            }
        }
        return items
    }

    // MARK: - Remote Data Fetching & CRC Verification

    /// Updater manifests are served with caching headers; a cached copy hides a
    /// freshly published version, so every request bypasses all caches.
    private static func uncachedRequest(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        URLCache.shared.removeCachedResponse(for: request)
        return request
    }

    private func fetchTextContent(from url: URL) async throws -> String {
        let (data, response) = try await session.data(for: Self.uncachedRequest(for: url))
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw URLError(.badServerResponse)
        }
        guard let content = String(data: data, encoding: .utf8) else {
            throw URLError(.cannotDecodeContentData)
        }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasPrefix("<!doctype") || trimmed.hasPrefix("<html") {
            throw URLError(.cannotParseResponse)
        }
        return content
    }

    func parseCRC32(_ string: String) -> UInt32? {
        let trimmed = string.trimmingCharacters(in: .whitespaces)
        if let dec = UInt32(trimmed) {
            return dec
        }
        // Some manifest generators write the checksum as a signed number.
        if let signed = Int32(trimmed) {
            return UInt32(bitPattern: signed)
        }
        if let hex = UInt32(trimmed.replacingOccurrences(of: "0x", with: ""), radix: 16) {
            return hex
        }
        return nil
    }

    // MARK: - Local File State

    enum LocalFileState: Equatable {
        case missing, intact, modified
        /// Present, but the manifest gives no usable checksum to compare with.
        case unverifiable
    }

    /// Checksums that mark a file as "install once": it is delivered when
    /// missing and belongs to the user afterwards (settings, caches).
    private static let installOnceChecksums: Set<UInt32> = [0, 0xFFFF_FFFF]

    func localState(of item: SkunkCraftsFileItem, at url: URL) -> LocalFileState {
        guard fileManager.fileExists(atPath: url.path) else { return .missing }
        guard let expected = item.expectedCRC.flatMap(parseCRC32) else { return .unverifiable }
        if Self.installOnceChecksums.contains(expected) { return .intact }
        guard let local = FileChecksum.crc32(of: url) else { return .unverifiable }
        return local == expected ? .intact : .modified
    }

    /// Files that hold the updater's own state on this machine. The depot's
    /// copies must never replace them.
    private func isClientFile(_ relativePath: String) -> Bool {
        let name = relativePath.lowercased()
        return name == "skunkcrafts_updater_ignore.txt"
            || (name.hasPrefix("skunkcrafts_updater") && name.hasSuffix(".cfg"))
    }

    // MARK: - Remote Depot

    private struct RemoteConfig {
        let content: String
        let entries: [(key: String, value: String)]

        init(content: String) {
            self.content = content
            entries = content.components(separatedBy: .newlines).compactMap(SkunkCraftsUpdaterService.configEntry)
        }

        subscript(key: String) -> String? { entries.first { $0.key == key }?.value }
    }

    private static func configEntry(in line: String) -> (key: String, value: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#"),
              let separator = trimmed.firstIndex(of: "|") ?? trimmed.firstIndex(of: "=") else { return nil }
        return (
            trimmed[..<separator].trimmingCharacters(in: .whitespaces).lowercased(),
            trimmed[trimmed.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        )
    }

    private func depotURL(for config: SkunkCraftsConfig) throws -> URL {
        guard var base = config.baseURL ?? config.remoteManifestURL else { throw URLError(.badURL) }
        if base.hasSuffix("skunkcrafts_updater.cfg") {
            base = String(base.dropLast("skunkcrafts_updater.cfg".count))
        }
        if !base.hasSuffix("/") {
            base += "/"
        }
        guard let url = URL(string: base) else { throw URLError(.badURL) }
        return url
    }

    private func fetchRemoteConfig(from depot: URL) async throws -> RemoteConfig {
        let config = RemoteConfig(content: try await fetchTextContent(from: depot.appendingPathComponent("skunkcrafts_updater.cfg")))
        // Newer depots publish a different file list. Without it an update would
        // change nothing but the version number, so refuse instead of guessing.
        if let level = config["protocol"].flatMap({ Int($0) }), level > 1 {
            throw AppError.custom("This add-on uses the newer SkunkCrafts protocol \(level), which XLauncher does not support yet. Use the SkunkCrafts Updater instead.")
        }
        return config
    }

    private func fetchWhitelist(from depot: URL) async throws -> [SkunkCraftsFileItem] {
        let content = try await fetchTextContent(from: depot.appendingPathComponent("skunkcrafts_updater_whitelist.txt"))
        return parseWhitelist(content: content).filter { !isClientFile($0.relativePath) }
    }

    /// Takes over what the depot publishes but keeps the lines only this
    /// machine knows about, such as a disabled update or skipped liveries.
    func mergedConfig(local: String, remote: String, keepsDepot: Bool) -> String {
        var localKeys: Set<String> = ["disabled", "locked", "liveries"]
        if keepsDepot { localKeys.formUnion(["module", "zone", "url", "base_url", "manifest_url"]) }

        var pending = RemoteConfig(content: remote).entries.filter { !localKeys.contains($0.key) }
        let lineEnding = local.contains("\r\n") ? "\r\n" : "\n"
        var lines = local.components(separatedBy: lineEnding)
        for index in lines.indices {
            guard let entry = Self.configEntry(in: lines[index]),
                  let match = pending.firstIndex(where: { $0.key == entry.key }) else { continue }
            let separator = lines[index].contains("|") ? "|" : "="
            lines[index] = entry.key + separator + pending.remove(at: match).value
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        lines += pending.map { "\($0.key)|\($0.value)" }
        return lines.joined(separator: lineEnding) + lineEnding
    }

    /// Records the installed release. Only called once every file is in place,
    /// because the version written here is what later checks compare against.
    private func recordInstalledRelease(_ remote: RemoteConfig, in addonFolder: URL) throws {
        let standardURL = addonFolder.appendingPathComponent("skunkcrafts_updater.cfg")
        guard let localURL = findConfig(in: addonFolder), localURL.pathExtension != "json",
              let local = try? String(contentsOf: localURL, encoding: .utf8) else {
            try remote.content.write(to: standardURL, atomically: true, encoding: .utf8)
            return
        }
        // A beta config points at its own depot, which must survive the update.
        let isBeta = localURL.lastPathComponent == "skunkcrafts_updater_beta.cfg"
        let merged = mergedConfig(local: local, remote: remote.content, keepsDepot: isBeta)
        if merged != local {
            try merged.write(to: localURL, atomically: true, encoding: .utf8)
        }
    }

    func checkAddonStatus(
        folderURL: URL,
        config: SkunkCraftsConfig,
        logHandler: @Sendable @escaping @MainActor (String) -> Void = { _ in }
    ) async throws -> (latestVersion: String?, isUpdateAvailable: Bool, needsRepair: Bool, statusMessage: String) {
        let baseURL = try depotURL(for: config)
        await logHandler("[SkunkCrafts] Checking \(config.name) from \(baseURL.absoluteString)...")

        // 1. Fetch remote skunkcrafts_updater.cfg
        let remoteVersion = try await fetchRemoteConfig(from: baseURL)["version"]
        await logHandler("[SkunkCrafts] Remote version: \(remoteVersion ?? "unknown")")

        // 2. Fetch remote whitelist (skunkcrafts_updater_whitelist.txt)
        var whitelistItems: [SkunkCraftsFileItem] = []
        do {
            whitelistItems = try await fetchWhitelist(from: baseURL)
            await logHandler("[SkunkCrafts] Fetched skunkcrafts_updater_whitelist.txt (\(whitelistItems.count) entries)")
        } catch {
            await logHandler("[SkunkCrafts] Could not fetch the file list of \(config.name), comparing versions only: \(error.localizedDescription)")
        }

        // 3. Fetch remote blacklist & read local ignore
        var ignoredSet = parseIgnoreFile(in: folderURL)
        let blacklistURL = baseURL.appendingPathComponent("skunkcrafts_updater_blacklist.txt")
        if let blacklistText = try? await fetchTextContent(from: blacklistURL) {
            ignoredSet.formUnion(parseBlacklist(content: blacklistText))
            await logHandler("[SkunkCrafts] Fetched skunkcrafts_updater_blacklist.txt")
        }

        // 4. Compare local CRC vs distant CRC for all whitelist files
        var modifiedCount = 0
        for item in whitelistItems {
            if isIgnored(relativePath: item.relativePath, ignoredSet: ignoredSet) {
                await logHandler("[SkunkCrafts] Ignored file: \(item.relativePath)")
                continue
            }

            let localFileURL: URL
            do {
                localFileURL = try PathSecurity.validateSubpath(relativePath: item.relativePath, within: folderURL)
            } catch {
                await logHandler("[SkunkCrafts] Insecure path rejected in whitelist: \(item.relativePath)")
                continue
            }

            switch localState(of: item, at: localFileURL) {
            case .missing:
                modifiedCount += 1
                await logHandler("[SkunkCrafts] Missing file: \(item.relativePath)")
            case .modified:
                modifiedCount += 1
                await logHandler("[SkunkCrafts] Modified file: \(item.relativePath)")
            case .intact, .unverifiable:
                break
            }
        }

        var versionMismatch = false
        var localIsNewer = false
        if let remoteVersion, let localVersion = config.version {
            versionMismatch = VersionComparator.isNewer(remoteVersion, than: localVersion)
            localIsNewer = VersionComparator.isNewer(localVersion, than: remoteVersion)
        }
        // Only a newer remote version counts as an update. Differing files at the
        // same version are almost always legitimate local configuration changes,
        // so they are reported as a repair hint instead of an offered download.
        // A local version ahead of the remote (pre-release, manual install) must
        // not be compared against the older manifest at all.
        let isUpdateAvailable = versionMismatch
        let needsRepair = !versionMismatch && !localIsNewer && modifiedCount > 0
        let latestVersion = localIsNewer ? config.version : (remoteVersion ?? config.version)

        var statusMessage = "Up to date"
        if versionMismatch, let rVersion = remoteVersion {
            if modifiedCount > 0 {
                statusMessage = "Update available (\(rVersion) - \(modifiedCount) modified files)"
            } else {
                statusMessage = "Update available (\(rVersion))"
            }
            await logHandler("[SkunkCrafts] Newer remote version found: Local '\(config.version ?? "none")' vs Remote '\(rVersion)'")
        } else if localIsNewer {
            await logHandler("[SkunkCrafts] Local version '\(config.version ?? "none")' is newer than remote '\(remoteVersion ?? "none")'. \(config.name) is up to date.")
        } else if needsRepair {
            statusMessage = "Up to date (\(modifiedCount) modified file\(modifiedCount > 1 ? "s" : ""))"
            await logHandler("[SkunkCrafts] \(config.name) is on the latest version; \(modifiedCount) file\(modifiedCount > 1 ? "s differ" : " differs") locally")
        } else {
            await logHandler("[SkunkCrafts] \(config.name) is up to date.")
        }

        return (latestVersion, isUpdateAvailable, needsRepair, statusMessage)
    }

    func downloadAndApplyUpdates(
        for addonFolder: URL,
        config: SkunkCraftsConfig,
        logHandler: @Sendable @escaping @MainActor (String) -> Void = { _ in },
        progressHandler: @Sendable @escaping @MainActor (String, Double) -> Void
    ) async throws {
        let baseURL = try depotURL(for: config)
        await logHandler("[SkunkCrafts] Starting update download for \(config.name)...")

        // 1. Fetch remote config and whitelist. Both are required: without the
        // file list there is nothing to install.
        let remoteConfig = try await fetchRemoteConfig(from: baseURL)
        let whitelistItems = try await fetchWhitelist(from: baseURL)

        // 2. Fetch remote blacklist & read local ignore
        var ignoredSet = parseIgnoreFile(in: addonFolder)
        if let blacklistText = try? await fetchTextContent(from: baseURL.appendingPathComponent("skunkcrafts_updater_blacklist.txt")) {
            ignoredSet.formUnion(parseBlacklist(content: blacklistText))
        }

        // 3. Filter files needing download
        var filesToDownload: [SkunkCraftsFileItem] = []
        for item in whitelistItems {
            if isIgnored(relativePath: item.relativePath, ignoredSet: ignoredSet) {
                await logHandler("[SkunkCrafts] Skipping ignored file: \(item.relativePath)")
                continue
            }

            let localFileURL: URL
            do {
                localFileURL = try PathSecurity.validateSubpath(relativePath: item.relativePath, within: addonFolder)
            } catch {
                await logHandler("[SkunkCrafts] Insecure path rejected in whitelist: \(item.relativePath)")
                continue
            }

            if localState(of: item, at: localFileURL) != .intact {
                filesToDownload.append(item)
            }
        }

        if filesToDownload.isEmpty {
            await logHandler("[SkunkCrafts] No files required download.")
            try recordInstalledRelease(remoteConfig, in: addonFolder)
            await progressHandler("Up to date", 1.0)
            return
        }

        let total = filesToDownload.count
        var failedPaths: [String] = []
        await logHandler("[SkunkCrafts] Downloading \(total) files from \(baseURL.absoluteString)...")
        for (index, item) in filesToDownload.enumerated() {
            let progress = Double(index + 1) / Double(total)
            let statusText = "Downloading (\(index + 1)/\(total)): \(item.relativePath)"
            await progressHandler(statusText, progress)

            let downloadURL = baseURL.appendingPathComponent(item.relativePath)
            await logHandler("[SkunkCrafts] Fetching \(downloadURL.absoluteString)...")

            let (fileData, response) = try await session.data(for: Self.uncachedRequest(for: downloadURL))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                await logHandler("[SkunkCrafts] Download failed for \(item.relativePath) (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0))")
                failedPaths.append(item.relativePath)
                continue
            }

            let destinationURL: URL
            do {
                destinationURL = try PathSecurity.validateSubpath(relativePath: item.relativePath, within: addonFolder)
            } catch {
                await logHandler("[SkunkCrafts] Insecure destination path rejected: \(item.relativePath)")
                continue
            }

            let parentDir = destinationURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)

            try fileData.write(to: destinationURL, options: .atomic)
            await logHandler("[SkunkCrafts] Replaced \(item.relativePath) (\(fileData.count) bytes)")
        }

        // Keep the old version number, so the update stays on offer.
        if let first = failedPaths.first {
            throw AppError.custom("\(failedPaths.count) of \(total) files could not be downloaded, e.g. \(first). Try again later.")
        }

        try recordInstalledRelease(remoteConfig, in: addonFolder)
        await logHandler("[SkunkCrafts] Update completed successfully.")
        await progressHandler("Up to date", 1.0)
    }
}

// MARK: - AddonUpdater Conformance

extension SkunkCraftsUpdaterService: AddonUpdater {
    func checkStatus(
        for addon: UpdateManager.UpdatableAddon,
        logHandler: @Sendable @escaping @MainActor (String) -> Void = { _ in }
    ) async throws -> AddonUpdateCheckResult {
        let config = SkunkCraftsConfig(
            name: addon.name,
            version: addon.currentVersion,
            remoteManifestURL: addon.remoteManifestURL,
            baseURL: nil
        )
        let result = try await checkAddonStatus(folderURL: addon.folderURL, config: config, logHandler: logHandler)
        return AddonUpdateCheckResult(
            latestVersion: result.latestVersion,
            isUpdateAvailable: result.isUpdateAvailable,
            needsRepair: result.needsRepair,
            statusMessage: result.statusMessage
        )
    }

    func applyUpdates(
        for addon: UpdateManager.UpdatableAddon,
        logHandler: @Sendable @escaping @MainActor (String) -> Void = { _ in },
        progressHandler: @Sendable @escaping @MainActor (String, Double) -> Void
    ) async throws {
        let config = SkunkCraftsConfig(
            name: addon.name,
            version: addon.latestVersion ?? addon.currentVersion,
            remoteManifestURL: addon.remoteManifestURL,
            baseURL: nil
        )
        try await downloadAndApplyUpdates(
            for: addon.folderURL,
            config: config,
            logHandler: logHandler,
            progressHandler: progressHandler
        )
    }
}
