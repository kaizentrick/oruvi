// Copyright (c) 2026 KaizenTrick. SPDX-License-Identifier: MIT
import Foundation

struct SystemMediaRestartPolicy {
    private var failures = 0

    mutating func delay(afterRunningFor duration: TimeInterval) -> TimeInterval {
        if duration >= 30 { failures = 0 }
        let delays: [TimeInterval] = [1, 2, 4, 8, 16, 30]
        let delay = delays[failures]
        failures = min(failures + 1, delays.count - 1)
        return delay
    }
}

/// A bounded, complete snapshot from the system's active Now Playing session.
/// No URLs are fetched and no history is persisted by this transport.
struct SystemMediaSnapshot: Equatable, Sendable {
    let id: String
    let bundleID: String
    let title: String
    let artist: String
    let album: String
    let duration: Double
    let elapsed: Double
    let sampledAt: Double
    let playing: Bool
    let rate: Double
    let artwork: Data?
    let prohibitsSkip: Bool

    init?(payload: [String: Any], uptime: Double, epoch: Double, continuingFrom previous: Self? = nil) {
        func text(_ key: String) -> String {
            String((payload[key] as? String ?? "").prefix(4096))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let parent = text("parentApplicationBundleIdentifier")
        let bundle = parent.isEmpty ? text("bundleIdentifier") : parent
        guard Self.validBundleID(bundle), payload["playing"] is NSNumber,
              uptime.isFinite, epoch.isFinite else { return nil }
        bundleID = bundle
        let reportedTitle = text("title")
        title = reportedTitle.isEmpty ? "Contenido en reproducción" : reportedTitle
        artist = text("artist"); album = text("album")
        playing = (payload["playing"] as? NSNumber)?.boolValue ?? false
        func seconds(_ key: String) -> Double {
            let value = (payload[key] as? NSNumber)?.doubleValue ?? 0
            return value.isFinite ? max(0, value / 1_000_000) : 0
        }
        duration = min(seconds("durationMicros"), 86_399)
        let reportedRate = (payload["playbackRate"] as? NSNumber)?.doubleValue ?? 1
        rate = reportedRate.isFinite ? min(16, max(0, reportedRate)) : 1
        let timestamp = seconds("timestampEpochMicros")
        // Never extrapolate an unbounded wall-clock delta after clock changes.
        let age = timestamp > 0 ? min(30, max(0, epoch - timestamp)) : 0
        let position = previous.map { $0.position(at: uptime, elapsed: $0.elapsed, sampledAt: $0.sampledAt) }
            ?? (seconds("elapsedTimeMicros") + (playing ? age * rate : 0))
        elapsed = duration > 0 ? min(duration, position) : position
        sampledAt = uptime
        let unique = text("contentItemIdentifier").isEmpty ? text("uniqueIdentifier") : text("contentItemIdentifier")
        // Include metadata even when an app reuses a queue/item identifier.
        let identity = [bundle, unique, title, artist, album].joined(separator: "\u{1f}")
        let hash = identity.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        id = "system:" + String(hash, radix: 16)
        prohibitsSkip = (payload["prohibitsSkip"] as? NSNumber)?.boolValue ?? false
        artwork = Self.imageBytes(payload["artworkData"])
    }
    static func imageBytes(_ value: Any?) -> Data? {
        let maximum = 8 * 1024 * 1024
        if let data = value as? Data { return data.count <= maximum ? data : nil }
        guard let encoded = value as? String, encoded.utf8.count <= ((maximum + 2) / 3) * 4,
              let decoded = Data(base64Encoded: encoded), decoded.count <= maximum else { return nil }
        return decoded
    }
    static func validBundleID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 255 && value.contains(".") &&
        value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46 || $0 == 95 }
    }
    func position(at uptime: Double, elapsed: Double, sampledAt: Double) -> Double {
        let advanced = elapsed + (playing ? max(0, uptime - sampledAt) * rate : 0)
        return duration > 0 ? min(duration, advanced) : advanced
    }
    func dictionary(at uptime: Double) -> [String: Any] {
        let position = position(at: uptime, elapsed: elapsed, sampledAt: sampledAt)
        var value: [String: Any] = ["status": "ok", "source": "oruvi.system", "id": id, "title": title,
                "artist": artist, "album": album, "duration": duration,
                "position": position, "sampleUptime": uptime, "playing": playing, "playbackRate": rate,
                "systemBundleID": bundleID, "systemProhibitsSkip": prohibitsSkip]
        if let artwork { value["systemArtwork"] = artwork }
        return value
    }
}

