import AppKit
import SwiftUI
import Observation
import IOKit.ps
import IOKit.pwr_mgt
import os

struct RGB: Equatable {
    var r: Double, g: Double, b: Double
    static let neutral = Array(repeating: RGB(r: 0.14, g: 0.14, b: 0.14), count: 4)
    static let dusk = [RGB(r: 0.16, g: 0.10, b: 0.28), RGB(r: 0.55, g: 0.29, b: 0.47), RGB(r: 0.93, g: 0.49, b: 0.32), RGB(r: 0.27, g: 0.39, b: 0.55)]
}
enum LayoutMode: String, CaseIterable, Identifiable {
    case editorial = "Editorial", listening = "Escucha", clock = "Reloj"
    var id: String { rawValue }
    var displayName: String { self == .editorial ? "Reloj + música" : (self == .listening ? "Música" : "Reloj") }
    var symbol: String { switch self { case .editorial: return "rectangle.split.2x1"; case .listening: return "music.note"; case .clock: return "clock" } }
}

@MainActor @Observable
final class StandbyModel {
    static let shared = StandbyModel()
    var track = TrackIdentity.empty {
        didSet { if track != oldValue { recordingSession = UUID().uuidString } }
    }
    @ObservationIgnored private(set) var recordingSession = UUID().uuidString
    var anchor = PlaybackAnchor() {
        didSet {
            if anchor.playing != oldValue.playing { playbackIsPlaying = anchor.playing }
        }
    }
    private(set) var playbackIsPlaying = false
    var artwork: NSImage?
    // A transition is display-only. The widget, cache and player must never
    // treat the preceding cover as a verified image of the incoming track.
    private(set) var outgoingCover: NSImage?
    var displayedCover: NSImage? { artwork ?? outgoingCover }
    private(set) var waitingForCoverPair = false
    private var hadLyricsColumn = false
    var showsLyricsColumn: Bool {
        visibleLyrics || (musicShowsLyrics && hadLyricsColumn && lyricsAvailability == .loading)
    }
    var artworkStatus = ""
    private(set) var cacheClearStatus = ""
    private(set) var isClearingDownloadCache = false
    var palette = RGB.neutral
    var lines: [LyricLine] = []
    var activeLine: Int?
    var lyricSource = ""
    var lyricsAvailability: LyricsAvailability = .idle
    var toastMessage: String?
    var activePlayer: PlayerSource = .music
    private var playerSelections = SurfacePlaybackPreferences(defaults: LumaEnvironment.preferences)
    private(set) var playbackSurface: PlaybackSurface = .notch
    @ObservationIgnored private var lastSurfacePlayers: [PlaybackSurface: PlayerSource] = [:]
    /// Existing settings bind to Standby only. The notch has a separate persisted key.
    var playerPreference: PlayerPreference {
        get { playerSelections.standby }
        set { setPlayerPreference(newValue, for: .standby) }
    }
    var notchPlayerPreference: PlayerPreference {
        get { playerSelections.notch }
        set { setPlayerPreference(newValue, for: .notch) }
    }
    var effectivePlayerPreference: PlayerPreference { playerSelections.preference(for: playbackSurface) }
    private func setPlayerPreference(_ value: PlayerPreference, for surface: PlaybackSurface) {
        guard playerSelections.preference(for: surface) != value else { return }
        playerSelections.set(value, for: surface, defaults: prefs)
        guard started, playbackSurface == surface else { return }
        invalidatePlaybackRequests(); clearTrack()
        activePlayer = value.source ?? lastSurfacePlayers[surface] ?? .music
        connectMusic()
    }
    /// Returns whether the new surface requires a different playback session.
    private func updatePlaybackSurface() -> Bool {
        let next: PlaybackSurface = isVisible ? .standby : .notch
        guard next != playbackSurface else { return false }
        lastSurfacePlayers[playbackSurface] = activePlayer
        let previousPreference = effectivePlayerPreference
        playbackSurface = next
        guard !demoMode else { return false }
        let nextConnected = prefs.bool(forKey: next.enabledKey)
        if connected && nextConnected && previousPreference == effectivePlayerPreference { return false }
        invalidatePlaybackRequests()
        // Standby can be pinned to the same player that Automatic just picked.
        // Keep its verified presentation until the new reader confirms the item.
        let canContinue = connected && nextConnected && hasTrack && activePlayer != .system &&
            (effectivePlayerPreference.source == nil || effectivePlayerPreference.source == activePlayer)
        if !canContinue {
            clearTrack()
            activePlayer = effectivePlayerPreference.source ?? lastSurfacePlayers[next] ?? .music
        }
        connected = nextConnected
        connectionStatus = connected ? "Actualizando reproductor de " + next.title + "…" : "Conecta el reproductor de " + next.title
        return true
    }
    var notchEnabled = true {
        didSet { prefs.set(notchEnabled, forKey: "notchEnabled"); notch?.reconcile() }
    }
    private(set) var nativeWidgetInUse = false
    var systemProhibitsSkip = false
    func setNativeWidgetPresence(_ present: Bool) {
        guard nativeWidgetInUse != present else { return }
        nativeWidgetInUse = present
        if started { policyChanged() }
    }
    private(set) var activeSystemBundleID = ""
    @ObservationIgnored private var systemArtworkData: Data?
    @ObservationIgnored private var systemArtworkOrigin = ArtworkOrigin<Data>()
    @ObservationIgnored private var spotifyArtworkOrigin = ArtworkOrigin<String>()
    @ObservationIgnored private var appliedSystemArtwork: Data?
    @ObservationIgnored private var musicPixels = ArtworkOrigin<[UInt8]>()
    private enum ArtworkSource {
        case player(Data), music, spotify(String), catalog

