import Foundation
import AppKit

@main
struct ReleaseVerification {
    @MainActor static func main() {
        var count = 0
        func check(_ value: Bool, _ name: String) {
            count += 1
            guard value else { fputs("FAIL: \(name)\n", stderr); exit(1) }
        }
        var mediaCheck = IdleMediaCheckState.idle
        check(mediaCheck.begin() && !mediaCheck.begin(), "a Standby media probe runs once until it completes")
        var duplicateProbes = 0
        for _ in 0..<60 {
            mediaCheck.invalidate()
            if mediaCheck.begin() { duplicateProbes += 1 }
        }
        check(duplicateProbes == 0 && mediaCheck.complete() == .waitingToRetry, "foreground changes request one fresh check after the old one finishes")
        check(mediaCheck.begin() && mediaCheck.complete() == .checking, "a fresh probe can finish normally after coalescing")
        check(mediaCheck.begin(), "a new idle period permits another probe")
        mediaCheck.invalidate()
        _ = mediaCheck.begin()
        mediaCheck.invalidate()
        check(mediaCheck.complete() == .invalidated, "disabling, locking or using Standby cancels a deferred recheck")
        let pauseStart = ContinuousClock.now
        let activationPause = IdleActivationPause(duration: .seconds(3600), at: pauseStart)
        check(activationPause.remainingSeconds(at: pauseStart) == 3600, "a one-hour pause supplies its full delay to the timer")
        check(activationPause.remainingSeconds(at: pauseStart + .milliseconds(3_599_750)) == 0.25,
              "rescheduling uses the same deadline even near expiration")
        check(activationPause.remainingSeconds(at: pauseStart + .seconds(3600)) == nil
              && activationPause.remainingSeconds(at: pauseStart + .seconds(4500)) == nil,
              "an expired pause stays expired after a long sleep")
        var idle = IdleActivationPolicy(enabled: true, delay: 300, visible: false, blocked: false,
                                        now: 1000, lastDismissed: 0, lastWake: 0)
        check(!idle.shouldActivate(idle: 0) && idle.nextCheck(idle: 0) == 300,
              "Standby waits for the earliest possible activation without polling every 30 seconds")
        idle.now += idle.nextCheck(idle: 0)
        check(!idle.shouldActivate(idle: 1) && idle.nextCheck(idle: 1) == 299,
              "input during the wait postpones activation at the next check")
        idle.now += idle.nextCheck(idle: 1)
        check(idle.shouldActivate(idle: 300), "activation is eligible at the exact new threshold")
        idle.lastWake = idle.now - 12
        idle.lastDismissed = idle.now - 4
        check(!idle.shouldActivate(idle: 300) && idle.nextCheck(idle: 300) == 296,
              "the most recent wake or dismissal still requires a full idle interval")
        check(!idle.shouldActivate(idle: .nan) && idle.nextCheck(idle: .nan) == 30,
              "a missing system reading gets a short retry")
        check(MediaProtection.foregroundProtectionReason(bundleID: "at.studio.AsideBrowser", conservative: true)?.contains("Navegador") == true,
              "a foreground Aside session triggers conservative protection")
        check(MediaProtection.foregroundProtectionReason(bundleID: "at.studio.AsideBrowser", conservative: false) == nil,
              "disabling the conservative rule leaves audio and display checks responsible")
        check(MediaProtection.foregroundProtectionReason(bundleID: "com.apple.QuickTimePlayerX", conservative: true)?.contains("vídeo") == true,
              "a video player blocks Standby before system audio sampling")
        check(MediaProtection.foregroundProtectionReason(bundleID: "com.apple.Music", conservative: true) == nil
              && MediaProtection.foregroundProtectionReason(bundleID: "at.studio.AsideBrowserFake", conservative: true) == nil,
              "the foreground rule excludes music and unrelated bundle prefixes")
        check(!MediaActivitySample().shouldProtect && MediaActivitySample(displayHeld: true).shouldProtect
              && MediaActivitySample(otherAudio: true).shouldProtect
              && MediaActivitySample(assertionsAvailable: false, audioAvailable: false).shouldProtect,
              "system media checks keep protecting audio, display use and unavailable readings")
        let cues = LRCParser.parse("[00:00.00]One\n[00:01.50]Two\n[00:03.00]\n[00:04.00]Three")
        check(cues.count == 4, "timed cue parsing")
        check(LRCParser.index(at: 1.5, in: cues) == 1, "cue boundary")
        check(LRCParser.index(at: -1, in: cues) == nil, "before first cue")
        check(LRCParser.index(at: .nan, in: cues) == nil, "nonfinite time")
        check(cues[2].text.isEmpty, "instrumental gap")
        let literal = LRCParser.parse("\u{FEFF}[00:01.2] [00:02.034] <00:01.20>time [00:12.00] and [offset:5000]\r\n")
        check(literal.map(\.time) == [1.2, 2.034] && literal.allSatisfy { $0.text == "time [00:12.00] and [offset:5000]" },
              "only leading timestamps and standalone offsets are metadata")
        let negative = LRCParser.parse("[offset:-2500]\n[00:01]Old\n[00:02]Current\n[00:02.000]Second\n[00:02.0]Current\n[00:03]Next")
        check(negative.map(\.time) == [0, 0.5] && negative.first?.text == "Current\nSecond",
              "offset preserves only the active pre-start cue and merges distinct simultaneous lines")
        let zero = LRCParser.parse("[OFFSET:-2000]\n[00:01]Previous\n[00:02]\n[00:03]Next")
        check(zero.first?.text.isEmpty == true && zero.first?.time == 0, "an actual cue at zero overrides an earlier cue")
        check(LRCParser.parse("[offset:+200]\n[00:01]One").first?.time == 1.2, "positive offsets retain their timing convention")
        check(LRCParser.parse("Cover art [00:05] must not be a cue\n[00:61]Invalid").isEmpty, "timestamps in prose and invalid seconds are ignored")
        let simultaneous = (0..<4000).map { "[00:01]Line \($0)" }.joined(separator: "\n")
        let merged = LRCParser.parse(simultaneous)
        check(merged.count == 1 && merged.first?.text.components(separatedBy: "\n").count == 4000
              && merged.first?.text.hasSuffix("Line 3999") == true, "many simultaneous lines merge in file order")
        let expanded = (0..<64).map { String(format: "[00:%02d.%03d]", $0 / 2, $0 % 2) }.joined()
            + String(repeating: "x", count: 64_000)
        check(LRCParser.parse(expanded).isEmpty, "repeated stamps cannot expand a bounded input indefinitely")
        let anchor = PlaybackAnchor(position: 10, uptime: 20, duration: 60, playing: true)
        check(anchor.value(at: 25) == 15, "monotonic playback")
        check(anchor.value(at: 100) == 60, "duration clamp")
        let fast = PlaybackAnchor(position: 10, uptime: 20, duration: 60, playing: true, rate: 2)
        check(fast.value(at: 25) == 20 && fast.delay(until: 22, at: 25) == 1, "Lyric cues follow playback speed")
        check(fast.delay(until: 61, at: 25) == nil, "A cue past the end cannot repeatedly wake the timer")
        let paused = PlaybackAnchor(position: 10, uptime: 20, duration: 60, playing: false)
        check(paused.value(at: 25) == 10 && paused.delay(until: 12, at: 25) == nil, "Pause freezes the lyric clock")
        check(PlaybackTime.format(121.9) == "2:01" && PlaybackTime.format(-2) == "0:00", "Playback time rounds down and clamps negative remaining time")
        check(PlaybackTime.format(.greatestFiniteMagnitude) == "—" && PlaybackTime.format(.nan) == "—", "Unknown or out-of-range media time never traps")
        let firstTrack = TrackIdentity(id: "first", title: "First", artist: "", album: "", duration: 100)
        let recording = TrackIdentity(id: "a", title: "Ámbar (feat. Luz)", artist: "Mar", album: "Día - Single", duration: 180)
        func matches(_ title: String = "Ambar", artist: String = "Mar & Luz", album: String = "Dia", duration: Double = 180) -> Bool {
            RecordingMatcher.matches(track: recording, title: title, artist: artist, album: album, duration: duration)
        }
        check(matches() && matches("Ámbar (ft. Luz)", artist: "Mar", duration: 181.5),
              "Accent and single suffix variants can move a guest credit from title to artist")
        check(!matches(artist: "Mar") && !matches(artist: "Mar & Sol") && !matches(artist: "Mar Luz"), "Guest credits must agree")
        let remix = TrackIdentity(id: "m", title: "Brisa (Norte Remix)", artist: "Mar, Luz Azul & Duna", album: "Marea", duration: 240)
        func matchesRemix(_ title: String, _ artist: String) -> Bool {
            RecordingMatcher.matches(track: remix, title: title, artist: artist, album: "Marea", duration: 241)
        }
        check(matchesRemix("Brisa - Norte Remix", "Mar;Duna;Luz Azul") &&
              matchesRemix("Brisa (Norte Remix) [feat. Duna & Luz Azul]", "Mar"),
              "Equivalent remix credits can reorder guests or move them to the title")
        check(!matchesRemix("Brisa", "Mar, Luz Azul & Duna") && !matchesRemix("Brisa (Norte Remix)", "Duna, Mar & Luz Azul") &&
              !matchesRemix("Brisa (Norte Remix)", "Mar, Luz & Azul Duna"), "Reject alternate cuts, leads and merged artist names")
        check(!matches(album: "Dia Deluxe") && !matches(album: ""), "Never substitute a different or missing release")
        check(!matches("Ambar (Live)") && !matches("Ambar Remix"), "Preserve recording version qualifiers")
        check(!matches(duration: 184) && !matches(duration: .nan), "Reject other cuts and invalid durations")
        var albumMate = recording
        albumMate.id = "a2"; albumMate.title = "Otro"
        var differentRelease = albumMate
        differentRelease.album = "Noche"
        var origin = ArtworkOrigin<String>()
        check(origin.accept("A", for: recording) == "A" && origin.accept("A", for: albumMate) == "A",
              "Tracks from the same album may share artwork")
        check(origin.accept(nil, for: differentRelease) == nil && origin.accept("A", for: differentRelease) == nil
              && origin.accept("A", for: differentRelease) == nil, "Missing or repeated updates cannot transfer another album's cover")
        check(origin.accept("B", for: differentRelease) == "B", "Accept the delayed replacement immediately")
        var otherPlayer = recording
        otherPlayer.sourceID = "com.spotify.client"
        check(!PlaybackRecovery.sameRecording(recording, otherPlayer), "Different players cannot accidentally share an ID")
        var nextTrack = firstTrack
        nextTrack.id = "next"
        var scrub = PlaybackScrub.idle
        scrub.update(fraction: 0.25, on: firstTrack)
        check(scrub.preview(on: firstTrack) == 0.25 && scrub.preview(on: nextTrack) == nil,
              "A preview stays tied to the track that began the drag")
        scrub.update(fraction: 0.5, on: nextTrack)
        scrub.update(fraction: 0.75, on: firstTrack)
        check(scrub.finish(fraction: 0.75, on: firstTrack, duration: 100) == nil,
              "The same drag cannot bind to a different track or revive after switching back")
        scrub.update(fraction: 0.5, on: nextTrack)
        scrub.invalidate()
        scrub.update(fraction: 0.6, on: nextTrack)
        check(scrub.finish(fraction: 0.6, on: nextTrack, duration: 100) == nil,
              "Loss of seek capability cancels the gesture even if it returns before release")
        scrub.update(fraction: 0.5, on: nextTrack)
        check(scrub.finish(fraction: 0.75, on: nextTrack, duration: 120) == 90 && scrub.preview(on: nextTrack) == nil,
              "A fresh drag seeks using the current duration and clears its preview")
        var render = RenderPolicy(visible: true, onBattery: false, lowPower: false, hot: false, reduceMotion: false, mode: .adaptive)
        check(RenderPolicy.meshSize(for: CGSize(width: 3840, height: 2160)) == CGSize(width: 960, height: 540),
              "A 4K gradient uses one sixteenth of the original pixel count")
        check(RenderPolicy.meshSize(for: CGSize(width: 1080, height: 1920)) == CGSize(width: 540, height: 960),
              "Portrait screens preserve the mesh aspect ratio")
        check(RenderPolicy.meshSize(for: CGSize(width: 512, height: 384)) == CGSize(width: 512, height: 384)
              && RenderPolicy.meshSize(for: .zero) == .zero, "No upscaling or allocations for empty bounds")
        check(render.framesPerSecond == 24, "standby adapts to 24 fps on AC power")
        render.onBattery = true
        check(render.framesPerSecond == 0, "adaptive standby keeps the mesh static on battery")
        render.mode = .fluid
        check(render.framesPerSecond == 12, "fluid standby budgets 12 fps on battery")
        render.onBattery = false
        check(render.framesPerSecond == 30, "fluid standby budgets 30 fps on AC power")
        let fluid = render
        render.lowPower = true
        check(render.framesPerSecond == 0, "macOS Low Power Mode stops the mesh")
        render = fluid; render.hot = true
        check(render.framesPerSecond == 0, "thermal pressure stops the mesh")
        render = fluid; render.reduceMotion = true
        check(render.framesPerSecond == 0, "Reduce Motion stops the mesh")
        render = fluid; render.mode = .saver
        check(render.framesPerSecond == 0, "Oruvi energy saver stops the mesh")
        render = fluid; render.visible = false
        check(render.framesPerSecond == 0 && render.pollingInterval(playing: true) == nil, "hidden Standby needs neither animation frames nor its fast sampling cadence")
        var recovery = PlaybackRecovery()
        recovery.succeed(at: 10); recovery.fail()
        check(recovery.waiting && recovery.retryInterval <= 1, "quick failure recovery")
        recovery.succeed(at: 20)
        check(!recovery.waiting, "valid sample restores state")
        check(!recovery.observeStopped(at: 20.1, minimumDuration: 1.2) &&
              !recovery.observeStopped(at: 20.2, minimumDuration: 1.2),
              "two close stop notifications do not prove that Music has emptied its queue")
        recovery.succeed(at: 20.3)
        check(!recovery.observeStopped(at: 22, minimumDuration: 1.2) &&
              recovery.observeStopped(at: 23.3, minimumDuration: 1.2), "a real stop is still confirmed after recovery")
        recovery.observeMusicClock(at: 30, position: 25, changed: true)
        recovery.observeMusicClock(at: 30.1, position: 25, changed: false)
        check(recovery.checkingMusicClock(at: 30.2), "a duplicate early sample is not proof that the seek settled")
        recovery.observeMusicClock(at: 30.6, position: 0, changed: false)
        check(recovery.checkingMusicClock(at: 30.7), "a temporary return to zero gets another read")
        recovery.observeMusicClock(at: 31.1, position: 25.3, changed: false)
        check(!recovery.checkingMusicClock(at: 31.2), "a confirmed position returns polling to the energy policy")
        recovery.observeMusicClock(at: 50, position: 0, changed: true)
        check(!recovery.checkingMusicClock(at: 52.5), "a stalled player cannot cause permanent rapid polling")
        for width in stride(from: 480.0, through: 2560.0, by: 160) {
            for height in stride(from: 320.0, through: 1200.0, by: 80) {
                let size = CGSize(width: width, height: height)
                let off = MusicLayoutMetrics(size: size, lyrics: false), on = MusicLayoutMetrics(size: size, lyrics: true)
                check(off.cover == on.cover && off.playerWidth == on.playerWidth && off.spacing == on.spacing, "toggle must not resize text or artwork")
                check(on.cover >= 0 && on.cover.isFinite, "finite geometry")
                if on.supportsSidebar { check(on.playerWidth + on.gap + on.lyricsWidth <= width + 1, "sidebar fits viewport") }
                else {
                    let stage = LyricsStageMetrics(compact: on.compact, heightBudget: on.cover)
                    let cues = CGFloat((stage.previous > 0 ? 1 : 0) + (stage.next > 0 ? 1 : 0))
                    check(stage.active + stage.previous + stage.next + stage.spacing * cues <= on.cover &&
                          stage.loading <= on.cover, "lyrics replacing the cover fit the artwork area")
                }
            }
        }
        let smallLyrics = LyricsStageMetrics(compact: true, heightBudget: 52)
        check(smallLyrics.active == 52 && smallLyrics.previous == 0 && smallLyrics.next == 0 && smallLyrics.activeLineLimit == 2,
              "a short artwork area keeps the active lyric legible before adding neighboring lines")
        let fullLyrics = LyricsStageMetrics(compact: false)
        check(fullLyrics.previous == 45 && fullLyrics.active == 144 && fullLyrics.next == 55,
              "the normal sidebar keeps both neighboring cues")
        let narrowColumns = EditorialLayoutMetrics(windowWidth: 480, inset: 28)
        check(narrowColumns.width == 424 && narrowColumns.musicWidth > 200,
              "the clock and music columns retain usable space at the minimum window width")
        let normalColumns = EditorialLayoutMetrics(windowWidth: 1180, inset: 54)
        check(normalColumns.width == 1072 && normalColumns.clockWidth == 1072 * 0.43 && normalColumns.gap == 59,
              "ordinary displays keep their clock proportion and column spacing")
        let wideColumns = EditorialLayoutMetrics(windowWidth: 5120, inset: 64)
        check(wideColumns.width == 1240 && wideColumns.clockWidth < 540 && wideColumns.musicWidth > 600,
              "the clock cannot claim the right column on an ultrawide display")
        check(abs(wideColumns.clockWidth + wideColumns.gap + wideColumns.musicWidth - wideColumns.width) < 0.01,
              "the two columns and their gap fit within the same width budget")
        for text in ["account/oruvi", "brand-team/Oruvi.app", "org/my_repo"] {
            check(UpdateConfiguration.feed(for: text)?.scheme == "https", "secure release feed")
        }
        for text in ["a/..", "a/.", "https://evil.test/a", "a/b/c", "a/b?x", "a/b#x", "a/b\nfoo", "/a", "a/"] {
            check(UpdateConfiguration.feed(for: text) == nil, "invalid release target")
        }
        check(AmbientTypeface.rounded.name == "SF Pro Rounded", "native rounded typeface")
        check(AmbientTypeface.allCases.filter(\.isAppleSystem).count == 6, "six system typography options")
        check(ClockWeight.allCases.count == 9, "nine system weights")
        for font in AmbientTypeface.allCases.filter(\.installed) {
            check(font.native(size: 30).pointSize == 30, "native font resolves without downloading")
            if !font.isAppleSystem {
                let choices = font.clockWeights
                let names = choices.map { font.native(size: 30, weight: $0.native).fontName }
                check(choices.contains(.regular) && Set(names).count == choices.count,
                      "every named weight in Settings selects a distinct font face")
                check(choices.contains(font.displayedClockWeight(.black)),
                      "existing saved weights resolve to a choice the current family can render")
            }
        }
        if AmbientTypeface.avenir.installed {
            check(AmbientTypeface.avenir.clockWeights.contains(.medium) &&
                  AmbientTypeface.avenir.native(size: 30, weight: .medium).fontName != AmbientTypeface.avenir.native(size: 30).fontName,
                  "Avenir's real medium face differs from its regular face")
        }
        print("PASS: \(count) release checks. Geometry, lyrics, recovery, typography and update target validation.")
    }
}
