import Foundation

/// Names for the colours of filaments: Bambu Lab's own, as they are printed on the spools, and plain ones for all others.
struct FilamentColors {
    struct Entry: Decodable, Equatable {
        /// Bambu Lab's number of the filament.
        let id: String
        /// For example "PLA Basic".
        let product: String
        let name: String
    }

    static let bundled = FilamentColors(Bundle.main.url(forResource: "Settings", withExtension: nil)?.appending(path: "filament-colors.json"))

    private let entries: [String: [Entry]]

    init(_ file: URL?) {
        entries = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: [Entry]].self, from: $0) } ?? [:]
    }

    /// - Parameter filament: a preset or product, for example "Bambu PLA Basic @BBL X1C", or only "PLA".
    func name(_ color: String, of filament: String) -> String {
        let digits = String(color.trimmingPrefix("#").prefix(6)).uppercased()
        let fitting = (entries[digits] ?? []).filter { filament.contains($0.product) || $0.product == filament || $0.product.hasPrefix(filament + " ") }
        // "PLA Basic" and not "PLA" for a preset that has both in its name.
        let longest = fitting.map(\.product.count).max() ?? 0
        let names = Set(fitting.filter { filament.contains($0.product) ? $0.product.count == longest : true }.map(\.name))
        // Several products can have this colour under different names, and then none of them is sure.
        return names.count == 1 ? names.first! : Self.plain(digits)
    }

    /// What anybody would call it.
    static func plain(_ color: String) -> String {
        guard let parts = PrinterStore.components(color) else { return "" }
        let (r, g, b) = (Double(parts[0]) / 255, Double(parts[1]) / 255, Double(parts[2]) / 255)
        let high = max(r, g, b), low = min(r, g, b), range = high - low, saturation = high == 0 ? 0 : range / high
        if high < 0.16 { return String(localized: "Black") }
        if saturation < 0.12 { return high > 0.9 ? String(localized: "White") : high > 0.65 ? String(localized: "Light Gray") : String(localized: "Gray") }
        let hue = (high == r ? (g - b) / range + (g < b ? 6 : 0) : high == g ? (b - r) / range + 2 : (r - g) / range + 4) * 60
        switch hue {
        case 15..<45: return high < 0.65 ? String(localized: "Brown") : saturation < 0.45 ? String(localized: "Beige") : String(localized: "Orange")
        case 45..<70: return String(localized: "Yellow")
        case 70..<165: return String(localized: "Green")
        case 165..<195: return String(localized: "Turquoise")
        case 195..<255: return String(localized: "Blue")
        case 255..<290: return String(localized: "Purple")
        case 290..<345: return String(localized: "Pink")
        default: return saturation < 0.5 && high > 0.8 ? String(localized: "Pink") : String(localized: "Red")
        }
    }
}
