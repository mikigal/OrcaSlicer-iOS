import simd
import SlicerEngine
import SwiftUI

extension PaintKind {
    var title: String {
        switch self {
        case .supports: String(localized: "Supports")
        case .seam: String(localized: "Seam")
        case .filaments: String(localized: "Filaments")
        case .fuzzySkin: String(localized: "Fuzzy Skin")
        }
    }
}

/// Controls for painting on a model.
struct PaintPanel: View {
    let workspace: Workspace
    @Bindable var session: PaintSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { Task { await workspace.finishPainting(keeps: false) } } label: { Text("Cancel").fixedSize().frame(minHeight: 44).contentShape(.rect) }
                    .accessibilityIdentifier(AccessibilityID.Paint.cancel)
                Spacer()
                Text(session.kind.title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button { Task { await workspace.finishPainting(keeps: true) } } label: { Text("Done").fontWeight(.semibold).fixedSize().frame(minHeight: 44).contentShape(.rect) }
                    .accessibilityIdentifier(AccessibilityID.Paint.done)
            }
            if session.kind == .supports, workspace.supportsAreOff {
                HStack {
                    Text("Supports are turned off, so nothing is printed from this.").font(.footnote).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { Task { await workspace.turnSupportsOn() } } label: { Text("Turn On").fixedSize().frame(minHeight: 44).contentShape(.rect) }
                        .font(.footnote.weight(.semibold))
                        .accessibilityIdentifier(AccessibilityID.Paint.turnOn)
                }
            }
            values
            HStack {
                Picker("Brush", selection: $session.tool) {
                    Text("Ball").tag(PaintSession.Tool.sphere)
                    Text("Circle").tag(PaintSession.Tool.circle)
                    if session.kind != .seam { Text("Fill").tag(PaintSession.Tool.fill) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier(AccessibilityID.Paint.tool)
                Button { session.clear() } label: { Image(systemName: "eraser.line.dashed").frame(minWidth: 44, minHeight: 36).contentShape(.rect) }
                    .accessibilityLabel("Remove All Paint")
                    .accessibilityIdentifier(AccessibilityID.Paint.clear)
            }
            if session.tool == .fill {
                slider("Edge Angle", value: $session.angle, in: 0...90, unit: "°", digits: 0)
            } else {
                slider("Size", value: $session.radius, in: 0.5...8, unit: "mm", digits: 1)
            }
            if session.kind == .supports, session.value == 1 {
                Toggle("Only on Overhangs", isOn: $session.onlyOverhangs).font(.footnote)
                    .accessibilityIdentifier(AccessibilityID.Paint.overhangs)
            }
        }
        .tint(.actionText)
    }

    @ViewBuilder private var values: some View {
        if session.kind == .filaments {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(session.values, id: \.self) { value in choice(value, "\(value)", session.color(of: value)) }
                    choice(0, String(localized: "Erase"), nil)
                }
            }
            .scrollIndicators(.hidden)
        } else {
            Picker("Paint", selection: $session.value) {
                Text(session.kind == .supports ? "Support" : session.kind == .seam ? "Seam" : "Rough").tag(1)
                if session.values.count > 1 { Text("Block").tag(2) }
                Text("Erase").tag(0)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier(AccessibilityID.Paint.value)
        }
    }

    private func choice(_ value: Int, _ name: String, _ color: SIMD4<UInt8>?) -> some View {
        Button { session.value = value } label: {
            HStack(spacing: 6) {
                if let color {
                    RoundedRectangle(cornerRadius: 4).fill(Color(red: Double(color.x) / 255, green: Double(color.y) / 255, blue: Double(color.z) / 255)).frame(width: 20, height: 20)
                }
                Text(name).font(.subheadline)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .background(session.value == value ? Color(.tertiarySystemFill) : .clear, in: .rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(color == nil ? name : String(localized: "Filament \(name)"))
        .accessibilityAddTraits(session.value == value ? .isSelected : [])
        .accessibilityIdentifier(AccessibilityID.Paint.filament(value))
    }

    private func slider(_ title: LocalizedStringKey, value: Binding<Float>, in range: ClosedRange<Float>, unit: String, digits: Int) -> some View {
        HStack {
            Text(title).font(.footnote)
            Slider(value: value, in: range) { Text(title) }
                .accessibilityIdentifier(AccessibilityID.Paint.size)
            Text(verbatim: "\(Double(value.wrappedValue).formatted(.number.precision(.fractionLength(digits)))) \(unit)").font(.footnote.monospacedDigit()).fixedSize().frame(minWidth: 56, alignment: .trailing)
        }
    }
}
