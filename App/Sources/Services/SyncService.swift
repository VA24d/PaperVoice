import Foundation
import Observation
import PaperModel

@Observable
@MainActor
final class SyncService {
    private enum Keys {
        static let bookmark = "papervoice.syncFolderBookmark"
        static let folderName = "papervoice.syncFolderName"
        static let lastSyncedAt = "papervoice.lastSyncedAt"
    }

    private(set) var syncFolderName: String?
    private(set) var isSyncing: Bool = false
    private(set) var lastSyncedAt: Date?
    var lastSyncError: String?

    var isConfigured: Bool {
        UserDefaults.standard.data(forKey: Keys.bookmark) != nil
    }

    init() {
        self.syncFolderName = UserDefaults.standard.string(forKey: Keys.folderName)
        if let timestamp = UserDefaults.standard.object(forKey: Keys.lastSyncedAt) as? Date {
            self.lastSyncedAt = timestamp
        }
    }

    func setSyncFolder(_ url: URL) throws {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        let bookmark = try url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        UserDefaults.standard.set(bookmark, forKey: Keys.bookmark)
        UserDefaults.standard.set(url.lastPathComponent, forKey: Keys.folderName)
        syncFolderName = url.lastPathComponent
        lastSyncError = nil
    }

    func clearSyncFolder() {
        UserDefaults.standard.removeObject(forKey: Keys.bookmark)
        UserDefaults.standard.removeObject(forKey: Keys.folderName)
        syncFolderName = nil
        lastSyncError = nil
    }

    func syncIfConfigured(libraryStore: LibraryStore) async {
        guard isConfigured else { return }
        await sync(libraryStore: libraryStore)
    }

    func sync(libraryStore: LibraryStore) async {
        guard !isSyncing else { return }
        guard let bookmarkData = UserDefaults.standard.data(forKey: Keys.bookmark) else {
            return
        }

        isSyncing = true
        lastSyncError = nil

        var isStale = false
        let resolvedURL: URL
        do {
            resolvedURL = try URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
        } catch {
            isSyncing = false
            lastSyncError = "Sync folder bookmark is invalid: \(error.localizedDescription)"
            return
        }

        let accessed = resolvedURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { resolvedURL.stopAccessingSecurityScopedResource() }
        }

