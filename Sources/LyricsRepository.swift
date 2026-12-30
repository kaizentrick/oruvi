import Foundation

enum LyricsResult: Sendable {
    case available(LyricsPayload)
    case message
    case unavailable
    case retry
    case rateLimited(until: TimeInterval)
}

actor LyricsRepository {
    private let root: URL
    private let local: URL
    private let client: BoundedHTTPClient
    private let lookupQueue = MediaLookupQueue()
    private var blockedUntil: TimeInterval = 0
    private var lastRequest: TimeInterval = -.infinity
    private var misses: [String: Date] = [:]
    private var cacheGeneration = 0

    #if LUMA_QA
    var queuedLookupCount: Int { lookupQueue.waitingCount }
    #endif

    init(root: URL = LumaEnvironment.supportDirectory, client: BoundedHTTPClient = BoundedHTTPClient()) {
        self.root = root.appendingPathComponent("LyricsCache", isDirectory: true)
        self.local = root.appendingPathComponent("ImportedLyrics", isDirectory: true)
        self.client = client
        try? FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        var cacheURL = self.root
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? cacheURL.setResourceValues(values)
    }
    private func read(_ url: URL, maxAge: TimeInterval? = nil) -> LyricsPayload? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_000_000,
              let data = try? Data(contentsOf: url), let payload = try? JSONDecoder().decode(LyricsPayload.self, from: data),
              payload.lines.contains(where: { !$0.text.isEmpty }), payload.lines.allSatisfy({ $0.time.isFinite && $0.time >= 0 }),
              zip(payload.lines, payload.lines.dropFirst()).allSatisfy({ $0.time <= $1.time }) else { return nil }
        if let maxAge,
           payload.parserVersion != LRCParser.cacheVersion || Date().timeIntervalSince(payload.savedAt) > maxAge { return nil }
        return payload
    }
    func clearDownloadedCache() -> Bool {
        cacheGeneration &+= 1
        misses.removeAll()
        return LumaEnvironment.removeDownloadedCache(in: root)
    }
    private func request(_ endpoint: String, items: [URLQueryItem]) async throws -> HTTPReply {
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= blockedUntil else { throw RemoteError.rateLimited(until: blockedUntil) }
        let pause = 0.65 - (now - lastRequest)
        if pause > 0 { try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000)) }
        try Task.checkCancellation()
        guard var url = URLComponents(string: "https://lrclib.net/api/" + endpoint) else { throw RemoteError.invalidURL }
        url.queryItems = items
        guard let endpointURL = url.url else { throw RemoteError.invalidURL }
        lastRequest = ProcessInfo.processInfo.systemUptime
        let reply = try await client.get(endpointURL)
        if let deadline = reply.retryDeadline {
            blockedUntil = deadline
            throw RemoteError.rateLimited(until: deadline)
        }
        return reply
    }
    func load(for track: TrackIdentity, allowNetwork: Bool) async -> LyricsResult {
        guard track.duration.isFinite, (0..<86400).contains(track.duration) else { return .message }
        let name = LumaEnvironment.cacheName(track) + ".json"
        if let saved = read(local.appendingPathComponent(name)) ??
            read(local.appendingPathComponent(LumaEnvironment.cacheName(track, legacy: true) + ".json")) {
            return .available(saved)
        }
        guard allowNetwork else { return .message }
        if let cached = downloadedResult(name) { return cached }
        guard !track.id.isEmpty, !track.title.isEmpty, !track.artist.isEmpty, (1...3600).contains(track.duration) else {
            return .message
        }
        let generation = cacheGeneration
        do {
            let waited = try await lookupQueue.acquire()
            defer { lookupQueue.release() }
            try Task.checkCancellation()
            // The preceding request may have finished looking up this same track.
            if waited, let cached = downloadedResult(name) { return cached }
            // Without an album a single hit cannot establish which release it came from.
            if !RecordingMatcher.albumName(track.album).isEmpty {
                let reply = try await request("get", items: [
                    URLQueryItem(name: "track_name", value: track.title), URLQueryItem(name: "artist_name", value: track.artist),
                    URLQueryItem(name: "album_name", value: track.album), URLQueryItem(name: "duration", value: String(Int(track.duration.rounded())))
                ])
                guard reply.status == 200 || reply.status == 404 else { return .retry }
                if reply.status == 200, let record = try? JSONDecoder().decode(RemoteLyrics.self, from: reply.data),
                   record.matches(track) {
                    if record.instrumental == true {
                        rememberMiss(name, generation: generation)
                        return .unavailable
                    }
                    if let payload = payload(record, for: track) {
                        save(payload, name: name, generation: generation)
                        return .available(payload)
                    }
                }
            }
            // A strict search fallback handles collaborative credits and differing album spellings.
            // It never assigns the first search result or fabricates timestamps for plain lyrics.
            let search = try await request("search", items: [
                URLQueryItem(name: "track_name", value: track.title),
                URLQueryItem(name: "artist_name", value: RecordingMatcher.primaryArtist(track.artist))
            ])
            guard search.status == 200 else { return .retry }
            let records = try JSONDecoder().decode([RemoteLyrics].self, from: search.data)
                .filter { $0.matches(track) }
                .sorted { abs(($0.duration ?? 0) - track.duration) < abs(($1.duration ?? 0) - track.duration) }
            if Set(records.map { RecordingMatcher.albumName($0.albumName ?? "") }).count == 1 {
                for record in records {
                    if let payload = payload(record, for: track) {
                        save(payload, name: name, generation: generation)
                        return .available(payload)
                    }
                }
            }
            rememberMiss(name, generation: generation)
            return .unavailable
        } catch RemoteError.rateLimited(let deadline) { return .rateLimited(until: deadline) }
        catch is CancellationError { return .message }
        catch { return .retry }
    }
    private func downloadedResult(_ name: String) -> LyricsResult? {
        if let saved = read(root.appendingPathComponent(name), maxAge: 30 * 86400) { return .available(saved) }
        if let date = misses[name], Date().timeIntervalSince(date) < 600 { return .unavailable }
        return nil
    }
    private func payload(_ record: RemoteLyrics, for track: TrackIdentity) -> LyricsPayload? {
        guard record.instrumental != true else { return nil }
        let lines = LRCParser.parse(record.syncedLyrics ?? "")
        guard let last = lines.last(where: { !$0.text.isEmpty }), last.time <= track.duration + 2.1 else { return nil }
        return LyricsPayload(lines: lines, source: "LRCLIB · sincronización por línea", savedAt: Date(),
                             parserVersion: LRCParser.cacheVersion)
    }
    private func save(_ payload: LyricsPayload, name: String, generation: Int) {
        guard generation == cacheGeneration, !Task.isCancelled else { return }
        if let data = try? JSONEncoder().encode(payload), data.count <= 1_000_000 {
            try? data.write(to: root.appendingPathComponent(name), options: .atomic)
            pruneCache()
        }
    }
    private func rememberMiss(_ name: String, generation: Int) {
        guard generation == cacheGeneration, !Task.isCancelled else { return }
        if misses.count >= 128, let oldest = misses.min(by: { $0.value < $1.value })?.key { misses.removeValue(forKey: oldest) }
        misses[name] = Date()
    }
    private func pruneCache() {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return }
        let files = urls.filter { $0.pathExtension == "json" }.map { url -> (URL, Date, Int) in
            let info = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return (url, info?.contentModificationDate ?? .distantPast, info?.fileSize ?? 0)
        }.sorted { $0.1 > $1.1 }
        var size = 0
        for (index, file) in files.enumerated() {
            size += file.2
            if index >= 128 || size > 16 * 1024 * 1024 { try? FileManager.default.removeItem(at: file.0) }
        }
    }
}
private struct RemoteLyrics: Decodable {
    let trackName: String?
    let artistName: String?
    let albumName: String?
    let duration: Double?
    let instrumental: Bool?
    let syncedLyrics: String?
    func matches(_ track: TrackIdentity) -> Bool {
        RecordingMatcher.matches(track: track, title: trackName ?? "", artist: artistName ?? "",
                                 album: albumName ?? "", duration: duration ?? 0)
    }
}
