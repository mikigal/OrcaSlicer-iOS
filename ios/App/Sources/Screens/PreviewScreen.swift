import SlicerEngine
import SlicerRenderer
import SwiftUI

struct PreviewScreen: View {
    let session: EngineSession
    @State private var style = ToolpathStyle()

    var body: some View {
        NavigationStack {
            Group {
                if let workspace = session.workspace, let output = workspace.output {
                    PreviewView(workspace: workspace, output: output, style: $style)
                        // A new slice starts with all layers.
                        .id(ObjectIdentifier(output.result))
                } else if case .running(let progress) = session.workspace?.slicing {
                    ProgressView(value: Double(progress.percent), total: 100) { Text(progress.stage.translated) }.padding(40)
                } else {
                    EmptyStateView(title: "Nothing Sliced Yet", systemImage: "square.3.layers.3d", message: "Slice the plate to see its toolpaths.")
                        .accessibilityIdentifier(AccessibilityID.Preview.emptyState)
                }
            }
            .navigationTitle("Preview")
            .navigationBarTitleDisplayMode(.inline)
        }
        .accessibilityIdentifier(AccessibilityID.Preview.screen)
    }
}

private struct PreviewView: View {
    let workspace: Workspace
    let output: Workspace.Output
    @Binding var style: ToolpathStyle
    @State private var topLayer: Double
    @State private var showsLegend = false
    @State private var isPrinting = false
    private let focus: SceneCanvas.Focus

    init(workspace: Workspace, output: Workspace.Output, style: Binding<ToolpathStyle>) {
        _style = style
        self.workspace = workspace
        self.output = output
        _topLayer = State(initialValue: Double(output.preview.layers.count))
        focus = workspace.focus
    }

    var body: some View {
        VStack(spacing: 0) {
            if let graphics = Graphics.shared {
                SceneCanvas(graphics: graphics, content: content, focus: focus, label: String(localized: "Toolpaths"), value: String(localized: "Layer \(Int(topLayer)) of \(layerCount)"))
                    .accessibilityIdentifier(AccessibilityID.Preview.canvas)
            }
            panel
        }
        .toolbar {
            if output.scene != nil {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Legend", systemImage: "paintpalette") { showsLegend = true }
                        .accessibilityIdentifier(AccessibilityID.Preview.legend)
                }
            }
            if PrinterStore.shared != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Print", systemImage: "printer") { isPrinting = true }
                        .disabled(!output.blockingWarnings.isEmpty || workspace.isOutdated)
                        .accessibilityIdentifier(AccessibilityID.Preview.print)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: output.file, preview: .plate(output.summary.filename, workspace))
                    // The engine says this G-code must not be printed, or it is not the plate as it is now.
                    .disabled(!output.blockingWarnings.isEmpty || workspace.isOutdated)
                    .accessibilityIdentifier(AccessibilityID.Preview.share)
            }
        }
        .sheet(isPresented: $isPrinting) {
            if let store = PrinterStore.shared { PrintSheet(store: store, workspace: workspace, output: output) }
        }
        .sheet(isPresented: $showsLegend) {
            if let scene = output.scene { LegendSheet(statistics: scene.statistics, style: $style) }
        }
    }

    private var layerCount: Int { output.preview.layers.count }

    private var content: SceneContent {
        var content = SceneContent()
        content.plate = workspace.plateGeometry
        content.toolpaths = output.scene
        content.layers = 0..<Int(topLayer)
        content.style = style
        return content
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if workspace.isOutdated {
                Label("The plate has changed. Slice it again before you export.", systemImage: "arrow.trianglehead.2.clockwise")
                    .font(.footnote)
                    .accessibilityIdentifier(AccessibilityID.Preview.outdated)
            }
            ForEach(Array(output.summary.warnings.enumerated()), id: \.offset) { _, warning in
                Label(warning.text.translated, systemImage: warning.blocking ? "xmark.octagon.fill" : "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(warning.blocking ? AnyShapeStyle(.red) : AnyShapeStyle(Color.primary))
            }
            if layerCount > 1 {
                let layer = output.preview.layers[max(0, Int(topLayer) - 1)]
                HStack {
                    Text("Layer \(Int(topLayer)) of \(layerCount)")
                    Spacer()
                    Text("\(Double(layer.z).formatted(.number.precision(.fractionLength(2)))) mm")
                }
                .font(.footnote.monospacedDigit())
                // Without a step: the system would draw a mark for each layer.
                Slider(value: Binding(get: { topLayer }, set: { topLayer = $0.rounded() }), in: 1...Double(layerCount)) { Text("Top layer") }
                    .accessibilityValue("Layer \(Int(topLayer))")
                    .accessibilityIdentifier(AccessibilityID.Preview.layer)
            }
            HStack {
                Label(Format.duration(output.summary.time), systemImage: "clock")
                    .accessibilityIdentifier(AccessibilityID.Preview.time)
                Spacer()
                Label(Self.filament(output.summary), systemImage: "scalemass")
                    .accessibilityIdentifier(AccessibilityID.Preview.filament)
            }
            .font(.subheadline)
        }
        // The 3D view gives way when the text grows.
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
    }

    static func filament(_ summary: SliceSummary) -> String {
        let weight = summary.filaments.reduce(0) { $0 + $1.weight }, length = summary.filaments.reduce(0) { $0 + $1.length } / 1000
        return "\(weight.formatted(.number.precision(.fractionLength(1)))) g, \(length.formatted(.number.precision(.fractionLength(2)))) m"
    }
}
