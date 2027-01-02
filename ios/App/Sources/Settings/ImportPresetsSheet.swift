import SlicerEngine
import SwiftUI
import UniformTypeIdentifiers

/// Files of the desktop app with presets.
enum PresetFile {
    static let extensions = ["orca_printer", "orca_filament", "orca_bundle", "zip", "json"]
    static let types = extensions.compactMap { UTType(filenameExtension: $0) }
    static func isOne(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }
}

/// Shows what is in a file with presets before anything changes.
struct ImportPresetsSheet: View {
    let workspace: Workspace
    let file: Workspace.PresetImport
    /// Names of presets that exist here and should be replaced, by kind.
    @State private var replacing: Set<String> = []
    @State private var isImporting = false
    @Environment(\.dismiss) private var dismiss

    private func id(_ preset: FilePreset) -> String { "\(preset.kind.map { "\($0)" } ?? "")/\(preset.name)" }
    private func isWanted(_ preset: FilePreset) -> Bool { preset.problem == nil && (!preset.exists || replacing.contains(id(preset))) }

    var body: some View {
        let wanted = file.presets.filter(isWanted), vendors = Set(wanted.compactMap(\.vendor)).sorted(), gcode = wanted.flatMap(\.gcode)
        NavigationStack {
            List {
                if !gcode.isEmpty {
                    let names = Set(gcode.map { workspace.settings.definitions[$0]?.title ?? $0 }).sorted().formatted(.list(type: .and))
                    Section {
                        Label("These presets have G-code of their own, which moves the printer: \(names). Import them only if you trust who made them.", systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier(AccessibilityID.ImportPresets.gcode)
                    }
                }
                ForEach([PresetKind.printer, .process, .filament], id: \.self) { kind in section(kind, file.presets.filter { $0.kind == kind }) }
                section(nil, file.presets.filter { $0.kind == nil })
                if !vendors.isEmpty {
                    Section { Text("Also adds the presets of \(vendors.map(name).formatted(.list(type: .and))).").font(.footnote) }
                }
            }
            .navigationTitle("Import Presets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.accessibilityIdentifier(AccessibilityID.ImportPresets.cancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") {
                        isImporting = true
                        Task {
                            await workspace.importPresets(file, replacing: names(wanted.filter(\.exists)))
                            isImporting = false
                            if workspace.failure == nil { dismiss() }
                        }
                    }
                    .disabled(wanted.isEmpty || isImporting)
                    .accessibilityIdentifier(AccessibilityID.ImportPresets.start)
                }
            }
        }
        .failureAlert(workspace)
        .interactiveDismissDisabled(isImporting)
        .blocksMenuBar()
    }

    private func name(_ vendor: String) -> String { workspace.vendors.first { $0.id == vendor }?.name ?? vendor }

    private func names(_ presets: [FilePreset]) -> PresetNames {
        var names = PresetNames()
        for kind in PresetKind.allCases { names[kind] = presets.filter { $0.kind == kind }.map(\.name) }
        return names
    }

    @ViewBuilder private func section(_ kind: PresetKind?, _ presets: [FilePreset]) -> some View {
        if !presets.isEmpty {
            Section {
                ForEach(presets, id: \.name) { preset in
                    VStack(alignment: .leading, spacing: 4) {
                        if preset.exists, preset.problem == nil {
                            Toggle(isOn: Binding(get: { replacing.contains(id(preset)) }, set: { if $0 { replacing.insert(id(preset)) } else { replacing.remove(id(preset)) } })) {
                                Text(preset.name)
                                Text("Replace the one you have").font(.footnote).foregroundStyle(Color.subdued)
                            }
                            .accessibilityIdentifier(AccessibilityID.ImportPresets.replace(preset.name))
                        } else {
                            Text(preset.name).foregroundStyle(preset.problem == nil ? Color.primary : Color.subdued)
                        }
                        if let problem = preset.problem {
                            Label(problem.translated, systemImage: "xmark.octagon.fill").font(.footnote).foregroundStyle(.red)
                        }
                        ForEach(Array(preset.warnings.enumerated()), id: \.offset) { _, warning in
                            Label(warning.text.translated, systemImage: "info.circle").font(.footnote).foregroundStyle(Color.subdued)
                        }
                    }
                    .accessibilityIdentifier(AccessibilityID.ImportPresets.preset(preset.name))
                }
            } header: {
                Text(kind == .printer ? "Printer" : kind == .process ? "Process" : kind == .filament ? "Filament" : "Other").foregroundStyle(Color.subdued)
            }
        }
    }
}

/// One of a person's own presets as a file of the desktop app, written only when somebody shares it.
nonisolated struct SharedPreset: Transferable {
    let name: String
    let write: @Sendable () async throws -> URL

    @MainActor init(_ name: String, _ kind: PresetKind, workspace: Workspace) {
        // A printer takes everything along that fits it.
        let end = kind == .printer ? "orca_printer" : kind == .filament ? "orca_filament" : "zip"
        self.name = Workspace.fileName(name + "." + end)
        write = { [fileName = Workspace.fileName(name + "." + end)] in try await workspace.exportPreset(kind, name, as: fileName) }
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { SentTransferredFile(try await $0.write()) }.suggestedFileName { $0.name }
    }
}
