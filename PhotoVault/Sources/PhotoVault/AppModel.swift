import Foundation
import CryptoKit
import Combine
import SwiftUI
import UIKit
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers
import CoreTransferable
import VaultCore

struct ImportProgress: Equatable {
    var done: Int
    var total: Int
}

struct MonthSection: Identifiable, Equatable {
    let id: Date
    let title: String
    let items: [VaultItem]
}

enum VaultOpenError: Error {
    /// Files are in the vault but the key that opens them is not on the phone.
    case keyMissingWithMedia
    /// The key on the phone does not open the files that are there.
    case keyMismatch
    /// The index is empty while Media is not: a lost index, not an empty vault.
    case indexLost
}

struct VaultSnapshot {
    let paths: VaultPaths
    let backupExclusionHolds: Bool
}

struct OpenedVault {
    let store: VaultStore
    let report: VaultStore.ReconcileReport
    let droppedLines: Int
    let readOnly: Bool
    /// Files the open had to rebuild from Media because the journal was lost.
    var recovered: Int = 0
}

/// Holds the vault for the running app: the lock, the lists the screens draw,
/// and the import pipeline.
///
/// The vault itself is opened off the main thread, after the lock screen is
/// already on screen, so a 40,000 item index never freezes the first frame.
/// Nothing here decrypts on the main thread except the small reads the viewer
/// asks for, and those are pushed to a background task too.
final class AppModel: ObservableObject {

    @Published private(set) var lockState: LockController.State = .locked
    @Published private(set) var items: [VaultItem] = []
    @Published private(set) var deletedItems: [VaultItem] = []
    @Published private(set) var photoItems: [VaultItem] = []
    @Published private(set) var videoItems: [VaultItem] = []
    @Published private(set) var favoriteItems: [VaultItem] = []
    @Published private(set) var sections: [MonthSection] = []
    @Published private(set) var importProgress: ImportProgress?
    /// How far "export everything" has got, so the row can say so instead of
    /// going dead the moment it is tapped.
    @Published private(set) var exportProgress: ImportProgress?
    /// Set while the backup folder is being copied.
    @Published private(set) var backupProgress = false
    @Published private(set) var startupFailure: String?
    /// What the settings sheet says about the last export or backup. Its
    /// results used to go to the library's notice bar, behind the sheet.
    @Published var settingsResult: String?
    @Published private(set) var isReady = false
    @Published private(set) var isBusy = false
    /// Bumped when the library should show its newest item: after an import
    /// lands, and when the library tab is tapped while it is already open.
    @Published private(set) var scrollToTopToken = 0
    /// The stored key does not open the stored files. Nothing may be written
    /// while this is set: a new import would be encrypted with a key no record
    /// points at, and the library would hold two kinds of file.
    @Published private(set) var keyMismatch = false
    /// What the last open moved aside or dropped, in words, for the banner.
    @Published private(set) var reconcileNotice: String?
    /// Set when the phone refused the "keep out of iCloud" flag on some path.
    @Published private(set) var backupExclusionWarning = false
    @Published var savedNotice: String?
    @Published private(set) var biometricsAvailable = false
    /// "Face ID" or "Touch ID", as the phone reports it. The lock screen and
    /// settings name the real sensor instead of always saying Face ID.
    @Published private(set) var biometricsKind = "Face ID"
    @Published private(set) var biometricsEnabled = false
    @Published var errorMessage: String?
    /// Said on the lock screen. errorMessage belongs to the library, which is
    /// not mounted while the vault is shut, so a Face ID failure used to go
    /// nowhere at all.
    @Published var lockMessage: String?
    @Published var noticeMessage: String?

    let settings: VaultSettings
    let thumbnails = ThumbnailLoader()

    private let lock: LockController
    private let library: PhotoLibraryService
    private var store: VaultStore?
    private var coordinator: ImportCoordinator?
    private var reloadGeneration = 0
    private var didBootstrap = false
    private var paths: VaultPaths?
    /// The unwrapped master key, held only while the vault is open.
    private var masterKey: SymmetricKey?
    /// Read by the toast: set once a cancel has been asked for, so the button
    /// can say it is stopping rather than looking dead.
    @Published private(set) var cancelRequested = false
    /// Bumped by every open and by every close. A completion that does not
    /// carry the current number is dropped: without it a vault opened on the
    /// way in could land after the lock fired, leaving the library readable
    /// behind the lock screen and a second index handle on the same journal.
    private var openGeneration = 0
    @Published private(set) var isOpening = false
    /// How many files the last open had to recover from the media folder. Read
    /// by the open's completion, which turns it into a notice.
    @Published private(set) var recoveredCount = 0

    // MARK: - Archive, recovery code, albums, duplicates

    /// The finished `.pvault` file the share sheet is about to hand out. Nil
    /// until an export finishes, and cleared when the sheet closes, because the
    /// file in tmp is deleted with it.
    @Published var archiveURL: URL?
    /// Survives the sheet closing and a relaunch: the protection page used to
    /// say there was no backup the moment the export sheet went away.
    @Published var lastArchiveExport: Date? = {
        let stored = UserDefaults.standard.double(forKey: "pvault.lastArchiveExport")
        return stored > 0 ? Date(timeIntervalSince1970: stored) : nil
    }()
    /// A `.pvault` handed to the app from Files, Mail or AirDrop.
    @Published var pendingArchiveURL: URL?
    @Published var archiveWorking = false
    @Published var archiveCancelRequested = false
    @Published private(set) var archivePreview: (count: Int, bytes: Int) = (0, 0)
    /// Shown exactly once, at setup. Only the wrapped form is ever written.
    @Published var recoveryCode: String?
    @Published private(set) var recoveryIsSetUp = false
    @Published private(set) var smartAlbums: [SmartAlbum] = [] {
        didSet {
            // Read on the reload queue; the list itself only changes when he
            // saves or deletes an album.
            albumSnapshotLock.lock()
            smartAlbumsSnapshot = smartAlbums
            albumSnapshotLock.unlock()
        }
    }
    /// The matches for every saved album, rebuilt with the lists.
    @Published private(set) var smartAlbumMatches: [UUID: [VaultItem]] = [:]
    private let albumSnapshotLock = NSLock()
    private var smartAlbumsSnapshot: [SmartAlbum] = []

    private func albumsForReload() -> [SmartAlbum] {
        albumSnapshotLock.lock()
        defer { albumSnapshotLock.unlock() }
        return smartAlbumsSnapshot
    }
    @Published private(set) var duplicateGroups: [DuplicateGroup] = []
    @Published private(set) var duplicateScanning = false
    @Published private(set) var vaultCheckRunning = false
    @Published private(set) var resumingCount = 0
    @Published private(set) var rehearsalRunning = false
    @Published var rehearsalPassed: Bool?
    private var hasReconciled = false
    private var lastPurge: Date = .distantPast

    private struct OpenTicket {
        let generation: Int
        let shouldReconcile: Bool
    }

    private func beginOpen() async -> OpenTicket {
        await MainActor.run {
            self.openGeneration += 1
            self.isOpening = true
            let shouldReconcile = !self.hasReconciled
            self.hasReconciled = true
            return OpenTicket(generation: self.openGeneration, shouldReconcile: shouldReconcile)
        }
    }

    init() {
        LockBridge.lock = { [weak self] in
            self?.lockNow()
        }
        let settings = VaultSettings()
        self.settings = settings
        let lock = LockController(store: KeychainPasscodeStore(), attempts: KeychainAttemptStore())
        lock.setBiometricsEnabled(settings.biometricsEnabled)
        self.lock = lock
        self.lockState = lock.state
        self.biometricsEnabled = lock.biometricsEnabled
        self.biometricsAvailable = Biometrics.isAvailable
        self.biometricsKind = Biometrics.label
        self.library = PhotosLibraryService()
        if lock.isUnavailable {
            self.startupFailure = T.vaultReadFailed
        }
    }

    // MARK: - Opening the vault

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        // A force quit in the middle of an import used to leave no trace at
        // all: the picker just stopped mattering and the rest of the photos
        // were never mentioned again.
        let interrupted = Self.pendingImportCount()
        if interrupted > 0 {
            noticeMessage = T.importInterrupted(interrupted)
            // Said once. Left in place it came back on every launch.
            Self.clearPendingImport()
        }

