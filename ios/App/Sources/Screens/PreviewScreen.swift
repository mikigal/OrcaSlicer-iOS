import CSlicerCore
import SlicerEngine
import SlicerRenderer
import SwiftUI
import UniformTypeIdentifiers

struct PreviewScreen: View {
    let session: EngineSession
    let navigation: AppNavigation
    @State private var style = ToolpathStyle()
    /// A person wants to see the model. Only the slider for the layers stays.
    @State private var hidesControls = false
    /// A narrow window looks like an iPhone, also on an iPad.
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var heightClass

    var body: some View {
        NavigationStack {
            Group {
                if let workspace = session.workspace, let output = workspace.output {
                    PreviewView(workspace: workspace, output: output, framing: navigation.framings[.preview] ?? 0, place: .init(sizeClass, heightClass), style: $style, hidesControls: $hidesControls)
                        // A new slice starts with all layers.
                        .id(ObjectIdentifier(output.result))
                } else if case .running(let progress) = session.workspace?.slicing {
                    ProgressView(value: Double(progress.percent), total: 100) { Text(progress.stage.translated) }.padding(40)
                        .frame(maxWidth: sizeClass == .regular ? 560 : nil)
                } else {
                    EmptyStateView(title: "Nothing Sliced Yet", systemImage: "square.3.layers.3d", message: "Slice the plate to see its toolpaths.")
                        .accessibilityIdentifier(AccessibilityID.Preview.emptyState)
                }
            }
            .overlay(alignment: .topLeading) {
                if let workspace = session.workspace, workspace.beds.count > 1 { BedMenu(workspace: workspace, onlyChooses: true).padding(12) }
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
    let framing: Int
    let place: ControlsPlace
    private var isWide: Bool { place != .below }
    @Binding var style: ToolpathStyle
    @Binding var hidesControls: Bool
    @State private var topLayer: Double
    /// How many moves of the top layer are shown; nil shows all and no nozzle.
    @State private var step: Double?
    @State private var values: ToolpathValues?
    @State private var showsLegend = false
    @Bindable private var navigation = AppNavigation.shared
    private let focus: SceneCanvas.Focus

    init(workspace: Workspace, output: Workspace.Output, framing: Int, place: ControlsPlace, style: Binding<ToolpathStyle>, hidesControls: Binding<Bool>) {
        _style = style
        _hidesControls = hidesControls
        self.framing = framing
        self.place = place
        self.workspace = workspace
        self.output = output
        _topLayer = State(initialValue: Double(output.preview.layers.count))
        focus = workspace.focus
    }

    var body: some View {
        CanvasAndControls(place: place, hiddenWidth: hidesControls && place != .below ? 56 : nil) {
            ZStack {
                if let graphics = Graphics.shared {
                    SceneCanvas(graphics: graphics, content: content, focus: focus, label: String(localized: "Toolpaths"), value: String(localized: "Layer \(Int(topLayer)) of \(layerCount)"), framing: framing)
                        .accessibilityIdentifier(AccessibilityID.Preview.canvas)
                        .belowBars(isWide)
                } else {
                    Color(.systemGroupedBackground).belowBars(isWide)
                }
                if place == .above {
                    CanvasButtons {
                        if !hidesControls {
                            if PrinterStore.shared != nil { printButton }
                            shareButton
                        }
                        hideButton
                    }
                }
            }
        } controls: {
            if hidesControls { onlySlider } else {
                VStack(spacing: 0) {
                    // A card has no room for a panel that stays above the list.
                    if place != .above { panel }
                    if isWide {
                        List {
                            if place == .above { Section { panel.labelStyle(.titleAndIcon).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) } }
                            if !output.summary.warnings.isEmpty { Section { warnings } }
                            if let scene = output.scene { LegendSections(statistics: scene.statistics, values: values, style: $style) }
                        }
                        .inColumn()
                        .contentMargins(.top, place == .above ? 4 : nil, for: .scrollContent)
                        .accessibilityIdentifier(AccessibilityID.Preview.column)
                    }
                }
            }
        }
        .toolbar {
            if output.scene != nil, !isWide {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Legend", systemImage: "paintpalette") { showsLegend = true }
                        .accessibilityIdentifier(AccessibilityID.Preview.legend)
                }
            }
            if PrinterStore.shared != nil {
                ToolbarItem(placement: .topBarTrailing) { printButton }
            }
            ToolbarItem(placement: .topBarTrailing) { shareButton }
            ToolbarItem(placement: .topBarTrailing) { hideButton }
        }
        .toolbarVisibility(place == .above ? .hidden : .automatic, for: .navigationBar)
        .sheet(isPresented: $navigation.isPrinting) {
            if let store = PrinterStore.shared { PrintSheet(store: store, workspace: workspace, output: output) }
        }
        .sheet(isPresented: $showsLegend) {
            if let scene = output.scene { LegendSheet(statistics: scene.statistics, values: values, style: $style) }
        }
        .task(id: style.coloring) {
            let coloring = style.coloring, result = output.result
            values = nil // the memory of the ones before is free first
            guard coloring.needsValues, let device = Graphics.shared?.device else { return }
            do {
                let made = try await Task.detached { try ToolpathValues(coloring, of: result, device: device) }.value
                if !Task.isCancelled { values = made }
            } catch {
                workspace.show(error)
                style.coloring = .lineType
            }
        }
        // It is in the column now.
        .onChange(of: isWide) { showsLegend = false }
    }

    private var printButton: some View {
        Button("Print", systemImage: "printer") { navigation.isPrinting = true }
            .disabled(!output.blockingWarnings.isEmpty || workspace.isOutdated)
            .accessibilityIdentifier(AccessibilityID.Preview.print)
    }

    private var hideButton: some View {
        Button(hidesControls ? "Show Controls" : "Hide Controls", systemImage: hidesControls ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
            withAnimation { hidesControls.toggle() }
        }
        .accessibilityIdentifier(hidesControls ? AccessibilityID.Preview.showControls : AccessibilityID.Preview.hideControls)
    }

    private var topLayerBinding: Binding<Double> {
        Binding(get: { topLayer }, set: {
            topLayer = $0.rounded()
            if step != nil { step = Double(layer.move_count) }
        })
    }

    /// Without the rest: below the picture, or upright at its side.
    @ViewBuilder private var onlySlider: some View {
        let spoken = String(localized: "Layer \(Int(topLayer))")
        if layerCount < 2 {
            Color.clear.frame(height: 1)
        } else if place == .below {
            HStack(spacing: 12) {
                // Without a step: the system would draw a mark for each layer.
                Slider(value: topLayerBinding, in: 1...Double(layerCount)) { Text("Top layer") }
                    .accessibilityValue(spoken)
                    .accessibilityIdentifier(AccessibilityID.Preview.layer)
                Text("\(Int(topLayer))").font(.footnote.monospacedDigit()).foregroundStyle(Color.subdued).accessibilityHidden(true)
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            .background(Color(.systemBackground))
        } else {
            VStack(spacing: 4) {
                Text("\(Int(topLayer))").font(.footnote.monospacedDigit()).foregroundStyle(Color.subdued).lineLimit(1).minimumScaleFactor(0.6).accessibilityHidden(true)
                UprightSlider(title: "Top layer", value: topLayerBinding, range: 1...Double(layerCount), identifier: AccessibilityID.Preview.layer, spoken: spoken)
            }
            .padding(.vertical, 12)
            .background(Color(.systemBackground))
        }
    }

    private var shareButton: some View {
        share
            // The engine says this G-code must not be printed, or it is not the plate as it is now.
            .disabled(!output.blockingWarnings.isEmpty || workspace.isOutdated)
            .accessibilityIdentifier(AccessibilityID.Preview.share)
    }

    @ViewBuilder private var share: some View {
        if output.needs3MF {
            Menu("Share", systemImage: "square.and.arrow.up") {
                ShareLink(item: PrinterFile(output: output), preview: .plate(output.printerFileName, workspace)) { Label("File for the Printer (3MF)", systemImage: "printer") }
                    .accessibilityIdentifier(AccessibilityID.Preview.sharePrinterFile)
                ShareLink(item: output.file, preview: .plate(output.summary.filename, workspace)) { Label("G-Code", systemImage: "doc.text") }
                    .accessibilityIdentifier(AccessibilityID.Preview.shareGCode)
            }
        } else {
            ShareLink(item: output.file, preview: .plate(output.summary.filename, workspace))
        }
    }

    private var layerCount: Int { output.preview.layers.count }

    private var content: SceneContent {
        var content = SceneContent()
        content.plate = workspace.plateGeometry
        content.toolpaths = output.scene
        content.layers = 0..<Int(topLayer)
        content.style = style
        content.values = values
        if let move = lastMove {
            content.lastMove = move
            let end = output.preview.moves[move]
            content.marks = [SIMD3(end.x, end.y, end.z)]
        }
        return content
    }

    private var layer: sc_preview_layer { output.preview.layers[max(0, Int(topLayer) - 1)] }

    /// Among all moves.
    private var lastMove: Int? { step.map { Int(layer.first_move) + Int($0) - 1 } }

    /// Goes through the top layer move by move, in printing order.
    @ViewBuilder private var steps: some View {
        if let step, let lastMove, layer.move_count > 1 {
            let move = output.preview.moves[lastMove]
            HStack {
                Text("Move \(Int(step)) of \(Int(layer.move_count))")
                Spacer()
                Text(Self.details(move)).foregroundStyle(Color.subdued).accessibilityIdentifier(AccessibilityID.Preview.stepDetails)
            }
            .font(.footnote.monospacedDigit())
            Slider(value: Binding(get: { step }, set: { self.step = $0.rounded() }), in: 1...Double(layer.move_count)) { Text("Moves of the top layer") }
                .accessibilityValue("Move \(Int(step))")
                .accessibilityIdentifier(AccessibilityID.Preview.step)
        }
    }

    private static func details(_ move: sc_preview_move) -> String {
        let isPrinting = move.move == PreviewMoveType.extrude.rawValue
        let name = isPrinting ? PreviewRole(rawValue: move.role)?.title ?? "" : String(localized: "Without printing")
        return "\(name), \(Double(move.feedrate).formatted(.number.precision(.fractionLength(0)))) mm/s"
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if workspace.isOutdated {
                Label("The plate has changed. Slice it again before you export.", systemImage: "arrow.trianglehead.2.clockwise")
                    .font(.footnote)
                    .accessibilityIdentifier(AccessibilityID.Preview.outdated)
            }
            if !isWide { warnings }
            if layerCount > 1 {
                HStack {
                    Text("Layer \(Int(topLayer)) of \(layerCount)")
                    Spacer()
                    Button { step = step == nil ? Double(layer.move_count) : nil } label: {
                        Image(systemName: step == nil ? "point.topleft.down.to.point.bottomright.curvepath" : "point.topleft.down.to.point.bottomright.curvepath.fill")
                            .frame(minWidth: 44, minHeight: 30).contentShape(.rect)
                    }
                    // In a list, a button without a style takes the touches of the whole row.
                    .buttonStyle(.borderless)
                    .tint(.actionText)
                    .accessibilityLabel("Moves of the top layer")
                    .accessibilityAddTraits(step == nil ? [] : .isSelected)
                    .accessibilityIdentifier(AccessibilityID.Preview.steps)
                    Text("\(Double(layer.z).formatted(.number.precision(.fractionLength(2)))) mm")
                }
                .font(.footnote.monospacedDigit())
                // Without a step: the system would draw a mark for each layer.
                Slider(value: topLayerBinding, in: 1...Double(layerCount)) { Text("Top layer") }
                    .accessibilityValue("Layer \(Int(topLayer))")
                    .accessibilityIdentifier(AccessibilityID.Preview.layer)
                steps
            }
            HStack {
                Label(Format.duration(output.summary.time), systemImage: "clock")
                    .accessibilityIdentifier(AccessibilityID.Preview.time)
                Spacer()
                Label(Self.filament(output.summary), systemImage: "scalemass")
                    .accessibilityIdentifier(AccessibilityID.Preview.filament)
            }
            .font(.subheadline)
            if let store = PrinterStore.shared, !store.printers.isEmpty { PrinterBar(store: store, workspace: workspace) { navigation.isPrinting = true } }
        }
        // The 3D view gives way when the text grows.
        .fixedSize(horizontal: false, vertical: true)
        // In the list of a card, whose round corners must not cut the text.
        .padding(.horizontal, place == .above ? 4 : 16)
        .padding(.vertical, 10)
        .background(Color(isWide ? .systemGroupedBackground : .systemBackground))
    }

    private var warnings: some View {
        ForEach(Array(output.summary.warnings.enumerated()), id: \.offset) { _, warning in
            Label(warning.text.translated, systemImage: warning.blocking ? "xmark.octagon.fill" : "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(warning.blocking ? AnyShapeStyle(.red) : AnyShapeStyle(Color.primary))
        }
    }

    static func filament(_ summary: SliceSummary) -> String {
        let weight = summary.filaments.reduce(0) { $0 + $1.weight }, length = summary.filaments.reduce(0) { $0 + $1.length } / 1000
        return "\(weight.formatted(.number.precision(.fractionLength(1)))) g, \(length.formatted(.number.precision(.fractionLength(2)))) m"
    }
}

/// The sliced plate as its printer takes it, written only when somebody shares it.
nonisolated private struct PrinterFile: Transferable {
    let output: Workspace.Output

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: UTType(filenameExtension: "3mf") ?? .data) { SentTransferredFile(try await $0.output.printerFile()) }
            .suggestedFileName { $0.output.printerFileName }
    }
}