        var status: String {
            switch self {
            case .player: return "Portada del reproductor"
            case .music: return "Portada de Música"
            case .spotify: return "Portada de Spotify"
            case .catalog: return "Portada · catálogo Apple"
            }
        }
    }
    @ObservationIgnored private var retainedArtwork: (track: TrackIdentity, cover: DecodedArtwork, source: ArtworkSource)?
    var notchVisible = false
    var notchMusicVisible = false {
        didSet {
            guard oldValue != notchMusicVisible else { return }
            updateLyricsVisibility()
            if notchMusicVisible, playbackSurface == .notch, !recovery.waiting,
               ProcessInfo.processInfo.systemUptime - lastPlaybackReadStartedAt >= 1 {
                readMusic()
            }
        }
    }
    @ObservationIgnored private var playerArtworkURL = ""
    var meshTheme: MeshTheme = .aurora {
        didSet { prefs.set(meshTheme.rawValue, forKey: "meshTheme") }
    }
    var hasLyrics: Bool { hasTrack && !lines.isEmpty }
    var visibleLyrics: Bool { musicShowsLyrics && hasLyrics }
    private var standbyCanShowLyrics: Bool { isVisible && layout != .clock }
    private var notchCanShowLyrics: Bool { notchVisible && notchMusicVisible }
    var lyricsLookupVisible: Bool { (standbyCanShowLyrics || notchCanShowLyrics) && !sessionSuspended }
    private var lyricsSurfaceVisible: Bool { ((standbyCanShowLyrics && visibleLyrics) || notchCanShowLyrics) && !sessionSuspended }
    var currentLyricText: String? {
        guard !isResynchronizing, let activeLine, lines.indices.contains(activeLine) else { return nil }
        let text = lines[activeLine].text
        return text.isEmpty ? nil : text
    }
    var needsPlayback: Bool { (isVisible || notchVisible || nativeWidgetInUse) && !sessionSuspended }
    var connectionStatus = "Conecta Música de este Mac"
    var connected = false
    var demoMode = false
    var isVisible = false
    var onBattery = false
    var lowPower = false
    var hot = false
    var reduceMotion = false
    var reduceTransparency = false
    @ObservationIgnored private var suspensionSources: Set<SessionSuspension> = []
    @ObservationIgnored let sessionSuspensionGeneration = OSAllocatedUnfairLock(initialState: 0)
    private(set) var sessionSuspended = false {
        didSet {
            guard oldValue != sessionSuspended else { return }
            sessionSuspensionGeneration.withLock { $0 += 1 }
            if started { policyChanged() }
        }
    }
    private(set) var playbackReadMilliseconds: Int?
    var settingsOpen = false
    var settingsSection: SettingsSection = .typography
    var isResynchronizing = true {
        didSet {
            if isResynchronizing {
                stopLyricsUpdates()
                cancelPendingArtwork()
            }
        }
    }
    var automaticActivationStatus = "En espera"
    var automaticActivationPause: IdleActivationPause?
    var isAutomaticActivationPaused: Bool { automaticActivationPause?.remainingSeconds() != nil }
    var shuffleEnabled = false
    var repeatMode = 0
    var playbackOptionsAvailable = false
    var musicShowsLyrics = false {
        didSet { prefs.set(musicShowsLyrics, forKey: "musicShowsLyrics"); updateLyricsVisibility() }
    }
    var clockTypeface: AmbientTypeface = .editorial {
        didSet { prefs.set(clockTypeface.rawValue, forKey: "clockTypeface") }
    }
    var clockWeight: ClockWeight = .ultraLight {
        didSet { prefs.set(clockWeight.rawValue, forKey: "clockWeight") }
    }
    var contentTypeface: AmbientTypeface = .modern {
        didSet { prefs.set(contentTypeface.rawValue, forKey: "contentTypeface") }
    }
    var lyricTypefaceOverride: AmbientTypeface? {
        didSet { prefs.set(lyricTypefaceOverride?.rawValue, forKey: "lyricTypeface") }
    }
    var lyricTypeface: AmbientTypeface { lyricTypefaceOverride ?? contentTypeface }
    var lyricSizePercent = LyricTypography.defaultSize {
        didSet {
            let value = SafePreference.number(lyricSizePercent, range: LyricTypography.sizeRange, fallback: LyricTypography.defaultSize)
            if !lyricSizePercent.isFinite || lyricSizePercent != value { lyricSizePercent = value; return }
            prefs.set(value, forKey: "lyricSizePercent")
        }
    }
    var avoidMedia = true {
        didSet { prefs.set(avoidMedia, forKey: "avoidMedia"); runtime?.rescheduleIdle() }
    }
    var protectBrowsers = true {
        didSet { prefs.set(protectBrowsers, forKey: "protectBrowsers"); runtime?.rescheduleIdle() }
    }
    var automaticSession = false
    var phraseIndex = 0
    var currentPhrase: String { MotivationalPhrases.all[phraseIndex] }
    var meshPalette: [RGB] {
        guard meshFollowsMusic, hasTrack || layout == .listening else { return meshTheme.palette }
        return displayedCover == nil ? RGB.neutral : palette
    }
    var layout: LayoutMode = .editorial {
        didSet { prefs.set(layout.rawValue, forKey: "layout"); runtime?.refreshPhrases(); updateLyricsVisibility() }
    }
    var energyMode: EnergyMode = .adaptive {
        didSet { prefs.set(energyMode.rawValue, forKey: "energyMode"); policyChanged() }
    }
    var automaticLyrics = true {
        didSet {
            guard oldValue != automaticLyrics else { return }
            prefs.set(automaticLyrics, forKey: "automaticLyrics")
            guard !demoMode else { return }
            stopLyricsUpdates()
            lines = []; activeLine = nil; lyricSource = ""
            lyricsRetryAt = 0
            lyricsAvailability = automaticLyrics ? .idle : .disabled
            fetchLyrics()
        }
    }
    var automaticArtwork = true {
        didSet {
            prefs.set(automaticArtwork, forKey: "automaticArtwork")
            guard oldValue != automaticArtwork, activePlayer == .music else { return }
            artworkTask?.cancel(); artworkTask = nil
            if artwork == nil { fetchArtwork() }
        }
    }
    var meshFollowsMusic = true {
        didSet { prefs.set(meshFollowsMusic, forKey: "meshFollowsMusic") }
    }
    var idleEnabled = true {
        didSet { prefs.set(idleEnabled, forKey: "idleEnabled"); runtime?.rescheduleIdle() }
    }
    var idleMinutes = 5.0 {
        didSet {
            let value = SafePreference.number(idleMinutes, range: 1...120, fallback: 5)
            if !idleMinutes.isFinite || idleMinutes != value { idleMinutes = value; return }
            prefs.set(value, forKey: "idleMinutes"); runtime?.rescheduleIdle()
        }
    }
    var showPhrases = true {
        didSet { prefs.set(showPhrases, forKey: "showPhrases"); runtime?.refreshPhrases() }
    }
    var phraseInterval = 60.0 {
        didSet {
            let value = SafePreference.number(phraseInterval, range: 15...600, fallback: 60)
            if !phraseInterval.isFinite || phraseInterval != value { phraseInterval = value; return }
            prefs.set(value, forKey: "phraseInterval"); runtime?.refreshPhrases()
        }
    }
    var keepAwake = false {
        didSet { prefs.set(keepAwake, forKey: "keepAwake"); updateDisplayAssertion() }
    }
    var twentyFourHour = true {
        didSet { prefs.set(twentyFourHour, forKey: "twentyFourHour") }
    }
    var lyricOffset = 0.0 {
        didSet {
            let value = SafePreference.number(lyricOffset, range: -2...2, fallback: 0)
            if !lyricOffset.isFinite || lyricOffset != value { lyricOffset = value; return }
            prefs.set(value, forKey: "lyricOffset"); updateCue()
        }
    }
    var appearance = "Oscuro" {
        didSet { prefs.set(appearance, forKey: "appearance"); runtime?.applyAppearance() }
    }
    @ObservationIgnored private let prefs = LumaEnvironment.preferences
    @ObservationIgnored private let musicQueue = DispatchQueue(label: "com.kaizentrick.luma.music", qos: .userInitiated)
    @ObservationIgnored private let repository = LyricsRepository()
    @ObservationIgnored private let playerRouter: PlayerRouter
    @ObservationIgnored private let allowsPlaybackReads: Bool
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private let artworkQueue = DispatchQueue(label: "com.kaizentrick.luma.artwork", qos: .utility)
    @ObservationIgnored private var recovery = PlaybackRecovery()
    @ObservationIgnored private let artworkRepository: ArtworkRepository
    @ObservationIgnored private var pollTimer: Timer?
    @ObservationIgnored private var scheduledPollInterval = 0.0
    @ObservationIgnored private var cueTimer: Timer?
    @ObservationIgnored private var cueDeadline: TimeInterval?
    #if LUMA_QA
    var scheduledLyricCue: Timer? { cueTimer }
    #endif
    @ObservationIgnored private var lyricsTask: Task<Void, Never>?
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var coverHandoffTask: Task<Void, Never>?
    @ObservationIgnored private var notificationTokens: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var powerSource: CFRunLoopSource?
    @ObservationIgnored private let playbackGeneration = OSAllocatedUnfairLock(initialState: 0)
    private var generation: Int { playbackGeneration.withLock { $0 } }
    private func invalidatePlaybackRequests() { playbackGeneration.withLock { $0 += 1 } }
    @ObservationIgnored private var lastAppliedSnapshotSequence: UInt64 = 0
    @ObservationIgnored private var lastPlaybackDemand = false
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var lastPlaybackReadStartedAt = -Double.infinity
    @ObservationIgnored private var pendingMusicHint = false
    @ObservationIgnored private var musicHintTimer: Timer?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var lyricsRetryAt = 0.0
    @ObservationIgnored private var artworkRetryAt = 0.0
    @ObservationIgnored private var appleArtworkRetryAt = 0.0
    @ObservationIgnored private var assertion: IOPMAssertionID = 0
    @ObservationIgnored private var hasAssertion = false
    @ObservationIgnored weak var mainWindow: NSWindow?
    @ObservationIgnored weak var runtime: AmbientRuntime?
    @ObservationIgnored weak var notch: NotchController?

