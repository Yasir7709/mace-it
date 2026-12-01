import SwiftUI

/// A horizontal row of cards that clearly scrolls (CLAUDE.md › Horizontal card rows):
/// cards are sized so the next one peeks in (~1/3 visible), a soft fade shows on the side
/// that has more cards, a thin indicator under the row shows where you are, and the
/// selected card is scrolled into view when the row appears.
struct PeekingCardRow<Item: Identifiable, Card: View>: View where Item.ID: Hashable {
    let items: [Item]
    let selectedID: Item.ID?
    /// How many cards fit (the fraction is the peeking part).
    var visibleCount: CGFloat = 3.35
    var spacing: CGFloat = 8
    @ViewBuilder let card: (Item, CGFloat) -> Card

    @State private var rowWidth: CGFloat = 340
    @State private var offset: CGFloat = 0
    @State private var contentWidth: CGFloat = 0

    private var cardWidth: CGFloat {
        max(70, (rowWidth - spacing * (visibleCount.rounded(.down))) / visibleCount)
    }

    private var maxOffset: CGFloat { max(0, contentWidth - rowWidth) }

    var body: some View {
        VStack(spacing: 8) {
            ScrollViewReader { (proxy: ScrollViewProxy) in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: spacing) {
                        ForEach(items) { (item: Item) in
                            card(item, cardWidth)
                                .id(item.id)
                        }
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 2)
                }
                .onScrollGeometryChange(for: CGRect.self, of: { (g: ScrollGeometry) -> CGRect in
                    CGRect(x: g.contentOffset.x, y: 0, width: g.contentSize.width, height: g.containerSize.width)
                }, action: { (_: CGRect, r: CGRect) in
                    offset = r.minX
                    contentWidth = r.width
                })
                .mask(PeekingRowFade(left: offset > 4, right: offset < maxOffset - 4))
                .onAppear {
                    guard let id = selectedID else { return }
                    DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
                }
            }
            if maxOffset > 1 {
                PeekingRowIndicator(fraction: rowWidth / max(rowWidth, contentWidth),
                                    progress: maxOffset > 0 ? min(1, max(0, offset / maxOffset)) : 0)
            }
        }
        .onGeometryChange(for: CGFloat.self, of: { (g: GeometryProxy) -> CGFloat in g.size.width },
                          action: { (w: CGFloat) in rowWidth = w })
    }
}

/// Soft fade on the edges that have more cards.
struct PeekingRowFade: View {
    let left: Bool
    let right: Bool

    var body: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [Color.black.opacity(left ? 0 : 1), Color.black], startPoint: .leading, endPoint: .trailing)
                .frame(width: 28)
            Color.black
            LinearGradient(colors: [Color.black, Color.black.opacity(right ? 0 : 1)], startPoint: .leading, endPoint: .trailing)
                .frame(width: 28)
        }
        .animation(.easeOut(duration: 0.2), value: left)
        .animation(.easeOut(duration: 0.2), value: right)
    }
}

/// Thin scroll indicator under the row.
struct PeekingRowIndicator: View {
    let fraction: CGFloat
    let progress: CGFloat

    var body: some View {
        let trackWidth: CGFloat = 44
        let thumb: CGFloat = max(10, trackWidth * fraction)
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.10))
                .frame(width: trackWidth, height: 3)
            Capsule().fill(Color.white.opacity(0.55))
                .frame(width: thumb, height: 3)
                .offset(x: (trackWidth - thumb) * progress)
        }
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }
}
