import simd
import SlicerEngine
import SwiftUI

extension ObjectPlacement {
    /// Four turns by 90 degrees end a tiny bit beside zero.
    var isTurned: Bool { simd_reduce_max(simd_abs(rotation)) > 0.001 }
}

/// Moves, rotates and scales the selected model with exact numbers.
struct PlacementPanel: View {
    private enum Tool: CaseIterable {
        case move, rotate, scale

        var title: LocalizedStringKey {
            switch self {
            case .move: "Move"
            case .rotate: "Rotate"
            case .scale: "Scale"
            }
        }
    }

    let workspace: Workspace
    let model: Workspace.Model
    @State private var tool = Tool.move
    @State private var keepsProportions = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(model.object.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Selected model: \((model.object.name as NSString).deletingPathExtension)")
                Spacer()
                Button { Task { await workspace.duplicate(model.id) } } label: {
                    Image(systemName: "plus.square.on.square").frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }
                    .accessibilityLabel("Duplicate")
                    .accessibilityIdentifier(AccessibilityID.Placement.duplicate)
                Button(role: .destructive) { Task { await workspace.remove(model.id) } } label: {
                    Image(systemName: "trash").frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }
                    .accessibilityLabel("Remove")
                    .accessibilityIdentifier(AccessibilityID.Placement.remove)
                Button { workspace.selected = nil } label: { Text("Done").fontWeight(.semibold).fixedSize().frame(minHeight: 44).contentShape(.rect) }
                    .accessibilityIdentifier(AccessibilityID.Placement.done)
            }
            Picker("Tool", selection: $tool) {
                ForEach(Tool.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier(AccessibilityID.Placement.tool)
            controls
            if !workspace.isInsidePlate(model) {
                Label("Reaches outside the plate", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier(AccessibilityID.Placement.outside)
            }
        }
        .tint(.actionText)
    }

    @ViewBuilder private var controls: some View {
        let placement = model.object.placement
        switch tool {
        case .move:
            row {
                field("X", placement.position.x, "mm", AccessibilityID.Placement.x) { place { $0.position.x = $1 }($0) }
                field("Y", placement.position.y, "mm", AccessibilityID.Placement.y) { place { $0.position.y = $1 }($0) }
                Button("Center") { workspace.center(model) }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier(AccessibilityID.Placement.center)
            }
        case .rotate:
            row {
                field("Z", placement.rotation.z, "°", AccessibilityID.Placement.angle) { place { $0.rotation.z = $1 }($0) }
                HStack(spacing: 10) {
                    ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.offset) { index, name in
                        Button("\(name) 90°") {
                            var axis = SIMD3<Double>.zero
                            axis[index] = 1
                            workspace.place(model.id, at: placement.rotated(by: 90, around: axis))
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Rotate 90 degrees around \(name)")
                        .accessibilityIdentifier(AccessibilityID.Placement.turn(name))
                    }
                }
                // Three in a row leave room for the plate.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
            Button { workspace.picksSide = true } label: { Text("Lay on a Side").fixedSize(horizontal: false, vertical: true) }
                .buttonStyle(.bordered)
                .disabled(workspace.picksSide)
                .accessibilityIdentifier(AccessibilityID.Placement.layOnSide)
        case .scale:
            row {
                field(String(localized: "All", comment: "All sides of a model; a percentage follows"), placement.scale.x * 100, "%", AccessibilityID.Placement.percent) { percent in
                    guard percent > 0 else { return }
                    place { $0.scale = SIMD3(repeating: $1 / 100) }(percent)
                }
                Toggle("Keep proportions", isOn: $keepsProportions).font(.footnote).fixedSize()
                    .accessibilityIdentifier(AccessibilityID.Placement.proportions)
            }
            // The sides of a turned model are not along the plate, so there a length would change the wrong one.
            if !placement.isTurned {
                row {
                    ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.offset) { index, name in
                        field(name, model.object.size[index], "", AccessibilityID.Placement.size(name)) { resize(index, to: $0) }
                    }
                    Text("mm").font(.subheadline).foregroundStyle(Color.subdued).fixedSize().accessibilityHidden(true)
                }
            } else {
                Text(ModelsSheet.size(model.object)).font(.footnote).foregroundStyle(Color.subdued)
            }
        }
    }

    private func row(@ViewBuilder _ content: () -> some View) -> some View { FittingRow { content() } }

    private func field(_ name: String, _ value: Double, _ unit: String, _ identifier: String, _ commit: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 4) {
            Text(name).font(.footnote).fixedSize().accessibilityHidden(true)
            NumberField(title: name, value: value, unit: unit, commit: commit).accessibilityIdentifier(identifier)
        }
        .font(.subheadline)
    }

    private func place(_ change: @escaping (inout ObjectPlacement, Double) -> Void) -> (Double) -> Void {
        { value in
            var placement = model.object.placement
            change(&placement, value)
            workspace.place(model.id, at: placement)
        }
    }

    private func resize(_ axis: Int, to length: Double) {
        let current = model.object.size[axis]
        guard length > 0, current > 0 else { return }
        var placement = model.object.placement
        if keepsProportions { placement.scale *= length / current } else { placement.scale[axis] *= length / current }
        workspace.place(model.id, at: placement)
    }
}

/// Side by side, or below each other when there is no room, for example with large text. It is one view for both, so that a
/// number that is still being typed stays.
private struct FittingRow: Layout {
    private let gap: CGFloat = 10, lineGap: CGFloat = 8

    private func sizes(_ subviews: Subviews) -> [CGSize] { subviews.map { $0.sizeThatFits(.unspecified) } }

    private func fits(_ sizes: [CGSize], _ width: CGFloat?) -> Bool {
        sizes.map(\.width).reduce(gap * CGFloat(max(0, sizes.count - 1)), +) <= width ?? .infinity
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = sizes(subviews), gaps = CGFloat(max(0, sizes.count - 1)), widths = sizes.map(\.width), heights = sizes.map(\.height)
        return fits(sizes, proposal.width)
            ? CGSize(width: widths.reduce(gap * gaps, +), height: heights.max() ?? 0)
            : CGSize(width: min(widths.max() ?? 0, proposal.width ?? .infinity), height: heights.reduce(lineGap * gaps, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = sizes(subviews), isRow = fits(sizes, bounds.width + 0.5)
        var x = bounds.minX, y = bounds.minY
        for (subview, size) in zip(subviews, sizes) {
            let proposal = ProposedViewSize(width: min(size.width, bounds.width), height: size.height)
            if isRow {
                subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: proposal)
                x += size.width + gap
            } else {
                subview.place(at: CGPoint(x: x, y: y), proposal: proposal)
                y += size.height + lineGap
            }
        }
    }
}
