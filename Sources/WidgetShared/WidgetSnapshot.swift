// Copyright (c) 2026 KaizenTrick. SPDX-License-Identifier: MIT
import Foundation

enum OruviWidgetIdentity {
    static let kind = "com.kaizentrick.Oruvi.NowPlaying"
    static let extensionID = "com.kaizentrick.Oruvi.Widgets"
    static let appGroup = "group.com.kaizentrick.Oruvi"
    static let requested = "com.kaizentrick.Oruvi.widget.requested"
    static let received = "com.kaizentrick.Oruvi.widget.received"
    static func receipt(for date: Date) -> String {
        // Only an opaque publication timestamp, never track or control data.
        String(date.timeIntervalSinceReferenceDate.bitPattern, radix: 16)
    }
    static let standbyURL = URL(string: "oruvi://standby")!
    static let playerURL = URL(string: "oruvi://player")!
    static let musicURL = URL(string: "oruvi://player/music")!
    static let spotifyURL = URL(string: "oruvi://player/spotify")!
    static let settingsURL = URL(string: "oruvi://widgets")!
}

enum WidgetPlaybackState: String, Codable, Sendable {
    case ready, idle, disconnected, sleeping, closed, unavailable, stale
}

enum WidgetAppearance: String, CaseIterable, Sendable {
    case palette, artwork, neutral

    var title: String {
        switch self {
        case .palette: return "Color"
        case .artwork: return "Portada"
        case .neutral: return "Neutro"
        }
    }
}

/// A single current presentation, never a listening history. Keep schema 1 so
/// an installed 0.10.0 widget can read an existing ready snapshot during update.
struct WidgetSnapshot: Codable, Equatable, Sendable {
    var schema = 1
    var generatedAt = Date()
    var session = ""
    var state: WidgetPlaybackState = .closed
    var trackID = ""
    var sourceID = ""
    var preference = "automatic"
    var title = "Conectar Oruvi"
    var artist = "Conecta el reproductor en los ajustes de Oruvi."
    var sourceName = ""
    var album: String?
    var appearance: String?
    var playing = false
    var canSkip = true
    var artwork: Data?
    // Presentation only. Never cache the outgoing image as this track's art.
    var transitionArtwork: Data?
    var displayedArtwork: Data? { artwork ?? transitionArtwork }
    var artworkPalette: [UInt32]?
    var message = ""
    static let maximumArtworkBytes = 256 * 1024
    static let maximumFileBytes = 512 * 1024
    static let maximumAge: TimeInterval = 3600

    var canControl: Bool { state == .ready && !trackID.isEmpty && !session.isEmpty }
    var backgroundStyle: WidgetAppearance { appearance.flatMap(WidgetAppearance.init(rawValue:)) ?? .palette }
    var displaySourceName: String {
        let legacyPrefix = "Automático · "
        guard state == .ready, sourceName != "Automático" else { return "" }
        return sourceName.hasPrefix(legacyPrefix) ? String(sourceName.dropFirst(legacyPrefix.count)) : sourceName
    }
    func isValid(at now: Date) -> Bool {
        schema == 1 && generatedAt.timeIntervalSince1970.isFinite &&
        now.timeIntervalSince(generatedAt) >= -60 && now.timeIntervalSince(generatedAt) <= Self.maximumAge &&
        ["automatic", "music", "spotify"].contains(preference) &&
        [session, trackID, sourceID, title, artist, sourceName, album ?? "", message].allSatisfy { $0.utf8.count <= 4096 } &&
        (appearance?.utf8.count ?? 0) <= 32 &&
        (transitionArtwork == nil || (state == .ready && artwork == nil)) &&
        (displayedArtwork?.count ?? 0) <= Self.maximumArtworkBytes &&
        (artworkPalette.map { $0.count == 4 && $0.allSatisfy { $0 <= 0xFFFFFF } } ?? true)
    }
    func samePresentation(as other: Self) -> Bool {
        var lhs = self, rhs = other
        lhs.generatedAt = .distantPast; rhs.generatedAt = .distantPast
        return lhs == rhs
    }
    static func placeholder(at date: Date = Date()) -> Self {
        var value = Self(); value.generatedAt = date; value.title = "Tu música"; value.artist = "Portada y controles"
        return value
    }
}

/// Do not disguise a denied/corrupt/expired read as "the app is closed".
enum WidgetSnapshotRead: Equatable, Sendable {
    case value(WidgetSnapshot), missing, unavailable, invalid, expired
    func presentation(at date: Date = Date()) -> WidgetSnapshot {
        if case .value(let snapshot) = self { return snapshot }
        var value = WidgetSnapshot(); value.generatedAt = date
        switch self {
        case .unavailable:
            value.state = .unavailable; value.title = "Revisa el acceso de Oruvi"
            value.artist = "Abre los ajustes de Oruvi para revisar los datos compartidos."
        case .invalid:
            value.state = .unavailable; value.title = "Reproducción no disponible"
            value.artist = "Revisa la conexión en los ajustes de Oruvi."
        case .expired:
            value.state = .stale; value.title = "Esperando a Oruvi"
            value.artist = "Abre Oruvi para recuperar la reproducción."
        default: break
        }
        return value
    }
}

enum WidgetSnapshotStore: Sendable, Equatable {
    case container(URL), memory(WidgetMemory), unavailable

