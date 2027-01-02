import simd
import SlicerEngine
import SlicerRenderer
import SwiftUI
import UniformTypeIdentifiers

struct PlateScreen: View {
    let session: EngineSession
    let navigation: AppNavigation

    var body: some View {
        NavigationStack {
            Group {
                switch session.state {
                case .starting: ProgressView("Loading Presets")
                case .failed(let message):
                    EmptyStateView(title: "The Slicer Cannot Start", systemImage: "exclamationmark.triangle", message: "\(message)")
                case .ready(let workspace): PlateView(workspace: workspace, navigation: navigation)
                }
            }
            .navigationTitle("Plate")
            .navigationBarTitleDisplayMode(.inline)
        }
        .accessibilityIdentifier(AccessibilityID.Plate.screen)
        .task { await session.start() }
    }
}

/// Files with models.
enum ModelFile {
    static let types = ["stl", "obj", "3mf", "step", "stp"].compactMap { UTType(filenameExtension: $0) }
}

private struct PlateView: View {
    let workspace: Workspace
    @Bindable var navigation: AppNavigation
    @State private var showsModels = false
    @State private var showsPresets = false
    /// A filament slot whose changed settings would go with it.
    @State private var removing: Int?
    @State private var isDropTarget = false
    @State private var drag: Drag?
    /// A narrow window looks like an iPhone, also on an iPad.
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var heightClass
    private var place: ControlsPlace { .init(sizeClass, heightClass) }
    private var isWide: Bool { place != .below }

    /// A finger on the selected model: where it was, and the point of the model that stays below the finger.
    private struct Drag {
        let placement: ObjectPlacement
        let start: SIMD3<Float>
        var hasMoved = false
    }

    private static let types = ModelFile.types + PresetFile.types

