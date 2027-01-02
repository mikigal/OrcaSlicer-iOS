import SwiftUI

/// A 3D view with its controls: below it in a narrow window, beside it in a wide one. It is one view for both, so that the
/// camera, and a number that is still being typed, stay when the window changes its size.
struct CanvasAndControls<Canvas: View, Controls: View>: View {
    let isWide: Bool
    @ViewBuilder let canvas: Canvas
    @ViewBuilder let controls: Controls
    /// Larger text needs a wider column.
    @ScaledMetric private var columnWidth = 360.0
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = isWide ? AnyLayout(ColumnLayout(columnWidth: columnWidth, share: textSize.isAccessibilitySize ? 0.5 : 0.45)) : AnyLayout(VStackLayout(spacing: 0))
        layout {
            canvas
            controls
        }
    }
}

extension Bool {
    /// Whether the controls of a 3D view go beside it: in a wide window, and on an iPhone that is held sideways, where below it
    /// they would leave only a strip for the picture.
    static func hasRoomBeside(_ width: UserInterfaceSizeClass?, _ height: UserInterfaceSizeClass?) -> Bool { width == .regular || height == .compact }
}

/// Gives the second view a column on the right, and the first one the rest.
private struct ColumnLayout: Layout {
    let columnWidth: Double
    /// The most of the window it may take. Very large text needs half of it, or words break in the middle.
    let share: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let column = min(columnWidth, bounds.width * share).rounded()
        subviews.first?.place(at: bounds.origin, proposal: .init(width: bounds.width - column, height: bounds.height))
        subviews.last?.place(at: CGPoint(x: bounds.maxX - column, y: bounds.minY), proposal: .init(width: column, height: bounds.height))
    }
}

extension View {
    /// For the 3D view itself: in a wide window it goes below the bars. Buttons on top of it have to stay clear of them, and
    /// nothing goes below the keyboard.
    func belowBars(_ isWide: Bool) -> some View { ignoresSafeArea(.container, edges: isWide ? .all : []) }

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
