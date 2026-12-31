import Foundation
import os

@main struct VerifyWidgetRecovery {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OruviRecovery-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = WidgetSnapshotStore(directory: root)
        var count = 0
        func check(_ value: @autoclosure () -> Bool, _ text: String) { count += 1; precondition(value(),text) }
        let now = Date()
        check(store.load() == .missing, "Missing file is distinguishable")
        check(WidgetSnapshotStore(directory:nil).load() == .unavailable, "Container failure is not a closed app")
        for result in [WidgetSnapshotRead.missing, .unavailable, .invalid, .expired] {
            let value = result.presentation(at:now)
            check(!value.canControl, "Failed reads cannot enable playback controls")
            check(value.artwork == nil && value.trackID.isEmpty, "Failed reads do not leak stale artwork or identities")
        }
        check(WidgetSnapshotRead.unavailable.presentation().state == .unavailable, "Permission failures exposed")
        var value = WidgetSnapshot(); value.state = .sleeping
        check(!value.canControl, "No widget playback controls during sleep")
        value = WidgetSnapshot(); value.state = .ready; value.session = "test"; value.trackID = "test"
        value.generatedAt = now.addingTimeInterval(-3599)
        check(WidgetTimelinePolicy.expiry(of: value, at: now)!.timeIntervalSince(now) < 2, "Nearly expired media is not prolonged five more minutes")
        check(WidgetTimelinePolicy.expiry(of: value, at: now.addingTimeInterval(2)) == nil, "Already expired media never gets a future ready timeline")
        for state in [WidgetPlaybackState.closed, .unavailable, .disconnected, .sleeping, .idle] {
            var empty = value; empty.state = state
            check(WidgetTimelinePolicy.expiry(of: empty, at: now) == nil, "Actionable empty/access states do not turn into misleading stale music")
        }
        value.generatedAt = now
        try store.write(value)
        check(store.load() == .value(value), "Atomic writer/reader round trip")
        check(store.load(at:now.addingTimeInterval(3700)) == .expired, "Expired current state identified")
        try Data("bad json".utf8).write(to:store.file!)
        check(store.load() == .invalid, "Corrupt data does not pretend app is closed")
        try store.write(value)
        check(store.load() == .value(value), "Recover after corrupt file")
        var policy = WidgetPublicationPolicy()
        policy.record(value,reload:false)
        let written = policy.lastWrite
        policy.recordReload(at:now.addingTimeInterval(30))
        check(policy.lastWrite == written, "Timeline reload cannot fake a successful disk write")
        check(!policy.needsWrite(value), "Identical content does not consume another write")
        check(policy.needsWrite(value,force:true), "Explicit refresh survives deduplication")
        value.generatedAt = now.addingTimeInterval(601)
        check(policy.needsWrite(value), "Long paused playback still renews expiry")
        var presence = WidgetPresencePolicy()
        check(!presence.active(at:now), "No imaginary widget on launch")
        presence.receivedRequest(at:now)
        presence.receivedCount(0)
        check(presence.active(at:now.addingTimeInterval(1)), "Late zero does not negate timeline demand")
        check(!presence.active(at:now.addingTimeInterval(1201)), "Demand expires rather than polling music forever")
        presence.receivedCount(2)
        check(presence.active(at:now.addingTimeInterval(1300)), "Two actual widget instances keep sampler eligible")
        presence.receivedCount(0)
        check(!presence.active(at:now.addingTimeInterval(1300)), "Widget removal releases demand")
        let ipc = WidgetMemory(group: "group.oruvi." + UUID().uuidString.prefix(15))!
        let shared = WidgetSnapshotStore.memory(ipc)
        defer { shared.clear() }
        check(shared.file == nil && shared.load() == .missing, "Community widgets need no container file")
        check(WidgetMemory(group: OruviWidgetIdentity.appGroup, user: .max) != nil, "Production name fits Darwin limits")
        check(WidgetMemory(group: "group.invalid/name") == nil && WidgetMemory(group: "group." + String(repeating: "a", count: 28)) == nil,
              "Reject invalid IPC namespaces without touching unrelated objects")
        value.generatedAt = Date()
        value.artwork = Data(repeating: 0xab, count: WidgetSnapshot.maximumArtworkBytes)
        try shared.write(value)
        check(shared.read() == value, "Maximum artwork fits in one complete publication")
        check(shared.load(at: value.generatedAt.addingTimeInterval(3601)) == .expired, "Expiry applies to memory as well")
        var invalid = value
        invalid.artwork = Data(repeating: 0xab, count: WidgetSnapshot.maximumArtworkBytes + 1)
        do { try shared.write(invalid); preconditionFailure("Invalid publication accepted") }
        catch WidgetSnapshotStore.StoreError.invalidSnapshot {}
        check(shared.read() == value, "A rejected publication cannot corrupt the previous one")
        for index in 0..<60 {
            value.trackID = String(index)
            value.artwork = Data(repeating: UInt8(index), count: (index + 1) * 873)
            try shared.write(value)
            check(shared.read() == value, "Fast replacements preserve metadata and artwork together")
        }
        var sleeping = WidgetSnapshot(); sleeping.state = .sleeping
        try shared.write(sleeping)
        check(shared.read() == sleeping && shared.read()?.artwork == nil, "After lock only the sleeping state remains")
        try ipc.write(Data("not JSON".utf8))
        check(shared.load() == .invalid, "Incomplete data cannot reach the widget")
        shared.clear()
        check(shared.load() == .missing, "Quitting unlinks shared memory")
        // Multiple widget sizes can read concurrently as Music changes tracks.
        // A missing object during replacement is retried by the provider.
        let results = OSAllocatedUnfairLock(initialState: (complete: 0, torn: 0))
        @Sendable func publication(_ byte: UInt8) -> WidgetSnapshot {
            var state = WidgetSnapshot()
            state.title = String(byte)
            state.artwork = Data(repeating: byte, count: 8192 + Int(byte) * 113)
            return state
        }
        try shared.write(publication(0))
        DispatchQueue.concurrentPerform(iterations: 4) { worker in
            for n in 1...100 {
                if worker == 0 {
                    do { try shared.write(publication(UInt8(n))) }
                    catch { results.withLock { $0.torn += 1 } }
                    continue
                }
                switch shared.load() {
                case .value(let item):
                    if let id = UInt8(item.title), item.artwork == publication(id).artwork {
                        results.withLock { $0.complete += 1 }
                    } else { results.withLock { $0.torn += 1 } }
                case .missing: continue
                default: results.withLock { $0.torn += 1 }
                }
            }
        }
        check(results.withLock { $0.complete > 0 && $0.torn == 0 } && shared.read()?.title == "100",
              "Concurrent readers never pair a new title with old or partial image bytes")

