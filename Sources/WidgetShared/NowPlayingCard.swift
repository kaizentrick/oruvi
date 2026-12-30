// Copyright (c) 2026 KaizenTrick. SPDX-License-Identifier: MIT
import AppKit
import SwiftUI
import WidgetKit

/// Shared with Settings so the preview uses the same spacing, content and colors.
struct WidgetBackdrop: View {
    let style: WidgetAppearance
    let palette: [UInt32]?
    let artwork: NSImage?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if style == .artwork, let artwork {
            GeometryReader { proxy in
                Image(nsImage: artwork)
                    .resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                    .overlay(colorScheme == .light ? Color.white.opacity(0.80) : Color.black.opacity(0.76))
            }
        } else if style != .neutral, let palette, palette.count == 4 {
            let colors = palette.map(backgroundColor)
            MeshGradient(width: 3, height: 3,
                         points: [[0, 0], [0.43, 0], [1, 0], [0, 0.62], [0.36, 0.42], [1, 0.55], [0, 1], [0.57, 1], [1, 1]],
                         colors: [colors[0], colors[2], colors[1], colors[2], colors[1], colors[3], colors[0], colors[3], colors[0]],
                         smoothsColors: true)
        } else {
            Color(nsColor: .windowBackgroundColor)
        }
    }

    private func backgroundColor(_ rgb: UInt32) -> Color {
        let light = colorScheme == .light
        let base = light ? 0.98 : 0.05
        let amount = light ? 0.32 : 0.43
        func channel(_ shift: UInt32) -> Double {
            let value = Double((rgb >> shift) & 255) / 255
            return base + (value - base) * amount
        }
        return Color(red: channel(16), green: channel(8), blue: channel(0))
    }
}

struct NowPlayingCard: View {
    let snapshot: WidgetSnapshot
    let family: WidgetFamily
    let artwork: NSImage?
    private var small: Bool { family == .systemSmall }
    private var large: Bool { family == .systemLarge }

    var body: some View {
        switch family {
        case .systemSmall:
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    cover.frame(width: 38, height: 38)
                    Spacer(minLength: 4)
                    standbyLink
                }
                heading
                Spacer(minLength: 0)
                transport
            }
        case .systemLarge:
            VStack(spacing: 9) {
                header
                cover.frame(maxWidth: .infinity, maxHeight: .infinity)
                heading.multilineTextAlignment(.center)
                transport
            }
        default:
            HStack(spacing: 14) {
                cover.frame(width: 94, height: 94)
                VStack(alignment: .leading, spacing: 5) {
                    header
                    heading
                    Spacer(minLength: 0)
                    transport
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            if !snapshot.displaySourceName.isEmpty {
                Text(snapshot.displaySourceName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary).lineLimit(1).privacySensitive()
            }
            Spacer(minLength: 4)
            standbyLink
        }
    }

    private var subtitle: String {
        if !snapshot.message.isEmpty { return snapshot.message }
        if large, let album = snapshot.album, !album.isEmpty { return snapshot.artist + " · " + album }
        return snapshot.artist
    }

    private var heading: some View {
        VStack(alignment: large ? .center : .leading, spacing: 3) {
            Text(snapshot.title)
                .font(.system(size: large ? 18 : small ? 13 : 15, weight: .semibold))
                .lineLimit(small ? 1 : 2).minimumScaleFactor(0.85)
            Text(subtitle)
                .font(.system(size: large ? 13 : 11))
                .foregroundStyle(.secondary)
                .lineLimit(small && snapshot.state == .ready ? 1 : 2)
        }
        .frame(maxWidth: .infinity, alignment: large ? .center : .leading)
        .fixedSize(horizontal: false, vertical: true)
        .privacySensitive(snapshot.state == .ready)
        .invalidatableContent()
    }

    private var cover: some View {
        Group {
            if let artwork {
                Image(nsImage: artwork).resizable().widgetAccentedRenderingMode(.fullColor)
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.06))
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: small ? 20 : 35, weight: .light)).foregroundStyle(.secondary)
                    }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: large ? 16 : 9, style: .continuous))
        .accessibilityLabel(snapshot.state == .idle && artwork != nil ? "Última portada reproducida" : "Portada de " + snapshot.title)
        .privacySensitive(artwork != nil)
    }

    private var standbyLink: some View {
        Link(destination: OruviWidgetIdentity.standbyURL) {
            Image(systemName: "rectangle.inset.filled").font(.system(size: 14, weight: .medium)).frame(width: 26, height: 26)
        }.buttonStyle(.plain).accessibilityLabel("Abrir Standby")
    }

    @ViewBuilder private var transport: some View {
        if snapshot.canControl {
            HStack(spacing: large ? 26 : small ? 8 : 14) {
                control(.previous, symbol: "backward.end.fill", title: "Anterior")
                control(.toggle, symbol: snapshot.playing ? "pause.fill" : "play.fill", title: snapshot.playing ? "Pausar" : "Reproducir")
                control(.next, symbol: "forward.end.fill", title: "Siguiente")
            }.frame(maxWidth: .infinity)
        } else if snapshot.state == .unavailable {
            Link("Revisar ajustes", destination: OruviWidgetIdentity.settingsURL)
                .font(.caption.weight(.semibold))
        } else if snapshot.state != .sleeping && snapshot.state != .ready {
            Button(intent: OruviWidgetPlaybackIntent(.refresh, snapshot: snapshot)) {
                Label(snapshot.state == .disconnected || snapshot.state == .closed ? "Conectar" : "Actualizar",
                      systemImage: "arrow.clockwise")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 26)
                    .background(.primary.opacity(0.08), in: Capsule())
            }.buttonStyle(.plain).invalidatableContent()
        }
    }

    private func control(_ action: OruviWidgetCommand, symbol: String, title: String) -> some View {
        let diameter: CGFloat = large ? 40 : 30
        return Button(intent: OruviWidgetPlaybackIntent(action, snapshot: snapshot)) {
            Image(systemName: symbol)
                .font(.system(size: (action == .toggle ? 17 : 13) + (large ? 4 : 0), weight: .semibold))
                .frame(width: diameter, height: diameter)
                .background(.primary.opacity(action == .toggle ? 0.09 : 0), in: Circle())
        }.buttonStyle(.plain)
            .disabled(action != .toggle && !snapshot.canSkip)
            .accessibilityLabel(title).invalidatableContent()
    }
}