    var policy: RenderPolicy {
        RenderPolicy(visible: isVisible && !sessionSuspended, onBattery: onBattery, lowPower: lowPower, hot: hot, reduceMotion: reduceMotion, mode: energyMode)
    }
    var energyLabel: String {
        if !isVisible || sessionSuspended { return "En espera" }
        if lowPower || hot || energyMode == .saver { return "Ahorro activo" }
        if onBattery && policy.framesPerSecond == 0 { return "Batería · fondo estático" }
        return onBattery ? "Batería · malla suave" : "Con corriente · malla fluida"
    }
    var hasTrack: Bool { !track.id.isEmpty }
    var canSkip: Bool { hasTrack && !systemProhibitsSkip }
    var canSeek: Bool { canSkip && anchor.duration > 0 && !isResynchronizing && !sessionSuspended }

    func lyricSeekPosition(at index: Int) -> TimeInterval? {
        guard canSeek, lines.indices.contains(index) else { return nil }
        let position = lines[index].time - lyricOffset
        guard position.isFinite, position <= anchor.duration else { return nil }
        return max(0, position)
    }
    func seekToLyric(_ line: LyricLine, at index: Int, on recording: TrackIdentity) {
        guard track == recording, let position = lyricSeekPosition(at: index), lines[index] == line else { return }
        control("seek", position: position)
    }
    var preferredScheme: ColorScheme? { appearance == "Sistema" ? nil : (appearance == "Claro" ? .light : .dark) }
    var effectiveAwake: Bool { keepAwake && isVisible && !sessionSuspended && !onBattery && !lowPower && !hot }

