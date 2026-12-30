import AppKit
import ImageIO

struct ArtworkPayload: Codable, Sendable {
    let data: Data
    let savedAt: Date
}

actor ArtworkRepository {
    private let root: URL
    private let client: BoundedHTTPClient
    private let lookupQueue = MediaLookupQueue()
    private var lastRequest: TimeInterval = -.infinity
    private var appleBlockedUntil: TimeInterval = 0
    private var spotifyBlockedUntil: TimeInterval = 0
    private var cacheGeneration = 0
    private var catalogMisses: [String: TimeInterval] = [:]

    #if LUMA_QA
    var queuedLookupCount: Int { lookupQueue.waitingCount }
    #endif
    private static let sizePattern = try! NSRegularExpression(pattern: #"/[0-9]+x[0-9]+bb\."#)

    init(root: URL = LumaEnvironment.supportDirectory, client: BoundedHTTPClient = BoundedHTTPClient()) {
        self.root = root.appendingPathComponent("ArtworkCache", isDirectory: true)
        self.client = client
        try? FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        var location = self.root
        var attributes = URLResourceValues(); attributes.isExcludedFromBackup = true
        try? location.setResourceValues(attributes)
    }
    func load(for track: TrackIdentity) async throws -> ArtworkPayload? {
        guard track.duration.isFinite, (0..<86400).contains(track.duration), track.duration > 0,
              !track.id.isEmpty, !track.title.isEmpty, !track.artist.isEmpty else { return nil }
        let name = LumaEnvironment.cacheName(track)
        let file = root.appendingPathComponent(name + ".json")
        if let cached = cachedArtwork(at: file) { return cached }
        if hasRecentMiss(name) { return nil }
        let generation = cacheGeneration
        let waited = try await lookupQueue.acquire()
        defer { lookupQueue.release() }
        try Task.checkCancellation()
        if waited {
            if let cached = cachedArtwork(at: file) { return cached }
            if hasRecentMiss(name) { return nil }
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= appleBlockedUntil else { throw RemoteError.rateLimited(until: appleBlockedUntil) }
        // Apple's documented Search API limit is roughly 20 calls/minute; stay below it.
        let wait = 3.2 - (now - lastRequest)
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        try Task.checkCancellation()
        guard var components = URLComponents(string: "https://itunes.apple.com/search") else { throw RemoteError.invalidURL }
        components.queryItems = [
            URLQueryItem(name: "term", value: track.title + " " + RecordingMatcher.primaryArtist(track.artist)),
            URLQueryItem(name: "media", value: "music"), URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "10"),
            URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "MX")
        ]
        guard let url = components.url else { throw RemoteError.invalidURL }
        lastRequest = ProcessInfo.processInfo.systemUptime
        let reply = try await client.get(url)
        try checkAppleLimit(reply)
        guard reply.status == 200 else { throw RemoteError.unavailable }
        let matches = try JSONDecoder().decode(CatalogResults.self, from: reply.data).results
            .filter {
                RecordingMatcher.matches(track: track, title: $0.trackName ?? "", artist: $0.artistName ?? "",
                                         album: $0.collectionName ?? "", duration: $0.duration) &&
                    $0.artworkUrl100.flatMap(RecordingMatcher.appleArtworkURL) != nil
            }
        guard Set(matches.map { RecordingMatcher.albumName($0.collectionName ?? "") }).count == 1,
              let record = matches.min(by: { abs($0.duration - track.duration) < abs($1.duration - track.duration) }),
              let original = record.artworkUrl100.flatMap(RecordingMatcher.appleArtworkURL) else {
            if generation == cacheGeneration, !Task.isCancelled { rememberMiss(name) }
            return nil
        }
        // The returned URL is the fallback if this image service doesn't accept a larger rendition.
        let sourceURL = original.absoluteString
        let larger = Self.sizePattern.stringByReplacingMatches(
            in: sourceURL, range: NSRange(sourceURL.startIndex..<sourceURL.endIndex, in: sourceURL), withTemplate: "/600x600bb.")
        let imageURL = RecordingMatcher.appleArtworkURL(larger) ?? original
        let image = try await catalogImage(preferred: imageURL, original: original)
        let payload = ArtworkPayload(data: image, savedAt: Date())
        // A request started before clearing can finish for playback without repopulating the cache.
        if generation == cacheGeneration, !Task.isCancelled, let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: file, options: .atomic)
            prune()
        }
        return payload
    }
    private func catalogImage(preferred: URL, original: URL) async throws -> Data {
        for url in preferred == original ? [original] : [preferred, original] {
            let reply = try? await client.get(url, maxBytes: 4_000_000)
            try Task.checkCancellation()
            try checkAppleLimit(reply)
            if let reply, reply.status == 200, Self.isImage(reply.data) { return reply.data }
        }
        throw RemoteError.invalidResponse
    }
    private func hasRecentMiss(_ name: String) -> Bool {
        guard let deadline = catalogMisses[name] else { return false }
        return ProcessInfo.processInfo.systemUptime < deadline
    }
    private func rememberMiss(_ name: String) {
        if catalogMisses.count >= 64, let oldest = catalogMisses.min(by: { $0.value < $1.value })?.key {
            catalogMisses.removeValue(forKey: oldest)
        }
        catalogMisses[name] = ProcessInfo.processInfo.systemUptime + 600
    }
    private func checkAppleLimit(_ reply: HTTPReply?) throws {
        if let deadline = reply?.retryDeadline {
            appleBlockedUntil = deadline
            throw RemoteError.rateLimited(until: deadline)
        }
    }
    private func cachedArtwork(at file: URL) -> ArtworkPayload? {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 6_000_000,
              let data = try? Data(contentsOf: file), let cached = try? JSONDecoder().decode(ArtworkPayload.self, from: data),
              (0..<30 * 86400).contains(Date().timeIntervalSince(cached.savedAt)), Self.isImage(cached.data) else { return nil }
        return cached
    }
    /// Spotify supplies its own artwork URL. Never substitute a different catalog image.
    /// Keep only the current decoded image in the model; Spotify artwork is not persisted here.
    func loadSpotify(_ text: String) async throws -> ArtworkPayload? {
        guard let url = ArtworkURLPolicy.spotify(text) else { return nil }
        try Task.checkCancellation()
        guard ProcessInfo.processInfo.systemUptime >= spotifyBlockedUntil else {
            throw RemoteError.rateLimited(until: spotifyBlockedUntil)
        }
        let result = try await client.get(url, maxBytes: 4_000_000)
        if let deadline = result.retryDeadline {
            spotifyBlockedUntil = max(spotifyBlockedUntil, deadline)
            throw RemoteError.rateLimited(until: spotifyBlockedUntil)
        }
        guard result.status == 200, Self.isImage(result.data) else { throw RemoteError.invalidResponse }
        return ArtworkPayload(data: result.data, savedAt: Date())
    }
    private static func isImage(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= 4_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 32,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) != nil && CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    }
    func clearCache() -> Bool {
        cacheGeneration &+= 1
        catalogMisses.removeAll()
        return LumaEnvironment.removeDownloadedCache(in: root)
    }
    private func prune() {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return }
        let sorted = urls.filter { $0.pathExtension == "json" }.map { url -> (URL, Date, Int) in
            let value = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return (url, value?.contentModificationDate ?? .distantPast, value?.fileSize ?? 0)
        }.sorted { $0.1 > $1.1 }
        var bytes = 0
        for (index, item) in sorted.enumerated() {
            bytes += item.2
            if index >= 64 || bytes > 32 * 1024 * 1024 { try? FileManager.default.removeItem(at: item.0) }
        }
    }
}
private struct CatalogResults: Decodable { let results: [CatalogSong] }
private struct CatalogSong: Decodable {
    let trackName: String?
    let artistName: String?
    let collectionName: String?
    let trackTimeMillis: Double?
    var duration: Double { (trackTimeMillis ?? 0) / 1000 }
    let artworkUrl100: String?
}