        let result: Result<VaultSnapshot, Error> = await withCheckedContinuation { (continuation: CheckedContinuation<Result<VaultSnapshot, Error>, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let paths = try VaultPaths.applicationDefault()
                    try paths.prepare()
                    let snapshot = VaultSnapshot(paths: paths,
                                                 backupExclusionHolds: paths.backupExclusionHolds)
                    continuation.resume(returning: .success(snapshot))
                } catch {
                    continuation.resume(returning: .failure(error))
                }
            }
        }

        switch result {
        case .success(let snapshot):
            await MainActor.run {
                self.paths = snapshot.paths
                self.backupExclusionWarning = !snapshot.backupExclusionHolds
                self.isReady = true
            }
        case .failure(let error):
            let message = Self.message(for: error)
            await MainActor.run { self.startupFailure = message }
        }
    }

    /// Opens the vault once a key is in hand. The index and every file stay
    /// shut until then: nothing is decrypted, replayed or swept while the lock
    /// screen is still up.
    private func openVault(with key: SymmetricKey, ticket: OpenTicket) async {
        let result: Result<OpenedVault, Error> = await withCheckedContinuation { (continuation: CheckedContinuation<Result<OpenedVault, Error>, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let paths = try self.paths ?? VaultPaths.applicationDefault()
                    try paths.prepare()
                    let mediaFiles = (try? FileManager.default.contentsOfDirectory(atPath: paths.mediaDirectory.path).count) ?? 0
                    var recovered = 0
                    var index: VaultIndex
                    do {
                        index = try VaultIndex(fileURL: paths.indexFile, key: key)
                        // An index with nothing in it over a Media folder with
                        // files in it is a lost index, not an empty vault.
                        if index.count == 0 && mediaFiles > 0 {
                            throw VaultOpenError.indexLost
                        }
                    } catch {
                        // The journal is gone or torn and there is no backup to
                        // fall back on. The files are still there, and the name
                        // is the id, so rebuild the map from them instead of
                        // offering "erase the vault" as the only way out.
                        guard mediaFiles > 0 else { throw error }
                        // The file is damaged and there is no backup. Move it
                        // aside first: rebuilding on top of it just throws the
                        // same error again.
                        let stamp = ISO8601DateFormatter().string(from: Date())
                            .replacingOccurrences(of: ":", with: "-")
                        let damaged = paths.root.appendingPathComponent("index.damaged-\(stamp).json")
                        try? FileManager.default.moveItem(at: paths.indexFile, to: damaged)
                        index = try VaultIndex(fileURL: paths.indexFile, key: key)
                        let scratch = try VaultStore(paths: paths, index: index, key: key)
                        recovered = try scratch.recoverIndexFromMedia()
                        guard recovered > 0 else { throw error }
                    }
                    let store = try VaultStore(paths: paths, index: index, key: key)
                    // Nothing decrypted from a previous run survives into this
                    // one: the whole playback folder goes as the vault opens.
                    store.purgeTemporaryExports()
                    // The journal came back from its backup copy, so it can be
                    // a few imports behind the media folder. Sweep the files
                    // the same way a rebuild does instead of opening a vault
                    // that is missing the last photos.
                    if index.recoveredFromBackup {
                        recovered += (try? store.recoverIndexFromMedia()) ?? 0
                    }
                    if store.items(includeDeleted: true).first != nil {
                        do {
                            try store.checkKey()
                        } catch {
                            throw VaultOpenError.keyMismatch
                        }
                    }
                    // The sweep is crash recovery, not part of every open:
                    // it stats every media file, and it only needs to run
                    // once per process launch.
                    let report = ticket.shouldReconcile ? store.reconcile() : VaultStore.ReconcileReport()
                    let opened = OpenedVault(store: store,
                                             report: report,
                                             droppedLines: index.droppedLines,
                                             readOnly: index.isReadOnly,
                                             recovered: recovered)
                    continuation.resume(returning: .success(opened))
                } catch {
                    continuation.resume(returning: .failure(error))
                }
            }
        }

        switch result {
        case .success(let opened):
            await MainActor.run {
                guard ticket.generation == self.openGeneration else { return }
                self.store = opened.store
                self.masterKey = key
                self.coordinator = ImportCoordinator(store: opened.store, settings: settings, library: library)
                self.thumbnails.provider = { [weak openedStore = opened.store] identifier in
                    try? openedStore?.readThumbnail(id: identifier)
                }
                // How long a film is lives in the film, so a grid cell asks for
                // it once, off the main thread, and keeps the answer.
                VideoDurationStore.shared.urlProvider = { [weak self] item in
                    self?.playbackURL(for: item)
                }
                VideoDurationStore.shared.setLearnedHook { [weak self] id, seconds in
                    self?.rememberDuration(id, seconds: seconds)
                }
                self.keyMismatch = false
                self.startupFailure = nil
                self.recoveredCount = opened.recovered
                if opened.recovered > 0 {
                    self.noticeMessage = T.recoveredNotice(opened.recovered)
                }
                self.reconcileNotice = Self.reconcileText(opened)
                self.isOpening = false
                // isReady is set when reload() publishes, not here: otherwise
                // the grid draws an empty library over the index parse.
                self.reload()
                self.purgeExpired()
            }
        case .failure(let error):
            let message = Self.message(for: error)
            await MainActor.run {
                guard ticket.generation == self.openGeneration else { return }
                self.isOpening = false
                if case VaultOpenError.keyMismatch = error { self.keyMismatch = true }
                self.startupFailure = message
                self.lock.lock()
                self.lockState = self.lock.state
            }
        }
    }

    /// The master key for this passcode, or a clear error when there is none to
    /// be had. A new key is made only for a vault that is genuinely empty: no
    /// wrapped key, no index, nothing in Media.
    private func resolveKey(passcode: String) async throws -> SymmetricKey {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<SymmetricKey, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let keyring = VaultKeyring(store: KeychainKeyStore(), wrapped: KeychainWrappedKeyStore())
                    let paths = try self.paths ?? VaultPaths.applicationDefault()
                    let mediaFiles = (try? FileManager.default.contentsOfDirectory(atPath: paths.mediaDirectory.path).count) ?? 0
                    let hasIndex = FileManager.default.fileExists(atPath: paths.indexFile.path)

                    // The slot file first when it exists: it is the newest
                    // construction, and the envelope below is kept only as the
                    // older copy on disk.
                    let slotsURL = paths.root.appendingPathComponent(KeySlots.fileName, isDirectory: false)
                    if let slots = try? KeySlotStore(fileURL: slotsURL).load(),
                       let pepper = KeychainDeviceSecrets.pepper(),
                       let slot = slots.slot(.passcode),
                       let key = try? KeySlotsCrypto.unwrap(slot,
                                                            secret: Data(passcode.utf8),
                                                            pepper: pepper) {
                        continuation.resume(returning: key)
                        return
                    }

                    // try?, not try: a throw here left the function before
                    // the staged envelope and the envelope on disk were ever
                    // tried, so a readable envelope could not open the vault.
                    if let key = try? keyring.unwrapKey(passcode: passcode) {
                        // The live envelope opened, so a staged one left over
                        // from an interrupted change is finished with. Leaving
                        // it meant the old and the new code both opened for ever.
                        try? KeychainWrappedKeyStore(account: "master.wrapped.next").deleteEnvelope()
                        continuation.resume(returning: key)
                        return
                    }
                    // A passcode change stages its envelope here and promotes it
                    // after the record. Finding one that opens means the change
                    // was interrupted: finish it.
                    let staged = KeychainWrappedKeyStore(account: "master.wrapped.next")
                    if let envelope = try? staged.loadEnvelope(),
                       let key = try keyring.unwrap(envelope: envelope, passcode: passcode) {
                        try? KeychainWrappedKeyStore().saveEnvelope(envelope)
                        try? staged.deleteEnvelope()
                        AppModel.saveEnvelopeFile(envelope, paths: paths)
                        continuation.resume(returning: key)
                        return
                    }
                    // The Keychain can be emptied while the files survive. The
                    // envelope on disk is sealed under the same passcode, so it
                    // opens the vault and heals the Keychain.
                    if let envelope = AppModel.loadEnvelopeFile(paths: paths),
                       let key = try keyring.unwrap(envelope: envelope, passcode: passcode) {
                        try? KeychainWrappedKeyStore().saveEnvelope(envelope)
                        continuation.resume(returning: key)
                        return
                    }
                    if try keyring.hasWrappedKey() {
                        continuation.resume(throwing: VaultOpenError.keyMismatch)
                        return
                    }
                    guard mediaFiles == 0 && !hasIndex else {
                        continuation.resume(throwing: VaultOpenError.keyMissingWithMedia)
                        return
                    }
                    let created = try keyring.createWrappedKey(passcode: passcode)
                    if let envelope = try? KeychainWrappedKeyStore().loadEnvelope() {
                        AppModel.saveEnvelopeFile(envelope, paths: paths)
                    }
                    continuation.resume(returning: created)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// The envelope beside the photos. Sealed under a passcode-derived key, so
    /// it is no more exposed than the photos themselves.
    static func saveEnvelopeFile(_ envelope: WrappedKeyEnvelope, paths: VaultPaths) {
        guard let data = try? JSONEncoder().encode(envelope) else { return }
        try? data.write(to: paths.envelopeFile, options: .atomic)
        VaultFileProtection.apply(to: paths.envelopeFile)
    }

    static func loadEnvelopeFile(paths: VaultPaths) -> WrappedKeyEnvelope? {
        guard let data = try? Data(contentsOf: paths.envelopeFile) else { return nil }
        return try? JSONDecoder().decode(WrappedKeyEnvelope.self, from: data)
    }

    private func rewrapKey(_ key: SymmetricKey, passcode: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let keyring = VaultKeyring(store: KeychainKeyStore(), wrapped: KeychainWrappedKeyStore())
                    try keyring.rewrapKey(key, passcode: passcode)
                    if let envelope = try? KeychainWrappedKeyStore().loadEnvelope(),
                       let paths = self.paths ?? (try? VaultPaths.applicationDefault()) {
                        AppModel.saveEnvelopeFile(envelope, paths: paths)
                    }
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Everything that must stop the moment the vault closes.
    /// Files left in the import folder that no queue entry points at are the
    /// only ones that may go: everything else is waiting to be imported.
    func sweepImportFolder() {
        guard let paths, let queue = importQueue else { return }
        let directory = AppModel.importFolder
        let keep = Set(queue.remaining().map { ($0.sourcePath as NSString).lastPathComponent })
        let files = (try? FileManager.default.contentsOfDirectory(at: directory,
                                                                  includingPropertiesForKeys: nil)) ?? []
        for file in files where !keep.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
        _ = paths
    }

    static var importFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let url = base.appendingPathComponent("VaultImport", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func closeVault() {
        // Any open still running is now stale and must not publish.
        openGeneration += 1
        isOpening = false
        // The import loop keeps its own reference to the coordinator, so it has
        // to be told to stop, and the journal handle has to be released: two
        // indexes on one file write over each other, and the older one wins.
        cancelRequested = true
        store?.close()
        store = nil
        clearPlaybackFiles()
        // One surface, one player: closing the vault releases the film it holds.
        SharedVideoPlayer.shared.recycle()
        // And every asset, loader, open handle and unwrapped key the registry
        // kept for films he has already watched.
        VaultPlaybackRegistry.shared.releaseAll()
        coordinator = nil
        masterKey = nil
        thumbnails.cancelPrefetch()
        thumbnails.clear()
        thumbnails.provider = nil
        VideoDurationStore.shared.clear()
        VideoDurationStore.shared.urlProvider = nil
        VideoDurationStore.shared.setLearnedHook(nil)
        items = []
        deletedItems = []
        photoItems = []
        videoItems = []
        favoriteItems = []
        itemsByID = [:]
        smartAlbumMatches = [:]
        sections = []
        isReady = false
        reconcileNotice = nil
        let directory = FileManager.default.temporaryDirectory
        DispatchQueue.global(qos: .utility).async {
            // Only the playback copies. The import folder holds the files the
            // queue is still going to import: deleting it on lock was deleting
            // the resume.
            for name in ["VaultPlayback"] {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name, isDirectory: true))
            }
        }
    }

    private static func reconcileText(_ opened: OpenedVault) -> String? {
        var parts: [String] = []
        if opened.report.quarantinedFiles > 0 {
            parts.append(T.orphanNotice(opened.report.quarantinedFiles))
        }
        if opened.report.refusedBecauseIndexIsEmpty {
            parts.append(T.indexEmptyFilesPresent)
        }
        if opened.report.recordsWithoutFiles > 0 {
            parts.append(T.recordsDropped(opened.report.recordsWithoutFiles))
        }
        if opened.droppedLines > 0 {
            parts.append(T.linesSkipped(opened.droppedLines))
        }
        if opened.readOnly {
            parts.append(T.vaultNewerVersion)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private static func message(for error: Error) -> String {
        if let error = error as? VaultOpenError {
            switch error {
            case .keyMissingWithMedia:
                return T.keyNotOnPhone
            case .keyMismatch:
                return T.keyDoesNotMatch
            case .indexLost:
                return T.indexLostFilesPresent
            }
        }
        if let error = error as? VaultPathError {
            switch error {
            case .applicationSupportUnavailable:
                return T.storageUnreachable
            }
        }
        return T.openFailedDetail(error.localizedDescription)
    }

    private func purgeExpired() {
        guard let store = store else { return }
        let moment = Date()
        guard moment.timeIntervalSince(lastPurge) > 3600 else { return }
        lastPurge = moment
        DispatchQueue.global(qos: .utility).async {
            _ = try? store.purgeExpiredDeleted()
            DispatchQueue.main.async { self.reload() }
        }
    }

    // MARK: - Lock

    func unlock(passcode: String) async -> LockController.UnlockResult {
        // One open at a time. Two in flight means two VaultIndex instances and
        // two append handles on the same journal file.
        guard !isOpening else { return .unavailable }
        let result: LockController.UnlockResult = await withCheckedContinuation { (continuation: CheckedContinuation<LockController.UnlockResult, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: self.lock.unlock(passcode: passcode))
            }
        }
        if case .success = result {
            // fall through to opening the vault
        } else if lock.isUnavailable {
            // The stored record cannot be read, but the envelope is sealed
            // under the same passcode. A code that opens it is the code, so a
            // fresh record is written and the keypad works again.
            if let key = try? await resolveKey(passcode: passcode) {
                try? lock.adoptPasscode(passcode)
                let ticket = await beginOpen()
                await openVault(with: key, ticket: ticket)
                await MainActor.run {
                    self.lockMessage = nil
                    self.lockState = self.lock.state
                }
                return .success
            }
            await MainActor.run { self.lockState = self.lock.state }
            return result
        } else {
            await MainActor.run { self.lockState = self.lock.state }
            return result
        }
        do {
            let key = try await resolveKey(passcode: passcode)
            let ticket = await beginOpen()
            await openVault(with: key, ticket: ticket)
            // One way only, and only after the vault is open: the migration
            // wraps the key that is already in hand.
            await migrateKeySlotsIfNeeded(passcode: passcode)
            // An import that was killed picks itself up here, without waiting
            // for him to open the library.
            sweepImportFolder()
            Task { await self.resumeInterruptedImport() }
            await MainActor.run {
                self.lockMessage = nil
                self.lockState = self.lock.state
            }
        } catch {
            // The passcode was right but the key did not come back. Nothing is
            // open, so the app belongs behind the lock screen again: leaving it
            // "unlocked" with no vault drew an empty library and offered no way
            // back to the keypad.
            await MainActor.run {
                self.startupFailure = Self.message(for: error)
                self.lock.lock()
                self.lockState = self.lock.state
                self.closeVault()
            }
        }
        return result
    }

    func setPasscode(_ passcode: String) async throws {
        // Refused before a byte is written: if this phone already holds a
        // vault, a new record would replace the one that opens it and the
        // photos would sit behind a passcode that opens nothing.
        do {
            try await preflightNewPasscode()
        } catch {
            // Said on the full failure screen, which carries the reset path:
            // "wrong passcode" would leave the person typing the same eight
            // digits forever.
            await MainActor.run { self.startupFailure = Self.message(for: error) }
            throw error
        }

        let failure: Error? = await withCheckedContinuation { (continuation: CheckedContinuation<Error?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try self.lock.setPasscode(passcode)
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error)
                }
            }
        }
        await MainActor.run {
            self.lockState = self.lock.state
            self.biometricsEnabled = self.lock.biometricsEnabled
        }
        if let failure = failure { throw failure }
        // The first passcode is also what wraps the master key, so the vault is
        // opened with it right away instead of waiting for the next unlock.
        do {
            let key = try await resolveKey(passcode: passcode)
            let ticket = await beginOpen()
            await openVault(with: key, ticket: ticket)
            // The code that gets him back in is made here, on the day the vault
            // is created, and never again: it is shown once and only its
            // wrapped form stays on disk.
            await makeRecoveryCodeIfNeeded()
        } catch {
            await MainActor.run {
                self.startupFailure = Self.message(for: error)
                self.lock.lock()
                self.lockState = self.lock.state
            }
        }
    }

    /// True only for a phone with no vault on it yet. Anything else means a
    /// passcode written now would open nothing.
    private func preflightNewPasscode() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let keyring = VaultKeyring(store: KeychainKeyStore(), wrapped: KeychainWrappedKeyStore())
                    let paths = try self.paths ?? VaultPaths.applicationDefault()
                    let mediaFiles = (try? FileManager.default.contentsOfDirectory(atPath: paths.mediaDirectory.path).count) ?? 0
                    let hasIndex = FileManager.default.fileExists(atPath: paths.indexFile.path)
                    guard !(try keyring.hasWrappedKey()) && mediaFiles == 0 && !hasIndex else {
                        throw VaultOpenError.keyMissingWithMedia
                    }
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func changePasscode(current: String, new: String) async throws {
        guard PasscodeRule.isValid(new) else { throw LockError.weakPasscode }
        guard let key = masterKey else { throw VaultOpenError.keyMismatch }

        // 1. The old code has to be right before anything is written.
        let check: Error? = await withCheckedContinuation { (continuation: CheckedContinuation<Error?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try self.lock.verifyCurrentPasscode(current)
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error)
                }
            }
        }
        if let check = check { throw check }

        // 2. The new envelope is staged beside the current one, never in place
        //    of it. A kill between here and step 3 used to leave the envelope
        //    under the new code and the record still on the old one, and then
        //    neither code opened the vault.
        let staged = KeychainWrappedKeyStore(account: "master.wrapped.next")
        let stage: Error? = await withCheckedContinuation { (continuation: CheckedContinuation<Error?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let keyring = VaultKeyring(store: KeychainKeyStore(), wrapped: KeychainWrappedKeyStore())
                    let envelope = try keyring.wrapEnvelope(key, passcode: new)
                    try staged.saveEnvelope(envelope)
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error)
                }
            }
        }
        if let stage = stage { throw stage }

        // 3. The record changes.
        let commit: Error? = await withCheckedContinuation { (continuation: CheckedContinuation<Error?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try self.lock.setPasscode(new)
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error)
                }
            }
        }
        await MainActor.run { self.lockState = self.lock.state }
        if let commit = commit {
            try? staged.deleteEnvelope()
            throw commit
        }

        // 4. The slot file's passcode slot is now stale. Deleting it makes the
        //    next unlock re-run the migration against the new passcode instead
        //    of leaving a file that opens the old one.
        if let paths = self.paths ?? (try? VaultPaths.applicationDefault()) {
            try? FileManager.default.removeItem(at: paths.root.appendingPathComponent(KeySlots.fileName))
        }

        // 5. Promote, then drop the staged copy.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                if let envelope = try? staged.loadEnvelope() {
                    try? KeychainWrappedKeyStore().saveEnvelope(envelope)
                    if let paths = self.paths ?? (try? VaultPaths.applicationDefault()) {
                        AppModel.saveEnvelopeFile(envelope, paths: paths)
                    }
                }
                try? staged.deleteEnvelope()
                continuation.resume()
            }
        }
    }

    func lockNow() {
        lock.lock()
        lockMessage = nil
        lockState = lock.state
        closeVault()
    }

    var hasPasscode: Bool {
        lock.hasPasscode
    }

    /// The wall-clock moment the keypad opens again, so the lock screen can
    /// restore a wait that was still running when the app was killed.
    var lockoutUntil: Date? {
        lock.lockoutUntil
    }

    var autoLockSeconds: TimeInterval {
        get { settings.autoLockSeconds }
        set { settings.autoLockSeconds = newValue; objectWillChange.send() }
    }

    var deleteOriginalsAfterImport: Bool {
        get { settings.deleteOriginalsAfterImport }
        set { settings.deleteOriginalsAfterImport = newValue; objectWillChange.send() }
    }

    /// Turning the switch on asks for the permission it needs right then, and
    /// turns itself back off with a reason if the answer cannot delete.
    /// Turns the switch on, or turns it back off and returns why. The reason
    /// goes back to the caller so the Settings sheet can show it while the
    /// sheet is up: the library's alert sits behind the sheet and never appears.
    func setDeleteOriginals(_ enabled: Bool) async -> String? {
        guard enabled else {
            await MainActor.run { self.deleteOriginalsAfterImport = false }
            return nil
        }
        let allowed = await PhotoLibraryAccess.requestDeleteAuthorization()
        await MainActor.run { self.deleteOriginalsAfterImport = allowed }
        guard !allowed else { return nil }
        return T.photoAccessDenied
    }

    @discardableResult
    func setBiometrics(_ enabled: Bool) async -> String? {
        guard enabled else {
            settings.biometricsEnabled = false
            lock.setBiometricsEnabled(false)
            biometricsEnabled = false
            let keyring = VaultKeyring(store: KeychainKeyStore(),
                                       wrapped: KeychainWrappedKeyStore(),
                                       biometric: KeychainBiometricKeyStore())
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .utility).async {
                    try? keyring.deleteBiometricCopy()
                    continuation.resume()
                }
            }
            return nil
        }
        guard let key = masterKey else {
            settings.biometricsEnabled = false
            lock.setBiometricsEnabled(false)
            biometricsEnabled = false
            return T.biometricsNeedsPasscodeFirst(Biometrics.label)
        }
        // The switch used to turn itself on and hope. The copy is read back
        // before the setting is kept, so "on" means it can actually open.
        let stored: Bool = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let keyring = VaultKeyring(store: KeychainKeyStore(),
                                           wrapped: KeychainWrappedKeyStore(),
                                           biometric: KeychainBiometricKeyStore())
                do {
                    // SecItemUpdate cannot change kSecAttrAccessControl, and
                    // the old item was written with one. Replace it.
                    try? keyring.deleteBiometricCopy()
                    try keyring.saveBiometricCopy(key)
                    continuation.resume(returning: (try? keyring.loadBiometricCopy()) != nil)
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }
        settings.biometricsEnabled = stored
        lock.setBiometricsEnabled(stored)
        biometricsEnabled = stored
        if stored {
            lockMessage = nil
            return nil
        }
        return T.biometricsKeyStoreFailed(Biometrics.label)
    }

    func unlockWithBiometrics() async {
        guard biometricsEnabled, !isOpening else { return }
        guard await Biometrics.authenticate(reason: T.unlockReason) else { return }
        let key: SymmetricKey? = await withCheckedContinuation { (continuation: CheckedContinuation<SymmetricKey?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let keyring = VaultKeyring(store: KeychainKeyStore(),
                                           wrapped: KeychainWrappedKeyStore(),
                                           biometric: KeychainBiometricKeyStore())
                continuation.resume(returning: try? keyring.loadBiometricCopy())
            }
        }
        guard let key = key else {
            await MainActor.run { self.lockMessage = T.biometricsFailed(self.biometricsKind) }
            return
        }
        await MainActor.run {
            self.lock.unlockAfterBiometricSuccess()
            self.lockMessage = nil
            self.lockState = self.lock.state
        }
        let ticket = await beginOpen()
        await openVault(with: key, ticket: ticket)
    }

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .background:
            // No purge here: every trip to another app deleted the file the
            // player had open, and coming back showed a dead video. The temp
            // directory is cleared by closeVault, where the vault is really shut.
            lock.noteDidEnterBackground()
        case .active:
            if lock.noteWillEnterForeground(autoLockAfter: settings.autoLockSeconds) {
                lockState = lock.state
                closeVault()
            } else if lockState == .unlocked && store == nil && startupFailure == nil {
                // Reported open with nothing behind it. Put the lock back
                // rather than showing an empty library.
                lock.lock()
                lockState = lock.state
            }
        default:
            break
        }
    }

    // MARK: - Lists

    /// Groups once, off the main thread, and publishes the result. The grid used
    /// to run two Calendar lookups per item on every pass of the body.
    func reload() {
        guard let store = store else { return }
        reloadGeneration += 1
        let generation = reloadGeneration
        DispatchQueue.global(qos: .userInitiated).async {
            let all = store.items()
            let deleted = store.items(includeDeleted: true).filter { $0.isDeleted }
            let sections = AppModel.makeSections(all)
            let photos = all.filter { $0.kind == .photo }
            let videos = all.filter { $0.kind == .video }
            let favorites = all.filter { $0.isFavorite }
            // Every saved album is matched here, once. The Albums tab used to
            // ask for each album's matches twice inside its body, which is a
            // full pass over the library per album per render.
            let albums = self.albumsForReload()
            var albumMatches: [UUID: [VaultItem]] = [:]
            albumMatches.reserveCapacity(albums.count)
            for album in albums {
                albumMatches[album.id] = album.apply(to: all)
            }
            DispatchQueue.main.async {
                guard generation == self.reloadGeneration else { return }
                self.items = all
                self.deletedItems = deleted
                self.sections = sections
                self.photoItems = photos
                self.videoItems = videos
                self.favoriteItems = favorites
                self.smartAlbumMatches = albumMatches
                // One dictionary for every lookup by id, rebuilt here so the
                // viewer and the grids never scan the whole vault per cell.
                var byID: [UUID: VaultItem] = [:]
                byID.reserveCapacity(all.count + deleted.count)
                for item in all { byID[item.id] = item }
                for item in deleted where byID[item.id] == nil { byID[item.id] = item }
                self.itemsByID = byID
                self.isReady = true
            }
        }
    }

    static func makeSections(_ items: [VaultItem]) -> [MonthSection] {
        let calendar = Calendar.current
        var buckets: [Date: [VaultItem]] = [:]
        for item in items {
            let parts = calendar.dateComponents([.year, .month], from: item.capturedAt)
            let key = calendar.date(from: parts) ?? item.capturedAt
            buckets[key, default: []].append(item)
        }
        return buckets.keys.sorted(by: >).map { key in
            MonthSection(id: key, title: Format.monthTitle(key), items: buckets[key] ?? [])
        }
    }

    /// Lookup by id without scanning either list. Rebuilt on every reload and
    /// emptied when the vault closes, beside the lists it mirrors.
    private(set) var itemsByID: [UUID: VaultItem] = [:]

    func item(withID id: UUID) -> VaultItem? {
        itemsByID[id]
    }

    var storageBytes: Int {
        items.reduce(0) { $0 + $1.byteSize } + deletedItems.reduce(0) { $0 + $1.byteSize }
    }

    /// Bytes held by photos and by videos separately, for the storage card.
    var photoBytes: Int { photoItems.reduce(0) { $0 + $1.byteSize } }
    var videoBytes: Int { videoItems.reduce(0) { $0 + $1.byteSize } }

    /// These run off the main thread. Every 512 changes the journal folds
    /// itself, which rewrites tens of megabytes at 40,000 items: doing that on
    /// the main thread froze the grid every time a favourite was tapped.
    private func mutate(_ work: @escaping (VaultStore) throws -> Void,
                        failure: String,
                        success: String? = nil,
                        done: ((Bool) -> Void)? = nil) {
        guard let store = store else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try work(store)
                DispatchQueue.main.async {
                    // Said only once the write went through. Setting it first
                    // meant a failure showed "moved to Recently Deleted" and an
                    // error alert on the same screen.
                    if let success { self.savedNotice = success }
                    self.reload()
                    done?(true)
                }
            } catch {
                DispatchQueue.main.async {
                    self.errorMessage = failure
                    done?(false)
                }
            }
        }
    }

    /// The caller needs the outcome: the viewer flips the heart before the
    /// write lands, so a failure has to put it back and say why.
    func toggleFavorite(_ id: UUID, done: ((Bool) -> Void)? = nil) {
        guard let item = store?.item(withID: id) else { done?(false); return }
        let target = !item.isFavorite
        mutate({ try $0.setFavorite(target, id: id) }, failure: T.favoriteFailed, done: done)
    }

    /// One pass over the selection instead of one per photo: doing it one at a
    /// time flipped each item on its own, so selecting two favourites and
    /// tapping the heart unfavourited both.
    func setFavorite(_ favorite: Bool, ids: [UUID]) {
        guard !ids.isEmpty else { return }
        mutate({
            for id in ids { try $0.setFavorite(favorite, id: id) }
        }, failure: favorite ? T.favoritesAddFailed : T.favoritesRemoveFailed,
           success: favorite ? T.favoritesAdded(ids.count) : T.favoritesRemoved(ids.count))
    }

    func delete(_ id: UUID) {
        mutate({ try $0.moveToRecentlyDeleted(id: id) },
               failure: T.deleteFailed,
               success: T.deletedMoved)
    }

    /// The whole selection in one background pass and one reload, instead of
    /// one journal write and one full re-read per photo.
    func delete(ids: [UUID]) {
        guard !ids.isEmpty else { return }
        mutate({
            for id in ids { try $0.moveToRecentlyDeleted(id: id) }
        }, failure: T.deleteSelectionFailed,
           success: T.movedToDeleted(ids.count))
    }

    func restore(_ id: UUID) {
        mutate({ try $0.restore(id: id) }, failure: T.restoreFailed, success: T.restored)
    }

    func purge(_ id: UUID) {
        mutate({ try $0.purge(id: id) }, failure: T.purgeFailed, success: T.purged)
        // Its asset and loader would otherwise outlive the file they read.
        VaultPlaybackRegistry.shared.release(id)
        VideoDurationStore.shared.forget(id)
    }

    /// Every deleted item in one pass, for "delete everything forever".
    func purgeAllDeleted() {
        let ids = deletedItems.map(\.id)
        guard !ids.isEmpty else { return }
        mutate({
            for id in ids { try $0.purge(id: id) }
        }, failure: T.purgeAllFailed,
           success: T.purgeAllDone)
        for id in ids {
            VaultPlaybackRegistry.shared.release(id)
            VideoDurationStore.shared.forget(id)
        }
    }

    func mediaData(for id: UUID) -> Data? {
        try? store?.readMedia(id: id)
    }

    /// A decrypted copy in the temporary directory, for the system share
    /// sheet. The file is removed when the vault closes with the rest of the
    /// playback copies. Nothing is written to the photo library.
    func shareURL(for item: VaultItem) -> URL? {
        guard let store = store else { return nil }
        // The extension only names the temp file the share sheet reads; the
        // bytes come from exportMedia either way. Keep it to plain letters
        // and digits so a filename can never turn into a path.
        // mov for a video and jpg for a photo, as the delivery spec asks, with
        // one exception: a HEIC photo keeps its own extension, because naming
        // HEIC bytes .jpg makes the receiving app guess wrong about the format.
        let fromName = (item.originalFilename as NSString).pathExtension.lowercased()
        let raw: String
        if item.kind == .video {
            raw = "mov"
        } else if fromName == "heic" || fromName == "heif" {
            raw = fromName
        } else {
            raw = "jpg"
        }
        let ext = raw.filter { $0.isLetter || $0.isNumber }
        return try? store.temporaryExport(id: item.id, fileExtension: ext)
    }

    /// Starts the decrypted copy for a video before its page is reached. Same
    /// call the page makes, started early on a background queue, so the player
    /// opens on a file that is already there instead of waiting for a write.
    func preparePlayback(for item: VaultItem) {
        guard item.kind == .video else { return }
        playbackLock.lock()
        let known = playbackFiles[item.id]
        playbackLock.unlock()
        if let known, FileManager.default.fileExists(atPath: known.path) { return }
        Task.detached(priority: .utility) { [weak self] in
            guard let url = self?.playbackURL(for: item) else { return }
            // Handed to the player as well, so its first frame is decoded
            // before the page is reached.
            await SharedVideoPlayer.shared.prewarm(url: url)
        }
    }

    /// One decrypted copy per video for as long as the vault is open. The page
    /// used to delete the file whenever it went off screen, so a swipe back and
    /// forth decrypted the same video again every time.
    private var playbackFiles: [UUID: URL] = [:]
    /// Insertion order, so the oldest decrypted copy can go when a fourth film
    /// is opened. Unbounded, this was every film watched since the last lock.
    private var playbackOrder: [UUID] = []
    private static let playbackFileLimit = 3
    private let playbackLock = NSLock()

    /// The whole lookup and the export are one critical section. Two callers
    /// that both missed the cache used to decrypt the same film at the same
    /// time, into the same file, while the poster generator was reading it.
    /// Every caller is on a background queue, so nothing on screen waits.
    func playbackURL(for item: VaultItem) -> URL? {
        playbackLock.lock()
        defer { playbackLock.unlock() }
        if let known = playbackFiles[item.id], FileManager.default.fileExists(atPath: known.path) {
            playbackOrder.removeAll { $0 == item.id }
            playbackOrder.append(item.id)
            return known
        }
        guard let fresh = try? store?.temporaryExport(id: item.id) else { return nil }
        let stale = playbackFiles[item.id]
        playbackFiles[item.id] = fresh
        if let stale, stale != fresh { try? FileManager.default.removeItem(at: stale) }
        playbackOrder.removeAll { $0 == item.id }
        playbackOrder.append(item.id)
        while playbackOrder.count > Self.playbackFileLimit {
            let oldest = playbackOrder.removeFirst()
            if let url = playbackFiles.removeValue(forKey: oldest), url != fresh {
                try? FileManager.default.removeItem(at: url)
            }
        }
        return fresh
    }

    /// Writes a length the store had to measure back into the record. No
    /// reload: the cell already has the number, and the next open reads it
    /// from the index.
    private func rememberDuration(_ id: UUID, seconds: Double) {
        // The store is only read on the main thread; the write itself is I/O.
        DispatchQueue.main.async {
            guard let store = self.store else { return }
            DispatchQueue.global(qos: .utility).async {
                try? store.setDuration(seconds, id: id)
            }
        }
    }

    /// Called when the vault closes: the decrypted copies go with it. It never
    /// blocks the lock screen on a decrypt that holds the lock; the store
    /// purges the temporary directory on the next open anyway.
    func clearPlaybackFiles() {
        guard playbackLock.`try`() else { return }
        let files = playbackFiles
        playbackFiles.removeAll()
        playbackOrder.removeAll()
        playbackLock.unlock()
        for (_, url) in files { try? FileManager.default.removeItem(at: url) }
    }

    /// One place for everything the app wants to say and no view used to show.
    var currentNotice: String? {
        savedNotice ?? noticeMessage ?? reconcileNotice
    }

    /// Only the two passing messages time out. What the open moved aside is a
    /// fact about his photos and stays until he closes it himself.
    var currentNoticeIsTransient: Bool {
        savedNotice != nil || noticeMessage != nil
    }

    func reportStartupFailure(_ text: String) {
        startupFailure = text
    }

    func scrollLibraryToTop() {
        scrollToTopToken &+= 1
    }

    func dismissNotice() {
        savedNotice = nil
        noticeMessage = nil
        reconcileNotice = nil
    }

    /// The viewer is a full screen cover, so the library's alert and notice bar
    /// are both behind it. It asks for the outcome and shows it itself.
    @discardableResult
    func exportToLibraryReporting(_ id: UUID) async -> Bool {
        guard let coordinator = coordinator else { return false }
        do {
            try await coordinator.exportToLibrary(id: id)
            await MainActor.run { self.savedNotice = T.savedToPhotos }
            return true
        } catch {
            await MainActor.run { self.savedNotice = T.saveToPhotosFailed }
            return false
        }
    }

    func exportToLibrary(_ id: UUID) {
        guard let coordinator = coordinator else { return }
        Task {
            do {
                try await coordinator.exportToLibrary(id: id)
                await MainActor.run {
                    self.savedNotice = T.savedToPhotos
                    Theme.Haptics.success()
                }
            } catch {
                await MainActor.run { self.errorMessage = T.saveItemFailed }
            }
        }
    }

    // MARK: - Import

    func handlePickedItems(_ picks: [PhotosPickerItem]) async {
        guard !picks.isEmpty else { return }
        guard let coordinator = coordinator else {
            await MainActor.run { self.errorMessage = T.vaultNotOpenImport }
            return
        }
        // The + stayed live during an import, so a second run started on top of
        // the first and reset the cancel flag underneath it.
        guard !isBusy else {
            await MainActor.run { self.noticeMessage = T.importAlreadyRunning }
            return
        }
        let total = picks.count
        cancelRequested = false
        await MainActor.run {
            self.isBusy = true
            self.importProgress = ImportProgress(done: 0, total: total)
        }

        // A phone that is nearly full is told so before the first photo, not
        // after the last one fails.
        if let root = paths?.root {
            do {
                try ImportSpace.check(bytes: 0, at: root)
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.importProgress = nil
                    self.errorMessage = T.notEnoughSpace
                }
                return
            }
        }

        // Stage the whole batch first: every file is copied into the import
        // folder and written to the queue before the first one is encrypted, so
        // a kill mid-batch resumes the batch and not only the file in hand.
        var stagedEntries: [ImportQueueEntry] = []
        for pick in picks {
            if let request = try? await AppModel.makeRequest(from: pick) {
                stagedEntries.append(ImportQueueEntry(sourcePath: request.sourceURL.path,
                                                      kind: request.kind,
                                                      originalFilename: request.originalFilename,
                                                      libraryIdentifier: request.libraryIdentifier,
                                                      isLivePhoto: request.isLivePhoto))
            }
        }
        try? importQueue?.enqueue(stagedEntries)

        Self.savePendingImport(picks.compactMap(\.itemIdentifier), total: total)
        var failed = 0
        // An item the picker hands over but the app cannot read: a photo still
        // in iCloud, or a format the phone will not give up. It used to be
        // counted nowhere, so the counter reached ten and the vault stayed empty
        // with no message at all.
        var unreadable = 0
        var originalsKept = 0
        var livePhotos = 0
        var duplicates = 0
        var imported = 0
        // Additions are held and handed to the grid in one go: one insert per
        // photo makes the grid re-diff 200 times during a 200 photo import.
        var buffered: [VaultItem] = []
        var lastFlush = Date()

        let generation = await MainActor.run { self.openGeneration }
        // The screen locking used to end a long import. This keeps the app
        // alive while the batch runs and lets go when it is done.
        let background = await MainActor.run { UIApplication.shared.beginBackgroundTask(withName: "vault-import") }
        defer {
            if background != .invalid {
                Task { @MainActor in UIApplication.shared.endBackgroundTask(background) }
            }
        }
        var stoppedByLock = false
        for (position, pick) in picks.enumerated() {
            // Cancelling stops after the item in hand, so nothing is left half
            // written and the count of what went in is exact.
            if cancelRequested { break }
            // The vault closed underneath this loop: the journal it holds is no
            // longer the one the app is using.
            if await MainActor.run(body: { self.openGeneration != generation }) {
                stoppedByLock = true
                break
            }
            // A hot phone slows the import down instead of letting iOS kill it.
            while ProcessInfo.processInfo.thermalState == .critical {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if cancelRequested { break }
            }
            do {
                // The staged copy is the one that gets imported, so the queue
                // and the file on disk are the same thing.
                if let queued = stagedEntries.first(where: { $0.libraryIdentifier == pick.itemIdentifier }),
                   FileManager.default.fileExists(atPath: queued.sourcePath) {
                    let outcome = try await coordinator.importOne(queued.request)
                    // The file goes only after the import succeeded and the
                    // entry left the queue. Deleting it on a throw used to leave
                    // an entry pointing at nothing.
                    try? importQueue?.complete(queued.id)
                    try? FileManager.default.removeItem(atPath: queued.sourcePath)
                    stagedEntries.removeAll { $0.id == queued.id }
                    if outcome.isDuplicate {
                        duplicates += 1
                    } else {
                        imported += 1
                        buffered.append(outcome.item)
                    }
                } else if let request = try await AppModel.makeRequest(from: pick) {
                    defer { try? FileManager.default.removeItem(at: request.sourceURL) }
                    let outcome = try await coordinator.importOne(request)
                    if outcome.isDuplicate {
                        duplicates += 1
                    } else {
                        imported += 1
                        buffered.append(outcome.item)
                    }
                    switch outcome.deletion {
                    case .failed: originalsKept += 1
                    case .skippedLivePhoto: livePhotos += 1
                    default: break
                    }
                } else {
                    unreadable += 1
                }
            } catch {
                failed += 1
            }
            if buffered.count >= 200 || Date().timeIntervalSince(lastFlush) >= 0.3 {
                let flush = buffered
                buffered = []
                lastFlush = Date()
                await MainActor.run { self.appendImported(flush) }
            }
            let progress = ImportProgress(done: position + 1, total: total)
            await MainActor.run { self.importProgress = progress }
        }

        let cancelled = cancelRequested
        Self.clearPendingImport()
        await MainActor.run {
            self.importProgress = nil
            self.isBusy = false
            // The new photos are at the top, and he was left looking at
            // whatever the grid was scrolled to before the import.
            if imported > 0 { self.scrollLibraryToTop() }
            self.cancelRequested = false
            self.reload()
            if imported > 0 {
                self.noticeMessage = T.importedNotice(imported)
            }
            var problems: [String] = []
            if stoppedByLock {
                problems.append(T.importStoppedAtLock(imported))
            } else if cancelled {
                problems.append(T.importStopped)
            }
            if failed > 0 { problems.append(T.importFailedNotice(failed)) }
            if unreadable > 0 {
                problems.append(T.importMissingNotice(unreadable))
            }
            if originalsKept > 0 { problems.append(T.originalsKeptNotice(originalsKept)) }
            if livePhotos > 0 { problems.append(T.livePhotosKept(livePhotos)) }
            if duplicates > 0 { problems.append(T.duplicatesSkipped(duplicates)) }
            if !problems.isEmpty {
                self.errorMessage = problems.joined(separator: " ")
            }
        }
    }

    /// Stops a running import after the item in hand.
    func cancelImport() {
        guard isBusy else { return }
        cancelRequested = true
    }

    /// Saves every item back to Photos, one at a time, and says how many made
    /// it. Without this the only copy of a photo is inside the app.
    func exportAllToLibrary() async {
        guard let coordinator = coordinator else { return }
        let all = items
        guard !all.isEmpty else { return }
        await MainActor.run {
            self.isBusy = true
            self.exportProgress = ImportProgress(done: 0, total: all.count)
        }
        let generation = await MainActor.run { self.openGeneration }
        var saved = 0
        for (position, item) in all.enumerated() {
            if await MainActor.run(body: { self.openGeneration != generation }) { break }
            do {
                try await coordinator.exportToLibrary(id: item.id)
                saved += 1
            } catch {
                // One item that cannot be saved does not stop the rest.
            }
            let progress = ImportProgress(done: position + 1, total: all.count)
            await MainActor.run { self.exportProgress = progress }
        }
        await MainActor.run {
            self.isBusy = false
            self.exportProgress = nil
            self.noticeMessage = T.exportedToPhotos(saved, all.count)
            self.settingsResult = T.exportedToPhotos(saved, all.count)
            Theme.Haptics.success()
        }
    }

    // MARK: - Backup

    /// The vault is already encrypted on disk, so the backup is the vault
    /// folder plus the wrapped key envelope: still useless without the
    /// passcode, and enough to restore on a new phone.
    @Published private(set) var backupURL: URL?

    func makeBackupFolder() async {
        guard let paths = paths else { return }
        await MainActor.run { self.backupProgress = true }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        let name = "PhotoVault-backup-" + formatter.string(from: Date())
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let target = documents.appendingPathComponent(name, isDirectory: true)

        let envelope: WrappedKeyEnvelope? = await withCheckedContinuation { (continuation: CheckedContinuation<WrappedKeyEnvelope?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let store = KeychainWrappedKeyStore()
                let loaded: WrappedKeyEnvelope? = (try? store.loadEnvelope()) ?? nil
                continuation.resume(returning: loaded)
            }
        }

        let built: URL? = await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    // One copy only. The old folder was never removed, so a single
                    // backup doubled the app's storage for good, and a folder is a
                    // poor thing to hand to a share sheet anyway.
                    if let existing = try? FileManager.default.contentsOfDirectory(at: documents,
                                                                                  includingPropertiesForKeys: nil) {
                        for entry in existing where entry.lastPathComponent.hasPrefix("PhotoVault-backup-") {
                            try? FileManager.default.removeItem(at: entry)
                        }
                    }
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true, attributes: nil)
                    for folder in [paths.mediaDirectory, paths.thumbnailDirectory] {
                        let destination = target.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
                        try? FileManager.default.copyItem(at: folder, to: destination)
                    }
                    if FileManager.default.fileExists(atPath: paths.indexFile.path) {
                        try? FileManager.default.copyItem(at: paths.indexFile,
                                                          to: target.appendingPathComponent("index.json"))
                    }
                    if let envelope = envelope, let data = try? JSONEncoder().encode(envelope) {
                        try? data.write(to: target.appendingPathComponent("key-envelope.json"))
                    }
                    let note = "This is the encrypted Photo Vault. The files cannot be opened without the passcode. Keep it somewhere safe."
                    try? note.write(to: target.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
                    let archive = try AppModel.zip(target)
                    try? FileManager.default.removeItem(at: target)
                    continuation.resume(returning: archive)
                } catch {
                    try? FileManager.default.removeItem(at: target)
                    continuation.resume(returning: nil)
                }
            }
        }
        await MainActor.run {
            self.backupProgress = false
            self.backupURL = built
            // Said in the settings sheet, which is the screen he is on: the
            // alert behind it was never visible.
            self.settingsResult = built == nil ? T.backupFailed : T.backupReady
        }
    }

    /// Zips a folder with the upload coordination the system provides, which is
    /// the only zip available without a third party library, and marks the
    /// result to stay off iCloud: the vault tree is excluded, and an unprotected
    /// copy beside it would be the one thing that leaves the phone.
    private static func zip(_ directory: URL) throws -> URL {
        var coordinationError: NSError?
        var outcome = Result<URL, Error>.failure(NSError(domain: "PhotoVault", code: 1,
                                                         userInfo: [NSLocalizedDescriptionKey: "zip failed"]))
        NSFileCoordinator().coordinate(readingItemAt: directory, options: [.forUploading],
                                       error: &coordinationError) { temporary in
            let destination = directory.deletingLastPathComponent()
                .appendingPathComponent(directory.lastPathComponent + ".zip")
            try? FileManager.default.removeItem(at: destination)
            do {
                try FileManager.default.copyItem(at: temporary, to: destination)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var mutable = destination
                try? mutable.setResourceValues(values)
                outcome = .success(destination)
            } catch {
                outcome = .failure(error)
            }
        }
        return try outcome.get()
    }

    // MARK: - Recovery

    var vaultFolderURL: URL? {
        paths?.root
    }

    func clearStartupFailure() {
        startupFailure = nil
        keyMismatch = false
        // The Keychain read that failed at launch may well work now.
        lock.reloadRecord()
        // A failed open can leave the lock saying "unlocked" with no store
        // behind it, and the retry then lands on an empty grid that looks like a
        // wiped vault. Go back to the keypad instead.
        if store == nil {
            lock.lock()
        }
        lockState = lock.state
    }

    /// Moves the whole vault folder aside instead of deleting it, so a reset is
    /// always reversible by hand and never destroys the encrypted files.
    func abandonVault() async throws {
        let paths = try self.paths ?? VaultPaths.applicationDefault()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let target = paths.root.deletingLastPathComponent()
            .appendingPathComponent("Vault-abandoned-" + formatter.string(from: Date()), isDirectory: true)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try FileManager.default.moveItem(at: paths.root, to: target)
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        // The passcode record and the wrapped key belong to the files that were
        // just moved aside. Left in place they are the same lock asking for the
        // same forgotten code, which is why the reset used to go nowhere.
        let forget: Error? = await withCheckedContinuation { (continuation: CheckedContinuation<Error?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let keyring = VaultKeyring(store: KeychainKeyStore(), wrapped: KeychainWrappedKeyStore())
                try? keyring.deleteWrappedKey()
                try? keyring.destroyKey()
                try? KeychainBiometricKeyStore().deleteBiometricKey()
                do {
                    try self.lock.forgetPasscode()
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error)
                }
            }
        }
        await MainActor.run {
            self.closeVault()
            self.startupFailure = nil
            self.keyMismatch = false
            self.reconcileNotice = nil
            self.settings.biometricsEnabled = false
            self.biometricsEnabled = false
            self.lockState = self.lock.state
        }
        if let forget = forget { throw forget }
    }

    // MARK: - Interrupted import

    private static let pendingImportKey = "photovault.pendingImport"
    private static let pendingImportCountKey = "photovault.pendingImport.count"

    /// The identifiers of the photos handed to the importer, written before the
    /// first one is encrypted. Only a count is read back: the point is to tell
    /// the person their last import did not finish, and that picking the same
    /// photos again is safe because duplicates are skipped.
    static func savePendingImport(_ identifiers: [String], total: Int) {
        UserDefaults.standard.set(identifiers, forKey: pendingImportKey)
        UserDefaults.standard.set(total, forKey: pendingImportCountKey)
    }

    static func pendingImportCount() -> Int {
        UserDefaults.standard.integer(forKey: pendingImportCountKey)
    }

    static func clearPendingImport() {
        UserDefaults.standard.removeObject(forKey: pendingImportKey)
        UserDefaults.standard.removeObject(forKey: pendingImportCountKey)
    }

    static func makeRequest(from pick: PhotosPickerItem) async throws -> ImportRequest? {
        let isVideo = pick.supportedContentTypes.contains { $0.conforms(to: .movie) }
        let isLivePhoto = pick.supportedContentTypes.contains { $0.conforms(to: .livePhoto) }
        guard let file = try await pick.loadTransferable(type: PickedFile.self) else { return nil }
        return ImportRequest(sourceURL: file.url,
                             kind: isVideo ? .video : .photo,
                             originalFilename: file.url.lastPathComponent,
                             capturedAt: nil,
                             libraryIdentifier: pick.itemIdentifier,
                             isLivePhoto: isLivePhoto)
    }
}

