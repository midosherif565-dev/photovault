import Foundation
import SwiftUI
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

enum VaultBootstrapError: Error {
    case masterKeyMissing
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
    @Published private(set) var startupFailure: String?
    @Published private(set) var isReady = false
    @Published private(set) var isBusy = false
    @Published private(set) var biometricsAvailable = false
    @Published private(set) var biometricsEnabled = false
    @Published var errorMessage: String?
    @Published var noticeMessage: String?

    let settings: VaultSettings
    let thumbnails = ThumbnailLoader()

    private let lock: LockController
    private let library: PhotoLibraryService
    private var store: VaultStore?
    private var coordinator: ImportCoordinator?
    private var reloadGeneration = 0
    private var didBootstrap = false

    init() {
        let settings = VaultSettings()
        self.settings = settings
        let lock = LockController(store: KeychainPasscodeStore(), attempts: KeychainAttemptStore())
        lock.setBiometricsEnabled(settings.biometricsEnabled)
        self.lock = lock
        self.lockState = lock.state
        self.biometricsEnabled = lock.biometricsEnabled
        self.biometricsAvailable = Biometrics.isAvailable
        self.library = PhotosLibraryService()
        if lock.isUnavailable {
            self.startupFailure = "The saved passcode could not be read, so the vault stays locked. The photos are still on the phone."
        }
    }

    // MARK: - Opening the vault

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true