    var body: some View {
        CanvasAndControls(place: place) {
            ZStack {
                canvas.belowBars(isWide)
                if workspace.models.isEmpty {
                    // Large text needs more room than there is, and must not push the other controls away.
                    FittingScrollView { empty }
                }
                if !workspace.hasTool {
                    if workspace.canUndo || workspace.canRedo { undoButtons }
                    if !workspace.models.isEmpty, workspace.calibration == nil { PlateTools(workspace: workspace) }
                    // One empty plate needs no menu.
                    if (!workspace.models.isEmpty || workspace.beds.count > 1), workspace.measuring == nil, !workspace.picksSide {
                        BedMenu(workspace: workspace).padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
                // The notes of these two are at the top.
                if place == .above, !workspace.hasTool, workspace.measuring == nil, !workspace.picksSide {
                    CanvasButtons {
                        if !workspace.models.isEmpty { shareButton }
                        openButton
                    }
                }
                if workspace.isOpening { ProgressView("Opening").padding().background(.regularMaterial, in: .rect(cornerRadius: 12)) }
                if isDropTarget { Rectangle().strokeBorder(Color.action, lineWidth: 4).allowsHitTesting(false) }
            }
            .dropDestination(for: DroppedModel.self) { models, _ in
                Task {
                    await workspace.open(models.map(\.file))
                    for model in models { try? FileManager.default.removeItem(at: model.file.deletingLastPathComponent()) }
                }
                return !models.isEmpty
            } isTargeted: { isDropTarget = $0 }
        } controls: {
            VStack(spacing: 0) {
                if let session = workspace.painting {
                    toolPanel { PaintPanel(workspace: workspace, session: session) }
                } else if let session = workspace.cutting {
                    toolPanel { CutPanel(workspace: workspace, session: session) }
                } else if let session = workspace.placingPart {
                    toolPanel { PartPanel(workspace: workspace, session: session) }
                } else if place == .above, selected != nil {
                    // There is no room for more.
                    FittingScrollView { panel }.background(Color(.systemBackground))
                } else {
                    if isWide { lists }
                    panel
                }
            }
        }
        .toolbar {
            if !workspace.models.isEmpty, !isWide, !workspace.hasTool {
                ToolbarItem(placement: .topBarLeading) {
                    Button("\(workspace.models.count)", systemImage: "cube") { showsModels = true }
                        .labelStyle(.titleAndIcon)
                        .accessibilityLabel("\(workspace.models.count) models")
                        .accessibilityIdentifier(AccessibilityID.Plate.models)
                }
            }
            if !workspace.models.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { shareButton }
            }
            ToolbarItem(placement: .topBarTrailing) { openButton }
        }
        .toolbarVisibility(place == .above ? .hidden : .automatic, for: .navigationBar)
        .fileImporter(isPresented: $navigation.isImporting, allowedContentTypes: Self.types, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await workspace.open(urls) }
            case .failure(let error): workspace.failure = error.localizedDescription
            }
        }
        .sheet(isPresented: $showsModels) { ModelsSheet(workspace: workspace) }
        .sheet(isPresented: $showsPresets) { PresetsSheet(workspace: workspace) }
        .sheet(item: Binding(get: { workspace.objectSettings }, set: { if $0 == nil { Task { await workspace.closeObjectSettings() } } })) { session in
            ObjectSettingsSheet(workspace: workspace, session: session)
        }
        // Their content is in the column now.
        .onChange(of: isWide) { (showsModels, showsPresets) = (false, false) }
        .failureAlert(workspace, isVisible: navigation.tab != .settings && !showsPresets && !workspace.isFirstRun && workspace.presetImport == nil)
        .workspaceNotices(workspace, isCovered: showsModels || showsPresets || navigation.isImporting || workspace.isFirstRun)
    }

    private var shareButton: some View {
        ShareLink(item: PlateProject(workspace: workspace), preview: .plate(workspace.projectName, workspace))
            .accessibilityLabel("Share Project")
            .accessibilityIdentifier(AccessibilityID.Plate.shareProject)
    }

    private var openButton: some View {
        Button("Open File", systemImage: "plus") { navigation.isImporting = true }
            .disabled(workspace.isBusy)
            .accessibilityIdentifier(AccessibilityID.Plate.open)
    }

    @ViewBuilder private var canvas: some View {
        if let graphics = Graphics.shared {
            SceneCanvas(graphics: graphics, content: content, focus: workspace.focus, label: String(localized: "Plate"),
                        value: workspace.models.isEmpty ? String(localized: "Empty (plate)", defaultValue: "Empty", comment: "Says that no model is on the plate") : workspace.models.map(\.object.name).joined(separator: ", "),
                        touches: touches,
                        framing: navigation.framings[.plate] ?? 0)
                .accessibilityIdentifier(AccessibilityID.Plate.canvas)
        } else {
            Color(.systemGroupedBackground)
        }
    }

    private var touches: SceneCanvas.Touches {
        if let session = workspace.cutting { return .init(tapped: session.touch, began: { _ in false }, moved: { _ in }) }
        if let session = workspace.placingPart { return .init(tapped: { _ in }, began: { beginPartDrag($0, session) }, moved: { movePartDrag($0) }) }
        guard let session = workspace.painting else { return .init(tapped: workspace.touch, began: beginDrag, moved: moveDrag) }
        // A finger beside the model turns the view.
        return .init(tapped: { session.touch($0, isNew: true) }, began: { session.touch($0, isNew: true) }, moved: { session.touch($0, isNew: false) })
    }

    @ViewBuilder private func toolPanel(_ content: () -> some View) -> some View {
        let panel = content().padding(.horizontal).padding(.vertical, 10)
        if isWide {
            // A card ends with its content, a column goes on to the bottom.
            FittingScrollView { panel }.frame(maxHeight: place == .beside ? .infinity : nil, alignment: .top).background(Color(.systemBackground))
        } else {
            panel.background(Color(.systemBackground))
        }
    }

    private var content: SceneContent {
        var content = SceneContent()
        content.plate = workspace.plateGeometry
        content.marks = workspace.measuring?.marks ?? []
        content.outlines = workspace.cutting?.outlines ?? workspace.measuring?.outlines ?? []
        content.meshes = workspace.models.compactMap { model in
            // The colour of a selected model would hide what is painted.
            model.geometry.map {
                var mesh = PlacedMesh($0, transform: model.transform, isSelected: model.id == workspace.selected && workspace.painting == nil && workspace.placingPart == nil)
                mesh.color = mesh.isSelected ? nil : workspace.color(of: model)
                return mesh
            }
        }
        content.meshes += workspace.helpers
        content.meshes += workspace.painting?.surfaces ?? (workspace.paintedSurfaces + (workspace.measuring?.surfaces ?? []))
        return content
    }

    // MARK: Touches

    private func model(at ray: Ray) -> Workspace.Model? {
        workspace.models.compactMap { model in model.geometry?.hit(ray, model.transform).map { (model, $0) } }.min { $0.1 < $1.1 }?.0
    }

    /// Only the selected model moves, so that turning the view never moves one by mistake.
    private func beginDrag(_ ray: Ray) -> Bool {
        guard !workspace.isSlicing, !workspace.isBusy, let model = model(at: ray), model.id == workspace.selected, let distance = model.geometry?.hit(ray, model.transform) else { return false }
        drag = Drag(placement: model.object.placement, start: ray.origin + distance * ray.direction)
        return true
    }

    private func beginPartDrag(_ ray: Ray, _ session: Workspace.PartSession) -> Bool {
        guard let distance = workspace.distance(to: session, ray) else { return false }
        drag = Drag(placement: session.placement, start: ray.origin + distance * ray.direction)
        return true
    }

    private func movePartDrag(_ ray: Ray) {
        guard let drag, let point = ray.point(atHeight: drag.start.z) else { return }
        var placement = drag.placement
        placement.position.x += Double(point.x - drag.start.x)
        placement.position.y += Double(point.y - drag.start.y)
        workspace.placePart(at: placement)
    }

    private func moveDrag(_ ray: Ray) {
        guard let drag, let id = workspace.selected, let point = ray.point(atHeight: drag.start.z) else { return }
        var placement = drag.placement
        placement.position.x += Double(point.x - drag.start.x)
        placement.position.y += Double(point.y - drag.start.y)
        workspace.place(id, at: placement, continuing: drag.hasMoved)
        self.drag?.hasMoved = true
    }

    // MARK: Parts

    private var undoButtons: some View {
        HStack(spacing: 0) {
            Button { navigation.finishTyping { Task { await workspace.undo() } } } label: {
                Image(systemName: "arrow.uturn.backward").frame(width: 48, height: 44).contentShape(.rect)
            }
            .disabled(!workspace.canUndo)
            .accessibilityLabel("Undo")
            .accessibilityIdentifier(AccessibilityID.Plate.undo)
            Button { navigation.finishTyping { Task { await workspace.redo() } } } label: {
                Image(systemName: "arrow.uturn.forward").frame(width: 48, height: 44).contentShape(.rect)
            }
            .disabled(!workspace.canRedo)
            .accessibilityLabel("Redo")
            .accessibilityIdentifier(AccessibilityID.Plate.redo)
        }
        .symbolsFitTheirButtons()
        .tint(.primary)
        .background(Color(.systemBackground), in: .capsule)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Text("No Model on the Plate").font(.headline)
            Button("Open File") { navigation.isImporting = true }
                .buttonStyle(.borderedProminent)
                .tint(.action)
                .accessibilityIdentifier(AccessibilityID.Plate.openFirst)
            Text("STL, OBJ, 3MF or STEP").font(.footnote).foregroundStyle(Color.subdued)
            ShapeMenu(workspace: workspace).tint(.actionText).frame(minHeight: 44)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .background(Color(.systemBackground), in: .rect(cornerRadius: 16))
        .padding()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.Plate.emptyState)
    }

    /// What a narrow window shows in sheets.
    private var lists: some View {
        List {
            // First, so that they stay visible above the panel of the selected one.
            if !workspace.models.isEmpty {
                Section { ModelRows(workspace: workspace, isInColumn: true) } header: { Text("Models").foregroundStyle(Color.subdued) }
            }
            PresetSections(workspace: workspace, removing: $removing, isInColumn: true).disabled(workspace.isSlicing)
        }
        .inColumn()
        .confirmsRemoval(of: $removing, workspace)
        .accessibilityIdentifier(AccessibilityID.Plate.column)
    }

    /// The model that can be moved now.
    private var selected: Workspace.Model? { workspace.isSlicing ? nil : workspace.models.first { $0.id == workspace.selected } }

    private var panel: some View {
        VStack(spacing: 10) {
            if let model = selected {
                PlacementPanel(workspace: workspace, model: model)
                    // A new panel for each model, so that an unfinished number goes to the one it was typed for.
                    .id(model.id)
                    .disabled(workspace.isBusy)
                if place == .beside { Divider() }
            }
            if selected == nil || place == .beside { slicePanel }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
    }

    private var slicePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !isWide {
                Button { showsPresets = true } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(workspace.selection.printer).font(.subheadline.weight(.semibold))
                            Text(details).font(.footnote).foregroundStyle(Color.subdued)
                        }
                        .multilineTextAlignment(.leading)
                        // The 3D view gives way when the text grows.
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(Color.subdued).accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(workspace.isSlicing)
                .accessibilityHint("Changes printer, filament and process")
                .accessibilityIdentifier(AccessibilityID.Plate.presets)
            } else if let changes {
                Button { navigation.tab = .settings } label: { Label(changes, systemImage: "slider.horizontal.3").frame(minHeight: 30).contentShape(.rect) }
                    .font(.footnote)
                    .tint(.actionText)
                    .accessibilityHint("Opens the settings")
                    .accessibilityIdentifier(AccessibilityID.Plate.changes)
            }

            if let calibration = workspace.calibration {
                Text(calibration.problem?.translated ?? String(localized: "A test print. Its models stay as they are. Enter the result under Settings, Calibration."))
                    .font(.footnote)
                    .foregroundStyle(calibration.problem == nil ? Color.subdued : Color.warningText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(AccessibilityID.Calibration.note)
            }

            switch workspace.slicing {
            case .running(let progress):
                HStack(spacing: 12) {
                    ProgressView(value: Double(progress.percent), total: 100) { Text(progress.stage.translated).font(.footnote) }
                        .accessibilityIdentifier(AccessibilityID.Plate.progress)
                    Button("Cancel") { workspace.cancelSlicing() }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier(AccessibilityID.Plate.cancel)
                }
                .frame(minHeight: 50)
            case .failed(let error):
                Label(error.message.translated, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(AccessibilityID.Plate.sliceFailure)
                sliceButton
            case .idle: sliceButton
            }
        }
    }

    private var details: String {
        let filaments = workspace.selection.filaments
        let filament = filaments.count == 1 ? filaments[0] : String(localized: "\(filaments.count) filaments")
        var parts = [filament, workspace.selection.process]
        if let changes { parts.append(changes) }
        return parts.joined(separator: " · ")
    }

    private var changes: String? {
        let changes = workspace.settings.changeCount
        return changes == 0 ? nil : String(localized: "\(changes) changes")
    }

    private var sliceButton: some View {
        Button { navigation.slice(workspace) } label: {
            Text(workspace.output != nil && !workspace.isOutdated ? "Show Preview" : "Slice").frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.borderedProminent)
        .tint(.action)
        .disabled(workspace.models.isEmpty || workspace.isBusy || workspace.calibration?.problem != nil)
        .accessibilityIdentifier(AccessibilityID.Plate.slice)
    }
}

extension SharePreview where Image == SwiftUI.Image, Icon == Never {
    /// The name of a file with a picture of the plate.
    static func plate(_ name: String, _ workspace: Workspace) -> Self {
        SharePreview(name, image: workspace.picture.map { SwiftUI.Image(decorative: $0, scale: 1) } ?? SwiftUI.Image(systemName: "cube"))
    }
}

/// The plate as a 3MF file, written only when somebody shares it.
nonisolated private struct PlateProject: Transferable {
    let name: String
    let write: @Sendable () async throws -> URL

    @MainActor init(workspace: Workspace) {
        name = workspace.projectName
        write = { try await workspace.exportProject() }
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: UTType(filenameExtension: "3mf") ?? .data) { SentTransferredFile(try await $0.write()) }
            .suggestedFileName { $0.name }
    }
}