    init(artworkRepository: ArtworkRepository = ArtworkRepository(), playerRouter: PlayerRouter? = nil) {
        self.artworkRepository = artworkRepository
        self.playerRouter = playerRouter ?? PlayerRouter()
        allowsPlaybackReads = !LumaEnvironment.isTesting || playerRouter != nil
        let defaults = LumaEnvironment.preferences
        defaults.register(defaults: ["twentyFourHour": true, "energyMode": "Automático", "appearance": "Oscuro", "automaticArtwork": true,
                                     "meshFollowsMusic": true, "idleEnabled": true, "idleMinutes": 5.0, "showPhrases": true, "phraseInterval": 60.0, "avoidMedia": true, "protectBrowsers": true, "notchEnabled": true])
        // One-time migration implements the requested automatic recovery; subsequent opt-outs persist.
        if defaults.integer(forKey: "settingsSchema") < 2 {
            defaults.set(true, forKey: "automaticLyrics")
            defaults.set(true, forKey: "automaticArtwork")
            defaults.set(2, forKey: "settingsSchema")
        }
        notchEnabled = defaults.bool(forKey: "notchEnabled")
        meshTheme = MeshTheme(rawValue: defaults.string(forKey: "meshTheme") ?? "") ?? .aurora
        automaticLyrics = defaults.bool(forKey: "automaticLyrics")
        automaticArtwork = defaults.bool(forKey: "automaticArtwork")
        meshFollowsMusic = defaults.bool(forKey: "meshFollowsMusic")
        idleEnabled = defaults.bool(forKey: "idleEnabled")
        idleMinutes = SafePreference.number(defaults.double(forKey: "idleMinutes"), range: 1...120, fallback: 5)
        avoidMedia = defaults.bool(forKey: "avoidMedia")
        protectBrowsers = defaults.bool(forKey: "protectBrowsers")
        musicShowsLyrics = defaults.bool(forKey: "musicShowsLyrics")
        clockTypeface = AmbientTypeface(rawValue: defaults.string(forKey: "clockTypeface") ?? "") ?? .editorial
        clockWeight = ClockWeight(rawValue: defaults.string(forKey: "clockWeight") ?? "") ?? .ultraLight
        contentTypeface = AmbientTypeface(rawValue: defaults.string(forKey: "contentTypeface") ?? "") ?? .modern
        if let name = defaults.string(forKey: "lyricTypeface"), let typeface = AmbientTypeface(rawValue: name), typeface.installed {
            lyricTypefaceOverride = typeface
        }
        lyricSizePercent = SafePreference.number(defaults.object(forKey: "lyricSizePercent") as? Double ?? LyricTypography.defaultSize,
                                                 range: LyricTypography.sizeRange, fallback: LyricTypography.defaultSize)
        showPhrases = defaults.bool(forKey: "showPhrases")
        phraseInterval = SafePreference.number(defaults.double(forKey: "phraseInterval"), range: 15...600, fallback: 60)
        keepAwake = defaults.bool(forKey: "keepAwake")
        twentyFourHour = defaults.bool(forKey: "twentyFourHour")
        lyricOffset = SafePreference.number(defaults.double(forKey: "lyricOffset"), range: -2...2, fallback: 0)
        energyMode = EnergyMode(rawValue: defaults.string(forKey: "energyMode") ?? "") ?? .adaptive
        layout = LayoutMode(rawValue: defaults.string(forKey: "layout") ?? "") ?? .editorial
        appearance = defaults.string(forKey: "appearance") ?? "Oscuro"
    }
    func start(initialSuspensions: Set<SessionSuspension>) {
        guard !started else { return }
        suspensionSources = initialSuspensions
        sessionSuspended = !initialSuspensions.isEmpty
        started = true
        installObservers(); refreshPower()
        if ProcessInfo.processInfo.arguments.contains("--demo") || LumaEnvironment.isTesting { useDemo() }
        else if prefs.bool(forKey: playbackSurface.enabledKey) { connectMusic() }
    }
    func attach(window: NSWindow) {
        guard mainWindow !== window else { return }
        mainWindow = window
        window.identifier = NSUserInterfaceItemIdentifier("oruvi.presentation")
        window.title = "Oruvi"
        window.isMovableByWindowBackground = false
        refreshVisibility()
    }
    func refreshVisibility() {
        let visible = (mainWindow?.isVisible ?? false) && (mainWindow?.occlusionState.contains(.visible) ?? false) && !(mainWindow?.isMiniaturized ?? false) && !NSApp.isHidden && !sessionSuspended
        guard visible != isVisible else { return }
        isVisible = visible
        if visible { notch?.hideForPresentation() } else { notch?.reconcile() }
        policyChanged()
    }
    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in action() }
        notificationTokens.append((center, token))
    }
    private func installObservers() {
        let workspace = NSWorkspace.shared.notificationCenter, standard = NotificationCenter.default
        observe(standard, .oruviSystemMediaChanged) { [weak self] in
            guard self?.effectivePlayerPreference == .automatic else { return }
            self?.playbackHint()
        }
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification, NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
            observe(standard, name) { [weak self] in self?.refreshVisibility() }
        }
        for (source, sleep, wake) in [
            (SessionSuspension.system, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
            (SessionSuspension.display, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification),
            (SessionSuspension.inactive, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification)
        ] {
            observe(workspace, sleep) { [weak self] in self?.setSuspended(true, source: source) }
            observe(workspace, wake) { [weak self] in self?.setSuspended(false, source: source) }
        }
        // Best-effort lock hints, in addition to public workspace notifications.
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { [weak self] in self?.setSuspended(true, source: .locked) }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { [weak self] in self?.setSuspended(false, source: .locked) }
        observe(workspace, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification) { [weak self] in self?.refreshPower() }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let token = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      let bundleID = app.bundleIdentifier else { return }
                MainActor.assumeIsolated { self?.nativePlayerLifecycleChanged(bundleID) }
            }
            notificationTokens.append((workspace, token))
        }
        observe(standard, .NSProcessInfoPowerStateDidChange) { [weak self] in self?.refreshPower() }
        observe(standard, ProcessInfo.thermalStateDidChangeNotification) { [weak self] in self?.refreshPower() }
        for name in ["com.apple.Music.playerInfo", "com.apple.iTunes.playerInfo", "com.spotify.client.PlaybackStateChanged"] {
            let source: PlayerSource = name.hasPrefix("com.spotify.") ? .spotify : .music
            observe(distributed, Notification.Name(name)) { [weak self] in
                if let selected = self?.effectivePlayerPreference.source, selected != source { return }
                self?.playbackHint()
            }
        }
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let model = Unmanaged<StandbyModel>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { model.refreshPower() }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue() {
            powerSource = source; CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }
    // Sample at the trailing edge of a short burst, including the last change.
    // Never read metadata from an untrusted distributed notification.
    private func playbackHint() {
        guard connected, needsPlayback, !demoMode, allowsPlaybackReads else { return }
        if reading { pendingMusicHint = true; return }
        guard musicHintTimer == nil else { return }
        let timer = Timer(timeInterval: 0.10, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.musicHintTimer = nil
                self?.readMusic()
            }
        }
        musicHintTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    func setSuspended(_ suspended: Bool, source: SessionSuspension) {
        if suspended { suspensionSources.insert(source) } else { suspensionSources.remove(source) }
        // Wake, unlock and session activation can arrive in any order.
        let blocked = !suspensionSources.isEmpty
        guard blocked != sessionSuspended else { return }
        sessionSuspended = blocked
        if blocked {
            endCoverHandoff()
            if let runtime { runtime.dismiss() } else { notch?.reconcile() }
        } else {
            refreshPower()
            runtime?.didWake()
            notch?.reconcileNextTurn()
        }
        refreshVisibility()
    }
    private func nativePlayerLifecycleChanged(_ bundleID: String) {
        guard let source = PlayerSource(rawValue: bundleID), source != .system,
              connected, needsPlayback, !demoMode else { return }
        if let explicit = effectivePlayerPreference.source, explicit != source { return }
        // Discard any queued sample from before the process started or stopped.
        invalidatePlaybackRequests()
        musicQueue.async { [playerRouter] in playerRouter.playerRestarted(source) }
        if reading { pendingMusicHint = true } else { readMusic() }
    }
    func refreshPower() {
        var battery = false
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for item in list {
                if let description = IOPSGetPowerSourceDescription(blob, item)?.takeUnretainedValue() as? [String: Any],
                   let state = description[kIOPSPowerSourceStateKey] as? String, state == kIOPSBatteryPowerValue { battery = true }
            }
        }
        onBattery = battery; lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        hot = ProcessInfo.processInfo.thermalState == .serious || ProcessInfo.processInfo.thermalState == .critical
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        policyChanged()
    }
    private func policyChanged() {
        let previousSurface = playbackSurface
        let sessionChanged = updatePlaybackSurface()
        let previousDemand = lastPlaybackDemand
        let demand = needsPlayback
        lastPlaybackDemand = demand
        updateDisplayAssertion()

        guard previousSurface != playbackSurface || previousDemand != demand else {
            if pollTimer != nil && scheduledPollInterval != playbackPollInterval { schedulePoll() }
            return
        }
        runtime?.refreshPhrases()
        if demand && connected && !demoMode {
            if previousDemand && !sessionChanged {
                updateLyricsVisibility()
                readMusic()
            } else {
                refreshPlayback()
            }
        } else {
            suspendPlaybackSampling()
            if demoMode { updateCue() }
        }
        if !lyricsLookupVisible { stopLyricsUpdates() }
        if !demand { cancelPendingArtwork() }
    }
    private func suspendPlaybackSampling() {
        SystemMediaBridge.shared.setEnabled(false)
        invalidatePlaybackRequests()
        playbackReadMilliseconds = nil
        pendingMusicHint = false
        musicHintTimer?.invalidate(); musicHintTimer = nil
        pollTimer?.invalidate(); pollTimer = nil
    }
    private func updateDisplayAssertion() {
        if effectiveAwake && !hasAssertion {
            hasAssertion = IOPMAssertionCreateWithName(kIOPMAssertionTypeNoDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Oruvi: pantalla ambiental con corriente" as CFString, &assertion) == kIOReturnSuccess
        } else if !effectiveAwake && hasAssertion { IOPMAssertionRelease(assertion); hasAssertion = false }
    }
    /// A new session, wake or explicit reconnect requests fresh metadata and position.
    func refreshPlayback(retryingAutomation: Bool = false) {
        guard preparePlaybackRefresh() else { return }
        if retryingAutomation { musicQueue.async { [playerRouter] in playerRouter.retryAutomation() } }
        if reading { pendingMusicHint = true } else { readMusic() }
    }
    private func preparePlaybackRefresh(restartingSystem: Bool = false) -> Bool {
        guard connected, !demoMode, needsPlayback else { return false }
        SystemMediaBridge.shared.setEnabled(!LumaEnvironment.isTesting && effectivePlayerPreference == .automatic,
                                            restarting: restartingSystem)
        invalidatePlaybackRequests()
        lyricsRetryAt = 0; artworkRetryAt = 0; appleArtworkRetryAt = 0
        playbackReadMilliseconds = nil
        recovery.invalidate(); isResynchronizing = true
        cancelCueTimer()
        return true
    }
    func connectMusic() {
        connectMusic(readImmediately: true)
    }
    private func connectMusic(readImmediately: Bool) {
        demoMode = false; connected = true
        prefs.set(true, forKey: playbackSurface.enabledKey)
        connectionStatus = "Conectando reproductor…"
        musicQueue.async { [playerRouter] in playerRouter.reset() }
        guard preparePlaybackRefresh(restartingSystem: true), readImmediately else { return }
        if reading { pendingMusicHint = true } else { readMusic() }
    }
    func disconnectMusic() {
        suspendPlaybackSampling()
        connected = false; demoMode = false
        prefs.set(false, forKey: playbackSurface.enabledKey)
        retainedArtwork = nil
        systemArtworkOrigin = ArtworkOrigin()
        spotifyArtworkOrigin = ArtworkOrigin()
        musicPixels = ArtworkOrigin()
        clearTrack(); isResynchronizing = false; connectionStatus = "Música desconectada"
    }
    private func clearTrack() {
        lyricsTask?.cancel(); lyricsTask = nil; artworkTask?.cancel(); artworkTask = nil
        endCoverHandoff()
        hadLyricsColumn = false
        track = .empty; anchor = PlaybackAnchor(); artwork = nil; palette = RGB.neutral
        playbackReadMilliseconds = nil
        playerArtworkURL = ""; activeSystemBundleID = ""; systemArtworkData = nil; systemProhibitsSkip = false
        appliedSystemArtwork = nil
        lyricsAvailability = .idle; toastMessage = nil
        lyricsRetryAt = 0; artworkRetryAt = 0; appleArtworkRetryAt = 0
        lines = []; activeLine = nil; lyricSource = ""; artworkStatus = ""
        playbackOptionsAvailable = false; shuffleEnabled = false; repeatMode = 0
        cancelCueTimer()
    }
    private func readMusic(followUp: Bool = false) {
        guard allowsPlaybackReads, connected, needsPlayback, !reading, !demoMode else { return }
        musicHintTimer?.invalidate(); musicHintTimer = nil
        lastPlaybackReadStartedAt = ProcessInfo.processInfo.systemUptime
        reading = true; pollTimer?.invalidate(); pollTimer = nil
        let session = generation, preference = effectivePlayerPreference, preferred = activePlayer
        musicQueue.async { [weak self, playerRouter, playbackGeneration] in
            let snapshot = playbackGeneration.withLock { $0 == session }
                ? playerRouter.snapshot(preference: preference, preferred: preferred) : nil
            DispatchQueue.main.async {
                guard let self else { return }; self.reading = false
                let pending = self.pendingMusicHint
                self.pendingMusicHint = false
                // Superseded reads should not start a download. Under a continuous
                // stream of changes, allow one follow-up to make forward progress.
                if let snapshot, session == self.generation, self.connected, self.needsPlayback, !pending || followUp {
                    self.apply(snapshot)
                }
                if pending { self.readMusic(followUp: !followUp) } else { self.schedulePoll() }
            }
        }
    }
    @discardableResult func apply(_ snapshot: [String: Any]) -> String {
        if let sequence = snapshot["playbackSequence"] as? UInt64 {
            guard sequence > lastAppliedSnapshotSequence else {
                return isResynchronizing ? "Sincronizando canción…" : ""
            }
            lastAppliedSnapshotSequence = sequence
        }
        let status = snapshot["status"] as? String ?? "error"
        if status != "ok" { playbackReadMilliseconds = nil }
        if status == "denied" {
            // A denied provider suspends this surface, not the independent preference
            // or opt-in of the other surface. Only Disconnect persists an opt-out.
            connected = false
            suspendPlaybackSampling()
            clearTrack(); isResynchronizing = false
            connectionStatus = snapshot["message"] as? String ?? "Permiso de Automatización requerido."
            return connectionStatus
        }
        if status == "stopped" || status == "notRunning" {
            let now = ProcessInfo.processInfo.systemUptime
            let switchingMusic = activePlayer == .music && playbackIsPlaying
            if hasTrack, status == "stopped" || switchingMusic,
               !recovery.observeStopped(at: now, minimumDuration: switchingMusic ? 1.2 : 0) {
                isResynchronizing = true
                connectionStatus = "Sincronizando canción…"
                updateCue()
                return connectionStatus
            }
            clearTrack(); recovery.succeed(at: now); isResynchronizing = false
            if status == "notRunning" {
                connectionStatus = effectivePlayerPreference.source.map { "Abre " + $0.name + " en este Mac" }
                    ?? "Reproduce contenido compatible con Ahora suena en este Mac"
            } else {
                connectionStatus = "Elige una canción en tu reproductor"
            }
            return connectionStatus
        }
        guard status == "ok" else {
            // A brief timeout can keep a recently confirmed cue visible. Only a
            // valid sample can confirm the recording again after a transition.
            recovery.fail()
            let age = ProcessInfo.processInfo.systemUptime - (recovery.lastSuccess ?? -.greatestFiniteMagnitude)
            if status == "transition" || age > 3 || !hasTrack { isResynchronizing = true }
            connectionStatus = snapshot["message"] as? String ?? "Actualizando canción…"
            updateCue()
            return connectionStatus
        }
        guard let sample = PlaybackSample(snapshot), let source = PlayerSource(rawValue: sample.track.sourceID) else {
            playbackReadMilliseconds = nil
            recovery.fail(); isResynchronizing = true
            connectionStatus = "Sincronizando canción…"
            return connectionStatus
        }
        let next = sample.track
        let changed = !PlaybackRecovery.sameRecording(track, next)
        // Never clear a valid song for a corrupt/incomplete playback sample.
        if activePlayer != source { activePlayer = source }
        if lastSurfacePlayers[playbackSurface] != source { lastSurfacePlayers[playbackSurface] = source }
        if changed {
            lyricsTask?.cancel(); lyricsTask = nil; artworkTask?.cancel(); artworkTask = nil
            lyricsRetryAt = 0; artworkRetryAt = 0; appleArtworkRetryAt = 0
            let samePlayer = hasTrack && track.sourceID == next.sourceID && source != .system
            let previousCover = samePlayer ? displayedCover : nil
            hadLyricsColumn = samePlayer && showsLyricsColumn
            endCoverHandoff()
            track = next; artwork = nil
            appliedSystemArtwork = nil
            lyricsAvailability = .idle
            artworkStatus = ""
            if let retainedArtwork, PlaybackRecovery.sameRecording(retainedArtwork.track, next) {
                artwork = retainedArtwork.cover.image
                artworkStatus = retainedArtwork.source.status
                if case .player(let data) = retainedArtwork.source { appliedSystemArtwork = data }
                setPalette(retainedArtwork.cover.palette)
            } else if let previousCover {
                beginCoverHandoff(previousCover)
            } else {
                setPalette(RGB.neutral)
            }
            lines = []; activeLine = nil; lyricSource = ""
            playbackOptionsAvailable = false; shuffleEnabled = false; repeatMode = 0
        }
        activeSystemBundleID = snapshot["systemBundleID"] as? String ?? ""
        systemProhibitsSkip = source == .system && ((snapshot["systemProhibitsSkip"] as? NSNumber)?.boolValue ?? false)
        let nextSystemArtwork = systemArtworkOrigin.accept(snapshot["systemArtwork"] as? Data, for: track)
        let newSystemArtwork = nextSystemArtwork.map { $0 != systemArtworkData } ?? false
        if changed { playerArtworkURL = "" }
        var newArtworkURL = false
        if source == .spotify, let url = snapshot["artworkURL"] as? String, url != playerArtworkURL,
           ArtworkURLPolicy.spotify(url) != nil, spotifyArtworkOrigin.accept(url, for: track) != nil {
            playerArtworkURL = url
            newArtworkURL = true
        }
        if newSystemArtwork || (newArtworkURL && needsSpotifyCover) {
            cancelPendingArtwork()
            artworkRetryAt = 0
        }
        if changed || nextSystemArtwork != nil { systemArtworkData = nextSystemArtwork }
        if let shuffle = snapshot["shuffle"] as? NSNumber, let repeated = snapshot["repeatMode"] as? NSNumber {
            shuffleEnabled = shuffle.boolValue; repeatMode = min(2, max(0, repeated.intValue)); playbackOptionsAvailable = true
        }
        let adjusted = changed ? sample.position : PlaybackRecovery.reconciledPosition(sample.position, sampleUptime: sample.uptime,
                                                                                        previous: anchor, playing: sample.playing)
        let reportedRate = (snapshot["playbackRate"] as? NSNumber)?.doubleValue ?? 1
        let rate = SafePreference.number(reportedRate, range: 0...16, fallback: 1)
        // Keep TrackIdentity stable for lyrics and artwork, but use the newest duration for transport.
        if changed || anchor.playing != sample.playing || anchor.rate != rate || anchor.duration != next.duration ||
            adjusted != anchor.value(at: sample.uptime) {
            anchor = PlaybackAnchor(position: adjusted, uptime: sample.uptime, duration: next.duration, playing: sample.playing, rate: rate)
        }
        recovery.succeed(at: sample.uptime)
        if source == .music && sample.playing {
            recovery.observeMusicClock(at: sample.uptime, position: sample.position, changed: changed)
        }
        if isResynchronizing { isResynchronizing = false }
        let readDuration = (snapshot["playbackReadDuration"] as? NSNumber)?.doubleValue
        let milliseconds = readDuration.flatMap { $0 >= 0 ? Int(exactly: ($0 * 1000).rounded()) : nil }
        if playbackReadMilliseconds != milliseconds { playbackReadMilliseconds = milliseconds }
        connectionStatus = activePlayer.name + (sample.playing ? " · reproduciendo" : " · en pausa")
        // Missing resources recover without having to close and reopen the app. Cooldowns
        // prevent a failed or unavailable lyric from being requested on every playback tick.
        let now = ProcessInfo.processInfo.systemUptime
        if lines.isEmpty && lyricsTask == nil && now >= lyricsRetryAt && lyricsLookupVisible { fetchLyrics() }
        let needsSystemCover = systemArtworkData.map { $0 != appliedSystemArtwork } ?? false
        if artworkTask == nil && now >= artworkRetryAt && (artwork == nil || needsSystemCover || needsSpotifyCover) { fetchArtwork() }
        updateCue()
        return ""
    }
    private var playbackPollInterval: TimeInterval {
        if recovery.waiting { return max(policy.visible ? 0.25 : 0.5, recovery.retryInterval) }
        if activePlayer == .music && anchor.playing && lyricsLookupVisible &&
           recovery.checkingMusicClock(at: ProcessInfo.processInfo.systemUptime) { return 0.55 }
        if policy.visible { return policy.pollingInterval(playing: anchor.playing) ?? 5 }
        // Change notifications still wake us immediately. The timer is a safety
        // net for missing notifications, especially near the end of a track.
        guard anchor.playing else { return 20 }
        let interval: Double = onBattery || lowPower ? 6 : 4
        guard anchor.duration > 0 else { return interval }
        return min(interval, anchor.delay(until: anchor.duration, at: ProcessInfo.processInfo.systemUptime)
                   .map { max(1, $0 + 0.15) } ?? interval)
    }
    private func schedulePoll() {
        guard !LumaEnvironment.isTesting, connected, !demoMode, !reading, needsPlayback else { return }
        let interval = playbackPollInterval
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.readMusic() } }
        scheduledPollInterval = interval
        timer.tolerance = min(interval * 0.1, 1); pollTimer = timer; RunLoop.main.add(timer, forMode: .common)
    }
    func control(_ command: String, position: Double = 0) {
        guard !sessionSuspended, hasTrack, position.isFinite else { return }
        if command == "seek" && !canSeek { return }
        if (command == "next" || command == "previous") && !canSkip { return }
        let duration = anchor.duration
        let target = duration > 0 ? min(max(0, position), duration) : max(0, position)
        if demoMode {
            let now = ProcessInfo.processInfo.systemUptime, current = anchor.value(at: ProcessInfo.processInfo.systemUptime)
            if command == "toggle" { anchor = PlaybackAnchor(position: current, uptime: now, duration: duration, playing: !anchor.playing) }
            else if command == "shuffle" { shuffleEnabled.toggle() }
            else if command == "repeat" { repeatMode = (repeatMode + 1) % 3 }
            else { anchor = PlaybackAnchor(position: command == "seek" ? target : 0, uptime: now, duration: duration, playing: anchor.playing) }
            updateCue(); return
        }
        guard connected else { return }
        let session = generation, source = activePlayer
        let preference = effectivePlayerPreference, expectedTrack = track
        musicQueue.async { [weak self, playerRouter, playbackGeneration] in
            let result = playerRouter.command(command, position: target, source: source, preference: preference,
                                              expectedTrack: expectedTrack) { playbackGeneration.withLock { $0 == session } }
            DispatchQueue.main.async {
                guard let self, session == self.generation, self.connected else { return }
                if result["status"] as? String != "ok" {
                    let message = result["message"] as? String ?? "Abre tu reproductor para usar los controles."
                    self.connectionStatus = message
                    self.showToast(message)
                }
                if self.reading { self.pendingMusicHint = true } else { self.readMusic() }
            }
        }
    }
    /// Native widget buttons execute inside the containing app. Validate the
    /// displayed session before dispatch and finish reading the real state before
    /// the App Intent's automatic timeline reload. Never change either selector.
    func controlFromNativeWidget(_ command: String, expectedTrackID: String,
                                 sourceID: String, preference: String) async -> String {
        #if LUMA_QA
        guard allowsPlaybackReads else { return "Conecta los controles en Oruvi." }
        #endif
        guard ["previous", "toggle", "next"].contains(command),
              connected, !demoMode, !sessionSuspended else { return "Conecta los controles en Oruvi." }
        guard !isResynchronizing, expectedTrackID == track.id, sourceID == activePlayer.rawValue,
              preference == effectivePlayerPreference.rawValue else {
            _ = await synchronizeNativeWidget(connectIfNeeded: false)
            return "El contenido cambió. Vuelve a pulsar el control."
        }
        if command != "toggle" && !canSkip { return "Este contenido no permite saltar." }
        let session = generation, source = activePlayer, selection = effectivePlayerPreference, queue = musicQueue, expectedTrack = track
        let result: ([String: Any], [String: Any])? = await withCheckedContinuation { continuation in
            queue.async { [playerRouter, playbackGeneration] in
                let commandResult = playerRouter.command(command, position: 0, source: source,
                    preference: selection, expectedTrack: expectedTrack, requireSameTrack: true) {
                        playbackGeneration.withLock { $0 == session }
                    }
                if commandResult["status"] as? String == "ok" {
                    queue.asyncAfter(deadline: .now() + 0.15) {
                        guard playbackGeneration.withLock({ $0 == session }) else { continuation.resume(returning: nil); return }
                        let value = playerRouter.snapshot(preference: selection, preferred: source, refreshSystem: true)
                        continuation.resume(returning: (commandResult, value))
                    }
                } else {
                    guard playbackGeneration.withLock({ $0 == session }) else { continuation.resume(returning: nil); return }
                    let value = playerRouter.snapshot(preference: selection, preferred: source, refreshSystem: true)
                    continuation.resume(returning: (commandResult, value))
                }
            }
        }
        guard let result, session == generation, connected, !sessionSuspended else { return "La sesión de Oruvi cambió." }
        let refreshMessage = apply(result.1)
        if result.0["status"] as? String != "ok" {
            return result.0["message"] as? String ?? "El reproductor no aceptó el control."
        }
        return refreshMessage
    }
    /// Explicit widget recovery awaits a fresh read before WidgetKit reloads.
    /// No transport command is sent here and neither source selector is edited.
    func synchronizeNativeWidget(connectIfNeeded: Bool) async -> String {
        guard allowsPlaybackReads, !sessionSuspended else { return "Oruvi está en reposo." }
        let retryAutomation = connectIfNeeded && connected && !demoMode
        if !connected || demoMode {
            guard connectIfNeeded else { return "Conecta el reproductor en los ajustes de Oruvi." }
            // The widget requests a fresh read below and awaits its result.
            connectMusic(readImmediately: false)
        }
        guard connected, !demoMode else { return "Conecta el reproductor en Oruvi." }
        let session = generation, selection = effectivePlayerPreference, source = activePlayer
        let snapshot: [String: Any]? = await withCheckedContinuation { continuation in
            musicQueue.async { [playerRouter, playbackGeneration] in
                guard playbackGeneration.withLock({ $0 == session }) else { continuation.resume(returning: nil); return }
                if retryAutomation { playerRouter.retryAutomation() }
                continuation.resume(returning: playerRouter.snapshot(preference: selection, preferred: source, refreshSystem: true))
            }
        }
        guard let snapshot, session == generation, connected, !sessionSuspended else { return "La sesión cambió. Actualiza el widget." }
        let message = apply(snapshot)
        schedulePoll()
        return message
    }
    func fetchLyrics() {
        lyricsTask?.cancel(); lyricsTask = nil
        // Browser/video titles must never be sent to a music-lyrics service.
        guard activePlayer != .system else {
            lyricsAvailability = .unavailable; lyricsRetryAt = .greatestFiniteMagnitude
            return
        }
        guard !demoMode, hasTrack, lyricsLookupVisible, !isResynchronizing else { return }
        lines = []; activeLine = nil; lyricSource = ""
        lyricsAvailability = .loading
        let identity = track, allowed = automaticLyrics
        lyricsRetryAt = ProcessInfo.processInfo.systemUptime + 600
        lyricsTask = Task { [weak self, repository] in
            for delay in [0, 15, 45] {
                do { if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000) }; try Task.checkCancellation() }
                catch { return }
                let result = await repository.load(for: identity, allowNetwork: allowed)
                guard !Task.isCancelled, let self, self.track == identity, self.automaticLyrics == allowed, self.lyricsLookupVisible else { return }
                switch result {
                case .available(let payload):
                    self.lines = payload.lines; self.lyricsAvailability = .ready; self.lyricSource = payload.source; self.updateCue(); self.lyricsTask = nil; return
                case .unavailable: self.lyricsAvailability = .unavailable; self.lyricsTask = nil; return
                case .message: self.lyricsAvailability = allowed ? .offline : .disabled; self.lyricsTask = nil; return
                case .rateLimited(let deadline):
                    self.lyricsAvailability = .offline
                    self.lyricsRetryAt = deadline
                    self.lyricsTask = nil
                    return
                case .retry: self.lyricsAvailability = .offline
                }
            }
            guard !Task.isCancelled, let self, self.track == identity else { return }
            self.lyricsRetryAt = ProcessInfo.processInfo.systemUptime + 30
            self.lyricsTask = nil
        }
    }
    private func stopLyricsUpdates() {
        cancelCueTimer()
        if lyricsTask != nil { lyricsTask?.cancel(); lyricsTask = nil; lyricsRetryAt = 0 }
    }
    private func updateLyricsVisibility() {
        guard started else { return }
        guard lyricsLookupVisible else { stopLyricsUpdates(); return }
        if lines.isEmpty && lyricsTask == nil && ProcessInfo.processInfo.systemUptime >= lyricsRetryAt { fetchLyrics() }
        updateCue()
    }
    private var needsSpotifyCover: Bool {
        guard activePlayer == .spotify, !playerArtworkURL.isEmpty else { return false }
        guard let artwork, let retainedArtwork, artwork === retainedArtwork.cover.image else { return true }
        switch retainedArtwork.source {
        case .player: return false
        case .spotify(let url): return url != playerArtworkURL
        default: return true
        }
    }

    func fetchArtwork() {
        artworkTask?.cancel(); artworkTask = nil
        guard !demoMode, hasTrack, connected, needsPlayback, !isResynchronizing else { return }
        let identity = track, source = activePlayer, artworkURL = playerArtworkURL, allowNetwork = automaticArtwork
        let embedded = systemArtworkData == appliedSystemArtwork ? nil : systemArtworkData
        artworkRetryAt = ProcessInfo.processInfo.systemUptime + 60
        artworkStatus = source == .music && allowNetwork && ProcessInfo.processInfo.systemUptime < appleArtworkRetryAt
            ? "El catálogo de Apple limitó temporalmente las descargas de portadas."
            : "Recuperando portada…"
        artworkTask = Task { [weak self, artworkRepository] in
            guard !Task.isCancelled else { return }
            defer {
                // A late or cancelled lookup cannot end a newer transition.
                if !Task.isCancelled, let self, self.track == identity,
                   self.outgoingCover != nil, !self.waitingForCoverPair {
                    self.endCoverHandoff()
                }
            }
            if let embedded {
                let decoded = await Task.detached(priority: .utility) { DecodedArtwork(embedded) }.value
                guard !Task.isCancelled, let self, self.track == identity, self.needsPlayback else { return }
                self.appliedSystemArtwork = embedded
                if let decoded, source != .music || self.musicPixels.accept(decoded.sample, for: identity) != nil {
                    self.setArtwork(decoded, from: .player(embedded))
                    return
                }
                if self.artwork != nil && !self.needsSpotifyCover {
                    self.artworkStatus = self.retainedArtwork?.source.status ?? ""
                    self.artworkTask = nil
                    return
                }
            }
            if source == .system || (source == .spotify && artworkURL.isEmpty) {
                self?.artworkStatus = "Portada no disponible"; self?.artworkTask = nil; return
            }
            // Music sometimes exposes embedded art just after its metadata.
            // Retry locally first, without moving the catalog requests earlier.
            let delays = source == .music ? [0.0, 0.45, 1.55, 12.0] : [0.0, 2.0, 12.0]
            for (attempt, delay) in delays.enumerated() {
                do { if delay > 0 { try await Task.sleep(for: .seconds(delay)) }; try Task.checkCancellation() }
                catch { return }
                guard let self, self.track == identity, self.connected, self.needsPlayback else { return }
                if source == .spotify {
                    do {
                        if let remote = try await artworkRepository.loadSpotify(artworkURL) {
                            let decoded = await Task.detached(priority: .utility) { DecodedArtwork(remote.data) }.value
                            guard !Task.isCancelled, self.track == identity, self.needsPlayback else { return }
                            if let decoded {
                                self.setArtwork(decoded, from: .spotify(artworkURL))
                                return
                            }
                        }
                    } catch RemoteError.rateLimited(let deadline) {
                        guard !Task.isCancelled, self.track == identity, self.needsPlayback else { return }
                        self.artworkStatus = "Spotify limitó temporalmente las descargas de portadas."
                        self.artworkRetryAt = deadline
                        self.artworkTask = nil
                        return
                    } catch { if Task.isCancelled { return } }
                    continue
                }
                let local = await self.readLocalMusicArtwork(for: identity)
                guard !Task.isCancelled, self.track == identity, self.needsPlayback else { return }
                if let local, self.musicPixels.accept(local.sample, for: identity) != nil {
                    self.setArtwork(local, from: .music)
                    return
                }
                if attempt >= 2 && allowNetwork && ProcessInfo.processInfo.systemUptime >= self.appleArtworkRetryAt {
                    do {
                        if let remote = try await artworkRepository.load(for: identity) {
                            let decoded = await Task.detached(priority: .utility) { DecodedArtwork(remote.data) }.value
                            guard !Task.isCancelled, self.track == identity, self.needsPlayback, self.automaticArtwork else { return }
                            if let decoded {
                                self.setArtwork(decoded, from: .catalog)
                                return
                            }
                        }
                    } catch RemoteError.rateLimited(let deadline) {
                        guard !Task.isCancelled, self.track == identity, self.needsPlayback, self.automaticArtwork else { return }
                        // Keep checking Music for an embedded image while the catalog is unavailable.
                        self.appleArtworkRetryAt = deadline
                        self.artworkStatus = "El catálogo de Apple limitó temporalmente las descargas de portadas."
                    } catch { if Task.isCancelled { return } }
                }
            }
            guard !Task.isCancelled, let self, self.track == identity else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if source == .music && allowNetwork && now < self.appleArtworkRetryAt {
                self.artworkRetryAt = min(now + 60, self.appleArtworkRetryAt)
            } else {
                self.artworkStatus = "Portada pendiente; se reintentará automáticamente"
                self.artworkRetryAt = now + 60
            }
            self.artworkTask = nil
        }
    }
    private func cancelPendingArtwork() {
        guard let artworkTask else { return }
        artworkTask.cancel()
        self.artworkTask = nil
        artworkRetryAt = 0
        artworkStatus = artwork == nil ? "" : retainedArtwork?.source.status ?? ""
    }
    private func readLocalMusicArtwork(for identity: TrackIdentity) async -> DecodedArtwork? {
        guard !LumaEnvironment.isTesting else { return nil }
        // A Swift task does not carry its cancellation state into a dispatch queue.
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let queue = artworkQueue
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    let bytes = LumaReadMusicArtwork(identity.id, identity.title, identity.artist, identity.album, identity.duration) {
                        cancelled.withLock { $0 }
                    }
                    let artwork = cancelled.withLock({ $0 }) ? nil : bytes.flatMap(DecodedArtwork.init)
                    continuation.resume(returning: artwork)
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }
    private func beginCoverHandoff(_ image: NSImage) {
        outgoingCover = image
        // Let WidgetKit publish a single complete card for fast changes.
        // Slower lookups keep the image while new controls become available.
        waitingForCoverPair = true
        coverHandoffTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.waitingForCoverPair = false
            self.coverHandoffTask = nil
            if self.artworkTask == nil && !self.isResynchronizing { self.endCoverHandoff() }
        }
    }
    private func endCoverHandoff() {
        coverHandoffTask?.cancel()
        coverHandoffTask = nil
        if waitingForCoverPair { waitingForCoverPair = false }
        if outgoingCover != nil { outgoingCover = nil }
    }
    private func setArtwork(_ decoded: DecodedArtwork, from source: ArtworkSource) {
        retainedArtwork = (track, decoded, source)
        artwork = decoded.image
        endCoverHandoff()
        artworkStatus = source.status
        setPalette(decoded.palette)
        artworkTask = nil
    }
    private func setPalette(_ value: [RGB]) {
        palette = value // Interpolate only the mesh, not every view in the application.
    }
    private func cancelCueTimer() {
        cueTimer?.invalidate(); cueTimer = nil
        cueDeadline = nil
    }
    private func updateCue() {
        guard lyricsSurfaceVisible, !isResynchronizing else { cancelCueTimer(); return }
        let now = ProcessInfo.processInfo.systemUptime
        let position = anchor.value(at: now) + lyricOffset
        let index = LRCParser.index(at: position, in: lines)
        if activeLine != index { activeLine = index }
        let next = (index ?? -1) + 1
        guard next < lines.count, let delay = anchor.delay(until: lines[next].time - lyricOffset, at: now) else {
            cancelCueTimer(); return
        }
        let deadline = now + delay
        let tolerance = 0.012
        // A consistent playback sample predicts the same cue, so leave its timer armed.
        if let cueTimer, cueTimer.isValid, let cueDeadline, abs(cueDeadline - deadline) <= tolerance { return }
        cancelCueTimer()
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] fired in
            MainActor.assumeIsolated {
                guard let self, self.cueTimer === fired else { return }
                self.cancelCueTimer()
                self.updateCue()
            }
        }
        timer.tolerance = tolerance
        cueTimer = timer; cueDeadline = deadline
        RunLoop.main.add(timer, forMode: .common)
    }
    func clearLyricsCache() {
        guard !isClearingDownloadCache else { return }
        isClearingDownloadCache = true
        cacheClearStatus = "Vaciando caché…"
        Task {
            async let lyricsCleared = repository.clearDownloadedCache()
            async let artworkCleared = artworkRepository.clearCache()
            let (lyrics, artwork) = await (lyricsCleared, artworkCleared)
            cacheClearStatus = lyrics && artwork
                ? "Caché de letras y portadas vacía."
                : "No se pudieron borrar todos los archivos de caché."
            isClearingDownloadCache = false
        }
    }
    func setNotchVisible(_ value: Bool) {
        guard notchVisible != value else { return }
        notchVisible = value
        if started { policyChanged() }
    }
    func toggleLyrics() {
        guard hasLyrics else { return }
        musicShowsLyrics.toggle()
    }
    func showToast(_ text: String) {
        toastTask?.cancel(); toastMessage = text
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(2800))
        toastTask = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }; self?.toastMessage = nil
        }
    }
    func showWindow() { runtime?.activate() }
    func dismissStandby() { runtime?.dismiss() }
    func selectLayout(_ value: LayoutMode) {
        guard layout != value else { return }
        // Crossfades belong to the view container, not every geometry/text change in the app.
        layout = value
    }
    func cycleLayout(_ direction: Int) {
        let modes = LayoutMode.allCases, index = LayoutMode.allCases.firstIndex(of: layout) ?? 0
        selectLayout(modes[(index + direction + modes.count) % modes.count])
    }
    func advancePhrase() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.7)) { phraseIndex = MotivationalPhrases.next(after: phraseIndex, random: Int.random(in: 0...Int.max)) }
    }
    func openMusic(source requestedSource: PlayerSource? = nil) {
        // Capture the source BEFORE dismissing Standby changes the active surface.
        let source = requestedSource ?? effectivePlayerPreference.source ?? activePlayer
        let bundleID = source == .system ? activeSystemBundleID : source.rawValue
        if requestedSource == nil && !connected && !demoMode { connectMusic() }
        notch?.collapse(); runtime?.dismiss()
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            connectionStatus = source.name + " no está instalado."; return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        if NSApp.isActive { NSApp.yieldActivation(toApplicationWithBundleIdentifier: bundleID) }
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { [weak self] app, error in
            DispatchQueue.main.async {
                if error != nil {
                    self?.connectionStatus = "No se pudo abrir " + source.name + "."
                } else if let app {
                    if NSApp.isActive {
                        NSApp.yieldActivation(to: app)
                        app.activate(from: .current, options: [.activateAllWindows])
                    } else {
                        app.activate(options: [.activateAllWindows])
                    }
                }
            }
        }
    }
    func useDemo() {
        suspendPlaybackSampling()
        connected = false; demoMode = true; isResynchronizing = false
        systemProhibitsSkip = false
        playbackOptionsAvailable = true; shuffleEnabled = false; repeatMode = 0
        lyricsTask?.cancel(); lyricsTask = nil; artworkTask?.cancel(); artworkTask = nil
        track = TrackIdentity(id: "luma-demo", title: "Still, here.", artist: "Oruvi · demostración", album: "Slow mornings", duration: 214)
        endCoverHandoff()
        anchor = PlaybackAnchor(position: 84, uptime: ProcessInfo.processInfo.systemUptime, duration: 214, playing: true)
        artwork = nil; artworkStatus = ""; palette = RGB.neutral
        lyricsAvailability = .ready
        lines = LRCParser.parse("[00:00.00]Un espacio para bajar el ritmo.\n[00:32.00]La luz se mueve despacio.\n[01:00.00]Deja que el día espere.\n[01:20.00]Quédate en este instante.\n[01:36.00]La música encuentra su lugar.\n[02:00.00]Todo lo demás puede esperar.\n[02:35.00]Respira. Ya estás aquí.\n[03:25.00]")
        lyricSource = "Demostración · texto original, sin audio"; connectionStatus = "Vista de demostración · sin audio"; updateCue()
    }
    func shutdown() {
        suspendPlaybackSampling()
        endCoverHandoff()
        cancelCueTimer(); lyricsTask?.cancel(); artworkTask?.cancel(); toastTask?.cancel(); runtime?.stop(); notch?.stop()
        for (center, token) in notificationTokens { center.removeObserver(token) }; notificationTokens.removeAll()
        if let powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .commonModes) }
        if hasAssertion { IOPMAssertionRelease(assertion); hasAssertion = false }
    }
}
