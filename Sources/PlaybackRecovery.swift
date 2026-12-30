import Foundation

struct PlaybackSample {
    let track: TrackIdentity
    let uptime: Double
    let position: Double
    let playing: Bool

    init?(_ snapshot: [String: Any]) {
        let duration = (snapshot["duration"] as? NSNumber)?.doubleValue ?? 0
        let uptime = (snapshot["sampleUptime"] as? NSNumber)?.doubleValue ?? ProcessInfo.processInfo.systemUptime
        let position = (snapshot["position"] as? NSNumber)?.doubleValue ?? 0
        guard let id = snapshot["id"] as? String, !id.isEmpty, let source = snapshot["source"] as? String,
              duration.isFinite, (0..<86400).contains(duration),
              uptime.isFinite, position.isFinite, position >= 0 else { return nil }
        track = TrackIdentity(id: id, title: snapshot["title"] as? String ?? "Sin título",
                              artist: snapshot["artist"] as? String ?? "", album: snapshot["album"] as? String ?? "",
                              duration: duration, sourceID: source)
        self.uptime = uptime
        self.position = position
        playing = (snapshot["playing"] as? NSNumber)?.boolValue ?? false
    }
}

/// Recovery is independent of play/pause: a timeout is not a pause command.
struct PlaybackRecovery {
    private(set) var waiting = true
    private(set) var failures = 0
    private var stoppedAt: TimeInterval?
    private var clockStartedAt: TimeInterval?
    private(set) var lastSuccess: Double?
    mutating func invalidate() { waiting = true; failures = 0; stoppedAt = nil; clockStartedAt = nil }
    mutating func succeed(at uptime: Double) { waiting = false; failures = 0; stoppedAt = nil; lastSuccess = uptime }
    mutating func fail() { waiting = true; failures = min(10, failures + 1); stoppedAt = nil }
    mutating func observeStopped(at uptime: TimeInterval, minimumDuration: TimeInterval) -> Bool {
        waiting = true
        // Two notifications can arrive together during a Music queue change.
        guard let stoppedAt else { stoppedAt = uptime; return false }
        return uptime - stoppedAt >= minimumDuration
    }
    mutating func observeMusicClock(at uptime: TimeInterval, position: Double, changed: Bool) {
        // Music can briefly roll back to zero after reporting a seek during buffering.
        if changed { clockStartedAt = uptime }
        if let start = clockStartedAt, uptime - start >= 0.4, position > 0.1 { clockStartedAt = nil }
    }
    func checkingMusicClock(at uptime: TimeInterval) -> Bool {
        guard let clockStartedAt else { return false }
        return uptime - clockStartedAt < 2.5
    }
    var retryInterval: Double {
        if stoppedAt != nil { return 0.4 }
        switch failures { case 0: return 0.25; case 1: return 0.5; case 2: return 1; case 3...5: return 2; default: return 5 }
    }
    static func sameRecording(_ a: TrackIdentity, _ b: TrackIdentity) -> Bool {
        a.sourceID == b.sourceID && a.id == b.id && a.title == b.title && a.artist == b.artist &&
            a.album == b.album && abs(a.duration - b.duration) <= 0.5
    }
    static func reconciledPosition(_ position: Double, sampleUptime: Double, previous: PlaybackAnchor, playing: Bool) -> Double {
        let predicted = previous.value(at: sampleUptime)
        // Ignore sub-60 ms sampling noise, but apply seeks, pauses and real drift immediately.
        return previous.playing == playing && abs(predicted - position) < 0.06 ? predicted : position
    }
}

/// Players can publish the new title before updating the old image or URL.
/// Remember its owner even through missing samples and cancelled decodes.
struct ArtworkOrigin<Value: Equatable> {
    private var last: (track: TrackIdentity, value: Value)?

    mutating func accept(_ value: Value?, for track: TrackIdentity) -> Value? {
        guard let value else { return nil }
        if let last, last.value == value {
            if PlaybackRecovery.sameRecording(last.track, track) { return value }
            guard !track.album.isEmpty, !track.artist.isEmpty, last.track.album == track.album,
                  last.track.artist == track.artist else { return nil }
        }
        last = (track, value)
        return value
    }
}
