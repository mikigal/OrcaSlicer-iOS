import SlicerEngine
import SlicerRenderer
import SwiftUI

/// What the colours of the preview mean, and which lines it shows.
struct LegendSheet: View {
    let statistics: ToolpathStatistics
    @Binding var style: ToolpathStyle
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Color By", selection: $style.coloring) {
                        ForEach(ToolpathColoring.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier(AccessibilityID.Preview.coloring)
                    if let range = statistics.range(of: style.coloring) { scale(range) }
                }
                Section {
                    ForEach(statistics.roles, id: \.role) { role, share in
                        Toggle(isOn: Binding(get: { !style.hidden.contains(role) }, set: { isOn in
                            if isOn { style.hidden.remove(role) } else { style.hidden.insert(role) }
                        })) {
                            HStack(spacing: 10) {
                                if style.coloring == .lineType {
                                    RoundedRectangle(cornerRadius: 4).fill(Color(ToolpathColors.color(of: role))).frame(width: 18, height: 18)
                                        .accessibilityHidden(true)
                                }
                                Text(role.title)
                                Spacer()
                                Text(share.formatted(.percent.precision(.fractionLength(share < 0.1 ? 1 : 0)))).foregroundStyle(Color.subdued).monospacedDigit()
                            }
                        }
                        .accessibilityIdentifier(AccessibilityID.Preview.role("\(role)"))
                    }
                } header: {
                    Text("Lines").foregroundStyle(Color.subdued)
                } footer: {
                    Text("Percent of the printed material").foregroundStyle(Color.subdued)
                }
            }
            .navigationTitle("Legend")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier(AccessibilityID.Preview.legendDone) }
            }
        }
        // The preview stays visible and usable above, to see what changes.
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        // Half-height sheets are translucent, and a bright model below makes the text hard to read.
        .presentationBackground(Color(.systemGroupedBackground))
    }

    private func scale(_ range: ClosedRange<Float>) -> some View {
        VStack(spacing: 4) {
            LinearGradient(colors: ToolpathColors.rampColors.map { Color($0) }, startPoint: .leading, endPoint: .trailing)
                .frame(height: 14)
                .clipShape(.capsule)
            HStack {
                Text(style.coloring.format(range.lowerBound))
                Spacer()
                Text(style.coloring.format((range.lowerBound + range.upperBound) / 2))
                Spacer()
                Text(style.coloring.format(range.upperBound))
            }
            .font(.footnote.monospacedDigit())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("From \(style.coloring.format(range.lowerBound)) to \(style.coloring.format(range.upperBound))")
        .accessibilityIdentifier(AccessibilityID.Preview.scale)
    }
}

private extension Color {
    init(_ rgb: SIMD3<Double>) { self.init(red: rgb.x, green: rgb.y, blue: rgb.z) }
}

extension ToolpathColoring {
    var title: String {
        switch self {
        case .lineType: "Line Type"
        case .speed: "Speed"
        case .lineWidth: "Line Width"
        case .layerHeight: "Layer Height"
        }
    }

    func format(_ value: Float) -> String {
        switch self {
        case .lineType: ""
        case .speed: "\(Double(value).formatted(.number.precision(.fractionLength(0)))) mm/s"
        case .lineWidth, .layerHeight: "\(Double(value).formatted(.number.precision(.fractionLength(2)))) mm"
        }
    }
}

extension PreviewRole {
    /// Upstream's names.
    var title: String {
        switch self {
        case .none: "Undefined"
        case .innerWall: "Inner Wall"
        case .outerWall: "Outer Wall"
        case .overhangWall: "Overhang Wall"
        case .sparseInfill: "Sparse Infill"
        case .solidInfill: "Internal Solid Infill"
        case .topSurface: "Top Surface"
        case .bottomSurface: "Bottom Surface"
        case .ironing: "Ironing"
        case .bridge: "Bridge"
        case .internalBridge: "Internal Bridge"
        case .gapInfill: "Gap Infill"
        case .skirt: "Skirt"
        case .brim: "Brim"
        case .support: "Support"
        case .supportInterface: "Support Interface"
        case .supportTransition: "Support Transition"
        case .primeTower: "Prime Tower"
        case .custom: "Custom"
        }
    }
}