// MARK: - Encrypted archive, recovery code, smart albums, duplicates

extension AppModel {

    var vaultIsEmpty: Bool { items.isEmpty }

    private var recoveryFileURL: URL? {
        paths?.root.appendingPathComponent(RecoveryKeyFile.fileName, isDirectory: false)
    }

    private func archiveStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        return formatter.string(from: Date())
    }

    // MARK: Archive

    /// Writes the whole library into one sealed file. Media leaves the vault
    /// decrypted and is encrypted again on the way back in, so the archive
    /// opens on a phone whose Keychain has never held this vault's key. That is
    /// the whole point: this is the copy that survives a deleted app.
    func exportArchive(password: String) async {
        guard let store = store else { return }
        await MainActor.run {
            self.archiveWorking = true
            self.archiveCancelRequested = false
            self.settingsResult = nil
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoVault-\(archiveStamp()).pvault", isDirectory: false)
        try? FileManager.default.removeItem(at: url)
        let outcome: Error? = await withCheckedContinuation { (continuation: CheckedContinuation<Error?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    _ = try VaultArchive.export(store: store,
                                                password: password,
                                                to: url,
                                                shouldCancel: { self.archiveCancelRequested })
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error)
                }
            }
        }
        await MainActor.run {
            self.archiveWorking = false
            if let outcome {
                self.settingsResult = Self.archiveMessage(for: outcome)
            } else {
                self.archiveURL = url
                let now = Date()
                self.lastArchiveExport = now
                UserDefaults.standard.set(now.timeIntervalSince1970, forKey: "pvault.lastArchiveExport")
                self.settingsResult = T.archiveReady
            }
        }
    }

    /// Refused unless the vault on this phone is empty: a restore that mixed
    /// into an existing library would either collide with it or overwrite it.
    func importArchive(from url: URL, password: String) async -> String? {
        guard let paths, let masterKey else { return T.archiveNeedsOpenVault }
        guard items.isEmpty else { return T.archiveNeedsEmptyVault }
        await MainActor.run { self.archiveWorking = true }
        let outcome: Result<Int, Error> = await withCheckedContinuation { (continuation: CheckedContinuation<Result<Int, Error>, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let count = try VaultArchive.importArchive(at: url,
                                                               password: password,
                                                               into: paths,
                                                               masterKey: masterKey)
                    continuation.resume(returning: .success(count))
                } catch {
                    continuation.resume(returning: .failure(error))
                }
            }
        }
        return await MainActor.run {
            self.archiveWorking = false
            switch outcome {
            case .success(let count):
                // The restore wrote a new index.json. The store's map was built
                // before it, so it is re-read before anything is published, and
                // the count is checked rather than trusted.
                do {
                    try store?.reloadIndex()
                } catch {
                    return Self.message(for: error)
                }
                self.reload()
                self.refreshRecoveryStatus()
                let live = store?.items().count ?? 0
                guard live == count else {
                    return T.archiveMismatch(count, live)
                }
                self.settingsResult = T.archiveImported(count)
                return nil
            case .failure(let error):
                return Self.archiveMessage(for: error)
            }
        }
    }

    func clearArchiveFile() {
        if let url = archiveURL {
            try? FileManager.default.removeItem(at: url)
        }
        archiveURL = nil
    }

    // MARK: Recovery code

    func refreshRecoveryStatus() {
        guard let url = recoveryFileURL else {
            recoveryIsSetUp = false
            return
        }
        recoveryIsSetUp = FileManager.default.fileExists(atPath: url.path)
    }

    /// Made once, at vault creation. If the file is already there the code has
    /// been shown before and is not shown again: there is no second look, which
    /// is the honest reason the setup screen makes him write it down.
    func makeRecoveryCodeIfNeeded() async {
        guard let url = recoveryFileURL, let masterKey else { return }
        if FileManager.default.fileExists(atPath: url.path) {
            await MainActor.run { self.recoveryIsSetUp = true }
            return
        }
        let code = RecoveryCode.generate()
        let outcome: Error? = await withCheckedContinuation { (continuation: CheckedContinuation<Error?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try RecoveryKeyFile.wrap(dek: masterKey, code: code).write(to: url)
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error)
                }
            }
        }
        await MainActor.run {
            if outcome == nil {
                self.recoveryIsSetUp = true
                self.recoveryCode = code
            }
        }
    }

    func dismissRecoveryCode() {
        recoveryCode = nil
    }

    /// The way back in with no passcode: the code unwraps the vault key, the
    /// same key is rewrapped under a new passcode, and the vault opens with it.
    /// Nothing is re-encrypted, because the key did not change.
    func recover(code: String, newPasscode: String) async -> String? {
        guard let url = recoveryFileURL else { return T.recoveryNoVault }
        guard PasscodeRule.isValid(newPasscode) else { return T.passcodeWeak }
        let outcome: Result<SymmetricKey, Error> = await withCheckedContinuation { (continuation: CheckedContinuation<Result<SymmetricKey, Error>, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    guard let file = try RecoveryKeyFile.load(from: url) else { throw RecoveryError.notSetUp }
                    continuation.resume(returning: .success(try file.unwrap(code: code)))
                } catch {
                    continuation.resume(returning: .failure(error))
                }
            }
        }
        switch outcome {
        case .failure(let error):
            return Self.archiveMessage(for: error)
        case .success(let key):
            do {
                try await rewrapKey(key, passcode: newPasscode)
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    DispatchQueue.global(qos: .userInitiated).async {
                        do {
                            try self.lock.adoptPasscode(newPasscode)
                            continuation.resume(returning: ())
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
                let ticket = await beginOpen()
                await openVault(with: key, ticket: ticket)
                await MainActor.run {
                    self.lockMessage = nil
                    self.startupFailure = nil
                    self.lockState = self.lock.state
                }
                return nil
            } catch {
                return Self.message(for: error)
            }
        }
    }

    // MARK: Smart albums

    private func albumStore() -> SmartAlbumStore? {
        guard let paths, let masterKey else { return nil }
        return SmartAlbumStore(fileURL: paths.root.appendingPathComponent("smart-albums.bin", isDirectory: false),
                               key: masterKey)
    }

    func loadSmartAlbums() {
        guard let store = albumStore() else { return }
        smartAlbums = (try? store.load()) ?? []
    }

    func saveSmartAlbum(name: String, query: String, onlyFavorites: Bool, onlyVideos: Bool) {
        guard let store = albumStore() else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = SmartAlbum(name: trimmed.isEmpty ? query : trimmed,
                               query: query,
                               onlyFavorites: onlyFavorites,
                               onlyVideos: onlyVideos)
        if let albums = try? store.add(album) {
            smartAlbums = albums
        }
    }

    func deleteSmartAlbum(id: UUID) {
        guard let store = albumStore() else { return }
        if let albums = try? store.remove(id: id) {
            smartAlbums = albums
        }
    }

    /// Straight out of the map the reload built. The fallback is for the one
    /// moment before the first reload finishes.
    func items(in album: SmartAlbum) -> [VaultItem] {
        smartAlbumMatches[album.id] ?? album.apply(to: items)
    }

    /// Walks every item, unwraps its key and authenticates it. Runs only when
    /// asked: on a large vault it is minutes of I/O, and nothing about it is
    /// safe to do at launch.
    func checkVault() async {
        guard let store, !vaultCheckRunning else { return }
        await MainActor.run { self.vaultCheckRunning = true }
        let result: (ok: Int, bad: Int) = await withCheckedContinuation { (continuation: CheckedContinuation<(Int, Int), Never>) in
            DispatchQueue.global(qos: .utility).async {
                var ok = 0
                var bad = 0
                for item in store.items(includeDeleted: false) {
                    do {
                        try store.verifyItem(id: item.id)
                        ok += 1
                    } catch {
                        bad += 1
                    }
                }
                continuation.resume(returning: (ok, bad))
            }
        }
        await MainActor.run {
            self.vaultCheckRunning = false
            self.settingsResult = result.bad == 0
                ? T.vaultCheckClean(result.ok)
                : T.vaultCheckFound(result.ok, result.bad)
        }
    }

    // MARK: Import queue

    private var importQueue: ImportQueue? {
        guard let paths else { return nil }
        return ImportQueue(fileURL: ImportQueue.defaultURL(paths: paths))
    }

    var resumingImportCount: Int { importQueue?.count ?? 0 }

    /// Drains whatever the last run left queued. The importer's own duplicate
    /// check makes a re-run of a file that did land a no-op, so the worst case
    /// is a second look, never a second copy.
    func resumeInterruptedImport() async {
        guard let queue = importQueue, let coordinator else { return }
        let pending = queue.remaining()
        guard !pending.isEmpty else { return }
        await MainActor.run {
            self.resumingCount = pending.count
            // The queue used to resume silently, so a lock mid-import looked
            // like the photos were simply lost.
            self.noticeMessage = T.resumingImport
        }
        for entry in pending {
            if Task.isCancelled { break }
            do {
                _ = try await coordinator.importOne(entry.request)
                try? queue.complete(entry.id)
            } catch {
                try? queue.drop(entry.id)
            }
        }
        await MainActor.run {
            self.resumingCount = 0
            self.reload()
        }
    }

    // MARK: Restore rehearsal

    func rehearseRestore() async {
        guard !rehearsalRunning else { return }
        await MainActor.run { self.rehearsalRunning = true }
        let outcome: ArchiveRehearsal.Result? = await withCheckedContinuation { (continuation: CheckedContinuation<ArchiveRehearsal.Result?, Never>) in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: try? ArchiveRehearsal.run())
            }
        }
        await MainActor.run {
            self.rehearsalRunning = false
            if let outcome {
                self.rehearsalPassed = outcome.passed
                self.settingsResult = outcome.passed
                    ? T.rehearsalPassed(outcome.itemCount)
                    : T.rehearsalFailed(outcome.failure ?? "")
            } else {
                self.settingsResult = T.rehearsalFailed("")
            }
        }
    }

    // MARK: Key slots

    /// One-way migration from the single envelope to the four equal slots.
    /// Runs after a successful unlock, once, and never touches a media file:
    /// the key it wraps is the key already in hand. If the phone dies part way
    /// through, the old envelope is still the way in and the next unlock
    /// finishes the job.
    func migrateKeySlotsIfNeeded(passcode: String) async {
        guard let paths, let masterKey else { return }
        let fileURL = paths.root.appendingPathComponent(KeySlots.fileName, isDirectory: false)
        let store = KeySlotStore(fileURL: fileURL)
        if (try? store.load()) != nil { return }
        guard let pepper = KeychainDeviceSecrets.pepper(),
              let deviceSecret = KeychainDeviceSecrets.deviceSecret() else { return }
        let recoveryURL = paths.root.appendingPathComponent(RecoveryKeyFile.fileName, isDirectory: false)
        let recovery = try? RecoveryKeyFile.load(from: recoveryURL)
        let outcome: Error? = await withCheckedContinuation { (continuation: CheckedContinuation<Error?, Never>) in
            DispatchQueue.global(qos: .utility).async {
                do {
                    _ = try store.migrate(dek: masterKey,
                                          passcode: passcode,
                                          recovery: recovery,
                                          biometricSecret: KeychainDeviceSecrets.biometricSecret(),
                                          deviceSecret: deviceSecret,
                                          pepper: pepper)
                    // The envelope stays. It is the copy on disk that a
                    // reinstall can still read, and deleting it before the
                    // unlock path knew about the slot file is exactly how a
                    // vault loses its only key.
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error)
                }
            }
        }
        if outcome != nil { store.discardStaging() }
    }

    /// What the export is about to write, before it starts: a phone that is
    /// nearly full should hear it here and not from a failed write.
    func refreshArchivePreview() {
        let live = items
        let bytes = live.reduce(0) { $0 + $1.byteSize }
        archivePreview = (live.count, bytes + live.count * 64)
    }

    func cancelArchiveExport() {
        archiveCancelRequested = true
    }

    var activityEntries: [ActivityEntry] {
        guard let paths else { return [] }
        return ActivityLog(fileURL: ActivityLog.defaultURL(paths: paths)).entries()
    }

    func recordActivity(_ kind: ActivityEntry.Kind, count: Int = 0) {
        guard let paths else { return }
        ActivityLog(fileURL: ActivityLog.defaultURL(paths: paths)).record(kind, count: count)
    }

    /// The archive and the recovery code fail in a handful of ways a person can
    /// act on. "The vault would not open" for all of them is not one of them.
    static func archiveMessage(for error: Error) -> String {
        if let archive = error as? VaultArchiveError {
            switch archive {
            case .authenticationFailed:
                return T.archiveWrongPassword
            case .truncated, .badHeader:
                return T.archiveDamaged
            case .notAnArchive:
                return T.archiveNotOurs
            case .unsupportedVersion, .unsupportedKDF:
                return T.archiveTooNew
            case .entryHashMismatch, .invalidEntry, .duplicateEntry:
                return T.archiveDamaged
            case .destinationNotEmpty:
                return T.archiveNeedsEmptyVault
            case .ioFailure(let reason):
                return reason == "cancelled" ? T.archiveCancelled : T.archiveWriteFailed
            }
        }
        if let recovery = error as? RecoveryError {
            switch recovery {
            case .wrongCode: return T.recoveryWrongCode
            case .badCode: return T.recoveryBadCode
            case .notSetUp: return T.recoveryNotSetUp
            case .wrapFailed: return T.recoveryBadCode
            }
        }
        return message(for: error)
    }

    /// The walk reads every file's size, so it never runs on the main thread:
    /// it used to freeze the screen for as long as the vault was big.
    func storageReport() async -> StorageReport? {
        guard let store else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<StorageReport?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: try? StorageBreakdown.report(store: store))
            }
        }
    }

    // MARK: Files from outside the app

    /// Open in, AirDrop, drag and drop: anything the system hands us arrives as
    /// a file URL. A `.pvault` goes to the restore screen; a photo or a film is
    /// imported exactly the way the picker imports one.
    func handleIncoming(urls: [URL]) async {
        guard !urls.isEmpty else { return }
        var importedCount = 0
        var refused = 0
        for url in urls {
            if url.pathExtension.lowercased() == "pvault" {
                await MainActor.run { self.pendingArchiveURL = url }
                continue
            }
            guard let coordinator else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            let type = UTType(filenameExtension: url.pathExtension.lowercased())
            let kind: VaultMediaKind = (type?.conforms(to: .movie) ?? false) ? .video : .photo
            do {
                let outcome = try await coordinator.importOne(ImportRequest(sourceURL: url,
                                                                           kind: kind,
                                                                           originalFilename: url.lastPathComponent))
                if !outcome.isDuplicate { importedCount += 1 }
            } catch {
                refused += 1
            }
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        await MainActor.run {
            if importedCount > 0 { self.reload() }
            if refused > 0 { self.errorMessage = T.incomingRefused }
        }
    }

    func clearPendingArchive() {
        pendingArchiveURL = nil
    }

    // MARK: Playback without a temp file

    /// A film opens through the range reader when its file is chunked (version
    /// 2, everything imported since the chunked format landed). A version 1 file
    /// is one envelope and cannot be range read, so the caller falls back to the
    /// old decrypt-to-temp path. The decision is made per file, by reading its
    /// first byte, and it is the same answer every time for the same file.
    func rangeReader(for item: VaultItem) -> VaultRangeReader? {
        guard item.kind == .video, let store, let masterKey else { return nil }
        let url = store.paths.mediaDirectory.appendingPathComponent(item.mediaFilename)
        return try? VaultRangeReader(url: url, itemID: item.id, masterKey: masterKey)
    }

    /// nil means "play it the old way": a legacy file, or a file this reader
    /// could not open.
    func streamingAsset(for item: VaultItem) -> AVURLAsset? {
        guard let reader = rangeReader(for: item) else { return nil }
        return VaultPlaybackRegistry.shared.asset(for: item, reader: reader)
    }

    // MARK: Grid updates

    /// One view update for a whole flush. The arrays are rebuilt from the
    /// in-memory list, which is what keeps the grid from querying anything
    /// while it scrolls.
    func appendImported(_ newItems: [VaultItem]) {
        guard !newItems.isEmpty else { return }
        var all = items
        all.append(contentsOf: newItems)
        all.sort { $0.capturedAt > $1.capturedAt }
        items = all
        sections = AppModel.makeSections(all)
        photoItems = all.filter { $0.kind == .photo }
        videoItems = all.filter { $0.kind == .video }
        favoriteItems = all.filter { $0.isFavorite }
    }

    // MARK: Duplicates

    func clearDuplicateGroups() {
        duplicateGroups = []
    }

    /// Reports only. Nothing is deleted here, and nothing is deleted later
    /// without the review screen's explicit confirmation.
    func scanForDuplicates() async {
        guard let store = store else { return }
        await MainActor.run { self.duplicateScanning = true }
        let found: [DuplicateGroup] = await withCheckedContinuation { (continuation: CheckedContinuation<[DuplicateGroup], Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: (try? DuplicateScanner.groups(in: store)) ?? [])
            }
        }
        await MainActor.run {
            self.duplicateGroups = found
            self.duplicateScanning = false
        }
    }
}

/// A picked photo or video, copied to a file the vault can read a chunk at a
/// time. Nothing is held in memory on the way in.
struct PickedFile: Transferable {
    let url: URL

    init(url: URL) {
        self.url = url
    }

    static func copyIn(_ source: URL) throws -> PickedFile {
        // Application Support, not tmp: the system may purge tmp while the
        // app is not running, and these files are a queue waiting to be
        // imported, not scratch.
        let directory = AppModel.importFolder
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
        }
        let target = directory.appendingPathComponent(UUID().uuidString + "-" + source.lastPathComponent)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: source, to: target)
        return PickedFile(url: target)
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .image) { file in
            SentTransferredFile(file.url)
        } importing: { received in
            try PickedFile.copyIn(received.file)
        }
        FileRepresentation(contentType: .movie) { file in
            SentTransferredFile(file.url)
        } importing: { received in
            try PickedFile.copyIn(received.file)
        }
    }
}
