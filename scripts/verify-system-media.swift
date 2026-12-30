import Foundation

@main struct VerifySystemMedia {
    static func main() throws {
        var assertions = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            assertions += 1
            guard condition() else { fatalError(message) }
        }
        let base: [String: Any] = ["bundleIdentifier": "com.apple.Safari", "title": "Vídeo 🎵", "artist": "Canal", "playing": true,
                                  "durationMicros": 120_000_000, "elapsedTimeMicros": 10_000_000, "timestampEpochMicros": 1_000_000_000]
        let sample = SystemMediaSnapshot(payload: base, uptime: 20, epoch: 1002)!
        check(sample.bundleID == "com.apple.Safari", "Browser identity")
        check(sample.title == "Vídeo 🎵", "Unicode")
        check(sample.elapsed == 12, "Timestamp compensation")
        check(sample.dictionary(at: 23)["position"] as? Double == 15, "Uptime extrapolation")
        check(sample.dictionary(at: 23)["sampleUptime"] as? Double == 23, "Consumers must not extrapolate the same interval twice")
        var faster = base; faster["playbackRate"] = 1.5
        let fast = SystemMediaSnapshot(payload: faster, uptime: 20, epoch: 1002)!.dictionary(at: 22)
        check(fast["position"] as? Double == 16 && fast["playbackRate"] as? Double == 1.5, "System rate reaches the lyric clock")
        check(sample.dictionary(at: 1000)["position"] as? Double == 120, "Finite duration clamp")
        check(sample.id == SystemMediaSnapshot(payload: base, uptime: 999, epoch: 1002)!.id, "Identity independent of time")
        func tick(position: Double, uptime: Double, overrides: [String: Any] = [:]) -> SystemMediaSnapshot {
            var payload = base
            payload["timestampEpochMicros"] = nil
            payload["elapsedTimeMicros"] = position * 1_000_000
            payload.merge(overrides) { _, replacement in replacement }
            return SystemMediaSnapshot(payload: payload, uptime: uptime, epoch: 1002)!
        }
        var updates = SystemMediaUpdates()
        check(updates.update(tick(position: 10, uptime: 100)), "Initial Now Playing session is announced")
        let ordinaryTicks = (1...100).filter { frame in
            let elapsed = Double(frame) / 10
            return updates.update(tick(position: 10 + elapsed, uptime: 100 + elapsed))
        }
        check(ordinaryTicks.isEmpty && updates.latest?.sampledAt == 110, "Routine samples stay fresh without waking the player")
        check(!updates.update(tick(position: 20.12, uptime: 110)), "A small correction does not trigger an extra read")
        check(updates.update(tick(position: 20.28, uptime: 110)), "Accumulated drift is detected against the announced position")
        check(updates.update(tick(position: 8, uptime: 111)), "A backward seek is announced immediately")
        check(updates.update(tick(position: 8, uptime: 111, overrides: ["playing": false])), "Pausing is announced at the same position")
        check(updates.update(tick(position: 8, uptime: 111, overrides: ["playing": false, "artworkData": "YQ=="])), "A new cover is announced")
        check(updates.update(nil) && !updates.update(nil), "Disappearance is announced once")
        var changed = base; changed["title"] = "Otro vídeo"
        check(sample.id != SystemMediaSnapshot(payload: changed, uptime: 20, epoch: 1002)!.id, "Changed content invalidates identity")
        changed = base; changed["parentApplicationBundleIdentifier"] = "com.google.Chrome"
        check(SystemMediaSnapshot(payload: changed, uptime: 20, epoch: 1002)!.bundleID == "com.google.Chrome", "Browser parent wins")
        changed = base; changed["playing"] = false
        check(SystemMediaSnapshot(payload: changed, uptime: 20, epoch: 1002)!.elapsed == 10, "Paused time remains still")
        changed = base; changed["title"] = NSNull(); changed["durationMicros"] = 0
        check(SystemMediaSnapshot(payload: changed, uptime: 20, epoch: 1002) != nil, "Untitled live content remains controllable")
        changed = base; changed["durationMicros"] = Double.nan; changed["elapsedTimeMicros"] = Double.infinity
        check(SystemMediaSnapshot(payload: changed, uptime: 20, epoch: 1002)!.duration == 0, "Nonfinite input sanitized")
        changed = base; changed["artworkData"] = Data([1, 2, 3]).base64EncodedString()
        check(SystemMediaSnapshot(payload: changed, uptime: 20, epoch: 1002)!.artwork == Data([1, 2, 3]), "Embedded artwork")
        changed["artworkData"] = "not base64"
        check(SystemMediaSnapshot(payload: changed, uptime: 20, epoch: 1002)!.artwork == nil, "Corrupt artwork rejected")
        check(SystemMediaSnapshot(payload: [:], uptime: 20, epoch: 1002) == nil, "Empty session clears content")
        var stream = SystemMediaStream()
        check(stream.apply(base, diff: true, uptime: 20, epoch: 1002) == nil, "A delta cannot bootstrap an item")
        var full = base
        full["artworkData"] = "AQID"
        var partial = full
        partial["playing"] = nil
        check(stream.apply(partial, diff: false, uptime: 19, epoch: 1001) == nil &&
              stream.apply(["playing": true], diff: true, uptime: 20, epoch: 1002)?.artwork == Data([1, 2, 3]),
              "Artwork received before the first player state survives until the session is complete")
        let initial = stream.apply(full, diff: false, uptime: 20, epoch: 1002)
        let correction = stream.apply(["prohibitsSkip": true], diff: true, uptime: 75, epoch: 1057)
        check(initial?.artwork == Data([1, 2, 3]) && correction?.artwork == initial?.artwork &&
              correction?.elapsed == 67 && correction?.prohibitsSkip == true,
              "A metadata-only delta preserves the decoded cover and the monotonic playback clock")
        let seek = stream.apply(["elapsedTimeMicros": 3_000_000], diff: true, uptime: 76, epoch: 1058)
        check(seek?.elapsed == 3, "A seek cannot inherit an old wall clock timestamp")
        let paused = stream.apply(["playing": false], diff: true, uptime: 77, epoch: 1059)
        let resumed = stream.apply(["playing": true], diff: true, uptime: 95, epoch: 1077)
        check(paused?.elapsed == 4 && resumed?.elapsed == 4, "A pause delta freezes the last confirmed clock")
        let removed = stream.apply(["artworkData": NSNull()], diff: true, uptime: 96, epoch: 1078)
        check(removed?.artwork == nil && removed?.title == sample.title, "Explicit null removes only the affected field")
        _ = stream.apply(["artworkData": "AQID"], diff: true, uptime: 97, epoch: 1079)
        let different = stream.apply(["contentItemIdentifier": "next"], diff: true, uptime: 98, epoch: 1080)
        check(different?.artwork == nil && different?.elapsed == 0, "A reused title with a new item ID drops stale media")
        _ = stream.apply(full, diff: false, uptime: 99, epoch: 1081)
        check(stream.apply([:], diff: false, uptime: 100, epoch: 1082) == nil &&
              stream.apply(["playing": true], diff: true, uptime: 101, epoch: 1083) == nil,
              "No patch can resurrect the media of a closed session")
        for invalid in ["", "../../file", "https://example.com", "app\ncommand", "no-dot"] {
            check(!SystemMediaSnapshot.validBundleID(invalid), "Invalid bundle ID rejected")
        }
        let raw = try JSONSerialization.data(withJSONObject: ["type": "data", "diff": false, "payload": base]) + Data([10])
        var parser = SystemMediaFrames(); var frames: [Data] = []
        for byte in raw { frames += try parser.append(Data([byte])) }
        check(frames.count == 1 && frames[0] == raw.dropLast(), "Byte-by-byte framing")
        check(parser.buffer.isEmpty, "No residual buffer")
        frames = try parser.append(raw + raw)
        check(frames.count == 2, "Multiple complete frames")
        do { _ = try parser.append(Data(repeating: 65, count: SystemMediaFrames.maximumBytes + 1)); fatalError("Missing size limit") }
        catch SystemMediaFrames.FrameError.oversized { check(parser.buffer.isEmpty, "Oversized frame clears buffer") }

