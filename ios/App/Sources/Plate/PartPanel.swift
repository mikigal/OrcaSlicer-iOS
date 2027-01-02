import simd
import SlicerEngine
import SwiftUI

extension ModelPart.PartType {
    /// Those a person can choose; a seam is painted.
    static let choices: [Self] = [.modifier, .negative, .supportBlocker, .supportEnforcer, .part]

    var title: String {
        switch self {
        case .part: String(localized: "Printed Part")
        case .negative: String(localized: "Cut-Out")
        case .modifier: String(localized: "Modifier")
        case .supportBlocker: String(localized: "Support Blocker")
        case .supportEnforcer: String(localized: "Support Enforcer")
        case .seam: String(localized: "Seam")
        }
    }

    var symbol: String {
        switch self {
        case .part: "cube.fill"
        case .negative: "minus.square"
        case .modifier: "slider.horizontal.below.square.filled.and.square"
        case .supportBlocker: "nosign"
        case .supportEnforcer: "arrow.down.to.line"
        case .seam: "line.diagonal"
        }
    }
}

extension PartShape {
    var title: String {
        switch self {
        case .cube: String(localized: "Cube")
        case .cylinder: String(localized: "Cylinder")
        case .sphere: String(localized: "Sphere")
        case .cone: String(localized: "Cone")
        case .disc: String(localized: "Disc")
        case .torus: String(localized: "Ring")
        case .slab: String(localized: "Slab")
        }
    }
}

/// Adds a modifier or another part to a model.
struct AddPartMenu: View {
    let workspace: Workspace
    let model: ObjectID
    /// Asks for a file with such a part.
    let openFile: (ModelPart.PartType) -> Void

    var body: some View {
        Menu("Add to Model", systemImage: "plus.square.on.square") {
            ForEach(ModelPart.PartType.choices, id: \.self) { type in
                Menu(type.title, systemImage: type.symbol) {
                    ForEach(PartShape.allCases, id: \.self) { shape in
                        Button(shape.title) { Task { await workspace.addPart(shape, as: type, to: model) } }
                    }
                    Divider()
                    Button("From a File", systemImage: "folder") { openFile(type) }
                }
            }
        }
        .accessibilityIdentifier(AccessibilityID.Parts.add)
    }
}

/// Moves, turns and scales one part of a model. A finger on the part moves it too.
struct PartPanel: View {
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
    let session: Workspace.PartSession
    @State private var tool = Tool.move
    @Environment(\.dynamicTypeSize) private var textSize

    private var model: Workspace.Model? { workspace.models.first { $0.id == session.object } }
    private var part: ModelPart? { model?.object.parts.first { $0.id == session.part } }
    /// A model needs something that is printed.
    private var canRemove: Bool { part?.type != .part || (model?.object.parts.count { $0.type == .part } ?? 0) > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { Task { await workspace.finishPlacing(keeps: false) } } label: { Text("Cancel").fixedSize().frame(minHeight: 44).contentShape(.rect) }
                    .accessibilityIdentifier(AccessibilityID.Parts.cancel)
                Spacer()
                ViewThatFits(in: .horizontal) {
                    Text(part?.type.title ?? "").font(.subheadline.weight(.semibold)).fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
                Spacer()
                if canRemove {
                    Button(role: .destructive) { Task { await workspace.removePart(session.part, of: session.object) } } label: {
                        Image(systemName: "trash").frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                    }
                    .accessibilityLabel("Remove")
                    .accessibilityIdentifier(AccessibilityID.Parts.remove)
                }
                Button { AppNavigation.shared.finishTyping { Task { await workspace.finishPlacing(keeps: true) } } } label: { Text("Done").fontWeight(.semibold).fixedSize().frame(minHeight: 44).contentShape(.rect) }
                    .accessibilityIdentifier(AccessibilityID.Parts.done)
            }
            Picker("Tool", selection: $tool) {
                ForEach(Tool.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier(AccessibilityID.Parts.tool)
            FittingRow {
                ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.offset) { axis, name in field(name, axis) }
                Text(tool == .rotate ? "°" : "mm").font(.subheadline).foregroundStyle(Color.subdued).fixedSize().accessibilityHidden(true)
            }
            // Very large text needs the room for the picture.
            if tool == .move, !textSize.isAccessibilitySize { Text("X, Y and Z are the middle of the part. Or drag it with a finger.").font(.footnote).fixedSize(horizontal: false, vertical: true) }
        }
        .tint(.actionText)
    }

    private func field(_ name: String, _ axis: Int) -> some View {
        // A number can be handed over when another tool is chosen already.
        let tool = tool
        let value = switch tool {
        case .move: session.placement.position[axis]
        case .rotate: session.placement.rotation[axis]
        case .scale: session.size[axis]
        }
        return HStack(spacing: 4) {
            Text(name).font(.footnote).fixedSize().accessibilityHidden(true)
            NumberField(title: name, value: value, unit: "") { number in
                var placement = session.placement
                switch tool {
                case .move: placement.position[axis] = number
                case .rotate: placement.rotation[axis] = number
                case .scale:
                    guard number > 0, session.length[axis] > 0 else { return }
                    placement.scale[axis] = number / session.length[axis]
                }
                workspace.placePart(at: placement)
            }
            .accessibilityIdentifier(AccessibilityID.Parts.field(name))
        }
        .font(.subheadline)
        // Each tool has fields of its own, so that a number being typed goes to the right one.
        .id("\(tool) \(name)")
    }
}