/// The adapter sends a full item, then only the properties that changed. Keep
/// one decoded cover instead of receiving and decoding base64 on every tick.
struct SystemMediaStream {
    private var fields: [String: Any] = [:]
    private var previous: SystemMediaSnapshot?
    private(set) var hasBaseline = false
    private static let identityKeys = ["bundleIdentifier", "parentApplicationBundleIdentifier",
                                       "title", "artist", "album", "uniqueIdentifier", "contentItemIdentifier"]
    private static let numericKeys = ["playing", "durationMicros", "elapsedTimeMicros",
                                      "timestampEpochMicros", "playbackRate", "prohibitsSkip"]

    mutating func apply(_ payload: [String: Any], diff: Bool, uptime: Double, epoch: Double) -> SystemMediaSnapshot? {
        guard !diff || hasBaseline else { return nil }
        if !diff {
            fields.removeAll(keepingCapacity: true)
            previous = nil
            hasBaseline = true
        }
        for key in Self.identityKeys where payload[key] != nil {
            let value = (payload[key] as? String).map { String($0.prefix(4096)) }
            if (fields[key] as? String) != value {
                fields["artworkData"] = nil
                fields["elapsedTimeMicros"] = nil
                fields["timestampEpochMicros"] = nil
                previous = nil
            }
            fields[key] = value
        }
        for key in Self.numericKeys where payload[key] != nil {
            fields[key] = payload[key] as? NSNumber
        }
        if let artwork = payload["artworkData"] {
            // A player can announce its cover before announcing play/pause.
            fields["artworkData"] = SystemMediaSnapshot.imageBytes(artwork)
        }
        let hasPosition = payload["elapsedTimeMicros"] != nil || payload["timestampEpochMicros"] != nil
        if payload["elapsedTimeMicros"] != nil && payload["timestampEpochMicros"] == nil {
            fields["timestampEpochMicros"] = nil
        }
        let value = SystemMediaSnapshot(payload: fields, uptime: uptime, epoch: epoch,
                                        continuingFrom: hasPosition ? nil : previous)
        previous = value
        return value
    }
}

struct SystemMediaUpdates {
    private(set) var latest: SystemMediaSnapshot?
    private var announcedPosition: (elapsed: Double, sampledAt: Double)?

    /// Keep the latest sample for transport while only waking playback for meaningful changes.
    mutating func update(_ value: SystemMediaSnapshot?) -> Bool {
        defer { latest = value }
        guard let value else {
            announcedPosition = nil
            return latest != nil
        }
        if let previous = latest, let position = announcedPosition,
           previous.id == value.id, previous.playing == value.playing, previous.rate == value.rate,
           previous.duration == value.duration, previous.prohibitsSkip == value.prohibitsSkip,
           previous.artwork == value.artwork {
            let predicted = value.position(at: value.sampledAt, elapsed: position.elapsed, sampledAt: position.sampledAt)
            if abs(value.elapsed - predicted) < 0.25 { return false }
        }
        announcedPosition = (value.elapsed, value.sampledAt)
        return true
    }
}

/// NDJSON may split anywhere (including within UTF-8 and base64). A whole-frame
/// bound prevents a broken helper from retaining an unlimited byte stream.
struct SystemMediaFrames {
    static let maximumBytes = 12 * 1024 * 1024
    private(set) var buffer = Data()
    enum FrameError: Error { case oversized }
    mutating func append(_ bytes: Data) throws -> [Data] {
        var frames: [Data] = []
        // Do not append an arbitrarily large chunk before checking its size.
        var start = bytes.startIndex
        while start < bytes.endIndex {
            let end = bytes[start...].firstIndex(of: 10) ?? bytes.endIndex
            guard buffer.count + bytes.distance(from: start, to: end) <= Self.maximumBytes else {
                buffer.removeAll(keepingCapacity: false); throw FrameError.oversized
            }
            buffer.append(contentsOf: bytes[start..<end])
            if end == bytes.endIndex { break }
            if !buffer.isEmpty { frames.append(buffer) }
            buffer = Data()
            start = bytes.index(after: end)
        }
        return frames
    }
}