        if isStale, let refreshed = try? resolvedURL.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            UserDefaults.standard.set(refreshed, forKey: Keys.bookmark)
        }
        if syncFolderName != resolvedURL.lastPathComponent {
            syncFolderName = resolvedURL.lastPathComponent
            UserDefaults.standard.set(resolvedURL.lastPathComponent, forKey: Keys.folderName)
        }

        let localRoot = libraryStore.papersRootURL
        let localSnapshot = libraryStore.currentMetadataSnapshot()

        do {
            let mergedMetadata = try await Task.detached(priority: .utility) {
                try Self.performBidirectionalSync(
                    localRoot: localRoot,
                    remoteRoot: resolvedURL,
                    localMetadata: localSnapshot
                )
            }.value

            libraryStore.applySyncedMetadata(mergedMetadata)
            let now = Date.now
            lastSyncedAt = now
            UserDefaults.standard.set(now, forKey: Keys.lastSyncedAt)
        } catch {
            lastSyncError = "Sync failed: \(error.localizedDescription)"
        }

        isSyncing = false
    }

    // MARK: - Coordinated Filesystem Sync Worker

    private nonisolated static func performBidirectionalSync(
        localRoot: URL,
        remoteRoot: URL,
        localMetadata: LibraryMetadata
    ) throws -> LibraryMetadata {
        let fm = FileManager.default
        let decoder = LibraryStore.makeDecoder()
        let encoder = LibraryStore.makeEncoder()

        try fm.createDirectory(at: localRoot, withIntermediateDirectories: true)

        // 1. Read remote library.json (triggering iCloud download if needed)
        let remoteLibraryURL = remoteRoot.appendingPathComponent("library.json")
        let remoteMetadata: LibraryMetadata
        if let remoteMetaData = coordinatedReadData(at: remoteLibraryURL),
           let decoded = try? decoder.decode(LibraryMetadata.self, from: remoteMetaData) {
            remoteMetadata = decoded
        } else {
            remoteMetadata = LibraryMetadata()
        }

        // 2. Merge tombstones (latest deletion timestamp wins per paper ID)
        var tombstoneByID: [UUID: Date] = [:]
        for t in localMetadata.deleted {
            if let existing = tombstoneByID[t.id] {
                tombstoneByID[t.id] = max(existing, t.at)
            } else {
                tombstoneByID[t.id] = t.at
            }
        }
        for t in remoteMetadata.deleted {
            if let existing = tombstoneByID[t.id] {
                tombstoneByID[t.id] = max(existing, t.at)
            } else {
                tombstoneByID[t.id] = t.at
            }
        }

        // 3. Enumerate local paper directories
        var localPapersByID: [UUID: (dir: URL, paper: Paper, mtime: Date)] = [:]
        if let localEntries = try? fm.contentsOfDirectory(
            at: localRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for dir in localEntries {
                let isDir = (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                guard isDir else { continue }
                let paperJSON = dir.appendingPathComponent("paper.json")
                guard let data = try? Data(contentsOf: paperJSON),
                      let paper = try? decoder.decode(Paper.self, from: data) else {
                    continue
                }
                let mtime = modificationDate(of: paperJSON) ?? paper.importedAt
                localPapersByID[paper.id] = (dir, paper, mtime)
            }
        }

        // 4. Enumerate remote *.papervoice folders (coordinated)
        let remotePackageDirs = coordinatedListPaperVoiceDirectories(in: remoteRoot)
        var remotePapersByID: [UUID: (dir: URL, paper: Paper, mtime: Date)] = [:]
        for pkgDir in remotePackageDirs {
            let paperJSON = pkgDir.appendingPathComponent("paper.json")
            guard let data = coordinatedReadData(at: paperJSON),
                  let paper = try? decoder.decode(Paper.self, from: data) else {
                continue
            }
            let mtime = modificationDate(of: paperJSON) ?? paper.importedAt
            remotePapersByID[paper.id] = (pkgDir, paper, mtime)
        }

        // 5. Apply tombstones to both local & remote
        let allIDs = Set(localPapersByID.keys).union(remotePapersByID.keys)
        for id in allIDs {
            guard let deletedAt = tombstoneByID[id] else { continue }
            let localEntry = localPapersByID[id]
            let remoteEntry = remotePapersByID[id]

            let localNewerThanDelete = localEntry.map { $0.mtime > deletedAt.addingTimeInterval(2) } ?? false
            let remoteNewerThanDelete = remoteEntry.map { $0.mtime > deletedAt.addingTimeInterval(2) } ?? false

            if localNewerThanDelete || remoteNewerThanDelete {
                // Re-imported / recreated after deletion -> lift tombstone
                tombstoneByID.removeValue(forKey: id)
                continue
            }

            if let localEntry {
                try? fm.removeItem(at: localEntry.dir)
                localPapersByID.removeValue(forKey: id)
            }
            if let remoteEntry {
                coordinatedDelete(at: remoteEntry.dir)
                remotePapersByID.removeValue(forKey: id)
            }
        }

        // 6. Reconcile surviving papers
        let activeIDs = Set(localPapersByID.keys).union(remotePapersByID.keys)
        for id in activeIDs {
            let localEntry = localPapersByID[id]
            let remoteEntry = remotePapersByID[id]

            switch (localEntry, remoteEntry) {
            case (nil, let remote?):
                // Remote only -> copy in
                let localDest = localRoot.appendingPathComponent(id.uuidString, isDirectory: true)
                try copyPaperFolderFromRemote(remoteDir: remote.dir, toLocalDir: localDest)

            case (let local?, nil):
                // Local only -> copy out
                let folderName = remoteFolderName(for: local.paper)
                let remoteDest = remoteRoot.appendingPathComponent(folderName, isDirectory: true)
                try copyPaperFolderToRemote(localDir: local.dir, toRemoteDir: remoteDest)

            case (let local?, let remote?):
                // Both exist: compare paper.json modification date
                let delta = remote.mtime.timeIntervalSince(local.mtime)
                if delta > 1.0 {
                    // Remote paper.json is newer -> update local content (preserve local progress for step below)
                    try copyPaperContentFromRemote(remoteDir: remote.dir, toLocalDir: local.dir)
                } else if delta < -1.0 {
                    // Local paper.json is newer -> update remote content
                    try copyPaperContentToRemote(localDir: local.dir, toRemoteDir: remote.dir)
                }

                // Reconcile progress.json by newer updatedAt
                reconcileProgress(
                    localDir: local.dir,
                    remoteDir: remote.dir,
                    decoder: decoder
                )

            case (nil, nil):
                break
            }
        }

        // 7. Merge collections (minus tombstoned paper IDs)
        let mergedTombstones = tombstoneByID
            .map { PaperTombstone(id: $0.key, at: $0.value) }
            .sorted { $0.at > $1.at }
        let deletedSet = Set(tombstoneByID.keys)

        var collectionsByID: [UUID: PaperCollection] = [:]
        var orderedCollectionIDs: [UUID] = []

        for col in localMetadata.collections + remoteMetadata.collections {
            let filteredIDs = col.paperIDs.filter { !deletedSet.contains($0) }
            if var existing = collectionsByID[col.id] {
                var seen = Set(existing.paperIDs)
                for pid in filteredIDs where !seen.contains(pid) {
                    existing.paperIDs.append(pid)
                    seen.insert(pid)
                }
                collectionsByID[col.id] = existing
            } else {
                var deduped: [UUID] = []
                var seen = Set<UUID>()
                for pid in filteredIDs where !seen.contains(pid) {
                    deduped.append(pid)
                    seen.insert(pid)
                }
                collectionsByID[col.id] = PaperCollection(id: col.id, name: col.name, paperIDs: deduped)
                orderedCollectionIDs.append(col.id)
            }
        }

        let mergedCollections = orderedCollectionIDs
            .compactMap { collectionsByID[$0] }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        var mergedLastOpened = remoteMetadata.lastOpened ?? [:]
        if let localOpened = localMetadata.lastOpened {
            for (key, date) in localOpened {
                if let existing = mergedLastOpened[key] {
                    mergedLastOpened[key] = max(existing, date)
                } else {
                    mergedLastOpened[key] = date
                }
            }
        }

        let merged = LibraryMetadata(
            collections: mergedCollections,
            deleted: mergedTombstones,
            lastOpened: mergedLastOpened.isEmpty ? nil : mergedLastOpened,
            utteranceCounts: localMetadata.utteranceCounts
        )

        // Write remote library.json (collections + tombstones as specified)
        let remoteWireMetadata = LibraryMetadata(
            collections: mergedCollections,
            deleted: mergedTombstones
        )
        if let remoteBytes = try? encoder.encode(remoteWireMetadata) {
            try? coordinatedWriteData(remoteBytes, to: remoteLibraryURL)
        }

        return merged
    }

    // MARK: - Paper Folder Copy & Progress Reconciliation

    private nonisolated static func remoteFolderName(for paper: Paper) -> String {
        let title = LibraryStore.sanitizedFileName(paper.title)
        let uuid8 = String(paper.id.uuidString.prefix(8)).lowercased()
        return "\(title) \u{2014} \(uuid8).papervoice"
    }

    private nonisolated static func copyPaperFolderFromRemote(remoteDir: URL, toLocalDir localDir: URL) throws {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("pv-sync-in-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }

        try fm.createDirectory(at: staging.appendingPathComponent("img", isDirectory: true), withIntermediateDirectories: true)

        for fileName in ["paper.json", "original.pdf", "progress.json"] {
            let src = remoteDir.appendingPathComponent(fileName)
            if let data = coordinatedReadData(at: src) {
                try data.write(to: staging.appendingPathComponent(fileName), options: .atomic)
            }
        }

        let remoteImgDir = remoteDir.appendingPathComponent("img", isDirectory: true)
        let imageFiles = coordinatedListFiles(in: remoteImgDir)
        for imgURL in imageFiles {
            if let data = coordinatedReadData(at: imgURL) {
                let destImg = staging.appendingPathComponent("img", isDirectory: true)
                    .appendingPathComponent(imgURL.lastPathComponent)
                try data.write(to: destImg, options: .atomic)
            }
        }

        if fm.fileExists(atPath: localDir.path) {
            try fm.removeItem(at: localDir)
        }
        try fm.moveItem(at: staging, to: localDir)
    }

    private nonisolated static func copyPaperFolderToRemote(localDir: URL, toRemoteDir remoteDir: URL) throws {
        try copyPaperContentToRemote(localDir: localDir, toRemoteDir: remoteDir)
        let localProgress = localDir.appendingPathComponent("progress.json")
        if let pData = try? Data(contentsOf: localProgress) {
            try coordinatedWriteData(pData, to: remoteDir.appendingPathComponent("progress.json"))
        }
    }

    private nonisolated static func copyPaperContentFromRemote(remoteDir: URL, toLocalDir localDir: URL) throws {
        let fm = FileManager.default
        for fileName in ["paper.json", "original.pdf"] {
            let src = remoteDir.appendingPathComponent(fileName)
            if let data = coordinatedReadData(at: src) {
                try data.write(to: localDir.appendingPathComponent(fileName), options: .atomic)
            }
        }

        let localImgDir = localDir.appendingPathComponent("img", isDirectory: true)
        let remoteImgDir = remoteDir.appendingPathComponent("img", isDirectory: true)
        let imageFiles = coordinatedListFiles(in: remoteImgDir)
        if !imageFiles.isEmpty {
            try? fm.removeItem(at: localImgDir)
            try fm.createDirectory(at: localImgDir, withIntermediateDirectories: true)
            for imgURL in imageFiles {
                if let data = coordinatedReadData(at: imgURL) {
                    try data.write(to: localImgDir.appendingPathComponent(imgURL.lastPathComponent), options: .atomic)
                }
            }
        }
    }

    private nonisolated static func copyPaperContentToRemote(localDir: URL, toRemoteDir remoteDir: URL) throws {
        let fm = FileManager.default
        coordinatedCreateDirectory(at: remoteDir)

        for fileName in ["paper.json", "original.pdf"] {
            let src = localDir.appendingPathComponent(fileName)
            if let data = try? Data(contentsOf: src) {
                try coordinatedWriteData(data, to: remoteDir.appendingPathComponent(fileName))
            }
        }

        let localImgDir = localDir.appendingPathComponent("img", isDirectory: true)
        let remoteImgDir = remoteDir.appendingPathComponent("img", isDirectory: true)
        if let localImages = try? fm.contentsOfDirectory(
            at: localImgDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ), !localImages.isEmpty {
            coordinatedCreateDirectory(at: remoteImgDir)
            for imgURL in localImages {
                if let data = try? Data(contentsOf: imgURL) {
                    try coordinatedWriteData(data, to: remoteImgDir.appendingPathComponent(imgURL.lastPathComponent))
                }
            }
        }
    }

    private nonisolated static func reconcileProgress(
        localDir: URL,
        remoteDir: URL,
        decoder: JSONDecoder
    ) {
        let localProgressURL = localDir.appendingPathComponent("progress.json")
        let remoteProgressURL = remoteDir.appendingPathComponent("progress.json")

        let localData = try? Data(contentsOf: localProgressURL)
        let remoteData = coordinatedReadData(at: remoteProgressURL)

        let localProg = localData.flatMap { try? decoder.decode(PlaybackProgress.self, from: $0) }
        let remoteProg = remoteData.flatMap { try? decoder.decode(PlaybackProgress.self, from: $0) }

        switch (localProg, remoteProg) {
        case (let local?, let remote?):
            if remote.updatedAt > local.updatedAt, let remoteData {
                try? remoteData.write(to: localProgressURL, options: .atomic)
            } else if local.updatedAt > remote.updatedAt, let localData {
                try? coordinatedWriteData(localData, to: remoteProgressURL)
            }
        case (nil, let remote?) where remoteData != nil:
            _ = remote
            try? remoteData?.write(to: localProgressURL, options: .atomic)
        case (let local?, nil) where localData != nil:
            _ = local
            if let localData {
                try? coordinatedWriteData(localData, to: remoteProgressURL)
            }
        default:
            break
        }
    }

    // MARK: - NSFileCoordinator & iCloud Placeholder Helpers

    private nonisolated static func ensureDownloadedIfUbiquitous(_ url: URL) {
        let fm = FileManager.default
        if let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
           values.isUbiquitousItem == true,
           values.ubiquitousItemDownloadingStatus != .current {
            try? fm.startDownloadingUbiquitousItem(at: url)
        }
    }

    private nonisolated static func coordinatedListPaperVoiceDirectories(in root: URL) -> [URL] {
        ensureDownloadedIfUbiquitous(root)
        var result: [URL] = []
        var coordError: NSError?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: root, options: [], error: &coordError) { url in
            if let entries = try? FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                result = entries.filter { entry in
                    let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    return isDir && entry.pathExtension.lowercased() == "papervoice"
                }
            }
        }
        return result
    }

    private nonisolated static func coordinatedListFiles(in dir: URL) -> [URL] {
        ensureDownloadedIfUbiquitous(dir)
        var result: [URL] = []
        var coordError: NSError?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: dir, options: [], error: &coordError) { url in
            if let entries = try? FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) {
                result = entries.filter {
                    (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                }
            }
        }
        return result
    }

    private nonisolated static func coordinatedReadData(at url: URL) -> Data? {
        ensureDownloadedIfUbiquitous(url)
        var readData: Data?
        var coordError: NSError?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordError) { safeURL in
            ensureDownloadedIfUbiquitous(safeURL)
            readData = try? Data(contentsOf: safeURL)
        }
        return readData
    }

    private nonisolated static func coordinatedWriteData(_ data: Data, to url: URL) throws {
        var coordError: NSError?
        var writeError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { safeURL in
            do {
                try FileManager.default.createDirectory(
                    at: safeURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try data.write(to: safeURL, options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let coordError { throw coordError }
        if let writeError { throw writeError }
    }

    private nonisolated static func coordinatedCreateDirectory(at url: URL) {
        var coordError: NSError?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: url, options: .forMerging, error: &coordError) { safeURL in
            try? FileManager.default.createDirectory(at: safeURL, withIntermediateDirectories: true)
        }
    }

    private nonisolated static func coordinatedDelete(at url: URL) {
        var coordError: NSError?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: url, options: .forDeleting, error: &coordError) { safeURL in
            try? FileManager.default.removeItem(at: safeURL)
        }
    }

    private nonisolated static func modificationDate(of url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}
