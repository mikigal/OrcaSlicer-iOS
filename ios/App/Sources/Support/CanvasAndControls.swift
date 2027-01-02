import SwiftUI

/// Where the controls of a 3D view are.
enum ControlsPlace {
    case below
    /// In a column on the right: in a wide window.
    case beside
    /// In a card on top of the picture: on an iPhone that is held sideways. Below the picture they would leave only a strip
    /// for it, and a column is half below the tabs.
    case above

    init(_ width: UserInterfaceSizeClass?, _ height: UserInterfaceSizeClass?) {
        self = height == .compact ? .above : width == .regular ? .beside : .below
    }
}

/// A 3D view with its controls. It is one view for all places, so that the camera, and a number that is still being typed,
/// stay when the window changes its size.
struct CanvasAndControls<Canvas: View, Controls: View>: View {
    let place: ControlsPlace
    /// The width of what is left when a person has hidden the controls. nil while they are there.
    var hiddenWidth: Double?
    @ViewBuilder let canvas: Canvas
    @ViewBuilder let controls: Controls
    /// Larger text needs a wider column.
    @ScaledMetric private var columnWidth = 360.0
    @ScaledMetric private var cardWidth = 320.0
    @Environment(\.dynamicTypeSize) private var textSize
    /// The window without the edges where nothing may be, and its right edge.
    @State private var room = Room(width: 0, edge: 0)

    nonisolated private struct Room: Equatable {
        var width: Double
        var edge: Double
    }

    /// The most of the window the column may take. Very large text needs half of it, or words break in the middle.
    private var share: Double { textSize.isAccessibilitySize ? 0.5 : 0.45 }
    private var column: Double { hiddenWidth ?? min(place == .above ? cardWidth : columnWidth, room.width * share).rounded() }

    var body: some View {
        // What is left of a column lies on the picture too.
        let isAbove = place == .above || place == .beside && hiddenWidth != nil
        let layout = place == .below ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(ColumnLayout(column: column))
        layout {
            canvas.environment(\.coveredWidth, isAbove ? column + room.edge : 0)
            controls
                .clipShape(.rect(cornerRadius: isAbove ? 20 : 0))
                .shadow(color: .black.opacity(isAbove ? 0.2 : 0), radius: 8)
                .padding(.vertical, isAbove ? 12 : 0)
                // Never at the very edge of the safe area: a list would grow into it, out of the card.
                .padding(.trailing, isAbove ? max(12 - room.edge, 1) : 0)
        }
        .onGeometryChange(for: Room.self) { Room(width: $0.size.width, edge: $0.safeAreaInsets.trailing) } action: { room = $0 }
    }
}

/// Gives the second view a column on the right, and the first one the rest.
private struct ColumnLayout: Layout {
    let column: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        subviews.first?.place(at: bounds.origin, proposal: .init(width: bounds.width - column, height: bounds.height))
        subviews.last?.place(at: CGPoint(x: bounds.maxX - column, y: bounds.minY), proposal: .init(width: column, height: bounds.height))
    }
}

/// A slider from the bottom to the top, as high as its place.
struct UprightSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    let identifier: String
    let spoken: String

    var body: some View {
        GeometryReader { room in
            Slider(value: $value, in: range) { Text(title) }
                .accessibilityValue(spoken)
                .accessibilityIdentifier(identifier)
                .frame(width: room.size.height)
                .rotationEffect(.degrees(-90))
                .position(x: room.size.width / 2, y: room.size.height / 2)
        }
    }
}

extension EnvironmentValues {
    /// How many points on the right of a 3D view are below the card with its controls.
    @Entry var coveredWidth = 0.0
}

/// Scrolls only when its content is higher than the room, and is not higher than its content.
struct FittingScrollView<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var height: CGFloat?

    var body: some View {
        ScrollView { content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 } }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: height)
    }
}

/// The buttons of the navigation bar, on the 3D view of an iPhone that is held sideways: the bar would take a strip of the
/// little height there is.
struct CanvasButtons<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .labelStyle(CanvasButtonLabel())
            .symbolsFitTheirButtons()
            .tint(.primary)
            .background(Color(.systemBackground), in: .capsule)
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
}

private struct CanvasButtonLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.icon.frame(width: 48, height: 44).contentShape(.rect) }
}

extension View {
    /// For the 3D view itself: in a wide window it goes below the bars. Buttons on top of it have to stay clear of them, and
    /// nothing goes below the keyboard.
    func belowBars(_ isWide: Bool) -> some View { modifier(BelowBars(isWide: isWide)) }

    /// For symbols in buttons of a fixed size on the 3D view.
    func symbolsFitTheirButtons() -> some View { dynamicTypeSize(...DynamicTypeSize.xxLarge) }

    /// For the list of a split view. The system's see-through background makes its text hard to read.
    func inSidebar(_ isWide: Bool) -> some View {
        scrollContentBackground(isWide ? .hidden : .automatic).background(isWide ? Color(.systemGray5) : .clear)
    }

    /// For the list in the column of `CanvasAndControls`. The system's margins are made for a list that fills the window.
    func inColumn() -> some View {
        contentMargins(.horizontal, 16, for: .scrollContent).listSectionSpacing(.compact)
    }

    /// For lists that fill a wide window: the rows do not get so long that a value is far from its name.
    func readableRows(_ isWide: Bool) -> some View { modifier(ReadableRows(isWide: isWide)) }
}

private struct BelowBars: ViewModifier {
    let isWide: Bool
    @Environment(\.coveredWidth) private var covered

    func body(content: Content) -> some View { content.padding(.trailing, -covered).ignoresSafeArea(.container, edges: isWide ? .all : []) }
}

private struct ReadableRows: ViewModifier {
    let isWide: Bool
    @State private var width = 0.0
    /// The list of pages lies above the left side.
    @State private var covered = 0.0
    private let limit = 720.0

    func body(content: Content) -> some View {
        let margin = (width - limit) / 2, isTooWide = isWide && margin > 20
        content
            .contentMargins(.leading, isTooWide ? covered + margin : nil, for: .scrollContent)
            .contentMargins(.trailing, isTooWide ? margin : nil, for: .scrollContent)
            .onGeometryChange(for: [Double].self) { [$0.size.width, $0.safeAreaInsets.leading] } action: { (width, covered) = ($0[0], $0[1]) }
    }
}
