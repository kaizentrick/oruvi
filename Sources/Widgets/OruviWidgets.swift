// Copyright (c) 2026 KaizenTrick. SPDX-License-Identifier: MIT
import AppKit
import SwiftUI
import WidgetKit
import AppIntents

struct OruviWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}
struct OruviWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> OruviWidgetEntry {
        OruviWidgetEntry(date: Date(), snapshot: .placeholder())
    }
    func getSnapshot(in context: Context, completion: @escaping (OruviWidgetEntry) -> Void) {
        let now = Date()
        completion(OruviWidgetEntry(date: now, snapshot: context.isPreview ? .placeholder(at: now) : current(at: now)))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<OruviWidgetEntry>) -> Void) {
        if context.isPreview {
            completion(Timeline(entries: [placeholder(in: context)], policy: .never)); return
        }
        // Hint is metadata-free and never sends a playback command or opts in.
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(OruviWidgetIdentity.requested), object: nil, userInfo: nil, deliverImmediately: true)
        // Give the running host one bounded, asynchronous opportunity to publish.
        // Reading before the hint used to archive the empty state for 15 minutes.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.6) {
            let now = Date()
            let value = current(at: now)
            var entries = [OruviWidgetEntry(date: now, snapshot: value)]
            if let expiry = WidgetTimelinePolicy.expiry(of: value, at: now) {
                entries.append(OruviWidgetEntry(date: expiry, snapshot: WidgetSnapshotRead.expired.presentation(at: expiry)))
            }
            completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(900))))
        }
    }
    private func current(at date: Date = Date()) -> WidgetSnapshot {
        WidgetSnapshotStore.shared().load(at: date).presentation(at: date)
    }
}

@main
struct OruviNowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: OruviWidgetIdentity.kind, provider: OruviWidgetProvider()) { entry in
            OruviWidgetView(snapshot: entry.snapshot)
        }
        .configurationDisplayName("Música y Standby")
        .description("Controla lo que se reproduce en tu Mac y abre Standby desde el escritorio.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct OruviWidgetView: View {
    let snapshot: WidgetSnapshot
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.redactionReasons) private var redactionReasons

    var body: some View {
        let image = snapshot.artwork.flatMap(NSImage.init(data:))
        NowPlayingCard(snapshot: snapshot, family: family, artwork: image)
            .containerBackground(for: .widget) {
                if renderingMode == .fullColor, !redactionReasons.contains(.privacy) {
                    WidgetBackdrop(style: snapshot.backgroundStyle, palette: snapshot.artworkPalette, artwork: image)
                        .privacySensitive(snapshot.artwork != nil)
                } else {
                    Color(nsColor: .windowBackgroundColor)
                }
            }
            .widgetURL(playerURL)
    }

    private var playerURL: URL {
        switch snapshot.sourceID {
        case "com.apple.Music": return OruviWidgetIdentity.musicURL
        case "com.spotify.client": return OruviWidgetIdentity.spotifyURL
        default: return OruviWidgetIdentity.playerURL
        }
    }
}
