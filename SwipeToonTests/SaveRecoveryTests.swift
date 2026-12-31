import Darwin
import Foundation
import UIKit
import XCTest
@testable import SwipeToon

final class SaveRecoveryTests: XCTestCase {
    private typealias Files = [String: Data]

    private struct Fixture {
        let folder: URL, peer: URL, draft: URL
        let before: Files, peerFiles: Files, draftBytes: Data
        let ids: [UUID]
        let reel: Reel
    }

    private let old = [2, 7, 10, 7], incoming = [3, 9], other = [8, 11]
    private lazy var references = Demo.sample.map(Loop.signature)

    private func shots(_ indices: [Int]) -> [UIImage] {
        indices.map { Demo.sample[$0] }
    }

    private func frameNumber(_ image: UIImage) throws -> Int {
        let picture = try XCTUnwrap(image.cgImage)
        XCTAssertEqual(picture.width, 1200)
        XCTAssertEqual(picture.height, 800)
        let signature = Loop.signature(image)
        let distances = references.map { Loop.difference(signature, $0) }
        let ranked = distances.enumerated().sorted { $0.element < $1.element }
        let best = try XCTUnwrap(ranked.first)
        let runnerUp = ranked.dropFirst().first?.element ?? Int.max
        XCTAssertGreaterThan(Double(runnerUp), Double(best.element) * 1.5, "Ambiguous S1 frame: \(distances)")
        return best.offset
    }

    private func snapshot(_ folder: URL) throws -> Files {
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        var files: Files = [:]
        for url in urls { files[url.lastPathComponent] = try Data(contentsOf: url) }
        return files
    }

    private func manifest(_ folder: URL) throws -> ReelManifest {
        let data = try Data(contentsOf: folder.appendingPathComponent("reel.json"))
        return try JSONDecoder().decode(ReelManifest.self, from: data)
    }

    private func names(_ ids: [UUID]) -> Set<String> {
        Set(ids.map { $0.uuidString + ".jpg" } + ["reel.json"])
    }

    @MainActor
    private func check(_ reel: Reel, _ order: [Int], cover: Bool, fps: Double = 7.5,
                       failed: Bool = false) throws {
        XCTAssertFalse(reel.readFailed)
        XCTAssertEqual(reel.saveFailed, failed)
        XCTAssertEqual(reel.coverLast, cover)
        XCTAssertEqual(reel.fps, fps)
        let coverPage = cover ? [try XCTUnwrap(order.last)] : []
        XCTAssertEqual(try reel.frames.map(frameNumber), order)
        XCTAssertEqual(try reel.pages.map(frameNumber), coverPage + order)
        if cover { XCTAssertTrue(reel.pages.first === reel.frames.last) }
        if let first = order.firstIndex(of: 7), let last = order.lastIndex(of: 7) {
            let frames = try XCTUnwrap(reel.frames.count == order.count ? reel.frames : nil)
            XCTAssertNotEqual(first, last)
            XCTAssertTrue(frames[first] === frames[last], "Duplicate B must share its original image")
        }
    }

    @MainActor
    private func checkControls(_ f: Fixture) throws {
        XCTAssertEqual(try snapshot(f.peer), f.peerFiles)
        try check(Reel.load(from: f.peer), other, cover: false, fps: 12)
        XCTAssertEqual(try Data(contentsOf: f.draft), f.draftBytes)
        XCTAssertEqual(try Draft.load(from: f.draft), Demo.sheets)
    }

    @MainActor
    private func fixture() async throws -> Fixture {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("reel", isDirectory: true)
        let peer = root.appendingPathComponent("peer", isDirectory: true)
        let draft = root.appendingPathComponent("draft.json")
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock {
            if files.fileExists(atPath: folder.path) {
                try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            }
            try files.removeItem(at: root)
        }

        let sample = try XCTUnwrap(Demo.sample.count == 12 ? Demo.sample : nil, "Missing S1 frames")
        XCTAssertEqual(Set(references).count, sample.count)
        let seed = Reel(folder: folder)
        seed.coverLast = true
        seed.fps = 7.5
        seed.replace(with: shots([2, 7, 10]))
        seed.duplicate(1)
        seed.move(2, by: 1)
        await seed.waitForSave()
        try check(seed, old, cover: true)
        let order = try manifest(folder).order
        let ids = try XCTUnwrap(order.count == 4 ? order : nil)
        XCTAssertEqual(ids[1], ids[3])
        XCTAssertEqual(Set(ids).count, 3)

        let control = Reel(folder: peer)
        control.fps = 12
        control.replace(with: shots(other))
        await control.waitForSave()
        XCTAssertFalse(control.saveFailed)
        try Draft.save(Demo.sheets, to: draft)
        let f = Fixture(folder: folder, peer: peer, draft: draft, before: try snapshot(folder),
                        peerFiles: try snapshot(peer), draftBytes: try Data(contentsOf: draft),
                        ids: ids, reel: Reel.load(from: folder))
        XCTAssertEqual(Set(f.before.keys), names(ids))
        try check(f.reel, old, cover: true)
        try checkControls(f)
        return f
    }

