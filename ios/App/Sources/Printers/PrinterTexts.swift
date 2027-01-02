import SlicerEngine
import SwiftUI

extension PrinterLink {
    var title: String {
        switch self {
        case .bambuLAN: "Bambu Lab"
        case .moonraker: "Klipper (Moonraker)"
        case .octoprint: "OctoPrint"
        case .prusalink: "PrusaLink"
        case .duet: "Duet"
        case .crealityprint: "Creality"
        case .elegoolink: "Elegoo"
        case .flashforge: "Flashforge"
        case .ultimaker: "UltiMaker"
        case .repetier: "Repetier"
        case .mks: "MKS"
        case .esp3d: "ESP3D"
        case .flashair: "FlashAir"
        case .astrobox: "AstroBox"
        }
    }
}

extension PrinterState {
    var title: String {
        switch activity {
        case .connecting: String(localized: "Connecting")
        case .offline: String(localized: "Offline")
        case .idle: String(localized: "Ready", comment: "A printer that can start a print")
        case .preparing(let what): what.fromPrinter
        case .printing: String(localized: "Printing")
        case .paused: String(localized: "Paused")
        case .finished: String(localized: "Finished")
        case .failed(let why): why.fromPrinter
        }
    }

    /// Why it is offline or paused, when the printer says so.
    var reason: String? {
        switch activity {
        case .offline(let reason): reason.fromPrinter
        case .paused(let reason): reason?.fromPrinter
        default: nil
        }
    }

    var symbol: String {
        switch activity {
        case .connecting: "ellipsis"
        case .offline: "wifi.slash"
        case .idle: "checkmark.circle"
        case .preparing: "thermometer.medium"
        case .printing: "printer.fill"
        case .paused: "pause.circle"
        case .finished: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle"
        }
    }

    /// A print that is going on, whatever its phase.
    var hasPrint: Bool {
        switch activity {
        case .preparing: !isChangingFilament
        case .printing, .paused: true
        default: false
        }
    }

    /// The printer has said this, and not the app about its connection.
    var isConnected: Bool {
        switch activity {
        case .connecting, .offline: false
        default: true
        }
    }

    /// Without a print. The printer may wait for somebody at its screen.
    var isChangingFilament: Bool { activity == .preparing("Changing filament") && job == nil }

    /// "42%, 6 min left"
    var progressText: String? {
        guard hasPrint, let progress else { return nil }
        let percent = progress.formatted(.percent.precision(.fractionLength(0)))
        return remaining.map { String(localized: "\(percent), \(Format.duration($0)) left") } ?? percent
    }
}

enum Format {
    static func duration(_ seconds: Double) -> String {
        let units: Set<Duration.UnitsFormatStyle.Unit> = seconds < 3600 ? [.minutes, .seconds] : [.days, .hours, .minutes]
        return Duration.seconds(seconds.rounded()).formatted(.units(allowed: units, width: .abbreviated))
    }
}

enum FilamentText {
    /// "PLA, Jade White"
    static func details(_ material: String, _ color: String?, of product: String) -> String {
        [material, color.map { FilamentColors.bundled.name($0, of: product) }].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// The colour of a filament. Has an outline, because white filament is invisible otherwise.
struct FilamentSwatch: View {
    /// "RRGGBB"; nil for an empty tray.
    let color: String?
    var size: CGFloat = 22

    var body: some View {
        let parts = color.flatMap(PrinterStore.components)
        RoundedRectangle(cornerRadius: 5)
            .fill(parts.map { Color(red: Double($0[0]) / 255, green: Double($0[1]) / 255, blue: Double($0[2]) / 255) } ?? .clear)
            .strokeBorder(Color.subdued, style: StrokeStyle(lineWidth: 1, dash: parts == nil ? [3] : []))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