        let result: Result<VaultStore, Error> = await withCheckedContinuation { (continuation: CheckedContinuation<Result<VaultStore, Error>, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let paths = try VaultPaths.applicationDefault()
                    let index = try VaultIndex(fileURL: paths.indexFile)
                    let keyring = VaultKeyring(store: KeychainKeyStore())
                    // A vault that already holds something must have its key.
                    // Making a new one here would leave every photo unreadable,
                    // so this asks for the key without creating it.
                    guard let key = try keyring.masterKey(createIfMissing: index.count == 0) else {
                        throw VaultBootstrapError.masterKeyMissing
                    }
                    let store = try VaultStore(paths: paths, index: index, key: key)
                    store.reconcile()
                    continuation.resume(returning: .success(store))
                } catch {
                    continuation.resume(returning: .failure(error))
                }
            }
        }

        switch result {
        case .success(let store):
            await MainActor.run {
                self.store = store
                self.coordinator = ImportCoordinator(store: store, settings: settings, library: library)
                self.thumbnails.provider = { [weak store] identifier in
                    try? store?.readThumbnail(id: identifier)
                }
                self.isReady = true
                self.reload()
                self.purgeExpired()
            }
        case .failure(let error):
            let message = Self.message(for: error)
            await MainActor.run { self.startupFailure = message }
        }
    }

    private static func message(for error: Error) -> String {
        if let error = error as? VaultBootstrapError {
            switch error {
            case .masterKeyMissing:
                return "This vault has photos in it, but the key that opens them is not on this phone any more. Nothing was deleted. Reinstalling with the same Apple ID is the only way back."
            }
        }
        if let error = error as? VaultPathError {
            switch error {
            case .applicationSupportUnavailable:
                return "The app could not reach its own storage, so the vault was not opened."
            }
        }
        return "The vault could not be opened. \(error)"
    }

    private func purgeExpired() {
        guard let store = store else { return }
        DispatchQueue.global(qos: .utility).async {
            _ = try? store.purgeExpiredDeleted()
            DispatchQueue.main.async { self.reload() }
        }
    }

    // MARK: - Lock

    func unlock(passcode: String) async -> LockController.UnlockResult {
        let result: LockController.UnlockResult = await withCheckedContinuation { (continuation: CheckedContinuation<LockController.UnlockResult, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: self.lock.unlock(passcode: passcode))
            }
        }
        await MainActor.run {
            if case .success = result {
                self.lockState = .unlocked
                self.reload()
            }
        }
        return result
    }

    func setPasscode(_ passcode: String) async throws {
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
        reload()
    }

    func changePasscode(current: String, new: String) async throws {
        let failure: Error? = await withCheckedContinuation { (continuation: CheckedContinuation<Error?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try self.lock.changePasscode(current: current, new: new)
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error)
                }
            }
        }
        await MainActor.run { self.lockState = self.lock.state }
        if let failure = failure { throw failure }
    }

    func lockNow() {
        lock.lock()
        lockState = lock.state
        thumbnails.clear()
    }

    var hasPasscode: Bool {
        lock.hasPasscode
    }

    var autoLockSeconds: TimeInterval {
        get { settings.autoLockSeconds }
        set { settings.autoLockSeconds = newValue; objectWillChange.send() }
    }

    var deleteOriginalsAfterImport: Bool {
        get { settings.deleteOriginalsAfterImport }
        set { settings.deleteOriginalsAfterImport = newValue; objectWillChange.send() }
    }

    func setBiometrics(_ enabled: Bool) {
        settings.biometricsEnabled = enabled
        lock.setBiometricsEnabled(enabled)
        biometricsEnabled = lock.biometricsEnabled
    }

    func unlockWithBiometrics() async {
        guard biometricsEnabled else { return }
        if await Biometrics.authenticate(reason: "Unlock your photo vault") {
            await MainActor.run {
                self.lock.unlockAfterBiometricSuccess()
                self.lockState = self.lock.state
                self.reload()
            }
        }
    }

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .background:
            lock.noteDidEnterBackground()
            store?.purgeTemporaryExports()
        case .active:
            if lock.noteWillEnterForeground(autoLockAfter: settings.autoLockSeconds) {
                lockState = .locked
                thumbnails.clear()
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
            DispatchQueue.main.async {
                guard generation == self.reloadGeneration else { return }
                self.items = all
                self.deletedItems = deleted
                self.sections = sections
                self.photoItems = photos
                self.videoItems = videos
                self.favoriteItems = favorites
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

    func item(withID id: UUID) -> VaultItem? {
        items.first { $0.id == id } ?? deletedItems.first { $0.id == id }
    }

    var storageBytes: Int {
        items.reduce(0) { $0 + $1.byteSize } + deletedItems.reduce(0) { $0 + $1.byteSize }
    }

    func toggleFavorite(_ id: UUID) {
        guard let store = store, let item = store.item(withID: id) else { return }
        do {
            try store.setFavorite(!item.isFavorite, id: id)
            reload()
        } catch {
            errorMessage = "Could not update that photo."
        }
    }

    func delete(_ id: UUID) {
        do {
            try store?.moveToRecentlyDeleted(id: id)
            reload()
        } catch {
            errorMessage = "Could not delete that photo."
        }
    }

    func restore(_ id: UUID) {
        do {
            try store?.restore(id: id)
            reload()
        } catch {
            errorMessage = "Could not restore that photo."
        }
    }

    func purge(_ id: UUID) {
        do {
            try store?.purge(id: id)
            reload()
        } catch {
            errorMessage = "Could not remove that photo."
        }
    }

    func mediaData(for id: UUID) -> Data? {
        try? store?.readMedia(id: id)
    }

    func playbackURL(for item: VaultItem) -> URL? {
        try? store?.temporaryExport(id: item.id)
    }

    func exportToLibrary(_ id: UUID) {
        guard let coordinator = coordinator else { return }
        Task {
            do {
                try await coordinator.exportToLibrary(id: id)
            } catch {
                await MainActor.run { self.errorMessage = "Could not save that item back to Photos." }
            }
        }
    }

    // MARK: - Import

    func handlePickedItems(_ picks: [PhotosPickerItem]) async {
        guard let coordinator = coordinator, !picks.isEmpty else { return }
        let total = picks.count
        await MainActor.run { self.importProgress = ImportProgress(done: 0, total: total) }

        var failed = 0
        var originalsKept = 0
        var livePhotos = 0
        var duplicates = 0

        for (position, pick) in picks.enumerated() {
            do {
                if let request = try await AppModel.makeRequest(from: pick) {
                    defer { try? FileManager.default.removeItem(at: request.sourceURL) }
                    let outcome = try await coordinator.importOne(request)
                    if outcome.isDuplicate { duplicates += 1 }
                    switch outcome.deletion {
                    case .failed: originalsKept += 1
                    case .skippedLivePhoto: livePhotos += 1
                    default: break
                    }
                }
            } catch {
                failed += 1
            }
            let progress = ImportProgress(done: position + 1, total: total)
            await MainActor.run { self.importProgress = progress }
        }

        await MainActor.run {
            self.importProgress = nil
            self.reload()
            var lines: [String] = []
            if failed > 0 { lines.append("\(failed) could not be imported. Your originals are still in Photos.") }
            if originalsKept > 0 { lines.append("\(originalsKept) originals were left in Photos because the library refused to delete them.") }
            if livePhotos > 0 { lines.append("\(livePhotos) Live Photos were kept in Photos on purpose: the vault holds the still, and deleting the original would take the video half with it.") }
            if duplicates > 0 { lines.append("\(duplicates) were already in the vault and were skipped.") }
            if !lines.isEmpty {
                self.errorMessage = lines.joined(separator: " ")
            }
        }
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

/// A picked photo or video, copied to a file the vault can read a chunk at a
/// time. Nothing is held in memory on the way in.
struct PickedFile: Transferable {
    let url: URL

    init(url: URL) {
        self.url = url
    }

    static func copyIn(_ source: URL) throws -> PickedFile {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VaultImport", isDirectory: true)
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