    private func checkPermissionError(_ error: Error) {
        let outer = error as NSError
        let underlying = outer.userInfo[NSUnderlyingErrorKey] as? NSError
        let errors: [NSError?] = [outer, underlying]
        let denied = errors.compactMap { $0 }.contains { e in
            (e.domain == NSCocoaErrorDomain && e.code == CocoaError.Code.fileWriteNoPermission.rawValue) ||
            (e.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM)].contains(e.code))
        }
        XCTAssertTrue(denied, "Expected write permission failure, got \(outer)")
    }

    @MainActor
    private func writeStage(_ reel: Reel, number: Int, denied: Bool) throws -> ReelWrite.Stage {
        let write = try XCTUnwrap(reel.lastWrite)
        XCTAssertEqual(write.number, number, "Expected a fresh filesystem write")
        if denied {
            checkPermissionError(try XCTUnwrap(write.error))
        } else {
            XCTAssertNil(write.error)
        }
        return write.stage
    }

    private func setWritable(_ writable: Bool, in folder: URL) throws {
        let files = FileManager.default
        let mode = writable ? 0o700 : 0o555
        try files.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path)
        let attributes = try files.attributesOfItem(atPath: folder.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, mode)
        let probe = folder.appendingPathComponent("write-probe")
        if writable {
            try Data([1]).write(to: probe, options: .atomic)
            try files.removeItem(at: probe)
        } else {
            XCTAssertThrowsError(try Data([1]).write(to: probe, options: .atomic)) {
                self.checkPermissionError($0)
            }
        }
    }

    @MainActor
    private func checkOldOnDisk(_ f: Fixture) throws -> Set<String> {
        try check(Reel.load(from: f.folder), old, cover: true)
        let disk = try snapshot(f.folder)
        for (name, bytes) in f.before { XCTAssertEqual(disk[name], bytes, name) }
        try checkControls(f)
        return Set(disk.keys).subtracting(f.before.keys)
    }

    private func stagedFiles(_ f: Fixture, previous: Set<String> = []) throws -> Set<String> {
        let disk = try snapshot(f.folder)
        XCTAssertEqual(disk["reel.json"], f.before["reel.json"])
        XCTAssertTrue(previous.isSubset(of: disk.keys))
        let staged = Set(disk.keys).subtracting(f.before.keys).subtracting(previous)
        XCTAssertEqual(staged.count, incoming.count)
        let numbers = try staged.map { name -> Int in
            XCTAssertTrue(name.hasSuffix(".jpg"))
            let bytes = try XCTUnwrap(disk[name])
            return try frameNumber(XCTUnwrap(UIImage(data: bytes)))
        }
        XCTAssertEqual(numbers.sorted(), incoming.sorted())
        return staged
    }

    @MainActor
    private func denyImportCommit(_ f: Fixture, previous: Set<String> = []) async throws -> Set<String> {
        let revision = f.reel.version
        let writes = f.reel.lastWrite?.number ?? 0
        var checks = 0
        var staged = Set<String>()
        do {
            try await f.reel.installImport(shots(incoming)) {
                checks += 1
                if checks == 2 {
                    do {
                        staged = try stagedFiles(f, previous: previous)
                        staged.formUnion(previous)
                        try setWritable(false, in: f.folder)
                    } catch {
                        XCTFail("Could not inject the post-staging fault: \(error)")
                        return false
                    }
                }
                return true
            }
            XCTFail("The manifest was published despite denied writes")
        } catch {
            checkPermissionError(error)
            let actual = try XCTUnwrap(f.reel.lastWrite?.error)
            XCTAssertEqual(actual.domain, (error as NSError).domain)
            XCTAssertEqual(actual.code, (error as NSError).code)
        }
        XCTAssertEqual(try writeStage(f.reel, number: writes + incoming.count + 1, denied: true), .manifest)
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(f.reel.version, revision)
        try check(f.reel, old, cover: true)
        let extras = try checkOldOnDisk(f)
        XCTAssertTrue(extras.isSubset(of: staged))
        XCTAssertEqual(extras, staged, "Both failed rollbacks must still be observable while read-only")
        try setWritable(true, in: f.folder)
        return staged
    }

    @MainActor
    private func checkReplacement(_ f: Fixture, afterImport staged: Set<String>? = nil) async throws {
        try check(f.reel, incoming, cover: true)
        let ids = try manifest(f.folder).order
        XCTAssertEqual(ids.count, incoming.count)
        XCTAssertEqual(Set(ids).count, incoming.count)
        XCTAssertTrue(Set(ids).isDisjoint(with: f.ids))
        let expected = names(ids)
        if let staged {
            XCTAssertTrue(expected.isDisjoint(with: staged))
            for _ in 0..<200 {
                if try Set(FileManager.default.contentsOfDirectory(atPath: f.folder.path)) == expected { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        XCTAssertEqual(Set(try snapshot(f.folder).keys), expected)
        try check(Reel.load(from: f.folder), incoming, cover: true)
        try checkControls(f)
    }

    @MainActor
    func testImportDeniedAfterStagingKeepsOldBookAndCanBeImportedAgain() async throws {
        let f = try await fixture()
        let revision = f.reel.version
        let first = try await denyImportCommit(f)
        let staged = try await denyImportCommit(f, previous: first)
        XCTAssertEqual(staged.count, incoming.count * 2)
        try await f.reel.installImport(shots(incoming))
        XCTAssertEqual(try writeStage(f.reel, number: 3 * (incoming.count + 1), denied: false), .manifest)
        XCTAssertEqual(f.reel.version, revision + 1)
        try await checkReplacement(f, afterImport: staged)
    }

    @MainActor
    func testReopenAfterWriteAccessReturnsLeavesNoUnreferencedJPEGs() async throws {
        let f = try await fixture()
        let first = try await denyImportCommit(f)
        let staged = try await denyImportCommit(f, previous: first)
        XCTAssertEqual(staged.count, incoming.count * 2)
        XCTAssertEqual(Set(try snapshot(f.folder).keys).subtracting(f.before.keys), staged)
        let leftovers = try checkOldOnDisk(f)
        XCTAssertTrue(leftovers.isEmpty, "Unreferenced files after restoring access and reopening: \(leftovers)")
    }

    @MainActor
    func testDeniedEditReopensOldOrderUntilRetryCommitsBothChanges() async throws {
        let f = try await fixture()
        try setWritable(false, in: f.folder)
        f.reel.move(3, by: -1)
        f.reel.coverLast = false
        await f.reel.waitForSave()
        XCTAssertEqual(try writeStage(f.reel, number: 1, denied: true), .manifest)
        let edited = [2, 7, 7, 10]
        try check(f.reel, edited, cover: false, failed: true)
        XCTAssertTrue(try checkOldOnDisk(f).isEmpty)

        f.reel.retrySave()
        await f.reel.waitForSave()
        XCTAssertEqual(try writeStage(f.reel, number: 2, denied: true), .manifest)
        try check(f.reel, edited, cover: false, failed: true)
        XCTAssertTrue(try checkOldOnDisk(f).isEmpty)

        try setWritable(true, in: f.folder)
        f.reel.retrySave()
        await f.reel.waitForSave()
        XCTAssertEqual(try writeStage(f.reel, number: 3, denied: false), .manifest)
        try check(f.reel, edited, cover: false)
        try check(Reel.load(from: f.folder), edited, cover: false)
        var ids = f.ids
        ids.swapAt(3, 2)
        XCTAssertEqual(try manifest(f.folder), ReelManifest(order: ids, coverLast: false, fps: 7.5))
        let disk = try snapshot(f.folder)
        XCTAssertEqual(Set(disk.keys), Set(f.before.keys))
        for (name, bytes) in f.before where name.hasSuffix(".jpg") { XCTAssertEqual(disk[name], bytes, name) }
        try checkControls(f)
    }

    @MainActor
    func testFailedReplacementBlocksPickerAndRetryWritesPendingImages() async throws {
        let f = try await fixture()
        try setWritable(false, in: f.folder)
        f.reel.replace(with: shots(incoming))
        await f.reel.waitForSave()
        let attempt = try writeStage(f.reel, number: 1, denied: true)
        guard case .jpeg(let id) = attempt else { return XCTFail("Expected the first JPEG write to fail") }
        try check(f.reel, incoming, cover: true, failed: true)
        XCTAssertTrue(try checkOldOnDisk(f).isEmpty)

        f.reel.retrySave()
        await f.reel.waitForSave()
        XCTAssertEqual(try writeStage(f.reel, number: 2, denied: true), .jpeg(id))
        try check(f.reel, incoming, cover: true, failed: true)
        XCTAssertTrue(try checkOldOnDisk(f).isEmpty)

        try setWritable(true, in: f.folder)
        let revision = f.reel.version
        var checks = 0
        do {
            try await f.reel.installImport(shots([9, 3])) {
                checks += 1
                return true
            }
            XCTFail("A new selection displaced the unsaved replacement")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteUnknown)
        }
        XCTAssertEqual(checks, 1)
        XCTAssertEqual(try writeStage(f.reel, number: 2, denied: true), .jpeg(id))
        XCTAssertEqual(f.reel.version, revision)
        try check(f.reel, incoming, cover: true, failed: true)
        XCTAssertTrue(try checkOldOnDisk(f).isEmpty)

        f.reel.retrySave()
        await f.reel.waitForSave()
        XCTAssertEqual(try writeStage(f.reel, number: 2 + incoming.count + 1, denied: false), .manifest)
        XCTAssertEqual(try manifest(f.folder).order.first, id)
        try await checkReplacement(f)
    }

    @MainActor
    func testReopenKeepsAnExistingJPEGAtThePendingReplacementID() async throws {
        let f = try await fixture()
        _ = try await denyImportCommit(f)
        try setWritable(false, in: f.folder)
        let images = shots(incoming)
        let number = try XCTUnwrap(f.reel.lastWrite).number
        f.reel.replace(with: images)
        await f.reel.waitForSave()
        let failed = try writeStage(f.reel, number: number + 1, denied: true)
        guard case .jpeg(let id) = failed else { return XCTFail("Missing pending replacement ID") }
        try setWritable(true, in: f.folder)

        let url = f.folder.appendingPathComponent(id.uuidString + ".jpg")
        let bytes = try XCTUnwrap(images.first?.jpegData(compressionQuality: 0.92))
        try bytes.write(to: url, options: .withoutOverwriting)
        XCTAssertEqual(try checkOldOnDisk(f), [url.lastPathComponent])
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        f.reel.retrySave()
        await f.reel.waitForSave()
        XCTAssertEqual(try writeStage(f.reel, number: number + 1 + incoming.count, denied: false), .manifest)
        XCTAssertEqual(try manifest(f.folder).order.first, id)
        try await checkReplacement(f)
    }

    @MainActor
    private func denyReplacementCommit(_ f: Fixture) async throws -> (Set<String>, Files) {
        let folder = f.folder
        f.reel.afterStaging = {
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        }
        f.reel.replace(with: shots(incoming))
        await f.reel.waitForSave()
        f.reel.afterStaging = nil
        XCTAssertEqual(try writeStage(f.reel, number: incoming.count + 1, denied: true), .manifest)
        try check(f.reel, incoming, cover: true, failed: true)
        let staged = try stagedFiles(f)
        let denied = try snapshot(folder)
        try setWritable(true, in: folder)
        return (staged, denied)
    }

    @MainActor
    func testRealReplacementRollbackKeepsBothRetryImagesAcrossReopen() async throws {
        let f = try await fixture()
        let folder = f.folder
        let (staged, denied) = try await denyReplacementCommit(f)
        XCTAssertEqual(try checkOldOnDisk(f), staged)
        XCTAssertEqual(try snapshot(folder), denied)

        f.reel.retrySave()
        await f.reel.waitForSave()
        XCTAssertEqual(try writeStage(f.reel, number: incoming.count + 2, denied: false), .manifest)
        XCTAssertEqual(names(try manifest(folder).order), staged.union(["reel.json"]))
        let saved = try snapshot(folder)
        for name in staged { XCTAssertEqual(saved[name], denied[name], name) }
        try await checkReplacement(f)
    }

    @MainActor
    func testReopenDuringAnotherImportProtectsStagingAndUnknownFiles() async throws {
        let f = try await fixture()
        let failed = try await denyImportCommit(f)
        let unknown = [UUID().uuidString + ".jpg", "legacy.jpg"]
        let bytes = try XCTUnwrap(f.before[f.ids[0].uuidString + ".jpg"])
        for name in unknown { try bytes.write(to: f.folder.appendingPathComponent(name)) }
        var checks = 0
        var live = Set<String>()
        try await f.reel.installImport(shots(incoming)) {
            checks += 1
            if checks == 2 {
                do {
                    live = try stagedFiles(f, previous: failed.union(unknown))
                    let before = try snapshot(f.folder)
                    try check(Reel.load(from: f.folder), old, cover: true)
                    XCTAssertEqual(try snapshot(f.folder), before.filter { !failed.contains($0.key) })
                } catch {
                    XCTFail("Reentrant reopen failed: \(error)")
                    return false
                }
            }
            return true
        }
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(names(try manifest(f.folder).order), live.union(["reel.json"]))
        try check(Reel.load(from: f.folder), incoming, cover: true)
        let after = try snapshot(f.folder)
        XCTAssertEqual(Set(after.keys), live.union(unknown).union(["reel.json"]))
        for name in unknown { XCTAssertEqual(after[name], bytes) }
        try checkControls(f)
    }

    @MainActor
    func testSecondInstancePublishesBetweenFirstImportStagingAndCommit() async throws {
        let f = try await fixture()
        let winner = Reel.load(from: f.folder)
        let winningOrder = [9, 3]
        let selection = shots(winningOrder)
        let unknown = UUID().uuidString + ".jpg"
        let bytes = try XCTUnwrap(f.before[f.ids[0].uuidString + ".jpg"])
        try bytes.write(to: f.folder.appendingPathComponent(unknown), options: .withoutOverwriting)
        let revision = f.reel.version
        var checks = 0
        var committed = Files()
        f.reel.afterStaging = { try await winner.installImport(selection) }
        defer { f.reel.afterStaging = nil }
        do {
            try await f.reel.installImport(shots(incoming)) {
                checks += 1
                if checks == 2 {
                    do {
                        let disk = try snapshot(f.folder)
                        let keep = names(try manifest(f.folder).order).union([unknown])
                        committed = disk.filter { keep.contains($0.key) }
                        let live = Set(disk.keys).subtracting(keep)
                        XCTAssertEqual(live.count, incoming.count)
                        let staged = try live.map { name -> Int in
                            let bytes = try XCTUnwrap(disk[name])
                            return try frameNumber(XCTUnwrap(UIImage(data: bytes)))
                        }
                        XCTAssertEqual(staged.sorted(), incoming.sorted())
                        try check(winner, winningOrder, cover: true)
                    } catch {
                        XCTFail("Could not check the overlapping imports: \(error)")
                        return false
                    }
                }
                return true
            }
            XCTFail("The stale picker displaced the committed book")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteUnknown)
        }
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(f.reel.lastWrite?.number, incoming.count)
        XCTAssertEqual(try writeStage(winner, number: winningOrder.count + 1, denied: false), .manifest)
        XCTAssertEqual(f.reel.version, revision)
        try check(f.reel, old, cover: true)
        XCTAssertEqual(committed[unknown], bytes)
        XCTAssertEqual(try snapshot(f.folder), committed, "Only this losing batch may be rolled back")
        try check(Reel.load(from: f.folder), winningOrder, cover: true)
        XCTAssertEqual(try snapshot(f.folder), committed)
        try checkControls(f)
    }

    @MainActor
    func testOverlappingImportsInOneInstanceKeepTheInnerPublication() async throws {
        let f = try await fixture()
        let reel = f.reel
        let revision = reel.version
        let selection = shots(other)
        reel.afterStaging = { [weak reel] in
            let current = try XCTUnwrap(reel)
            current.afterStaging = nil
            try await current.installImport(selection)
        }
        do {
            try await reel.installImport(shots(incoming))
            XCTFail("The older picker result displaced the newer selection")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteUnknown)
        }
        XCTAssertEqual(reel.version, revision + 1)
        XCTAssertEqual(try writeStage(reel, number: incoming.count + other.count + 1, denied: false), .manifest)
        try check(reel, other, cover: true)
        XCTAssertEqual(Set(try snapshot(f.folder).keys), names(try manifest(f.folder).order))
        try check(Reel.load(from: f.folder), other, cover: true)
        try checkControls(f)
    }

    @MainActor
    func testFailedReplacementRetryCannotAdoptAnotherInstancesPublication() async throws {
        let f = try await fixture()
        let winner = Reel.load(from: f.folder)
        try setWritable(false, in: f.folder)
        f.reel.replace(with: shots(incoming))
        await f.reel.waitForSave()
        let attempt = try writeStage(f.reel, number: 1, denied: true)
        guard case .jpeg = attempt else { return XCTFail("Expected a real failed replacement") }
        let revision = f.reel.version
        try check(f.reel, incoming, cover: true, failed: true)
        try setWritable(true, in: f.folder)

        try await winner.installImport(shots(other))
        winner.fps = 11
        await winner.waitForSave()
        try check(winner, other, cover: true, fps: 11)
        let committed = try snapshot(f.folder)
        XCTAssertEqual(Set(committed.keys), names(try manifest(f.folder).order))
        for _ in 0..<2 {
            f.reel.retrySave()
            await f.reel.waitForSave()
            XCTAssertEqual(try writeStage(f.reel, number: 1, denied: true), attempt)
            XCTAssertEqual(f.reel.version, revision)
            try check(f.reel, incoming, cover: true, failed: true)
            XCTAssertEqual(try snapshot(f.folder), committed)
            try check(Reel.load(from: f.folder), other, cover: true, fps: 11)
        }
        try checkControls(f)
    }

    @MainActor
    func testStaleEditFailsEvenWhenEveryOriginalIsStillPresent() async throws {
        let f = try await fixture()
        let winner = Reel.load(from: f.folder)
        winner.fps = 9
        await winner.waitForSave()
        try check(winner, old, cover: true, fps: 9)
        let committed = try snapshot(f.folder)
        XCTAssertEqual(Set(committed.keys), Set(f.before.keys))
        XCTAssertNotEqual(committed["reel.json"], f.before["reel.json"])
        f.reel.coverLast = false
        await f.reel.waitForSave()
        try check(f.reel, old, cover: false, failed: true)
        XCTAssertNil(f.reel.lastWrite)
        XCTAssertEqual(try snapshot(f.folder), committed)
        try check(Reel.load(from: f.folder), old, cover: true, fps: 9)
        try checkControls(f)
    }

    @MainActor
    func testEmptyLaunchAndPriorPublisherCannotAdoptALaterVersion() async throws {
        let f = try await fixture()
        let folder = f.folder.deletingLastPathComponent().appendingPathComponent("fresh", isDirectory: true)
        let empty = Reel.load(from: folder)
        XCTAssertFalse(empty.readFailed)
        XCTAssertTrue(empty.frames.isEmpty)
        let first = Reel(folder: folder)
        first.replace(with: shots(incoming))
        await first.waitForSave()
        try check(first, incoming, cover: false, fps: 8)
        let otherWriter = Reel.load(from: folder)
        otherWriter.fps = 12
        await otherWriter.waitForSave()
        try check(otherWriter, incoming, cover: false, fps: 12)
        let committed = try snapshot(folder)

        empty.replace(with: shots(other))
        await empty.waitForSave()
        try check(empty, other, cover: false, fps: 8, failed: true)
        XCTAssertNil(empty.lastWrite)
        XCTAssertEqual(try snapshot(folder), committed)
        first.coverLast = true
        await first.waitForSave()
        try check(first, incoming, cover: true, fps: 8, failed: true)
        XCTAssertEqual(try writeStage(first, number: incoming.count + 1, denied: false), .manifest)
        XCTAssertEqual(try snapshot(folder), committed)
        try check(Reel.load(from: folder), incoming, cover: false, fps: 12)
        XCTAssertTrue(try checkOldOnDisk(f).isEmpty)
    }

    @MainActor
    func testChangedJPEGRejectsEditAndRetryEvenIfReplacementDecodes() async throws {
        let f = try await fixture()
        let url = f.folder.appendingPathComponent(f.ids[0].uuidString + ".jpg")
        let original = try XCTUnwrap(f.before[url.lastPathComponent])
        let different = try XCTUnwrap(f.before[f.ids[2].uuidString + ".jpg"])
        XCTAssertNotEqual(original, different)
        for (index, bytes) in [Data([0]), Data(original.dropLast(2)), different, original].enumerated() {
            try bytes.write(to: url, options: .atomic)
            let disk = try snapshot(f.folder)
            if index == 0 { f.reel.coverLast = false } else { f.reel.retrySave() }
            await f.reel.waitForSave()
            try check(f.reel, old, cover: false, failed: true)
            XCTAssertNil(f.reel.lastWrite)
            XCTAssertEqual(try snapshot(f.folder), disk)
            let reopened = Reel.load(from: f.folder)
            if index < 2 {
                XCTAssertTrue(reopened.readFailed)
                XCTAssertTrue(reopened.frames.isEmpty)
            } else {
                try check(reopened, index == 2 ? [10, 7, 10, 7] : old, cover: true)
            }
            XCTAssertEqual(try snapshot(f.folder), disk)
        }
        try checkControls(f)
    }

    @MainActor
    func testOriginalChangedAfterPreparationBlocksPublication() async throws {
        let f = try await fixture()
        let frame = f.folder.appendingPathComponent(f.ids[0].uuidString + ".jpg")
        let changed = try XCTUnwrap(f.before[f.ids[2].uuidString + ".jpg"])
        f.reel.afterStaging = { try changed.write(to: frame, options: .atomic) }
        f.reel.coverLast = false
        await f.reel.waitForSave()
        f.reel.afterStaging = nil
        var expected = f.before
        expected[frame.lastPathComponent] = changed
        XCTAssertEqual(try snapshot(f.folder), expected)
        XCTAssertNil(f.reel.lastWrite)
        try check(f.reel, old, cover: false, failed: true)
        try check(Reel.load(from: f.folder), [10, 7, 10, 7], cover: true)
        try checkControls(f)
    }

    @MainActor
    func testRetryRechecksAnExistingJPEGBeforePublishing() async throws {
        let f = try await fixture()
        let folder = f.folder
        let (staged, denied) = try await denyReplacementCommit(f)
        let name = try XCTUnwrap(staged.sorted().first)
        let url = folder.appendingPathComponent(name)
        var expected = denied
        expected[name] = Data([0])
        f.reel.afterStaging = { try Data([0]).write(to: url, options: .atomic) }
        f.reel.retrySave()
        await f.reel.waitForSave()
        f.reel.afterStaging = nil
        try check(f.reel, incoming, cover: true, failed: true)
        XCTAssertEqual(try writeStage(f.reel, number: incoming.count + 1, denied: true), .manifest)
        XCTAssertEqual(try snapshot(folder), expected)
        XCTAssertEqual(try checkOldOnDisk(f), staged)
        XCTAssertEqual(try snapshot(folder), expected)
    }

    @MainActor
    func testOnlyACompleteReadCanRetireRollbackFilesAndReferencesWin() async throws {
        let f = try await fixture()
        let failed = try await denyImportCommit(f)
        let files = FileManager.default
        let book = f.folder.appendingPathComponent("reel.json")
        let frame = f.folder.appendingPathComponent(f.ids[2].uuidString + ".jpg")
        let before = try snapshot(f.folder)
        let original = try XCTUnwrap(f.before["reel.json"])
        let invalid = try JSONEncoder().encode(ReelManifest(order: f.ids, fps: 99))
        for url in [book, frame] {
            try files.removeItem(at: url)
            XCTAssertTrue(Reel.load(from: f.folder).frames.isEmpty)
            XCTAssertEqual(Reel.load(from: f.folder).readFailed, url == frame,
                           "Only an absent manifest can be treated as an empty first launch")
            XCTAssertEqual(try snapshot(f.folder), before.filter { $0.key != url.lastPathComponent })
            for broken in (url == book ? [Data([0]), invalid] : [Data([0])]) {
                try broken.write(to: url, options: .atomic)
                let damaged = try snapshot(f.folder)
                XCTAssertTrue(Reel.load(from: f.folder).readFailed)
                XCTAssertEqual(try snapshot(f.folder), damaged)
            }
            try XCTUnwrap(before[url.lastPathComponent]).write(to: url, options: .atomic)
        }

        let name = try XCTUnwrap(failed.sorted().first)
        let id = try XCTUnwrap(UUID(uuidString: String(name.dropLast(4))))
        try JSONEncoder().encode(ReelManifest(order: [id, id])).write(to: book, options: .atomic)
        let loaded = Reel.load(from: f.folder)
        XCTAssertFalse(loaded.readFailed)
        XCTAssertEqual(loaded.frames.count, 2)
        XCTAssertTrue(loaded.frames.first === loaded.frames.last)
        let disk = try snapshot(f.folder)
        XCTAssertEqual(Set(disk.keys), Set(f.before.keys).union([name]))
        XCTAssertEqual(disk[name], before[name])
        try original.write(to: book, options: .atomic)
        XCTAssertEqual(try checkOldOnDisk(f), [name], "A once-published ID must leave the rollback list")
    }

    @MainActor
    func testReferenceSurvivesAnInvalidSiblingAndLeavesCleanupPermanently() async throws {
        let f = try await fixture()
        let pending = try await denyImportCommit(f)
        let name = try XCTUnwrap(pending.sorted().first)
        let id = try XCTUnwrap(UUID(uuidString: String(name.dropLast(4))))
        let book = f.folder.appendingPathComponent("reel.json")
        let sibling = UUID()
        let link = f.folder.appendingPathComponent(sibling.uuidString + ".jpg")
        let peerID = try XCTUnwrap(manifest(f.peer).order.first)
        let peerImage = f.peer.appendingPathComponent(peerID.uuidString + ".jpg")
        let files = FileManager.default
        try files.createSymbolicLink(at: link, withDestinationURL: peerImage)
        try JSONEncoder().encode(ReelManifest(order: [id, sibling])).write(to: book, options: .atomic)
        let before = try snapshot(f.folder)
        let invalid = Reel.load(from: f.folder)
        XCTAssertTrue(invalid.readFailed)
        XCTAssertTrue(invalid.frames.isEmpty)
        XCTAssertEqual(try snapshot(f.folder), before, "An incomplete read cannot clean even the unclaimed JPEG")
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: link.path), peerImage.path)

        try files.removeItem(at: link)
        try XCTUnwrap(f.before["reel.json"]).write(to: book, options: .atomic)
        XCTAssertEqual(try checkOldOnDisk(f), [name])
        XCTAssertEqual(try snapshot(f.folder)[name], before[name])
        XCTAssertEqual(try checkOldOnDisk(f), [name])
    }

    @MainActor
    func testInFlightReferenceCannotReturnToCleanupOnLosingCommit() async throws {
        let f = try await fixture()
        let book = f.folder.appendingPathComponent("reel.json")
        let oldBytes = try XCTUnwrap(f.before["reel.json"])
        var checks = 0
        var claimed = ""
        var expected = f.before
        do {
            try await f.reel.installImport(shots(incoming)) {
                checks += 1
                if checks == 2 {
                    do {
                        let live = try stagedFiles(f)
                        claimed = try XCTUnwrap(live.sorted().first)
                        expected[claimed] = try Data(contentsOf: f.folder.appendingPathComponent(claimed))
                        let id = try XCTUnwrap(UUID(uuidString: String(claimed.dropLast(4))))
                        let invalid = ReelManifest(order: [id, UUID()])
                        try JSONEncoder().encode(invalid).write(to: book, options: .atomic)
                        XCTAssertTrue(Reel.load(from: f.folder).readFailed)
                        try oldBytes.write(to: book, options: .atomic)
                    } catch {
                        XCTFail("Could not claim an in-flight image: \(error)")
                        return false
                    }
                }
                return true
            }
            XCTFail("A new inode was accepted as the original book")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteUnknown)
        }
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(f.reel.lastWrite?.number, incoming.count)
        XCTAssertEqual(try snapshot(f.folder), expected)
        XCTAssertEqual(try checkOldOnDisk(f), [claimed])
        XCTAssertEqual(try snapshot(f.folder), expected)
    }

    @MainActor
    func testLinkedBookOrImageCannotLoadOrAcquireAWritableBase() async throws {
        let f = try await fixture()
        let files = FileManager.default
        let book = f.folder.appendingPathComponent("reel.json")
        let image = f.folder.appendingPathComponent(f.ids[0].uuidString + ".jpg")
        let alias = f.folder.appendingPathComponent("alias")
        for url in [book, image] {
            try files.linkItem(at: url, to: alias)
            let invalid = Reel.load(from: f.folder)
            XCTAssertTrue(invalid.readFailed)
            XCTAssertTrue(invalid.frames.isEmpty)
            try files.removeItem(at: alias)
            invalid.replace(with: shots(incoming))
            await invalid.waitForSave()
            XCTAssertTrue(invalid.readFailed)
            XCTAssertTrue(invalid.saveFailed)
            XCTAssertNil(invalid.lastWrite)
            XCTAssertEqual(try invalid.frames.map(frameNumber), incoming)
            XCTAssertEqual(try snapshot(f.folder), f.before)
            try check(Reel.load(from: f.folder), old, cover: true)
        }
        try checkControls(f)
    }

    @MainActor
    func testRollbackRejectsReplacedFileDirectoryAndLinksAtRecordedNames() async throws {
        let f = try await fixture()
        let first = try await denyImportCommit(f)
        let failed = try await denyImportCommit(f, previous: first)
        let urls = failed.sorted().map { f.folder.appendingPathComponent($0) }
        guard urls.count == 4 else { return XCTFail("Expected four pending JPEGs") }
        let files = FileManager.default
        let bytes = try Data(contentsOf: urls[0])
        try bytes.write(to: urls[0], options: .atomic)
        try files.removeItem(at: urls[1])
        try files.createDirectory(at: urls[1], withIntermediateDirectories: false)
        let child = urls[1].appendingPathComponent("keep")
        try bytes.write(to: child)
        try files.removeItem(at: urls[2])
        try files.createSymbolicLink(at: urls[2], withDestinationURL: f.draft)
        let alias = f.folder.appendingPathComponent("alias.jpg")
        let originalBytes = try Data(contentsOf: urls[3])
        var original = stat()
        XCTAssertEqual(lstat(urls[3].path, &original), 0)
        XCTAssertEqual(original.st_nlink, 1)
        try files.linkItem(at: urls[3], to: alias)
        try check(Reel.load(from: f.folder), old, cover: true)
        XCTAssertEqual(try Data(contentsOf: urls[0]), bytes)
        XCTAssertEqual(try Data(contentsOf: child), bytes)
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: urls[2].path), f.draft.path)
        XCTAssertEqual(try Data(contentsOf: urls[3]), try Data(contentsOf: alias))
        for url in [urls[3], alias] {
            var current = stat()
            XCTAssertEqual(lstat(url.path, &current), 0)
            XCTAssertEqual(current.st_dev, original.st_dev)
            XCTAssertEqual(current.st_ino, original.st_ino)
            XCTAssertEqual(current.st_nlink, 2)
            XCTAssertEqual(try Data(contentsOf: url), originalBytes)
        }
        try checkControls(f)
    }

    @MainActor
    func testReferenceReadUnderRenamedDirectorySurvivesRoundTrip() async throws {
        let f = try await fixture()
        let pending = try await denyImportCommit(f)
        let name = try XCTUnwrap(pending.sorted().first)
        let bytes = try XCTUnwrap(snapshot(f.folder)[name])
        let id = try XCTUnwrap(UUID(uuidString: String(name.dropLast(4))))
        let files = FileManager.default
        let renamed = f.folder.deletingLastPathComponent().appendingPathComponent("renamed", isDirectory: true)
        var before = stat(), during = stat()
        XCTAssertEqual(lstat(f.folder.path, &before), 0)
        try files.moveItem(at: f.folder, to: renamed)
        XCTAssertEqual(lstat(renamed.path, &during), 0)
        XCTAssertEqual(during.st_dev, before.st_dev)
        XCTAssertEqual(during.st_ino, before.st_ino)
        let book = renamed.appendingPathComponent("reel.json")
        try JSONEncoder().encode(ReelManifest(order: [id, id])).write(to: book, options: .atomic)
        let index = try frameNumber(XCTUnwrap(UIImage(data: bytes)))
        try check(Reel.load(from: renamed), [index, index], cover: false, fps: 8)
        XCTAssertEqual(Set(try snapshot(renamed).keys), Set(f.before.keys).union([name]))
        try XCTUnwrap(f.before["reel.json"]).write(to: book, options: .atomic)
        try files.moveItem(at: renamed, to: f.folder)
        for _ in 0..<2 {
            XCTAssertEqual(try checkOldOnDisk(f), [name])
            XCTAssertEqual(try snapshot(f.folder)[name], bytes)
        }
    }

    @MainActor
    func testReplacementLosesAfterStagingAndRetiresOnlyItsOwnFreshImages() async throws {
        let f = try await fixture()
        let (retry, denied) = try await denyReplacementCommit(f)
        let folder = f.folder
        let loser = Reel.load(from: folder)
        let winner = Reel.load(from: folder)
        let unknown = UUID().uuidString + ".jpg"
        let first = try XCTUnwrap(retry.first)
        let bytes = try XCTUnwrap(denied[first])
        try bytes.write(to: folder.appendingPathComponent(unknown), options: .withoutOverwriting)
        let existing = Set(denied.keys).union([unknown])
        let selection = shots(other)
        loser.afterStaging = {
            let files = FileManager.default
            let staged = Set(try files.contentsOfDirectory(atPath: folder.path)).subtracting(existing)
            XCTAssertEqual(staged.count, 2)
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("reel.json")), denied["reel.json"])
            for name in staged {
                let data = try Data(contentsOf: folder.appendingPathComponent(name))
                XCTAssertTrue(retry.contains { denied[$0] == data })
            }
            winner.replace(with: selection)
            await winner.waitForSave()
            XCTAssertFalse(winner.saveFailed)
            XCTAssertEqual(winner.lastWrite?.stage, .manifest)
            let live = Set(try files.contentsOfDirectory(atPath: folder.path))
            XCTAssertTrue(staged.union(retry).union([unknown]).isSubset(of: live))
        }
        loser.replace(with: shots(incoming))
        await loser.waitForSave()
        loser.afterStaging = nil
        try check(loser, incoming, cover: true, failed: true)
        try check(winner, other, cover: true)
        let committed = try snapshot(folder)
        XCTAssertEqual(Set(committed.keys), names(try manifest(folder).order).union(retry).union([unknown]))
        XCTAssertEqual(committed[unknown], bytes)
        for name in retry { XCTAssertEqual(committed[name], denied[name], name) }
        for stale in [loser, f.reel] {
            stale.retrySave()
            await stale.waitForSave()
            try check(stale, incoming, cover: true, failed: true)
            try check(Reel.load(from: folder), other, cover: true)
            XCTAssertEqual(try snapshot(folder), committed)
        }
        XCTAssertEqual(loser.lastWrite?.number, incoming.count)
        XCTAssertEqual(try writeStage(f.reel, number: incoming.count + 1, denied: true), .manifest)
        try checkControls(f)
    }

    @MainActor
    func testLosingRetryCannotRetireItsReusedReplacementFiles() async throws {
        let f = try await fixture()
        let (retry, denied) = try await denyReplacementCommit(f)
        let winner = Reel.load(from: f.folder)
        let selection = shots(other)
        f.reel.afterStaging = { try await winner.installImport(selection) }
        f.reel.retrySave()
        await f.reel.waitForSave()
        f.reel.afterStaging = nil
        XCTAssertEqual(try writeStage(f.reel, number: incoming.count + 1, denied: true), .manifest)
        try check(f.reel, incoming, cover: true, failed: true)
        try check(winner, other, cover: true)
        let disk = try snapshot(f.folder)
        XCTAssertEqual(Set(disk.keys), names(try manifest(f.folder).order).union(retry))
        for name in retry { XCTAssertEqual(disk[name], denied[name], name) }
        try check(Reel.load(from: f.folder), other, cover: true)
        XCTAssertEqual(try snapshot(f.folder), disk)
        try checkControls(f)
    }

    @MainActor
    func testIncompleteWinningSetCannotAuthorizeReplacementCleanup() async throws {
        let f = try await fixture()
        let folder = f.folder
        let winner = Reel.load(from: folder)
        let selection = shots(other)
        let held = folder.deletingLastPathComponent().appendingPathComponent("held.jpg")
        f.reel.afterStaging = {
            winner.replace(with: selection)
            await winner.waitForSave()
            XCTAssertFalse(winner.saveFailed)
            let book = try Data(contentsOf: folder.appendingPathComponent("reel.json"))
            let ids = try JSONDecoder().decode(ReelManifest.self, from: book).order
            let name = try XCTUnwrap(ids.first).uuidString + ".jpg"
            try FileManager.default.moveItem(at: folder.appendingPathComponent(name), to: held)
        }
        f.reel.replace(with: shots(incoming))
        await f.reel.waitForSave()
        f.reel.afterStaging = nil
        try check(f.reel, incoming, cover: true, failed: true)
        XCTAssertTrue(Reel.load(from: folder).readFailed)
        let ids = try manifest(folder).order
        let name = try XCTUnwrap(ids.first).uuidString + ".jpg"
        try FileManager.default.moveItem(at: held, to: folder.appendingPathComponent(name))
        let retained = try snapshot(folder)
        XCTAssertEqual(retained.count, names(ids).count + incoming.count)
        try check(Reel.load(from: folder), other, cover: true)
        XCTAssertEqual(try snapshot(folder), retained)
        try checkControls(f)
    }

    @MainActor
    func testExternalBookAloneDoesNotProveReplacementImagesDisposable() async throws {
        let f = try await fixture()
        let folder = f.folder
        let book = folder.appendingPathComponent("reel.json")
        let external = try JSONEncoder().encode(ReelManifest(order: f.ids, fps: 12))
        f.reel.afterStaging = {
            try external.write(to: book, options: .atomic)
            XCTAssertFalse(Reel.load(from: folder).readFailed)
        }
        f.reel.replace(with: shots(incoming))
        await f.reel.waitForSave()
        f.reel.afterStaging = nil
        try check(f.reel, incoming, cover: true, failed: true)
        let retained = try snapshot(folder)
        XCTAssertEqual(retained.count, f.before.count + incoming.count)
        XCTAssertEqual(retained["reel.json"], external)
        for (name, bytes) in f.before where name.hasSuffix(".jpg") { XCTAssertEqual(retained[name], bytes) }
        try check(Reel.load(from: folder), old, cover: false, fps: 12)
        XCTAssertEqual(try snapshot(folder), retained)
        try checkControls(f)
    }

    @MainActor
    func testLosingReplacementKeepsRenamedClaimAndSameByteSubstitution() async throws {
        let f = try await fixture()
        let folder = f.folder
        let renamed = folder.deletingLastPathComponent().appendingPathComponent("during", isDirectory: true)
        let original = try XCTUnwrap(f.before["reel.json"])
        let existing = Set(f.before.keys)
        let selection = shots(other)
        f.reel.afterStaging = {
            let files = FileManager.default
            try files.moveItem(at: folder, to: renamed)
            let staged = Set(try files.contentsOfDirectory(atPath: renamed.path)).subtracting(existing).sorted()
            guard staged.count == 2 else { return XCTFail("Expected two replacement JPEGs") }
            let id = try XCTUnwrap(UUID(uuidString: String(staged[0].dropLast(4))))
            let book = renamed.appendingPathComponent("reel.json")
            try JSONEncoder().encode(ReelManifest(order: [id, UUID()])).write(to: book, options: .atomic)
            XCTAssertTrue(Reel.load(from: renamed).readFailed)
            try original.write(to: book, options: .atomic)
            try files.moveItem(at: renamed, to: folder)
            let winner = Reel.load(from: folder)
            winner.replace(with: selection)
            await winner.waitForSave()
            XCTAssertFalse(winner.saveFailed)
            let changed = folder.appendingPathComponent(staged[1])
            try Data(contentsOf: changed).write(to: changed, options: .atomic)
        }
        f.reel.replace(with: shots(incoming))
        await f.reel.waitForSave()
        f.reel.afterStaging = nil
        try check(f.reel, incoming, cover: true, failed: true)
        let disk = try snapshot(folder)
        let extras = Set(disk.keys).subtracting(names(try manifest(folder).order))
        let kept = try extras.map { name -> Int in
            let data = try XCTUnwrap(disk[name])
            return try frameNumber(XCTUnwrap(UIImage(data: data)))
        }
        XCTAssertEqual(kept.sorted(), incoming.sorted())
        try check(Reel.load(from: folder), other, cover: true)
        XCTAssertEqual(try snapshot(folder), disk)
        try checkControls(f)
    }

    @MainActor
    private func checkRecovery(_ f: Fixture) throws {
        let disk = try snapshot(f.folder)
        let bytes = try XCTUnwrap(disk["reel.previous.json"])
        XCTAssertEqual(bytes, f.before["reel.json"])
        let previous = try JSONDecoder().decode(ReelManifest.self, from: bytes)
        XCTAssertEqual(previous, ReelManifest(order: f.ids, coverLast: true, fps: 7.5))
        let restored = f.folder.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: restored, withIntermediateDirectories: false)
        try bytes.write(to: restored.appendingPathComponent("reel.json"), options: .withoutOverwriting)
        for id in Set(previous.order) {
            let name = id.uuidString + ".jpg"
            let jpeg = try XCTUnwrap(disk[name])
            XCTAssertEqual(jpeg, f.before[name], name)
            try jpeg.write(to: restored.appendingPathComponent(name), options: .withoutOverwriting)
        }
        XCTAssertEqual(try snapshot(restored), f.before)
        try check(Reel.load(from: restored), old, cover: true)
        XCTAssertEqual(try snapshot(f.folder), disk)
        try checkControls(f)
    }

    @MainActor
    func testMissingReadbackAfterSwapRetainsRecoverableBookAndBothGroups() async throws {
        let f = try await fixture()
        let moved = f.folder.deletingLastPathComponent().appendingPathComponent("unconfirmed.json")
        f.reel.afterManifestSwap = { book in
            do {
                try FileManager.default.moveItem(at: book, to: moved)
            } catch {
                XCTFail("move after manifest swap failed: \(error)")
            }
        }
        f.reel.replace(with: shots(incoming))
        f.reel.coverLast = false
        f.reel.fps = 11
        await f.reel.waitForSave()
        f.reel.afterManifestSwap = nil
        try check(f.reel, incoming, cover: false, fps: 11, failed: true)
        XCTAssertEqual(try writeStage(f.reel, number: incoming.count + 1, denied: false), .manifest)
        let newBook = try JSONDecoder().decode(ReelManifest.self, from: Data(contentsOf: moved))
        XCTAssertFalse(newBook.coverLast)
        XCTAssertEqual(newBook.fps, 11)
        let retained = try snapshot(f.folder)
        XCTAssertNil(retained["reel.json"])
        XCTAssertTrue(Reel.load(from: f.folder).readFailed)
        XCTAssertEqual(Set(retained.keys), names(f.ids + newBook.order).subtracting(["reel.json"])
            .union(["reel.previous.json"]))
        let staged = try newBook.order.map { id -> Int in
            let bytes = try XCTUnwrap(retained[id.uuidString + ".jpg"])
            return try frameNumber(XCTUnwrap(UIImage(data: bytes)))
        }
        XCTAssertEqual(staged, incoming)
        f.reel.retrySave()
        await f.reel.waitForSave()
        XCTAssertTrue(f.reel.saveFailed)
        XCTAssertEqual(f.reel.lastWrite?.number, incoming.count + 1)
        XCTAssertEqual(try snapshot(f.folder), retained)
        try checkRecovery(f)
    }

    @MainActor
    func testChangedReadbackDoesNotOverwriteWinnerOrRetireRecoveryOnNextSave() async throws {
        let f = try await fixture()
        let rival = ReelManifest(order: [f.ids[2], f.ids[0]], fps: 12)
        let bytes = try JSONEncoder().encode(rival)
        f.reel.afterManifestSwap = { book in
            do {
                try bytes.write(to: book, options: .atomic)
            } catch {
                XCTFail("replace after manifest swap failed: \(error)")
            }
        }
        do {
            try await f.reel.installImport(shots(incoming))
            XCTFail("The unconfirmed picker result replaced the visible set")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteUnknown)
        }
        f.reel.afterManifestSwap = nil
        try check(f.reel, old, cover: true)
        XCTAssertEqual(try writeStage(f.reel, number: incoming.count + 1, denied: false), .manifest)
        let retained = try snapshot(f.folder)
        XCTAssertEqual(retained["reel.json"], bytes)
        XCTAssertEqual(retained.count, f.before.count + incoming.count + 1)
        let winner = Reel.load(from: f.folder)
        try check(winner, [10, 2], cover: false, fps: 12)
        XCTAssertEqual(try snapshot(f.folder), retained)
        try checkRecovery(f)

        winner.replace(with: shots(other))
        await winner.waitForSave()
        try check(Reel.load(from: f.folder), other, cover: false, fps: 12)
        let later = try snapshot(f.folder)
        for (name, data) in retained where name != "reel.json" { XCTAssertEqual(later[name], data, name) }
        XCTAssertEqual(Set(later.keys), Set(retained.keys).union(names(try manifest(f.folder).order)))
        try checkRecovery(f)
    }

    @MainActor
    func testTwoUnconfirmedSwapsBlockRetryAndSecondSlotAloneProtectsOriginals() async throws {
        let f = try await fixture()
        let replaceBook: @Sendable (URL) -> Void = { book in
            do {
                let data = try Data(contentsOf: book)
                try data.write(to: book, options: .atomic)
            } catch {
                XCTFail("rewrite after manifest swap failed: \(error)")
            }
        }
        f.reel.afterManifestSwap = replaceBook
        f.reel.replace(with: shots(incoming))
        await f.reel.waitForSave()
        try check(f.reel, incoming, cover: true, failed: true)
        XCTAssertEqual(try writeStage(f.reel, number: incoming.count + 1, denied: false), .manifest)
        let first = try snapshot(f.folder)
        XCTAssertEqual(first["reel.previous.json"], f.before["reel.json"])
        XCTAssertNil(first["reel.previous-2.json"])

        let editor = Reel.load(from: f.folder)
        try check(editor, incoming, cover: true)
        editor.afterManifestSwap = replaceBook
        editor.fps = 11
        await editor.waitForSave()
        try check(editor, incoming, cover: true, fps: 11, failed: true)
        XCTAssertEqual(try writeStage(editor, number: 1, denied: false), .manifest)
        let full = try snapshot(f.folder)
        XCTAssertEqual(full["reel.previous.json"], f.before["reel.json"])
        XCTAssertEqual(full["reel.previous-2.json"], first["reel.json"])
        XCTAssertEqual(Set(full.keys), Set(first.keys).union(["reel.previous-2.json"]))

        let winner = Reel.load(from: f.folder)
        try check(winner, incoming, cover: true, fps: 11)
        winner.replace(with: shots(other))
        await winner.waitForSave()
        XCTAssertTrue(winner.saveFailed)
        XCTAssertNil(winner.lastWrite)
        winner.retrySave()
        await winner.waitForSave()
        XCTAssertTrue(winner.saveFailed)
        XCTAssertNil(winner.lastWrite)
        XCTAssertEqual(try snapshot(f.folder), full)

        try FileManager.default.removeItem(at: f.folder.appendingPathComponent("reel.previous.json"))
        winner.retrySave()
        await winner.waitForSave()
        XCTAssertEqual(try writeStage(winner, number: other.count + 1, denied: false), .manifest)
        try check(winner, other, cover: true, fps: 11)
        try check(Reel.load(from: f.folder), other, cover: true, fps: 11)
        let later = try snapshot(f.folder)
        XCTAssertNil(later["reel.previous.json"])
        for (name, bytes) in full where name != "reel.json" && name != "reel.previous.json" {
            XCTAssertEqual(later[name], bytes, name)
        }
        try checkControls(f)
    }

    @MainActor
    func testSecondSlotAlonePreventsEmptyReadAndFirstWriteAfterBookLoss() async throws {
        let f = try await fixture()
        try FileManager.default.moveItem(at: f.folder.appendingPathComponent("reel.json"),
                                         to: f.folder.appendingPathComponent("reel.previous-2.json"))
        let retained = try snapshot(f.folder)
        XCTAssertTrue(Reel.load(from: f.folder).readFailed)
        let fresh = Reel(folder: f.folder)
        fresh.replace(with: shots(incoming))
        await fresh.waitForSave()
        XCTAssertTrue(fresh.saveFailed)
        XCTAssertNil(fresh.lastWrite)
        XCTAssertEqual(try snapshot(f.folder), retained)
        try checkControls(f)
    }

    @MainActor
    func testLastSlotTakenAfterStagingBlocksManifestAndJPEGCleanup() async throws {
        let f = try await fixture()
        let second = f.folder.appendingPathComponent("reel.previous-2.json")
        try Data([1]).write(to: f.folder.appendingPathComponent("reel.previous.json"), options: .withoutOverwriting)
        f.reel.afterStaging = { try Data([2]).write(to: second, options: .withoutOverwriting) }
        f.reel.replace(with: shots(incoming))
        await f.reel.waitForSave()
        XCTAssertTrue(f.reel.saveFailed)
        guard case .jpeg = try writeStage(f.reel, number: incoming.count, denied: false) else {
            return XCTFail("No manifest write is allowed after the last slot is taken")
        }
        let disk = try snapshot(f.folder)
        for (name, bytes) in f.before { XCTAssertEqual(disk[name], bytes, name) }
        XCTAssertEqual(disk["reel.previous.json"], Data([1]))
        XCTAssertEqual(disk["reel.previous-2.json"], Data([2]))
        XCTAssertEqual(disk.count, f.before.count + 2 + incoming.count)
        try check(Reel.load(from: f.folder), old, cover: true)
        XCTAssertEqual(try snapshot(f.folder), disk)
        try checkControls(f)
    }
}