    init(directory: URL?) { self = directory.map(Self.container) ?? .unavailable }
    static func shared() -> Self {
        let group = Bundle.main.object(forInfoDictionaryKey: "OruviWidgetAppGroup") as? String ?? OruviWidgetIdentity.appGroup
        if group.hasPrefix("group.") {
            return WidgetMemory(group: group).map(Self.memory) ?? .unavailable
        }
        // Team-signed builds use the matching, OS-authorized group container.
        let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        return Self(directory: root?.appendingPathComponent("Library/Caches/OruviWidget", isDirectory: true))
    }
    var file: URL? {
        guard case .container(let directory) = self else { return nil }
        return directory.appendingPathComponent("now-playing.json")
    }
    func load(at date: Date = Date()) -> WidgetSnapshotRead {
        do {
            let data: Data
            if case .memory(let memory) = self {
                guard let bytes = try memory.read() else { return .missing }
                data = bytes
            } else {
                guard let file else { return .unavailable }
                let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                      let size = values.fileSize, size > 0, size <= WidgetSnapshot.maximumFileBytes else { return .invalid }
                data = try Data(contentsOf: file)
            }
            guard data.count <= WidgetSnapshot.maximumFileBytes,
                  let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data) else { return .invalid }
            guard snapshot.isValid(at: date) else {
                return snapshot.isValid(at: snapshot.generatedAt) && date.timeIntervalSince(snapshot.generatedAt) > WidgetSnapshot.maximumAge ? .expired : .invalid
            }
            return .value(snapshot)
        } catch StoreError.invalidSnapshot {
            return .invalid
        } catch {
            let error = error as NSError
            if error.domain == NSCocoaErrorDomain && [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(error.code) { return .missing }
            if error.domain == NSPOSIXErrorDomain && error.code == 2 { return .missing }
            return .unavailable
        }
    }
    func read(at date: Date = Date()) -> WidgetSnapshot? {
        if case .value(let value) = load(at: date) { return value }; return nil
    }
    func write(_ snapshot: WidgetSnapshot) throws {
        guard snapshot.isValid(at: Date()) else { throw StoreError.invalidSnapshot }
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= WidgetSnapshot.maximumFileBytes else { throw StoreError.oversized }
        if case .memory(let memory) = self { return try memory.write(data) }
        guard case .container(let directory) = self, let file else { throw StoreError.unavailable }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw StoreError.unavailable }
        if let previous = try? file.resourceValues(forKeys: [.isSymbolicLinkKey]), previous.isSymbolicLink == true { throw StoreError.unavailable }
        try data.write(to: file, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        var excluded = URLResourceValues(); excluded.isExcludedFromBackup = true
        var target = directory; try? target.setResourceValues(excluded)
    }
    func clear() {
        if case .memory(let memory) = self { memory.clear() }
        if let file { try? FileManager.default.removeItem(at: file) }
    }
    enum StoreError: Error { case unavailable, invalidSnapshot, oversized }
}

struct WidgetPublicationPolicy {
    private(set) var previous: WidgetSnapshot?
    private(set) var lastWrite: Date?
    private(set) var lastReload: Date?
    private var lastReloadWasPending = false

    // Give the player a chance to finish one complete card before spending
    // a WidgetKit reload on a temporary sync message or an outgoing image.
    private var settlingTime: TimeInterval {
        guard let previous, previous.state == .ready else { return 0 }
        if previous.transitionArtwork != nil { return 3 }
        if previous.trackID.isEmpty { return 1.5 }
        if previous.artwork == nil && ["com.apple.Music", "com.spotify.client"].contains(previous.sourceID) { return 2 }
        return 0
    }
    mutating func record(_ value: WidgetSnapshot, reload: Bool) {
        previous = value; lastWrite = value.generatedAt
        if reload { recordReload(at: value.generatedAt) }
    }
    mutating func recordReload(at now: Date) {
        lastReload = now
        lastReloadWasPending = settlingTime > 0
    }
    func needsWrite(_ value: WidgetSnapshot, force: Bool = false) -> Bool {
        force || (previous.map { !value.samePresentation(as: $0) } ?? true) ||
        value.generatedAt.timeIntervalSince(lastWrite ?? .distantPast) >= 600
    }
    func reloadDelay(at now: Date) -> TimeInterval {
        if previous?.state == .sleeping || previous?.state == .disconnected { return 0 }
        let settling = settlingTime
        let correction = lastReloadWasPending && settling == 0 && previous?.state == .ready
        let cooldown = (correction ? 0.5 : 5) - max(0, now.timeIntervalSince(lastReload ?? .distantPast))
        return max(0, cooldown, settling - max(0, now.timeIntervalSince(lastWrite ?? .distantPast)))
    }
}

enum WidgetTimelinePolicy {
    /// A timeline must retire private media exactly when its snapshot expires.
    /// Missing/denied/idle presentations keep their actionable explanation.
    static func expiry(of snapshot: WidgetSnapshot, at now: Date) -> Date? {
        guard (snapshot.state == .ready || snapshot.artwork != nil), snapshot.isValid(at: now) else { return nil }
        return snapshot.generatedAt.addingTimeInterval(WidgetSnapshot.maximumAge + 0.01)
    }
}

/// WidgetCenter enumeration can lag behind getTimeline. A metadata-free demand
/// hint keeps an existing connection eligible, but NEVER connects a disabled
/// player. Gallery previews do not send demand. No permanent placement flag.
struct WidgetPresencePolicy {
    static let lease: TimeInterval = 20 * 60
    private(set) var count = 0
    private(set) var requestedAt: Date?
    mutating func receivedRequest(at date: Date) { requestedAt = date }
    mutating func receivedCount(_ value: Int) { count = max(0, value) }
    func active(at now: Date) -> Bool {
        count > 0 || requestedAt.map { (0...Self.lease).contains(now.timeIntervalSince($0)) } == true
    }
}
