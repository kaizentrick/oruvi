import AppKit
import Observation
import os

/// Tests the actual async observer -> thumbnail -> atomic write -> reload path.
/// Does not start the app delegate, playback router, a real player or networking.
@main struct VerifyWidgetPipeline {
    @MainActor static func main() async throws {
        precondition(LumaEnvironment.isTesting)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OruviPipeline-" + UUID().uuidString)
        let store = WidgetSnapshotStore(directory: root)
        let model = StandbyModel.shared
        model.automaticLyrics = false; model.automaticArtwork = false
        var count = 0, reloads = 0
        func check(_ value: @autoclosure () -> Bool, _ text: String) { count += 1; precondition(value(), text) }
        func settle() async throws { try await Task.sleep(nanoseconds: 800_000_000) }
        let controller = NativeWidgetController(model: model, resolveStore: { store })
        defer {
            controller.stop(); model.shutdown(); LumaEnvironment.cleanTestingData()
            try? FileManager.default.removeItem(at: root)
        }
        model.connected = true
        model.apply(["status":"ok", "source":"oruvi.system", "id":"browser-A", "title":"Video A", "artist":"Channel A", "album":"", "duration":100, "position":12, "playing":true])
        controller.startForVerification { reloads += 1 }
        controller.acceptConfigurationCount(0)
        check(!controller.sharingVerified && controller.status.contains("Comprobando") &&
              controller.connectionSummary.contains("Comprobando"),
              "An early WidgetCenter count cannot report a successful publication before read-back")
        try await settle()
        check(store.read()?.title == "Video A", "Bootstrap writes before WidgetCenter reports any widgets")
        check(controller.sharingVerified && controller.connectionSummary == "Añadir al escritorio",
              "Verified sharing and widget placement remain separate signals")
        check(store.read()?.displaySourceName == "Ahora suena", "The widget source label omits the automatic selection mode")
        check(store.read()?.playing == true, "Playback state crosses actual async pipeline")
        check(reloads == 1, "First reload occurs only after verified write")
        check(!controller.deliveryConfirmed, "Self-read alone is not evidence of a widget read")
        controller.confirmDelivery("stale")
        check(!controller.deliveryConfirmed, "An unknown receipt cannot confirm a publication")
        let firstReceipt = OruviWidgetIdentity.receipt(for: store.read()!.generatedAt)
        controller.confirmDelivery(firstReceipt)
        check(controller.deliveryConfirmed, "Widget confirms the exact serialized publication")
        let playingChange = DispatchSemaphore(value: 0)
        withObservationTracking { _ = model.playbackIsPlaying } onChange: { playingChange.signal() }
        model.anchor = PlaybackAnchor(position: 20, uptime: ProcessInfo.processInfo.systemUptime, duration: 100, playing: true)
        check(playingChange.wait(timeout: .now()) == .timedOut, "Position-only samples do not wake the widget observer")
        model.anchor.playing = false
        check(playingChange.wait(timeout: .now()) == .success, "Play and pause still wake the widget observer")
        model.anchor.playing = true
        controller.acceptConfigurationCount(0)
        try await settle()
        check(store.read()?.title == "Video A", "Late empty enumeration cannot erase real music")
        controller.receiveDemand()
        controller.acceptConfigurationCount(0)
        try await settle()
        check(model.nativeWidgetInUse, "Timeline demand survives delayed WidgetCenter membership")
        check(store.read()?.trackID == "browser-A", "Two widgets do not clear one another")
        let current = store.read()
        for _ in 0..<20 { controller.receiveDemand() }
        try await settle()
        check(store.read()?.generatedAt == current?.generatedAt, "Repeated timeline hints deduplicate writes")
        check(reloads == 1, "Repeated timeline hints cannot form a reload loop")
        controller.renewForVerification()
        try await Task.sleep(for: .seconds(6))
        check(reloads == 2, "Unchanged heartbeat renews the visible timeline before its expiry")
        controller.confirmDelivery(firstReceipt)
        check(!controller.deliveryConfirmed, "Late receipt cannot confirm a newer publication")
        let colorspace = CGColorSpaceCreateDeviceRGB()
        let bitmap = CGContext(data: nil, width: 384, height: 384, bitsPerComponent: 8, bytesPerRow: 0, space: colorspace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        bitmap.setFillColor(CGColor(gray: 0.4, alpha: 1)); bitmap.fill(CGRect(x:0,y:0,width:384,height:384))
        model.artwork = NSImage(cgImage: bitmap.makeImage()!, size: NSSize(width:384,height:384))
        model.palette = Array(repeating: RGB(r: 0.4, g: 0.4, b: 0.4), count: 4)
        try await settle()
        let imageData = store.read()?.artwork
        check(imageData != nil, "Late artwork is published without changing the track")
        let image = imageData.flatMap { NSImage(data:$0) }
        check(image?.size.width == 384, "Retina cover for the large widget is decodable and bounded")
        check(store.read()?.artworkPalette == Array(repeating: 0x666666, count: 4), "The cover palette is published with late artwork")
        model.palette = Array(repeating: RGB(r: 0.2, g: 0.2, b: 0.2), count: 4)
        try await settle()
        check(store.read()?.artwork == imageData && store.read()?.artworkPalette == Array(repeating: 0x333333, count: 4),
              "Palette-only changes reach the widget without rebuilding the thumbnail")
        bitmap.setFillColor(CGColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: 384, height: 384))
        let correctedCover = NSBitmapImageRep(cgImage: bitmap.makeImage()!).representation(using: .png, properties: [:])!
        model.apply(["status": "ok", "source": "oruvi.system", "id": "browser-A", "title": "Video A",
                     "artist": "Channel A", "duration": 100, "position": 12, "playing": true, "systemArtwork": correctedCover])
        try await settle()
        let corrected = store.read()
        check(corrected?.title == "Video A" && corrected?.artwork != nil && corrected?.artwork != imageData,
              "A later verified cover replaces the provisional image for the same recording")
        check(corrected?.artworkPalette != Array(repeating: 0x666666, count: 4), "Replacement cover updates the widget palette")
        let verifiedCover = model.artwork
        bitmap.setFillColor(CGColor(red: 0.1, green: 0.6, blue: 0.8, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: 384, height: 384))
        let supersededCover = NSBitmapImageRep(cgImage: bitmap.makeImage()!).representation(using: .png, properties: [:])!
        let playback: [String: Any] = ["status": "ok", "source": "oruvi.system", "id": "browser-A",
                                       "title": "Video A", "artist": "Channel A", "duration": 100,
                                       "position": 12, "playing": true]
        model.apply(playback.merging(["systemArtwork": supersededCover]) { _, new in new })
        model.apply(playback.merging(["systemArtwork": correctedCover]) { _, new in new })
        let artworkChange = DispatchSemaphore(value: 0)
        withObservationTracking { _ = model.artwork } onChange: { artworkChange.signal() }
        try await settle()
        check(artworkChange.wait(timeout: .now()) == .timedOut && model.artwork === verifiedCover &&
              store.read()?.artwork == corrected?.artwork && model.artworkStatus == "Portada del reproductor",
              "Reverting to the already displayed cover cancels a superseded decode without publishing it")
        let missingTrack = model.apply(["status": "ok", "source": "oruvi.system"])
        let invalidPosition = model.apply(playback.merging(["position": Double.nan]) { _, new in new })
        check(missingTrack == "Sincronizando canción…" && invalidPosition == missingTrack,
              "A nominally successful provider reply reports pending synchronization if its metadata is invalid")
        try await settle()
        let synchronizing = store.read()
        check(synchronizing?.title == "Video A" && synchronizing?.artwork == corrected?.artwork &&
              synchronizing?.message == "Sincronizando canción…" && synchronizing?.canControl == false,
              "An invalid sample withdraws controls without discarding the title or cover")
        model.apply(playback)
        try await settle()
        check(store.read()?.trackID == "browser-A" && store.read()?.canControl == true && store.read()?.message.isEmpty == true,
              "Confirming the same track restores widget controls without requiring a metadata change")
        let synchronizationChange = DispatchSemaphore(value: 0)
        withObservationTracking { _ = model.isResynchronizing } onChange: { synchronizationChange.signal() }
        model.apply(playback)
        check(synchronizationChange.wait(timeout: .now()) == .timedOut,
              "Unchanged playback samples do not wake the widget through synchronization state")
        model.apply(["status":"ok", "source":"oruvi.system", "id":"browser-B", "title":"Video B", "artist":"Channel B", "album":"", "duration":100, "position":0, "playing":false])
        try await settle()
        check(store.read()?.title == "Video B" && store.read()?.playing == false, "Track and pause propagate together")
        check(store.read()?.artwork == nil, "New title never inherits old cover")
        check(store.read()?.artworkPalette == nil, "New title never inherits old cover colors")
        let pausedAnchor = model.anchor
        let pausedSession = model.recordingSession
        let anchorChanged = DispatchSemaphore(value: 0)
        withObservationTracking { _ = model.anchor } onChange: { anchorChanged.signal() }
        for _ in 0..<100 {
            model.apply(["status":"ok", "source":"oruvi.system", "id":"browser-B", "title":"Video B", "artist":"Channel B",
                         "duration":100, "position":0, "playing":false])
        }
        check(model.anchor == pausedAnchor && anchorChanged.wait(timeout: .now()) == .timedOut && model.recordingSession == pausedSession,
              "One hundred paused polls trigger neither a UI clock update nor a new control session")
        model.apply(["status":"ok", "source":"oruvi.system", "id":"browser-B", "title":"Video B", "artist":"Channel C",
                     "duration":100, "position":0, "playing":false])
        check(model.recordingSession != pausedSession && model.artwork == nil,
              "The same ID with different metadata revokes the old widget controls")
        model.setSuspended(true, source: .system)
        model.setSuspended(true, source: .display)
        try await settle()
        check(store.read()?.state == .sleeping && store.read()?.artwork == nil && store.read()?.artworkPalette == nil, "Sleep removes media presentation")
        model.setSuspended(false, source: .display)
        try await settle()
        check(store.read()?.state == .sleeping, "Partial wake keeps the published widget asleep")
        model.setSuspended(false, source: .system)
        try await settle()
        check(store.read()?.title == "Video B" && store.read()?.canControl == false,
              "Wake keeps the last known presentation while awaiting a fresh sample")
        model.setSuspended(true, source: .locked)
        try await settle()
        check(store.read()?.state == .sleeping && store.read()?.trackID.isEmpty == true &&
              store.read()?.canControl == false, "Lock alone clears media and controls from the published widget")
        model.setSuspended(true, source: .inactive)
        model.setSuspended(false, source: .locked)
        try await settle()
        check(store.read()?.state == .sleeping && !model.needsPlayback,
              "Unlocking before session activation cannot resume playback or republish the track")
        model.setSuspended(false, source: .inactive)
        try await settle()
        check(store.read()?.title == "Video B" && model.needsPlayback, "Active session restores widget playback demand")
        func musicSample(_ id: String, cover: Data? = nil) {
            var sample: [String: Any] = ["status": "ok", "source": "com.apple.Music", "id": id, "title": id,
                                         "artist": "QA", "album": "Album " + id, "duration": 140, "playing": true]
            if let cover { sample["systemArtwork"] = cover }
            model.apply(sample)
        }
        musicSample("one", cover: supersededCover)
        try await settle()
        guard let firstCard = store.read(), let firstCover = model.artwork, firstCard.artwork != nil else {
            preconditionFailure("the first Music sample must publish a verified cover")
        }
        let firstColors = model.palette
        model.apply(["status": "stopped"])
        model.apply(["status": "notRunning"])
        check(model.isResynchronizing && model.displayedCover === firstCover && model.track.id == "one",
              "a short player dropout cannot clear the track or publish an empty player")
        musicSample("one")
        check(!model.isResynchronizing && model.artwork === firstCover, "a fresh sample recovers the same image without decoding it again")
        musicSample("two", cover: supersededCover)
        musicSample("three")
        try await settle()
        check(model.track.id == "three" && model.recordingSession != firstCard.session && model.artwork == nil &&
              model.displayedCover === firstCover && model.palette == firstColors,
              "rapid skips keep only the outgoing visuals and advance transport identity immediately")
        check(store.read() == firstCard && controller.preview().value == firstCard,
              "quick transitions never publish a placeholder between complete cards")
        try await Task.sleep(for: .seconds(2))
        let loading = store.read()
        check(loading?.trackID == "three" && loading?.canControl == true && loading?.artwork == nil &&
              loading?.transitionArtwork == firstCard.artwork && loading?.artworkPalette == firstCard.artworkPalette,
              "a slow Music lookup releases current controls without mislabelling old pixels")
        musicSample("three", cover: correctedCover)
        try await settle()
        let incoming = store.read()
        check(incoming?.trackID == "three" && incoming?.transitionArtwork == nil && incoming?.artwork != nil &&
              incoming?.artwork != firstCard.artwork && incoming?.artworkPalette != firstCard.artworkPalette &&
              model.outgoingCover == nil && model.displayedCover === model.artwork,
              "only the confirmed cover and its palette replace the outgoing pair")
        musicSample("four")
        check(model.outgoingCover != nil, "a new switch starts with the last verified image")
        model.setSuspended(true, source: .locked)
        try await settle()
        check(model.outgoingCover == nil && store.read()?.state == .sleeping && store.read()?.displayedArtwork == nil,
              "locking during a pending transition clears the widget immediately")
        model.setSuspended(false, source: .locked)
        for source in ["com.apple.Music", "com.spotify.client"] {
            model.apply(["status": "ok", "source": source, "id": source, "title": "Song",
                         "artist": "Artist", "album": "Album", "duration": 100, "playing": true])
            model.artwork = NSImage(cgImage: bitmap.makeImage()!, size: NSSize(width:384,height:384))
            model.palette = Array(repeating: RGB(r: 0.4, g: 0.4, b: 0.4), count: 4)
            try await settle()
            let beforeStop = store.read()
            check(beforeStop?.artwork != nil && beforeStop?.canControl == true, "Active music publishes artwork and controls")
            check(beforeStop?.album == "Album", "The large widget identifies the actual release")
            model.apply(["status": "stopped"])
            if source == PlayerSource.music.rawValue {
                try await settle()
                check(store.read()?.state == .ready && store.read()?.artwork == beforeStop?.artwork &&
                      store.read()?.canControl == false, "pending stop keeps the cover but disables stale controls")
                try await Task.sleep(for: .milliseconds(550))
            }
            model.apply(["status": "stopped"])
            try await settle()
            let idle = store.read()
            check(idle?.state == .idle && idle?.canControl == false && idle?.trackID.isEmpty == true, "Stopped music hides the previous track and disables playback")
            check(idle?.artwork == beforeStop?.artwork && idle?.artworkPalette == beforeStop?.artworkPalette, "Stopped music retains the last cover and palette")
            check(idle.flatMap { WidgetTimelinePolicy.expiry(of: $0, at: Date()) } != nil, "Retained cover expires without the app")
        }
        controller.appearance = .neutral
        controller.keepsLastCover = false
        try await settle()
        let styled = store.read()
        check(styled?.state == .idle && styled?.artwork == nil && styled?.artworkPalette == nil && styled?.album == nil,
              "Turning off retained artwork removes it even from a paused desktop session")
        check(styled?.backgroundStyle == .neutral && controller.preview().image == nil,
              "The preview and persisted presentation agree")
        let restoredStyle = NativeWidgetController(model: model, resolveStore: { store })
        check(!restoredStyle.keepsLastCover && restoredStyle.appearance == .neutral, "Widget preferences survive relaunch")
        controller.keepsLastCover = true
        controller.appearance = .palette
        model.connected = false
        try await settle()
        check(store.read()?.state == .disconnected && store.read()?.canControl == false, "Disconnected widget hides playback controls")
        check(store.read()?.artwork == nil && store.read()?.artworkPalette == nil, "Disconnect discards the retained cover")
        check(!model.connected, "Passive demand does not opt a disabled player in")
        check(controller.storageError.isEmpty && controller.lastPublishedAt != nil, "Publication diagnostics reflect successful read-back")
        controller.stop()
        check(store.read() == nil, "Quit clears the shared media")
        try await settle()
        check(store.read() == nil, "No observer can republish after shutdown")
        let interrupted = FirstWidgetWrite()
        let stopStarted = DispatchSemaphore(value: 0)
        model.connected = true
        model.apply(["status": "ok", "source": "oruvi.system", "id": "first-write", "title": "Private media",
                     "duration": 120, "position": 1, "playing": true])
        let firstWrite = NativeWidgetController(model: model, resolveStore: {
            DispatchQueue.main.async {
                interrupted.stop()
                stopStarted.signal()
            }
            precondition(stopStarted.wait(timeout: .now() + 3) == .success)
            return store
        })
        interrupted.controller = firstWrite
        firstWrite.startForVerification {}
        try await settle()
        check(interrupted.didStop, "Shutdown overlapped first lookup of the cache container")
        check(store.read() == nil, "Shutdown removes a write even before its result reaches the main actor")

        let rapid = StandbyModel()
        defer { rapid.shutdown() }
        rapid.connected = true
        rapid.apply(["status": "ok", "source": "oruvi.system", "id": "old", "title": "Old media", "playing": true])
        let switched = DispatchSemaphore(value: 0)
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let fastSkip = NativeWidgetController(model: rapid, resolveStore: {
            let attempt = attempts.withLock { $0 += 1; return $0 }
            if attempt == 1 {
                DispatchQueue.main.async {
                    for id in ["middle", "last"] {
                        rapid.apply(["status": "ok", "source": "oruvi.system", "id": id, "title": id, "playing": true])
                    }
                    switched.signal()
                }
                precondition(switched.wait(timeout: .now() + 3) == .success)
            } else {
                precondition(store.read() == nil, "The superseded snapshot must not reach disk")
            }
            return store
        })
        var publishedIDs: [String] = []
        fastSkip.startForVerification { if let id = store.read()?.trackID { publishedIDs.append(id) } }
        try await settle()
        check(attempts.withLock { $0 } == 2 && store.read()?.trackID == "last" && publishedIDs == ["last"],
              "Rapid skips during a blocked write reload only the newest track")
        fastSkip.stop()

        let blockedPath = root.appendingPathComponent("not-a-directory")
        try Data([0]).write(to: blockedPath)
        let resolutions = OSAllocatedUnfairLock(initialState: 0)
        let recovery = NativeWidgetController(model: model, resolveStore: {
            let attempt = resolutions.withLock { count in count += 1; return count }
            switch attempt {
            case 1: return WidgetSnapshotStore(directory: nil)
            case 2: return WidgetSnapshotStore(directory: blockedPath)
            default: return store
            }
        })
        defer { recovery.stop() }
        recovery.startForVerification {}
        try await settle()
        check(recovery.storageError.contains("no puso a disposición") && recovery.lastPublishedAt == nil,
              "A missing container has its own diagnostic")
        recovery.republishForVerification()
        try await settle()
        check(recovery.storageError.contains("guardar o verificar") && recovery.lastPublishedAt == nil,
              "A failed write is distinct from a missing container or denied access")
        recovery.republishForVerification()
        try await settle()
        check(resolutions.withLock { $0 } == 3 && recovery.storageError.isEmpty && recovery.lastPublishedAt != nil,
              "The next attempt resolves the container again after a write failure")
        check(store.read()?.trackID == "first-write", "Recovery writes the current media to the usable store")
        model.track = TrackIdentity(id: String(repeating: "a", count: 4097), title: "Invalid", artist: "", album: "", duration: 120)
        try await settle()
        check(recovery.storageError.contains("estado válido") && resolutions.withLock { $0 } == 3,
              "Invalid data is not diagnosed as denied access or a stale container")
        check(!recovery.sharingVerified && recovery.lastPublishedAt != nil &&
              recovery.connectionSummary == "Revisar sincronización",
              "An earlier successful publication cannot make a current synchronization failure look healthy")
        model.setSuspended(true, source: .locked)
        try await settle()
        check(store.read()?.state == .sleeping && store.read()?.trackID.isEmpty == true && recovery.storageError.isEmpty,
              "Lock publishes a clean snapshot even during the ordinary write retry delay")
        recovery.stop()
        let lockedStore = WidgetSnapshotStore(directory: root.appendingPathComponent("lock-overlap"))
        let lockModel = StandbyModel()
        defer { lockModel.shutdown() }
        lockModel.connected = true
        lockModel.apply(["status": "ok", "source": "oruvi.system", "id": "interrupted-track",
                         "title": "Current media", "duration": 120, "playing": true])
        let lockStarted = DispatchSemaphore(value: 0)
        let lockLookups = OSAllocatedUnfairLock(initialState: 0)
        let interruptedSnapshotStayedPrivate = OSAllocatedUnfairLock(initialState: false)
        let lockController = NativeWidgetController(model: lockModel, resolveStore: {
            let attempt = lockLookups.withLock { $0 += 1; return $0 }
            if attempt == 1 {
                DispatchQueue.main.async {
                    lockModel.setSuspended(true, source: .locked)
                    lockStarted.signal()
                }
                precondition(lockStarted.wait(timeout: .now() + 3) == .success)
            } else if attempt == 2 {
                interruptedSnapshotStayedPrivate.withLock { $0 = lockedStore.read() == nil }
            }
            return lockedStore
        })
        defer { lockController.stop() }
        lockController.startForVerification {}
        try await settle()
        check(interruptedSnapshotStayedPrivate.withLock { $0 } && lockedStore.read()?.state == .sleeping,
              "A lock during App Group lookup discards the old media write before publishing sleep")
        let wakeStore = WidgetSnapshotStore(directory: root.appendingPathComponent("wake-recovery"))
        let wakeModel = StandbyModel()
        defer { wakeModel.shutdown() }
        wakeModel.connected = true
        wakeModel.setSuspended(true, source: .locked)
        let wakeLookups = OSAllocatedUnfairLock(initialState: 0)
        let wakeController = NativeWidgetController(model: wakeModel, resolveStore: {
            let attempt = wakeLookups.withLock { $0 += 1; return $0 }
            return attempt == 1 ? WidgetSnapshotStore(directory: nil) : wakeStore
        })
        defer { wakeController.stop() }
        wakeController.startForVerification {}
        try await settle()
        check(wakeController.storageError.contains("no puso a disposición"), "Locked startup can enter a storage retry delay")
        wakeModel.setSuspended(false, source: .locked)
        wakeModel.apply(["status": "ok", "source": "oruvi.system", "id": "after-wake",
                         "title": "Fresh song", "duration": 100, "playing": true])
        try await settle()
        check(wakeLookups.withLock { $0 } == 2 && wakeStore.read()?.trackID == "after-wake" &&
              wakeController.storageError.isEmpty,
              "Unlock retries storage immediately and publishes the confirmed track")
        let widgetReads = OSAllocatedUnfairLock(initialState: 0)
        let musicAllowed = OSAllocatedUnfairLock(initialState: true)
        let widgetRouter = PlayerRouter(isRunning: { _ in true }, readNative: { source in
            if source == .spotify {
                return ["status": "ok", "id": "spotify-fallback", "title": "Paused song", "playing": false]
            }
            widgetReads.withLock { $0 += 1 }
            guard musicAllowed.withLock({ $0 }) else { return ["status": "denied"] }
            return ["status": "ok", "id": "first-widget-read", "title": "Current song",
                    "duration": 100, "position": 12, "playing": true]
        }, dispatchNative: { _, _, _, _ in
            preconditionFailure("Connecting a widget must never send a transport command")
        })
        let widgetModel = StandbyModel(playerRouter: widgetRouter)
        defer { widgetModel.shutdown() }
        widgetModel.notchPlayerPreference = .music
        widgetModel.setNativeWidgetPresence(true)
        let message = await widgetModel.synchronizeNativeWidget(connectIfNeeded: true)
        check(message.isEmpty && widgetModel.track.id == "first-widget-read" && widgetModel.connected,
              "Explicit widget recovery connects and awaits real playback through the selected provider")
        check(widgetReads.withLock { $0 } == 1, "Connecting a disconnected widget performs one playback read")
        widgetModel.notchPlayerPreference = .automatic
        musicAllowed.withLock { $0 = false }
        _ = await widgetModel.synchronizeNativeWidget(connectIfNeeded: false)
        check(widgetModel.connected && widgetModel.activePlayer == .spotify && widgetReads.withLock { $0 } == 2,
              "Automatic playback stays connected when Music denies access")
        musicAllowed.withLock { $0 = true }
        _ = await widgetModel.synchronizeNativeWidget(connectIfNeeded: false)
        check(widgetModel.activePlayer == .spotify && widgetReads.withLock { $0 } == 2,
              "Passive widget recovery does not retry a cached Automation denial")
        let restored = await widgetModel.synchronizeNativeWidget(connectIfNeeded: true)
        check(restored.isEmpty && widgetModel.activePlayer == .music && widgetReads.withLock { $0 } == 3 &&
              widgetModel.notchPlayerPreference == .automatic,
              "Explicit widget recovery retries Automation without switching the saved selector")

        // Drive the actual App Intent handler against a private two-track player.
        // A stale card must not send a command even when the player is still running.
        let queue = OSAllocatedUnfairLock(initialState: (track: 1, playing: true, commands: [String]()))
        let transport = PlayerRouter(isRunning: { $0 == .music }, readNative: { _ in
            let player = queue.withLock { $0 }
            return ["status": "ok", "id": "id-\(player.track)", "title": "Song \(player.track)",
                    "artist": "Test", "playing": player.playing, "duration": 130, "position": 1]
        }, dispatchNative: { source, command, _, _ in
            precondition(source == .music)
            queue.withLock { player in
                player.commands.append(command)
                switch command {
                case "toggle": player.playing.toggle()
                case "next": player.track += 1
                case "previous": player.track -= 1
                default: preconditionFailure("Unexpected command")
                }
            }
            return ["status": "ok"]
        })
        let player = StandbyModel(playerRouter: transport)
        player.automaticLyrics = false; player.automaticArtwork = false
        player.notchPlayerPreference = .music
        let ipc = WidgetSnapshotStore.memory(WidgetMemory(group: "group.oruvi." + UUID().uuidString.prefix(15))!)
        let controls = NativeWidgetController(model: player, resolveStore: { ipc })
        defer { controls.stop(); player.shutdown() }
        controls.startForVerification {}
        func press(_ command: String, from card: WidgetSnapshot) async {
            await controls.perform(command: command, session: card.session, trackID: card.trackID,
                                   sourceID: card.sourceID, preference: card.preference)
            try? await Task.sleep(for: .milliseconds(360))
        }
        await press("refresh", from: WidgetSnapshot())
        check(ipc.read()?.canControl == true && queue.withLock { $0.commands.isEmpty }, "Connect without altering playback")
        let initial = ipc.read()!
        await press("toggle", from: initial)
        check(ipc.read()?.playing == false, "Pause publishes the confirmed paused state")
        await press("toggle", from: ipc.read()!)
        check(ipc.read()?.playing == true, "Resume restores playback")
        await press("next", from: ipc.read()!)
        check(ipc.read()?.trackID == "id-2", "Next publishes the second track")
        await press("next", from: initial)
        check(ipc.read()?.trackID == "id-2" && queue.withLock { $0.commands.count == 3 }, "Reject stale widget action")
        await press("previous", from: ipc.read()!)
        check(ipc.read()?.trackID == "id-1" && queue.withLock { $0.commands == ["toggle", "toggle", "next", "previous"] },
              "Previous restores the first recording, one command per current action")
        controls.stop()
        check(ipc.load() == .missing, "Closing the controller releases the community memory object")

        let lockedModel = StandbyModel()
        defer { lockedModel.shutdown() }
        lockedModel.setNativeWidgetPresence(true)
        lockedModel.start(initialSuspensions: [.locked])
        let lockedSnapshot = NativeWidgetController(model: lockedModel).makeSnapshot()
        check(!lockedModel.needsPlayback && lockedSnapshot.state == .sleeping && !lockedSnapshot.canControl,
              "A widget launched into a locked session starts suspended before receiving notifications")
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let gate = DispatchSemaphore(value: 0)
        let hintRouter = PlayerRouter(isRunning: { $0 == .music }, readNative: { _ in
            let number = reads.withLock { $0 += 1; return $0 }
            if number == 1 { precondition(gate.wait(timeout: .now() + 3) == .success) }
            return ["status": "ok", "id": "song-\(number)", "title": "Test", "playing": false]
        })
        let hints = StandbyModel(playerRouter: hintRouter)
        defer { hints.shutdown() }
        hints.notchPlayerPreference = .automatic
        hints.setNativeWidgetPresence(true)
        hints.start(initialSuspensions: [])
        hints.connectMusic()
        func hintBurst() {
            for _ in 0..<50 { NotificationCenter.default.post(name: .oruviSystemMediaChanged, object: nil) }
        }
        hintBurst()
        gate.signal()
        try await settle()
        check(hints.track.id == "song-2" && reads.withLock { $0 } == 2, "One in-flight follow-up observes the final item")
        hintBurst()
        try await settle()
        check(hints.track.id == "song-3" && reads.withLock { $0 } == 3, "Fifty simultaneous events coalesce into one read")
        hintBurst()
        hints.setSuspended(true, source: .locked)
        try await settle()
        check(reads.withLock { $0 } == 3, "Lock cancels a pending burst before it can query the player")
        print("PASS: \(count) actual async widget pipeline checks, including bootstrap, enumeration races, cover, pause, sleep and shutdown.")
    }
}

@MainActor private final class FirstWidgetWrite {
    weak var controller: NativeWidgetController?
    private(set) var didStop = false

    func stop() {
        controller?.stop()
        didStop = true
    }
}
