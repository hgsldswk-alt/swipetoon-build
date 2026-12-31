import CryptoKit
import Darwin
import ImageIO
import Observation
import os
import UIKit

struct ReelManifest: Codable, Equatable {
    var order: [UUID]
    var coverLast = false
    var fps = 8.0
}

struct ReelWrite: Sendable {
    enum Stage: Equatable, Sendable { case jpeg(UUID), manifest }
    let number: Int
    let stage: Stage
    let error: NSError?
}

private final class ReelWrites: Sendable {
    private let last = OSAllocatedUnfairLock<ReelWrite?>(initialState: nil)
    var latest: ReelWrite? { last.withLock { $0 } }

    func record<T: Sendable>(_ stage: ReelWrite.Stage, _ write: () throws -> T) throws -> T {
        let result = Result { try write() }
        last.withLock { previous in
            let error: NSError?
            switch result {
            case .success: error = nil
            case .failure(let cause): error = cause as NSError
            }
            previous = ReelWrite(number: (previous?.number ?? 0) + 1, stage: stage, error: error)
        }
        return try result.get()
    }
}

private struct FileStamp: Hashable {
    let device: dev_t, inode: ino_t
    let born: Int, birthNanos: Int
    let changed: Int, changeNanos: Int
    let size: off_t

    private static func path(_ url: URL) -> String {
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    init?(_ url: URL, directory: Bool = false) {
        var info = stat()
        guard url.isFileURL, lstat(Self.path(url), &info) == 0 else { return nil }
        let type = info.st_mode & mode_t(S_IFMT)
        guard directory ? type == mode_t(S_IFDIR) : (type == mode_t(S_IFREG) && info.st_nlink == 1)
        else { return nil }
        device = info.st_dev
        inode = info.st_ino
        born = info.st_birthtimespec.tv_sec
        birthNanos = info.st_birthtimespec.tv_nsec
        changed = directory ? 0 : info.st_ctimespec.tv_sec
        changeNanos = directory ? 0 : info.st_ctimespec.tv_nsec
        size = directory ? 0 : info.st_size
    }

    static func missing(_ url: URL) -> Bool {
        var info = stat()
        return url.isFileURL && lstat(path(url), &info) != 0 && errno == ENOENT
    }
}

private struct FileVersion: Equatable {
    let stamp: FileStamp
    let digest: SHA256.Digest

    static func read(_ url: URL) throws -> (Data, FileVersion) {
        guard let stamp = FileStamp(url) else { throw CocoaError(.fileReadCorruptFile) }
        let bytes = try Data(contentsOf: url)
        let digest = SHA256.hash(data: bytes)
        guard FileStamp(url) == stamp else { throw CocoaError(.fileReadCorruptFile) }
        return (bytes, FileVersion(stamp: stamp, digest: digest))
    }

    func matches(_ url: URL, contents: Bool) -> Bool {
        guard FileStamp(url) == stamp else { return false }
        guard contents else { return true }
        guard let bytes = try? Data(contentsOf: url), SHA256.hash(data: bytes) == digest else { return false }
        return FileStamp(url) == stamp
    }

