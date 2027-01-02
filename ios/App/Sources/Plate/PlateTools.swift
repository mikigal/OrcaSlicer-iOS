import simd
import SlicerEngine
import SwiftUI

/// Tools for the models in a corner of the plate, and what they ask for.
struct PlateTools: View {
    let workspace: Workspace

    var body: some View {
        ZStack {
            menu.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(12)
            if workspace.picksSide { question }
            if let points = workspace.measured { measuring(points) }
            if let tool = workspace.runningTool {
                ProgressView(tool == .orient ? "Orienting" : tool == .arrange ? "Arranging" : "Simplifying").padding().background(.regularMaterial, in: .rect(cornerRadius: 12))
            }
        }
    }

    private var question: some View {
        banner {
            Text("Tap the side to lay on the plate").font(.subheadline)
        } button: {
            Button { workspace.picksSide = false } label: { Text("Cancel").fontWeight(.semibold).frame(minHeight: 44).contentShape(.rect) }
                .accessibilityIdentifier(AccessibilityID.Placement.layOnSideCancel)
        }
    }

    private func measuring(_ points: [SIMD3<Float>]) -> some View {
        banner {
            VStack(alignment: .leading, spacing: 2) {
                if points.count == 2 {
                    let way = simd_abs(points[1] - points[0])
                    Text(verbatim: "\(Self.number(simd_length(way))) mm").font(.headline)
                    Text(verbatim: "X \(Self.number(way.x)) · Y \(Self.number(way.y)) · Z \(Self.number(way.z))").font(.footnote).foregroundStyle(Color.subdued)
                } else {
                    Text(points.isEmpty ? "Tap the first point" : "Tap the second point").font(.subheadline)
                }
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(AccessibilityID.Plate.measured)
        } button: {
            Button { workspace.measured = nil } label: { Text("Done").fontWeight(.semibold).frame(minHeight: 44).contentShape(.rect) }
                .accessibilityIdentifier(AccessibilityID.Plate.measureDone)
        }
    }

    private static func number(_ value: Float) -> String { Double(value).formatted(.number.precision(.fractionLength(0...2))) }

    private func banner(_ text: () -> some View, button: () -> some View) -> some View {
        HStack(spacing: 12) {
            text().fixedSize(horizontal: false, vertical: true)
            button().font(.subheadline).tint(.actionText)
        }
        .padding(.horizontal, 16)
        .background(Color(.systemBackground), in: .rect(cornerRadius: 16))
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// For `SimplifyLimit.levels`, with upstream's names.
    private static var levels: [String] {
        [String(localized: "Extra High Detail"), String(localized: "High Detail"), String(localized: "Medium Detail"), String(localized: "Low Detail"), String(localized: "Extra Low Detail")]
    }

    private var menu: some View {
        Menu {
            if let selected = workspace.selected, workspace.models.count > 1 {
                Button("Orient Selected Model", systemImage: "cube") { run(.orient, on: selected) }
                    .accessibilityIdentifier(AccessibilityID.Plate.orientSelected)
            }
            Button(workspace.models.count > 1 ? "Orient All Models" : "Orient Model", systemImage: "rotate.3d") { run(.orient) }
                .accessibilityIdentifier(AccessibilityID.Plate.orient)
            Button(workspace.models.count > 1 ? "Arrange All Models" : "Arrange Model", systemImage: "square.grid.2x2") { run(.arrange) }
                .accessibilityIdentifier(AccessibilityID.Plate.arrange)
            if let model = workspace.models.first(where: { $0.id == workspace.selected }) ?? (workspace.models.count == 1 ? workspace.models[0] : nil) {
                Menu("Paint", systemImage: "paintbrush") {
                    ForEach(PaintKind.allCases.filter { $0 != .filaments || workspace.selection.filaments.count > 1 }, id: \.self) { kind in
                        Button(kind.title) { Task { await workspace.startPainting(kind, on: model.id) } }
                    }
                }
                .accessibilityIdentifier(AccessibilityID.Paint.menu)
                Button("Settings of the Model", systemImage: "slider.horizontal.3") { Task { await workspace.openSettings(of: model.id) } }
                    .accessibilityIdentifier(AccessibilityID.ObjectSettings.open)
                Menu("Simplify", systemImage: "triangle") {
                    Section(model.object.painted.isEmpty ? "\(model.object.triangles) triangles" : "Its paint gets lost") {
                        ForEach(Array(zip(SimplifyLimit.levels, Self.levels)), id: \.1) { limit, name in
                            Button(name) { Task { await workspace.simplify(model.id, to: limit) } }
                        }
                    }
                }
                .accessibilityIdentifier(AccessibilityID.Plate.simplify)
            }
            ShapeMenu(workspace: workspace)
            Button("Measure", systemImage: "ruler") { workspace.measured = [] }
                .accessibilityIdentifier(AccessibilityID.Plate.measure)
        } label: {
            Image(systemName: "wand.and.sparkles").frame(width: 48, height: 44).contentShape(.rect)
        }
        .menuOrder(.fixed)
        .tint(.primary)
        .background(Color(.systemBackground), in: .capsule)
        .disabled(workspace.isBusy || workspace.isSlicing)
        .accessibilityLabel("Plate Tools")
        .accessibilityIdentifier(AccessibilityID.Plate.tools)
    }

    private func run(_ tool: Workspace.PlateTool, on id: ObjectID? = nil) {
        Task { await workspace.run(tool, on: id) }
    }
}

/// Puts a simple shape on the plate.
struct ShapeMenu: View {
    let workspace: Workspace

    var body: some View {
        Menu("Add Shape", systemImage: "cube.transparent") {
            ForEach(BasicShape.allCases, id: \.self) { shape in
                Button(shape.title, systemImage: shape.symbol) { Task { await workspace.add(shape) } }
                    .accessibilityIdentifier(AccessibilityID.Plate.shape("\(shape)"))
            }
        }
        .disabled(workspace.isBusy)
        .accessibilityIdentifier(AccessibilityID.Plate.shapes)
    }
}
