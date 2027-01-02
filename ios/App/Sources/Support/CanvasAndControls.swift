import SwiftUI

/// A 3D view with its controls: below it in a narrow window, beside it in a wide one. It is one view for both, so that the
/// camera, and a number that is still being typed, stay when the window changes its size.
struct CanvasAndControls<Canvas: View, Controls: View>: View {
    let isWide: Bool
    @ViewBuilder let canvas: Canvas
    @ViewBuilder let controls: Controls
    /// Larger text needs a wider column.
    @ScaledMetric private var columnWidth = 360.0

    var body: some View {
        let layout = isWide ? AnyLayout(ColumnLayout(columnWidth: columnWidth)) : AnyLayout(VStackLayout(spacing: 0))
        layout {
            // Below the bars too: only the controls have to stay clear of them.
            canvas.ignoresSafeArea(edges: isWide ? .all : [])
            controls
        }
    }
}

/// Gives the second view a column on the right, and the first one the rest.
private struct ColumnLayout: Layout {
    let columnWidth: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        // The 3D view keeps more than half of the window.
        let column = min(columnWidth, bounds.width * 0.45).rounded()
        subviews.first?.place(at: bounds.origin, proposal: .init(width: bounds.width - column, height: bounds.height))
        subviews.last?.place(at: CGPoint(x: bounds.maxX - column, y: bounds.minY), proposal: .init(width: column, height: bounds.height))
    }
}

extension View {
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
