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
        // Some hosts serve their files to browsers only. The official client
        // identifies itself as one too, so depots are published with that in mind.
        configuration.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        session = URLSession(configuration: configuration)
    }

    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) XLauncher"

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

    /// `cacheKey` goes into the query, so a CDN never answers with an older copy.
    /// Servers that refuse a query string are asked again without it.
    private func fetchData(_ name: String, from depot: URL, cacheKey: (name: String, value: String)) async throws -> Data {
        let url = depot.appendingPathComponent(name)
        var components = URLComponents(url: url, resolvingAgainstBaseURL: true)
        components?.queryItems = [URLQueryItem(name: cacheKey.name, value: cacheKey.value)]

        var (data, response) = try await session.data(for: Self.uncachedRequest(for: components?.url ?? url))
        if let status = (response as? HTTPURLResponse)?.statusCode, status == 403 || status == 404 {
            (data, response) = try await session.data(for: Self.uncachedRequest(for: url))
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200...299).contains(status) else {
            throw URLError((response as? HTTPURLResponse)?.statusCode == 404 ? .fileDoesNotExist : .badServerResponse)
        }
        return data
    }

    private func text(from data: Data) throws -> String {
        guard var content = String(data: data, encoding: .utf8) else {
            throw URLError(.cannotDecodeContentData)
        }
        if content.hasPrefix("\u{FEFF}") { content.removeFirst() }
        let start = content.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if start.hasPrefix("<!doctype") || start.hasPrefix("<html") {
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

    /// The checksum -1 marks a file as "install once": it is delivered when
    /// missing and belongs to the user afterwards (settings, profiles).
    private static let installOnceChecksum = UInt32(bitPattern: -1)

    func localState(of item: SkunkCraftsFileItem, at url: URL) -> LocalFileState {
        guard fileManager.fileExists(atPath: url.path) else { return .missing }
        guard let expected = item.expectedCRC.flatMap(parseCRC32) else { return .unverifiable }
        if expected == Self.installOnceChecksum { return .intact }
        guard let local = FileChecksum.crc32(of: url) else { return .unverifiable }
        return local == expected ? .intact : .modified
    }

    /// Files that hold the updater's own state on this machine. A depot must
    /// neither replace nor delete them.
    private func isClientFile(_ relativePath: String) -> Bool {
        let name = relativePath.lowercased()
        return name == "skunkcrafts_updater_ignore.txt"
            || (name.hasPrefix("skunkcrafts_updater") && name.hasSuffix(".cfg"))
            || name.hasPrefix("skunkcrafts/")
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
        // Thranda's former server; older installations still name it.
        for formerHost in ["72.2.11.3:8080", "72.2.11.34:8080"] {
            base = base.replacingOccurrences(of: "://\(formerHost)/", with: "://updates.thranda.org/")
        }
        if base.hasSuffix("skunkcrafts_updater.cfg") {
            base = String(base.dropLast("skunkcrafts_updater.cfg".count))
        }
        if !base.hasSuffix("/") {
            base += "/"
        }
        guard let url = URL(string: base) else { throw URLError(.badURL) }
        return url
    }

    /// What a depot currently publishes.
    private struct Release {
        let config: RemoteConfig
        let version: String
        let files: [SkunkCraftsFileItem]
        /// Exact download sizes; files without a known size are left out.
        let sizes: [String: Int64]
        /// Files to remove from the installation.
        let obsolete: [String]
    }

    private func fetchRelease(from depot: URL) async throws -> Release {
        let now = String(Int(Date().timeIntervalSince1970))
        let config = RemoteConfig(content: try text(from: try await fetchData("skunkcrafts_updater.cfg", from: depot, cacheKey: ("t", now))))
        guard let version = config["version"], !version.isEmpty else {
            throw AppError.custom("The server of this add-on returned no valid configuration.")
        }
        guard config["locked"] != "true" else {
            throw AppError.custom("The developer is publishing an update right now. Try again later.")
        }

        // "lists|<whitelist>;<sizeslist>;<blacklist>": checksums that tell lists
        // of this release from older ones a CDN may still hold.
        let checksums = (config["lists"] ?? "").components(separatedBy: ";").map(parseCRC32)
        func list(_ name: String, _ index: Int) async throws -> String {
            let expected = checksums.count == 3 ? checksums[index] : nil
            let data = try await fetchData("skunkcrafts_updater_\(name).txt", from: depot, cacheKey: ("v", expected.map(String.init) ?? version))
            if let expected, FileChecksum.crc32(of: data) != expected {
                throw AppError.custom("The server still delivers an outdated file list. Try again later.")
            }
            return try text(from: data)
        }
        /// Not every depot has these. One that is announced must be there, though.
        func optionalList(_ name: String, _ index: Int) async throws -> String {
            do {
                return try await list(name, index)
            } catch where checksums.count != 3 {
                return ""
            }
        }

        let files: [SkunkCraftsFileItem]
        let sizes: [(String, Int64)]
        if let level = config["protocol"].flatMap({ Int($0) }), level >= 2 {
            // One manifest, "path|crc|size", replaces whitelist and sizeslist.
            // The 4.x client reads it, but the publishing guide does not cover it.
            let name = config["manifest"] ?? "skunkcrafts_updater_manifest.txt"
            files = parseWhitelist(content: try text(from: try await fetchData(name, from: depot, cacheKey: ("v", version))))
                .filter { !isClientFile($0.relativePath) }
            sizes = files.compactMap { file in file.expectedSize.map { (file.relativePath, $0) } }
        } else {
            files = parseWhitelist(content: try await list("whitelist", 0)).filter { !isClientFile($0.relativePath) }
            sizes = parseWhitelist(content: try await optionalList("sizeslist", 1)).compactMap { item in
                item.expectedCRC.flatMap { Int64($0) }.map { (item.relativePath, $0) }
            }
        }
        // A published file wins over the blacklist, whatever the case: on a Mac
        // "Wing.obj" and "wing.obj" are usually the same file.
        let published = Set(files.map { $0.relativePath.lowercased() })
        let obsolete = parseBlacklist(content: try await optionalList("blacklist", 2))
            .filter { !isClientFile($0) && !published.contains($0.lowercased()) }

        return Release(
            config: config,
            version: version,
            files: files,
            sizes: Dictionary(sizes.filter { $0.1 >= 0 }, uniquingKeysWith: { _, last in last }),
            obsolete: obsolete.sorted()
        )
    }

    /// Obsolete files that are still installed. Only files, never folders.
    private func installedObsoleteFiles(of release: Release, in addonFolder: URL) -> [(path: String, url: URL)] {
        release.obsolete.compactMap { path in
            guard let url = try? PathSecurity.validateSubpath(relativePath: path, within: addonFolder),
                  let type = (try? fileManager.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType,
                  type != .typeDirectory else { return nil }
            return (path, url)
        }
    }

    /// What the user excluded: the ignore file, and liveries if switched off.
    private func userExclusions(in addonFolder: URL) -> Set<String> {
        var excluded = parseIgnoreFile(in: addonFolder)
        if let url = findConfig(in: addonFolder), let content = try? String(contentsOf: url, encoding: .utf8),
           RemoteConfig(content: content)["liveries"]?.lowercased() == "false" {
            excluded.insert("liveries")
        }
        return excluded
    }

    /// Takes over name, version and depot address from the published config.
    /// All other lines belong to this machine or to the official client.
    func mergedConfig(local: String, remote: String, keepsDepot: Bool) -> String {
        let adoptedKeys: Set<String> = keepsDepot ? ["name", "version"] : ["name", "version", "module", "zone"]

        var pending = RemoteConfig(content: remote).entries.filter { adoptedKeys.contains($0.key) }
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

        // 1. Fetch what the depot publishes
        let release = try await fetchRelease(from: baseURL)
        let remoteVersion = release.version
        await logHandler("[SkunkCrafts] Remote version: \(remoteVersion) (\(release.files.count) files)")

        // 2. Files to remove
        let ignoredSet = userExclusions(in: folderURL)
        var modifiedCount = 0
        for (path, _) in installedObsoleteFiles(of: release, in: folderURL) {
            modifiedCount += 1
            await logHandler("[SkunkCrafts] Obsolete file: \(path)")
        }

        // 3. Compare local CRC vs distant CRC for all whitelist files
        for item in release.files {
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
        if let localVersion = config.version {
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
        let latestVersion = localIsNewer ? config.version : remoteVersion

        var statusMessage = "Up to date"
        if versionMismatch {
            if modifiedCount > 0 {
                statusMessage = "Update available (\(remoteVersion) - \(modifiedCount) modified files)"
            } else {
                statusMessage = "Update available (\(remoteVersion))"
            }
            await logHandler("[SkunkCrafts] Newer remote version found: Local '\(config.version ?? "none")' vs Remote '\(remoteVersion)'")
        } else if localIsNewer {
            await logHandler("[SkunkCrafts] Local version '\(config.version ?? "none")' is newer than remote '\(remoteVersion)'. \(config.name) is up to date.")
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

        // 1. Fetch what the depot publishes
        let release = try await fetchRelease(from: baseURL)

        // 2. What the user excluded
        let ignoredSet = userExclusions(in: addonFolder)

        // 3. Filter files needing download
        var filesToDownload: [SkunkCraftsFileItem] = []
        for item in release.files {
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

            // A size that does not match means a truncated or outdated copy.
            if let expectedSize = release.sizes[item.relativePath], expectedSize != Int64(fileData.count) {
                await logHandler("[SkunkCrafts] Wrong size for \(item.relativePath) (\(fileData.count) instead of \(expectedSize) bytes)")
                failedPaths.append(item.relativePath)
                continue
            }

            try fileData.write(to: destinationURL, options: .atomic)
            await logHandler("[SkunkCrafts] Replaced \(item.relativePath) (\(fileData.count) bytes)")
        }

        // Keep the old version number, so the update stays on offer.
        if let first = failedPaths.first {
            throw AppError.custom("\(failedPaths.count) of \(total) files could not be downloaded, e.g. \(first). Try again later.")
        }

        // Last, so a failed update never leaves the add-on without files it needs.
        for (path, url) in installedObsoleteFiles(of: release, in: addonFolder) {
            try fileManager.removeItem(at: url)
            await logHandler("[SkunkCrafts] Removed obsolete file \(path)")
        }

        try recordInstalledRelease(release.config, in: addonFolder)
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
