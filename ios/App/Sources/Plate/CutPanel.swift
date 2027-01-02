import SlicerEngine
import SwiftUI

/// Controls for cutting a model in two.
struct CutPanel: View {
    let workspace: Workspace
    @Bindable var session: CutSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { workspace.cancelCut() } label: { Text("Cancel").fixedSize().frame(minHeight: 44).contentShape(.rect) }
                    .accessibilityIdentifier(AccessibilityID.Cut.cancel)
                Spacer()
                // The buttons need the room with large text.
                ViewThatFits(in: .horizontal) {
                    Text("Cut").font(.subheadline.weight(.semibold)).fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
                Spacer()
                Button { Task { await workspace.finishCut() } } label: { Text("Cut").fontWeight(.semibold).fixedSize().frame(minHeight: 44).contentShape(.rect) }
                    .disabled(!session.isPossible)
                    .accessibilityIdentifier(AccessibilityID.Cut.start)
            }
            HStack {
                Picker("Direction", selection: $session.axis) {
                    ForEach(CutSession.Axis.allCases, id: \.self) { axis in Text(verbatim: ["X", "Y", "Z"][axis.rawValue]).tag(axis) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 140)
                .accessibilityIdentifier(AccessibilityID.Cut.axis)
                Slider(value: $session.position, in: session.range) { Text("Position") }
                    .accessibilityIdentifier(AccessibilityID.Cut.position)
                NumberField(title: String(localized: "Position"), value: session.position, unit: "mm") { session.position = min(max($0, session.range.lowerBound), session.range.upperBound) }
            }
            Picker("Keep", selection: $session.kept) {
                Text("Both").tag(CutSession.Kept.both)
                Text("Upper").tag(CutSession.Kept.upper)
                Text("Lower").tag(CutSession.Kept.lower)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier(AccessibilityID.Cut.kept)
            if session.kept == .both {
                HStack {
                    Text("Joint").font(.footnote).fixedSize()
                    Spacer()
                    Picker("Joint", selection: $session.joint) {
                        Text("None").tag(CutSession.Joint.none)
                        Text("Plugs").tag(CutSession.Joint.connectors(.plug))
                        Text("Dowels").tag(CutSession.Joint.connectors(.dowel))
                        Text("Snaps").tag(CutSession.Joint.connectors(.snap))
                        Text("Dovetail").tag(CutSession.Joint.groove)
                        Text("Parts of One Model").tag(CutSession.Joint.parts)
                    }
                    .accessibilityIdentifier(AccessibilityID.Cut.joint)
                }
                if case .connectors = session.joint { connectors }
            }
            if let problem = session.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(AccessibilityID.Cut.problem)
            }
            if !session.model.object.painted.isEmpty { Text("The paint on this model gets lost.").font(.footnote) }
        }
        .tint(.actionText)
    }

    @ViewBuilder private var connectors: some View {
        HStack {
            Text(session.connectors.isEmpty ? "Tap the cut to place connectors." : "\(session.connectors.count) connectors").font(.footnote).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if !session.connectors.isEmpty {
                Button { session.removeConnectors() } label: { Text("Remove").font(.footnote).frame(minHeight: 44).contentShape(.rect) }
                    .accessibilityIdentifier(AccessibilityID.Cut.clear)
            }
        }
        HStack {
            Text("Diameter").font(.footnote).fixedSize()
            Slider(value: $session.diameter, in: 1...20) { Text("Diameter") }
            Text(verbatim: "\(session.diameter.formatted(.number.precision(.fractionLength(1)))) mm").font(.footnote.monospacedDigit()).fixedSize()
        }
    }
}
