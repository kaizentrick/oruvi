// Copyright (c) 2026 KaizenTrick. SPDX-License-Identifier: MIT
import SwiftUI
import WidgetKit

struct NativeWidgetSettings: View {
    @Bindable private var widgets = NativeWidgetController.shared
    @State private var family = WidgetFamily.systemMedium

    var body: some View {
        Section {
            VStack(spacing: 16) {
                Picker("Tamaño de la vista previa", selection: $family) {
                    Text("Pequeño").tag(WidgetFamily.systemSmall)
                    Text("Mediano").tag(WidgetFamily.systemMedium)
                    Text("Grande").tag(WidgetFamily.systemLarge)
                }
                .labelsHidden().pickerStyle(.segmented)
                .frame(maxWidth: 320)
                .accessibilityIdentifier("widgets.preview.size")
                preview
                Text("Para añadirlo, haz clic secundario en el escritorio, elige Editar widgets y busca Oruvi. Ahí eliges el tamaño.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        } header: {
            Text("Vista previa")
        }
        Section("Apariencia") {
            Picker("Fondo", selection: $widgets.appearance) {
                ForEach(WidgetAppearance.allCases, id: \.self) { style in
                    Text(style.title).tag(style)
                }
            }.pickerStyle(.segmented).accessibilityIdentifier("widgets.appearance")
            Toggle("Conservar la última portada al detener la música", isOn: $widgets.keepsLastCover)
                .accessibilityIdentifier("widgets.keepsLastCover")
        }
        Section("Conexión") {
            HStack(spacing: 10) {
                Image(systemName: widgets.sharingVerified ? "checkmark.circle.fill" : "square.grid.2x2")
                    .foregroundStyle(widgets.sharingVerified ? Color.green : Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(widgets.status).fixedSize(horizontal: false, vertical: true)
                    if widgets.sharingVerified, let date = widgets.lastPublishedAt {
                        Text("Última sincronización · " + date.formatted(date: .omitted, time: .standard))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                Button("Actualizar") { widgets.refreshNow() }
                    .help("Conectar y actualizar widgets sin iniciar ni pausar la reproducción")
                    .accessibilityIdentifier("widgets.refresh")
            }
            Text("macOS decide cuándo actualiza el escritorio. Si el widget se queda atrás, pulsa Actualizar. Tu música seguirá como está.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var preview: some View {
        let (snapshot, image) = widgets.preview()
        let compact = family == .systemSmall
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return NowPlayingCard(snapshot: snapshot, family: family, artwork: image)
            .padding(16)
            .frame(maxWidth: compact ? 160 : 344)
            .frame(height: family == .systemLarge ? 344 : 160)
            .background { WidgetBackdrop(style: widgets.appearance, palette: snapshot.artworkPalette, artwork: image) }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.10)))
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Vista previa del widget. " + snapshot.title + ". " + snapshot.artist)
    }
}

@MainActor extension StandbyModel {
    func showNativeWidgetSettings() {
        showWindow()
        settingsSection = .widgets
        settingsOpen = true
    }
}