    func afterRename(to url: URL) -> FileVersion? {
        guard let (_, file) = try? Self.read(url), file.digest == digest,
              file.stamp.device == stamp.device, file.stamp.inode == stamp.inode,
              file.stamp.born == stamp.born, file.stamp.birthNanos == stamp.birthNanos else { return nil }
        return file
    }
}

private actor ReelStore {
    let folder: URL
    nonisolated let writes = ReelWrites()

    struct Directory: Hashable {
        let stamp: FileStamp

        init?(_ folder: URL) {
            guard let stamp = FileStamp(folder, directory: true) else { return nil }
            self.stamp = stamp
        }
    }

    typealias Images = [UUID: FileVersion]

    struct Version {
        let directory: Directory?
        let manifest: FileVersion?
        let images: Images

        func matches(in folder: URL, contents: Bool, candidate: URL? = nil) -> Bool {
            guard let directory, Directory(folder) == directory else { return false }
            let book = folder.appendingPathComponent("reel.json")
            guard let manifest else {
                return FileStamp.missing(book) && ReelStore.recoverySlots(in: folder).allSatisfy {
                    $0 == candidate || FileStamp.missing($0)
                }
            }
            return manifest.matches(book, contents: true) && images.allSatisfy {
                $0.value.matches(ReelStore.imageURL($0.key, in: folder), contents: contents)
            }
        }

        func stagingURL(in folder: URL) -> URL? {
            let slots = ReelStore.recoverySlots(in: folder)
            if manifest != nil { return slots.first(where: FileStamp.missing) }
            return matches(in: folder, contents: false) ? slots.first : nil
        }
    }

    struct Loaded {
        let version: Version
        let manifest: ReelManifest?
        let frames: [UIImage]
    }

    private struct Disk {
        var staging: [Directory: Images] = [:]
        var failedImports: [Directory: Images] = [:]
        var published: [Directory: (manifest: FileVersion, originals: Images, committed: Bool)] = [:]

        mutating func protect(_ ids: [UUID], in directory: Directory) {
            for id in ids {
                staging[directory]?[id] = nil
                failedImports[directory]?[id] = nil
            }
        }
    }
    private static let disk = OSAllocatedUnfairLock(initialState: Disk())

    struct Prepared {
        let data: Data
        let folder: URL
        let directory: Directory
        let prior: Version
        let images: Images
        let created: Images
        let replacement: Bool
        let writes: ReelWrites

        func publish(afterSwap: (@Sendable (URL) -> Void)?) throws -> Version? {
            try ReelStore.disk.withLock { state in
                let destination = folder.appendingPathComponent("reel.json")
                func imagesUnchanged(contents: Bool) -> Bool {
                    images.allSatisfy {
                        $0.value.matches(ReelStore.imageURL($0.key, in: folder), contents: contents)
                    }
                }
                guard prior.matches(in: folder, contents: true),
                      created.allSatisfy({ state.staging[directory]?[$0.key] == $0.value }),
                      imagesUnchanged(contents: true) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                guard let staged = prior.stagingURL(in: folder) else { throw CocoaError(.fileWriteUnknown) }
                let candidate = try writes.record(.manifest) { () -> FileVersion in
                    try data.write(to: staged, options: .withoutOverwriting)
                    let (bytes, file) = try FileVersion.read(staged)
                    guard bytes == data else { throw CocoaError(.fileWriteUnknown) }
                    guard prior.matches(in: folder, contents: false, candidate: staged),
                          imagesUnchanged(contents: false), file.matches(staged, contents: false) else {
                        _ = ReelStore.unlinkFailed(staged, file, in: folder, directory: directory)
                        throw CocoaError(.fileWriteUnknown)
                    }
                    let flags = prior.manifest == nil ? UInt32(RENAME_EXCL) : UInt32(RENAME_SWAP)
                    guard renamex_np(staged.path, destination.path, flags) == 0 else {
                        let code = Int(errno)
                        _ = ReelStore.unlinkFailed(staged, file, in: folder, directory: directory)
                        throw NSError(domain: NSPOSIXErrorDomain, code: code)
                    }
                    return file
                }
                state.protect(Array(images.keys), in: directory)
                afterSwap?(destination)
                guard Directory(folder) == directory,
                      let stamp = candidate.afterRename(to: destination),
                      imagesUnchanged(contents: false) else {
                    return nil
                }
                if let previous = prior.manifest {
                    guard let original = previous.afterRename(to: staged),
                          stamp.matches(destination, contents: true) else { return nil }
                    _ = ReelStore.unlinkFailed(staged, original, in: folder, directory: directory)
                }
                let old = state.published.removeValue(forKey: directory)
                var originals = images
                if let old, old.manifest == prior.manifest {
                    if replacement {
                        for (id, original) in old.originals where images[id] == nil {
                            _ = ReelStore.unlinkFailed(id, original, in: folder, directory: directory)
                        }
                    } else {
                        originals.merge(old.originals) { _, original in original }
                    }
                }
                state.published[directory] = (stamp, originals, true)
                return Version(directory: directory, manifest: stamp, images: images)
            }
        }
    }

    private var firstDirectory: Directory?
    init(folder: URL) { self.folder = folder }

    static func imageURL(_ id: UUID, in folder: URL) -> URL {
        folder.appendingPathComponent(id.uuidString + ".jpg")
    }

    private static func recoverySlots(in folder: URL) -> [URL] {
        [folder.appendingPathComponent("reel.previous.json", isDirectory: false),
         folder.appendingPathComponent("reel.previous-2.json", isDirectory: false)]
    }

    private static func frame(from bytes: Data) throws -> UIImage {
        guard bytes.starts(with: [0xff, 0xd8]), bytes.suffix(2).elementsEqual([0xff, 0xd9]),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceCreateImageAtIndex(source, 0,
                  [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) != nil,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let frame = UIImage(data: bytes) else { throw CocoaError(.fileReadCorruptFile) }
        return frame
    }

    private static func unlinkFailed(_ id: UUID, _ stamp: FileVersion, in folder: URL,
                                     directory: Directory) -> Bool {
        guard recoverySlots(in: folder).allSatisfy(FileStamp.missing) else { return false }
        return unlinkFailed(imageURL(id, in: folder), stamp, in: folder, directory: directory)
    }

    private static func unlinkFailed(_ url: URL, _ stamp: FileVersion, in folder: URL,
                                     directory: Directory) -> Bool {
        guard Directory(folder) == directory, stamp.matches(url, contents: true) else { return false }
        return unlink(url.path) != 0 && errno != ENOENT
    }

    private static func rollback(_ created: Images, in folder: URL, directory: Directory,
                                 prior: Version, picker: Bool) {
        guard !created.isEmpty else { return }
        disk.withLock { state in
            let unchanged = prior.matches(in: folder, contents: true)
            var displaced = false
            if !picker, !unchanged, Directory(folder) == directory,
               let winner = state.published[directory], winner.committed, winner.manifest != prior.manifest,
               let current = try? read(from: folder, state: &state, cleanup: []),
               current.version.manifest == winner.manifest,
               current.version.images.allSatisfy({ winner.originals[$0.key] == $0.value }) {
                displaced = true
            }
            var candidates = Set<UUID>()
            for (id, stamp) in created {
                guard state.staging[directory]?[id] == stamp else { continue }
                state.staging[directory]?[id] = nil
                guard Directory(folder) == directory, prior.images[id] == nil,
                      state.published[directory]?.originals[id] == nil else { continue }
                if unchanged || displaced {
                    let failed = unlinkFailed(id, stamp, in: folder, directory: directory)
                    if failed && (picker || displaced) { state.failedImports[directory, default: [:]][id] = stamp }
                } else if picker, FileStamp(imageURL(id, in: folder)) == stamp.stamp {
                    state.failedImports[directory, default: [:]][id] = stamp
                    candidates.insert(id)
                }
            }
            if !candidates.isEmpty, Directory(folder) == directory {
                _ = try? read(from: folder, state: &state, cleanup: candidates)
            }
        }
    }

    static func read(from folder: URL) throws -> Loaded {
        try disk.withLock { state in try read(from: folder, state: &state) }
    }

    private static func read(from folder: URL, state: inout Disk, cleanup: Set<UUID>? = nil) throws -> Loaded {
        let destination = folder.appendingPathComponent("reel.json")
        guard let directory = Directory(folder) else {
            guard FileStamp.missing(folder) else { throw CocoaError(.fileReadCorruptFile) }
            return Loaded(version: Version(directory: nil, manifest: nil, images: [:]), manifest: nil, frames: [])
        }
        if FileStamp.missing(destination) {
            guard recoverySlots(in: folder).allSatisfy(FileStamp.missing) else { throw CocoaError(.fileReadCorruptFile) }
            return Loaded(version: Version(directory: directory, manifest: nil, images: [:]), manifest: nil, frames: [])
        }
        let (data, prior) = try FileVersion.read(destination)
        let manifest: ReelManifest
        do {
            manifest = try JSONDecoder().decode(ReelManifest.self, from: data)
        } catch {
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let refs = object["order"] as? [Any] {
                state.protect(refs.compactMap { ($0 as? String).flatMap(UUID.init(uuidString:)) }, in: directory)
            }
            throw error
        }
        state.protect(manifest.order, in: directory)
        guard (1...Reel.limit).contains(manifest.order.count), (3...15).contains(manifest.fps) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var images: [UUID: UIImage] = [:]
        var current = Images()
        for id in Set(manifest.order) {
            let (bytes, file) = try FileVersion.read(imageURL(id, in: folder))
            images[id] = try frame(from: bytes)
            current[id] = file
        }
        let frames = try manifest.order.map { id -> UIImage in
            guard let frame = images[id] else { throw CocoaError(.fileReadCorruptFile) }
            return frame
        }
        let version = Version(directory: directory, manifest: prior, images: current)
        guard version.matches(in: folder, contents: false) else { throw CocoaError(.fileReadCorruptFile) }
        if state.published[directory]?.manifest != prior {
            state.published[directory] = (prior, current, false)
        }
        if let pending = state.failedImports[directory] {
            for (id, stamp) in pending where cleanup?.contains(id) != false {
                guard current[id] == nil, state.published[directory]?.originals[id] == nil,
                      state.staging[directory]?[id] == nil else { continue }
                if !unlinkFailed(id, stamp, in: folder, directory: directory) {
                    state.failedImports[directory]?[id] = nil
                }
            }
        }
        return Loaded(version: version, manifest: manifest, frames: frames)
    }

    func prepare(_ manifest: ReelManifest, newImages: [UIImage]?, picker: Bool, base: Version) throws -> Prepared {
        let data = try JSONEncoder().encode(manifest)
        guard try JSONDecoder().decode(ReelManifest.self, from: data) == manifest else {
            throw CocoaError(.fileWriteUnknown)
        }
        if newImages != nil, base.directory == nil, firstDirectory == nil, Directory(folder) == nil {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        guard let directory = Directory(folder) else { throw CocoaError(.fileWriteUnknown) }
        if base.directory == nil && firstDirectory == nil { firstDirectory = directory }
        let prior = Version(directory: base.directory ?? firstDirectory, manifest: base.manifest, images: base.images)
        guard directory == prior.directory,
              Self.disk.withLock({ _ in prior.matches(in: folder, contents: true) }) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var images = Images()
        var created = Images()
        do {
            if let newImages {
                guard manifest.order.count == newImages.count else { throw CocoaError(.fileWriteUnknown) }
                for (id, image) in zip(manifest.order, newImages) where images[id] == nil {
                    try Task.checkCancellation()
                    try autoreleasepool {
                        guard image.size.width > 0, image.size.height > 0,
                              let jpeg = image.jpegData(compressionQuality: 0.92), !jpeg.isEmpty else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                        _ = try Self.frame(from: jpeg)
                        let url = Self.imageURL(id, in: folder)
                        let (stamp, fresh) = try Self.disk.withLock { state -> (FileVersion, Bool) in
                            guard Directory(folder) == directory, prior.images[id] == nil,
                                  state.staging[directory]?[id] == nil,
                                  state.published[directory]?.originals[id] == nil else {
                                throw CocoaError(.fileWriteUnknown)
                            }
                            if !FileStamp.missing(url) {
                                guard !picker, let (bytes, existing) = try? FileVersion.read(url), bytes == jpeg
                                else { throw CocoaError(.fileWriteFileExists) }
                                state.failedImports[directory]?[id] = nil
                                return (existing, false)
                            }
                            guard prior.stagingURL(in: folder) != nil else { throw CocoaError(.fileWriteUnknown) }
                            try writes.record(.jpeg(id)) {
                                try jpeg.write(to: url, options: .withoutOverwriting)
                            }
                            let (bytes, file) = try FileVersion.read(url)
                            guard bytes == jpeg else { throw CocoaError(.fileWriteUnknown) }
                            state.staging[directory, default: [:]][id] = file
                            return (file, true)
                        }
                        images[id] = stamp
                        if fresh { created[id] = stamp }
                    }
                }
            } else {
                for id in manifest.order {
                    guard let original = prior.images[id] else { throw CocoaError(.fileWriteUnknown) }
                    images[id] = original
                }
            }
            try Task.checkCancellation()
        } catch {
            Self.rollback(created, in: folder, directory: directory, prior: prior, picker: picker)
            throw error
        }
        return Prepared(data: data, folder: folder, directory: directory, prior: prior,
                        images: images, created: created, replacement: newImages != nil, writes: writes)
    }

    func rollbackImport(_ prepared: Prepared) {
        Self.rollback(prepared.created, in: folder, directory: prepared.directory,
                      prior: prepared.prior, picker: true)
    }

    func verifyAfterReplacement(_ committed: Version) {
        Self.disk.withLock { state in
            guard let directory = committed.directory, state.failedImports[directory]?.isEmpty == false,
                  committed.matches(in: folder, contents: false) else { return }
            _ = try? Self.read(from: folder, state: &state)
        }
    }

    func save(_ manifest: ReelManifest, newImages: [UIImage]?, base: Version,
              afterStaging: (@MainActor @Sendable () async throws -> Void)?,
              afterSwap: (@Sendable (URL) -> Void)?) async throws -> Version {
        let prepared = try prepare(manifest, newImages: newImages, picker: false, base: base)
        let committed: Version?
        do {
            if let afterStaging { try await afterStaging() }
            committed = try prepared.publish(afterSwap: afterSwap)
        } catch {
            Self.rollback(prepared.created, in: folder, directory: prepared.directory,
                          prior: prepared.prior, picker: false)
            throw error
        }
        guard let committed else { throw CocoaError(.fileWriteUnknown) }
        if newImages != nil { verifyAfterReplacement(committed) }
        return committed
    }
}

@MainActor @Observable
final class Reel {
    nonisolated static let limit = 18
    private(set) var frames: [UIImage]
    private(set) var version = 0
    private(set) var saveFailed = false
    private(set) var readFailed = false
    private var manifest: ReelManifest
    private let store: ReelStore?
    var lastWrite: ReelWrite? { store?.writes.latest }
    @ObservationIgnored private var saved: ReelStore.Version?
    @ObservationIgnored var afterStaging: (@MainActor @Sendable () async throws -> Void)?
    @ObservationIgnored var afterManifestSwap: (@Sendable (URL) -> Void)?
    @ObservationIgnored private var replacement: UUID?
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var writer: Task<Void, Never>?

    init(frames: [UIImage] = [], folder: URL? = nil) {
        let initial = Array(frames.prefix(Self.limit))
        self.frames = initial
        manifest = ReelManifest(order: initial.map { _ in UUID() })
        store = folder.map { ReelStore(folder: $0) }
        saved = folder.map { ReelStore.Version(directory: ReelStore.Directory($0), manifest: nil, images: [:]) }
        if !initial.isEmpty { replacement = UUID() }
    }

    var coverLast: Bool {
        get { manifest.coverLast }
        set {
            guard newValue != manifest.coverLast else { return }
            manifest.coverLast = newValue
            scheduleSave()
        }
    }

    var fps: Double {
        get { manifest.fps }
        set {
            guard (3...15).contains(newValue), newValue != manifest.fps else { return }
            manifest.fps = newValue
            scheduleSave()
        }
    }

    var pages: [UIImage] { Reel.pages(frames, coverLast: coverLast) }

    nonisolated static func pages<T>(_ frames: [T], coverLast: Bool) -> [T] {
        let available = frames.prefix(limit)
        guard coverLast, available.count > 1, let last = available.last else { return Array(available) }
        return [last] + available.prefix(limit - 1)
    }

    nonisolated static func page(forFrame index: Int, count: Int, coverLast: Bool) -> Int {
        let size = min(limit, count)
        guard size > 1 else { return 0 }
        let frame = min(max(0, index), size - 1)
        guard coverLast else { return frame }
        return frame == limit - 1 ? 0 : frame + 1
    }

    nonisolated static func frame(forPage index: Int, count: Int, coverLast: Bool) -> Int {
        let size = min(limit, count)
        guard size > 1 else { return 0 }
        let page = min(max(0, index), min(limit, size + (coverLast ? 1 : 0)) - 1)
        guard coverLast else { return page }
        return page == 0 ? size - 1 : page - 1
    }

    func replace(with new: [UIImage]) {
        guard !new.isEmpty else { return }
        frames = Array(new.prefix(Self.limit))
        manifest.order = frames.map { _ in UUID() }
        replacement = UUID()
        changed()
    }

    func installImport(_ images: [UIImage], isCurrent: () -> Bool = { true }) async throws {
        guard (2...Self.limit).contains(images.count) else { throw CocoaError(.fileReadCorruptFile) }
        let prior = manifest, revision = version
        await waitForSave()
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        guard !saveFailed, writer == nil, version == revision, manifest == prior else {
            throw CocoaError(.fileWriteUnknown)
        }
        var next = prior
        next.order = images.map { _ in UUID() }
        if let store {
            guard let base = saved else { throw CocoaError(.fileWriteUnknown) }
            let staged = try await store.prepare(next, newImages: images, picker: true, base: base)
            let committed: ReelStore.Version?
            do {
                if let afterStaging { try await afterStaging() }
                try Task.checkCancellation()
                guard isCurrent() else { throw CancellationError() }
                guard !saveFailed, writer == nil, version == revision, manifest == prior else {
                    throw CocoaError(.fileWriteUnknown)
                }
                committed = try staged.publish(afterSwap: afterManifestSwap)
            } catch {
                await store.rollbackImport(staged)
                throw error
            }
            guard let committed else { throw CocoaError(.fileWriteUnknown) }
            saved = committed
            Task { await store.verifyAfterReplacement(committed) }
        }
        manifest = next
        frames = images
        replacement = nil
        readFailed = false
        version += 1
    }

    func remove(_ index: Int) {
        guard frames.count > 1, frames.indices.contains(index) else { return }
        frames.remove(at: index)
        manifest.order.remove(at: index)
        changed()
    }

    func duplicate(_ index: Int) {
        guard frames.indices.contains(index), frames.count < Self.limit else { return }
        frames.insert(frames[index], at: index + 1)
        manifest.order.insert(manifest.order[index], at: index + 1)
        changed()
    }

    func move(_ index: Int, by step: Int) {
        let target = index + step
        guard frames.indices.contains(index), frames.indices.contains(target) else { return }
        frames.swapAt(index, target)
        manifest.order.swapAt(index, target)
        changed()
    }

    nonisolated static var home: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("reel", isDirectory: true)
    }

    static func load(from folder: URL) -> Reel {
        restore(Result { try ReelStore.read(from: folder) }, from: folder)
    }

    static func openLastSet() async -> Reel {
        let folder = home
        let result = await Task.detached(priority: .userInitiated) {
            Result { try ReelStore.read(from: folder) }
        }.value
        return restore(result, from: folder)
    }

    private static func restore(_ result: Result<ReelStore.Loaded, Error>, from folder: URL) -> Reel {
        let reel = Reel(folder: folder)
        do {
            let loaded = try result.get()
            reel.saved = loaded.version
            if let manifest = loaded.manifest {
                reel.manifest = manifest
                reel.frames = loaded.frames
            }
        } catch {
            reel.saved = nil
            reel.readFailed = true
        }
        return reel
    }

    private func changed() {
        version += 1
        scheduleSave()
    }

    func retrySave() {
        guard saveFailed else { return }
        scheduleSave()
    }

    private func scheduleSave() {
        guard let store, !frames.isEmpty else { return }
        pending = true
        guard writer == nil else { return }
        writer = Task {
            while pending {
                pending = false
                let batch = replacement
                let snapshot = manifest
                let images = batch == nil ? nil : frames
                do {
                    guard let base = saved else { throw CocoaError(.fileWriteUnknown) }
                    saved = try await store.save(snapshot, newImages: images, base: base,
                                                 afterStaging: afterStaging, afterSwap: afterManifestSwap)
                    if replacement == batch { replacement = nil }
                    readFailed = false
                    saveFailed = false
                } catch {
                    saveFailed = true
                }
            }
            writer = nil
        }
    }

    func waitForSave() async {
        await writer?.value
    }
}