        typealias Image = WidgetExtensionRecovery.Image
        let suffix = "/Oruvi.app/" + WidgetExtensionRecovery.relativePath
        let installed = Image(path: "/Applications" + suffix, device: 1, inode: 22)
        let staging = "/test/Oruvi/org.sparkle-project.Sparkle/Installation"
        let oldPath = staging + "/one/two" + suffix
        func superseded(_ path: String, _ inode: UInt64, device: dev_t = 1) -> Bool {
            Image(path: path, device: device, inode: inode).isSuperseded(by: installed, staging: staging)
        }
        check(superseded(oldPath, 12), "Recognize the previous executable staged by Sparkle")
        check(superseded(installed.path, 12), "Recognize a replaced file mapped at the same path")
        check(!superseded(installed.path, 22) && !superseded(oldPath, 22), "Never retire the installed image")
        check(!superseded(oldPath, 0) && !superseded(oldPath, 12, device: 2), "Unknown identity and other volumes are excluded")
        check(!superseded("/elsewhere" + suffix, 12) && !superseded(staging + "-other" + suffix, 12),
              "Do not touch similarly named bundles")
        check(!superseded(staging + "/../elsewhere" + suffix, 12), "Reject traversal outside Sparkle staging")
        check(!superseded(staging + "/one/Oruvi.app/Contents/MacOS/Oruvi", 12), "Never target the application")
        print("PASS: \(count) native widget recovery, storage-error and lifecycle checks.")
    }
}