/// The same 24 × 24 sample provides the palette and detects old covers even
/// when the Music and Now Playing bridges supply different file encodings.
struct DecodedArtwork {
    let image: NSImage
    let palette: [RGB]
    let sample: [UInt8]

    init?(_ data: Data) {
        guard data.count <= 8 * 1024 * 1024, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 960, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        var pixels = [UInt8](repeating: 0, count: 24 * 24 * 4)
        let colors: [RGB] = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: 24, height: 24, bitsPerComponent: 8, bytesPerRow: 96, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return RGB.neutral }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 24, height: 24))
            let pointer = bytes.bindMemory(to: UInt8.self)
            var bins: [Int: (Double, Double, Double, Int)] = [:]
            for index in stride(from: 0, to: pointer.count, by: 4) {
                let r = Double(pointer[index]) / 255, g = Double(pointer[index + 1]) / 255, b = Double(pointer[index + 2]) / 255
                guard pointer[index + 3] > 200, max(r, max(g, b)) > 0.10, min(r, min(g, b)) < 0.94 else { continue }
                let key = (Int(pointer[index]) / 32) * 64 + (Int(pointer[index + 1]) / 32) * 8 + Int(pointer[index + 2]) / 32
                let old = bins[key] ?? (0, 0, 0, 0); bins[key] = (old.0 + r, old.1 + g, old.2 + b, old.3 + 1)
            }
            var result: [RGB] = []
            for bin in bins.sorted(by: { $0.value.3 == $1.value.3 ? $0.key < $1.key : $0.value.3 > $1.value.3 }) {
                let n = Double(bin.value.3), c = RGB(r: bin.value.0 / n, g: bin.value.1 / n, b: bin.value.2 / n)
                if result.allSatisfy({ abs($0.r - c.r) + abs($0.g - c.g) + abs($0.b - c.b) > 0.30 }) { result.append(c) }
                if result.count == 4 { break }
            }
            guard let first = result.first else { return RGB.neutral }
            while result.count < 4 {
                let k = [0.65, 0.85, 1.15, 0.75][result.count]
                result.append(RGB(r: min(0.88, first.r * k + 0.05), g: min(0.88, first.g * k + 0.05), b: min(0.88, first.b * k + 0.05)))
            }
            return result
        }
        self.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        palette = colors
        sample = pixels
    }
}