        var retry = SystemMediaRestartPolicy()
        let rapidFailures = (0..<8).map { _ in retry.delay(afterRunningFor: 0.1) }
        check(rapidFailures == [1, 2, 4, 8, 16, 30, 30, 30], "Rapid failures use capped exponential backoff")
        check(retry.delay(afterRunningFor: 60) == 1, "A sustained run restores quick recovery")

        func child(_ script: String) -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", script]
            process.standardInput = FileHandle.nullDevice
            return process
        }
        let firstAttempt = DispatchSemaphore(value: 0), secondAttempt = DispatchSemaphore(value: 0)
        var launches = 0
        let bridge = SystemMediaBridge {
            launches += 1
            if launches == 1 {
                firstAttempt.signal()
                return child("exit 1")
            }
            secondAttempt.signal()
            return child(#"""
            printf '%s\n' 'malformed frame' \
            '{"type":"data","diff":false,"payload":{"bundleIdentifier":"com.example.Player","title":"Starting","playing":true}}' \
            '{"type":"data","diff":false,"payload":{"bundleIdentifier":"com.example.Player","title":"Recovered","playing":true,"artworkData":"AQID"}}' \
            '{"type":"data","diff":true,"payload":{"playing":false,"elapsedTimeMicros":4000000}}'
            exec /bin/sleep 10
            """#)
        }
        defer { bridge.shutdown() }
        let notification = DispatchSemaphore(value: 0)
        let token = NotificationCenter.default.addObserver(forName: .oruviSystemMediaChanged, object: nil, queue: nil) { _ in
            notification.signal()
        }
        defer { NotificationCenter.default.removeObserver(token) }
        bridge.setEnabled(true)
        check(firstAttempt.wait(timeout: .now() + 3) == .success, "The first stream helper starts")
        check(secondAttempt.wait(timeout: .now() + 0.3) == .timedOut, "A failed helper is not restarted in a tight loop")
        check(secondAttempt.wait(timeout: .now() + 5) == .success, "An unexpected helper exit restarts the stream")
        let until = ContinuousClock.now + .seconds(3)
        while bridge.current?.playing != false && ContinuousClock.now < until { Thread.sleep(forTimeInterval: 0.01) }
        check(bridge.current?.title == "Recovered", "A valid event survives a preceding malformed frame")
        check(bridge.current?.artwork == Data([1, 2, 3]) && bridge.current?.elapsed == 4 && bridge.current?.playing == false,
              "The actual subprocess reader applies an incremental pause without losing the artwork or title")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        check(notification.wait(timeout: .now()) == .success && notification.wait(timeout: .now()) == .timedOut,
              "A burst of meaningful events queues only one main-thread notification")
        bridge.shutdown()
        check(bridge.current == nil, "Shutdown clears the cached system session")

        let stoppedAttempts = DispatchSemaphore(value: 0)
        let stopped = SystemMediaBridge {
            stoppedAttempts.signal()
            return child("exit 1")
        }
        defer { stopped.shutdown() }
        stopped.setEnabled(true)
        check(stoppedAttempts.wait(timeout: .now() + 3) == .success, "The second stream helper starts")
        Thread.sleep(forTimeInterval: 0.2)
        stopped.setEnabled(false)
        check(stoppedAttempts.wait(timeout: .now() + 1.4) == .timedOut, "Disabling a stream cancels a pending restart")
        print("System media: \(assertions) assertions passed.")
    }
}
