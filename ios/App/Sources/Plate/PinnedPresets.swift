import SlicerEngine
import SwiftUI

/// Presets for what a person has at hand: their printers in the network, and the filaments that are loaded in the one for the
/// selected preset. They come first in the lists.
struct PinnedPresets {
    struct Filament: Identifiable {
        let preset: String
        /// For example "A1, Nardo Gray" for each place where it is.
        var places: [(name: String, color: String?)]
        var id: String { preset }
    }

    struct Connected: Identifiable {
        let printer: Printer
        let preset: String
        var id: UUID { printer.id }
    }

    /// The printer in the network that the selected preset is for. Another one has other spools.
    static func printer(_ store: PrinterStore?, model: String?) -> Printer? { model.flatMap { model in store?.printers.first { $0.model == model } } }

    /// - Parameter presets: those that fit the selected printer.
    static func filaments(_ trays: [PrinterState.Tray], _ presets: [Preset]) -> [Filament] {
        var result: [Filament] = []
        for tray in trays {
            guard let material = tray.material, let preset = preset(for: tray, presets) else { continue }
            let color = tray.color.map { FilamentColors.bundled.name($0, of: tray.product ?? material) }
            let place = (name: [tray.label.fromPrinter, color].compactMap(\.self).joined(separator: ", "), color: tray.color)
            if let i = result.firstIndex(where: { $0.preset == preset.name }) { result[i].places.append(place) } else { result.append(Filament(preset: preset.name, places: [place])) }
        }
        return result
    }

    /// "Bambu PLA Matte" is "Bambu PLA Matte @BBL P1S". Without a name there is only the material, and for that the generic one.
    static func preset(for tray: PrinterState.Tray, _ presets: [Preset]) -> Preset? {
        let wanted = tray.product ?? tray.material.map { "Generic \($0)" }
        return presets.first { $0.compatible && title($0.name).caseInsensitiveCompare(wanted ?? "") == .orderedSame }
    }

    private static func title(_ name: String) -> String { name.range(of: " @").map { String(name[..<$0.lowerBound]) } ?? name }

    /// With the nozzle the printer says it has, or else the usual one.
    static func printers(_ store: PrinterStore?, _ presets: [Preset]) -> [Connected] {
        (store?.printers ?? []).compactMap { printer in
            guard let model = printer.model else { return nil }
            let fitting = presets.filter { $0.model == model && $0.system }
            let nozzle = store?.states[printer.id]?.nozzles.first?.kind?.prefix { $0 != " " }
            let preset = fitting.first { $0.nozzle.map { $0 == nozzle ?? "0.4" } ?? false } ?? fitting.first { $0.nozzle == "0.4" } ?? fitting.first
            return preset.map { Connected(printer: printer, preset: $0.name) }
        }
    }
}

/// The colour of a spool.
struct SpoolColor: View {
    /// "RRGGBB"
    let color: String?

    var body: some View {
        let parts = color.flatMap(PrinterStore.components)
        RoundedRectangle(cornerRadius: 5)
            .fill(parts.map { Color(red: Double($0[0]) / 255, green: Double($0[1]) / 255, blue: Double($0[2]) / 255) } ?? .clear)
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.subdued.opacity(0.6), lineWidth: 1) }
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
    }
}
