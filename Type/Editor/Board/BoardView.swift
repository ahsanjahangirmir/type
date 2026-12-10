import AppKit
import SwiftUI

/// A board: flush columns with hairline dividers, calm cards, controls that fade in on hover, and
/// a custom drag that parts the cards around where the lifted one will land.
///
/// Every column, card and detail is keyed by its item's uid. An item that's dragged or flying (see
/// BoardController+Flight) is drawn above the board by `BoardFloaterLayer` while it waits, hidden,
/// in its place in the board, so its place keeps its size and the cards around it part and close
/// as they would for the card itself.
struct BoardView: View {
    @ObservedObject var controller: BoardController

    @State private var rail = RailMetrics.zero
    @State private var hovering = false

    private var style: BoardStyle { controller.style }

    var body: some View {
        if let board = controller.board {
            ZStack(alignment: .topLeading) {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(controller.shownColumns(board), id: \.column.title.uid) { shown in
                            BoardColumnView(controller: controller, column: shown.column, cards: shown.cards, index: shown.index,
                                            count: board.columns.count)
                                .transition(columnTransition(shown.column.title.uid))
                        }
                        BoardAddColumnTile(style: style, emphasised: hovering) { controller.addColumn() }
                            .padding(.leading, 14)
                            .padding(.top, (BoardMetrics.headerHeight - BoardMetrics.addTileSize) / 2)
                            .padding(.trailing, 24)
                    }
                    .coordinateSpace(.named(BoardView.content))
                    .frame(maxHeight: .infinity, alignment: .top)
                    // A click on the board, away from its cards, ends editing (as Esc does).
                    .contentShape(.rect)
                    .onTapGesture { controller.backgroundClicked() }
                }
                .scrollIndicators(.never)
                .scrollPosition($controller.scrollPosition)
                .mask(edgeFade)
                .onScrollGeometryChange(for: RailMetrics.self) { g in
                    RailMetrics(content: g.contentSize.width, visible: g.containerSize.width, offset: g.contentOffset.x)
                } action: { _, new in
                    rail = new
                    controller.scrollX = new.offset
                    controller.visibleWidth = new.visible
                    controller.contentWidth = new.content
                }

                BoardFloaterLayer(controller: controller, floaters: controller.floaters)
            }
            // No scroll bar: a board scrolls sideways with the trackpad or Shift and the wheel, near
            // its edges while dragging, and its edges fade to show there's more.
            .coordinateSpace(.named(BoardView.space))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: style.palette.selection).opacity(0.35))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(style.accent.opacity(0.8), lineWidth: 1.5))
                    .padding(-4)
                    .opacity(controller.isSelected ? 1 : 0)
                    .allowsHitTesting(false)
                    .animation(Motion.animation(.easeOut(duration: 0.15)), value: controller.isSelected)
            }
            .onHover { h in withAnimation(Motion.animation(.easeOut(duration: 0.15))) { hovering = h } }
            .contextMenu {
                Button("Add Column") { controller.addColumn() }
                Divider()
                Button("Turn into List") { controller.host?.turnIntoList() }
                Button("Delete Board") { controller.host?.deleteWholeBoard() }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Board")
        }
    }

    /// Columns running past either edge fade out softly rather than being cut.
    private var edgeFade: some View {
        let left = rail.offset > 1, right = rail.offset < rail.maxOffset - 1
        return HStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(left ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing).frame(width: 28)
            Color.black
            LinearGradient(colors: [.black, .black.opacity(right ? 0 : 1)], startPoint: .leading, endPoint: .trailing).frame(width: 40)
        }
        .animation(.easeOut(duration: 0.2), value: left)
        .animation(.easeOut(duration: 0.2), value: right)
    }

    static let content = "boardContent"
    static let space = "board"

    /// A column added or removed fades; one flying elsewhere (hidden here) just goes.
    private func columnTransition(_ id: Int) -> AnyTransition {
        if controller.floating.contains(id) { return .identity }
        return Motion.transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 40)),
                                             removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .top))))
    }
}

// MARK: - Floating copies

/// The cards and columns above the board: lifted under the pointer, or flying to their places.
struct BoardFloaterLayer: View {
    @ObservedObject var controller: BoardController
    @ObservedObject var floaters: BoardFloaters

    private var style: BoardStyle { controller.style }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(floaters.items) { f in
                copy(of: f)
                    .scaleEffect(f.vanishing ? 0.5 : 1 + 0.03 * f.lift)
                    .opacity(f.vanishing ? 0 : 1)
                    .shadow(color: .black.opacity(0.16 * f.lift), radius: 18 * f.lift, y: 10 * f.lift)
                    .shadow(color: .black.opacity(0.06 * min(1, 3 * f.lift)), radius: 3, y: 1)
                    .offset(x: f.frame.minX, y: f.frame.minY)
                    .transition(.identity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func copy(of f: BoardFloater) -> some View {
        if let board = controller.board {
            switch f.kind {
            case .card:
                if let (ci, card) = board.columns.enumerated().lazy.compactMap({ i, c in c.cards.first { $0.item.uid == f.id }.map { (i, $0) } }).first {
                    BoardCardView(controller: controller, card: card, column: board.columns[ci].title.uid, lifted: true, lift: f.lift)
                        .frame(width: f.frame.width)
                }
            case .column:
                if let index = board.columns.firstIndex(where: { $0.title.uid == f.id }) {
                    BoardColumnCopy(controller: controller, column: board.columns[index], index: index, count: board.columns.count,
                                    size: f.frame.size, lift: f.lift)
                }
            }
        }
    }
}

// MARK: - Column

/// A column's copy, drawn above the board as it moves: on the page's colour, its corners rounding
/// as it lifts. Landed (`lift` 0) it looks just like the column it hands over to.
struct BoardColumnCopy: View {
    @ObservedObject var controller: BoardController
    let column: BoardColumn
    let index: Int
    let count: Int
    let size: CGSize
    let lift: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10 * lift, style: .continuous)
        BoardColumnView(controller: controller, column: column, cards: column.cards, index: index, count: count, lifted: true, lift: lift)
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(shape.fill(controller.style.page))
            .clipShape(shape)
    }
}

struct BoardColumnView: View {
    @ObservedObject var controller: BoardController
    let column: BoardColumn
    /// Its cards as shown (with a dragged card where it would land).
    let cards: [BoardCard]
    let index: Int
    let count: Int
    var lifted = false
    /// How far a lifted copy is off the board: 1 held up, 0 landed. A landed copy looks just like
    /// the column, its rule and all.
    var lift: CGFloat = 0

    @State private var hovering = false
    @State private var titleHeight: CGFloat = 0

    private var style: BoardStyle { controller.style }
    private var id: Int { column.title.uid }
    private var collapsed: Bool { controller.collapsedColumns.contains(id) }
    /// Drawn above the board meanwhile (see `BoardFloaterLayer`).
    private var hidden: Bool { !lifted && controller.floating.contains(id) }
    /// A card dragged over the column while it's collapsed lands in it.
    private var dropTarget: Bool {
        !lifted && collapsed && controller.drag?.kind == .card && controller.drag?.column == index
    }

    var body: some View {
        Group {
            if collapsed { collapsedStrip } else { expanded }
        }
        .frame(width: collapsed ? BoardMetrics.collapsedWidth : BoardMetrics.columnWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .contentShape(.rect)
        .overlay(alignment: .trailing) {
            Rectangle().fill(style.rule.opacity(0.9)).frame(width: 1).padding(.vertical, 6)
                .opacity(lifted ? 1 - lift : 1)
        }
        .opacity(hidden ? 0 : 1)
        .animation(nil, value: hidden)
        .background {
            // Where a dragged column will land.
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(style.ink.opacity(0.035))
                .padding(.horizontal, 4)
                .opacity(!lifted && controller.drag?.id == id ? 1 : 0)
        }
        .onHover { h in withAnimation(Motion.animation(.easeOut(duration: 0.15))) { hovering = h } }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(BoardView.content)) } action: { f in
            guard !lifted else { return }
            controller.columnFrames[id] = f
            controller.itemFrameChanged(id)
        }
    }

    // MARK: Expanded

    private var expanded: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: BoardMetrics.cardSpacing) {
                    ForEach(cards, id: \.item.uid) { card in
                        BoardCardView(controller: controller, card: card, column: id, lifted: lifted)
                            .transition(cardTransition(card.item.uid))
                    }
                    BoardAddRow(style: style, shown: cards.isEmpty || (!lifted && hovering), emptyColumn: cards.isEmpty) {
                        controller.addCard(toColumn: id)
                    }
                }
                .padding(.horizontal, BoardMetrics.columnInset)
                .padding(.top, BoardController.cardsTop)
                .padding(.bottom, 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    if !lifted { controller.columnContentHeight(h, column: id) }
                }
            }
            .scrollIndicators(.never)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
                if !lifted { controller.columnScroll[id] = y }
            }
            .onChange(of: controller.focusToken) {
                // The card taking the caret scrolls into view (a column taller than the board).
                guard !lifted, let editing = controller.editingID,
                      let card = cards.first(where: { $0.item.uid == editing || $0.details.contains { $0.uid == editing } }) else { return }
                withAnimation(Motion.animation(.snappy(duration: 0.25))) { proxy.scrollTo(card.item.uid) }
            }
            }
        }
    }

    private var editingTitle: Bool { !lifted && controller.editingID == id }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Group {
                if editingTitle {
                    BoardTextField(controller: controller, id: id, column: id, place: id, text: column.title.text, font: style.titleFont,
                                   color: style.palette.ink, placeholder: "Untitled", singleLine: true, height: titleHeight) { titleHeight = $0 }
                        .alignmentGuide(.firstTextBaseline) { _ in BoardTextField.firstBaseline(for: style.titleFont) }
                } else {
                    Text(column.title.text.isEmpty ? "Untitled" : BoardInline.attributed(column.title.text, font: style.titleFont, style: style))
                        .font(Font(style.titleFont))
                        .foregroundStyle(column.title.text.isEmpty ? style.muted.opacity(0.7) : style.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .onTapGesture { if !lifted { controller.beginEditing(id: id, caret: .end) } }
                    Text("\(cards.count)")
                        .font(.system(size: max(10, style.fontSize * 0.68), weight: .medium).monospacedDigit())
                        .foregroundStyle(style.muted.opacity(0.75))
                        .contentTransition(.numericText())
                }
            }
            .animation(nil, value: editingTitle)
            Spacer(minLength: 4)
            BoardColumnMenu(controller: controller, column: column, index: index, count: count)
                .opacity(hovering && !lifted ? 1 : 0)
        }
        .padding(.leading, BoardMetrics.columnInset + 2)
        .padding(.trailing, BoardMetrics.columnInset - 4)
        .frame(height: BoardMetrics.headerHeight)
        .contentShape(.rect)
        .gesture(columnDrag)
        .animation(Motion.animation(.snappy(duration: 0.2)), value: cards.count)
    }

    private var columnDrag: some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(BoardView.space))
            .onChanged { value in
                guard !lifted, controller.editingID != id else { return }
                let begins = controller.drag == nil
                if begins {
                    guard !controller.dragSpent else { return }
                    controller.beginColumnDrag(id: id, at: value.startLocation)
                }
                guard controller.drag?.id == id else { return }
                // Once the mouse monitor has the drag, it moves the copy (once per move, not twice).
                if begins || controller.dragAnchor == nil { controller.moveDrag(to: value.location) }
                controller.noteDragPointer(value.location)
            }
            .onEnded { _ in
                if controller.dragSpent { controller.dragSpent = false; return }
                if controller.drag?.id == id { controller.endDrag() }
            }
    }

    // MARK: Collapsed

    private var collapsedStrip: some View {
        VStack(spacing: 10) {
            Button { controller.toggleCollapsed(id) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(style.muted)
                    .frame(width: 22, height: 22)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help("Expand Column")
            Text("\(cards.count)")
                .font(.system(size: max(10, style.fontSize * 0.68), weight: .medium).monospacedDigit())
                .foregroundStyle(dropTarget ? style.accent : style.muted.opacity(0.75))
                .contentTransition(.numericText())
            Text(column.title.text.isEmpty ? "Untitled" : column.title.text)
                .font(Font(style.titleFont))
                .foregroundStyle(style.ink.opacity(0.8))
                .lineLimit(1)
                .fixedSize()
                .rotationEffect(.degrees(90))
                .frame(width: 22, height: 120, alignment: .center)
        }
        .padding(.top, (BoardMetrics.headerHeight - 22) / 2)
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(style.accent.opacity(0.1))
                .padding(.horizontal, 3)
                .opacity(dropTarget ? 1 : 0)
        }
        .animation(Motion.animation(.easeOut(duration: 0.15)), value: dropTarget)
        .animation(Motion.animation(.snappy(duration: 0.2)), value: cards.count)
        .contentShape(.rect)
        .onTapGesture { if !lifted { controller.toggleCollapsed(id) } }
        .pointerStyle(.link)
        .gesture(columnDrag)
    }

    /// A card added or removed fades and scales; one flying elsewhere (hidden here) just goes.
    private func cardTransition(_ id: Int) -> AnyTransition {
        if lifted || controller.floating.contains(id) { return .identity }
        return Motion.transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.94, anchor: .top)),
                                             removal: .opacity.combined(with: .scale(scale: 0.9))))
    }
}

// MARK: - Card

struct BoardCardView: View {
    @ObservedObject var controller: BoardController
    let card: BoardCard
    /// The column it's drawn in (its title's uid).
    let column: Int
    var lifted = false
    /// How far a lifted copy is raised (0 as it lands): its edge darkens with it, and is the card's
    /// own edge by the time it's down.
    var lift: CGFloat = 0

    @State private var hovering = false
    @State private var fieldHeight: CGFloat = 0
    /// Where the card's text starts, in the card.
    @State private var textOrigin: CGPoint = .zero

    private var style: BoardStyle { controller.style }
    private var id: Int { card.item.uid }
    private var folded: Bool { controller.foldedCards.contains(id) }
    private var checked: Bool { card.item.checked == true }
    /// Drawn above the board meanwhile (see `BoardFloaterLayer`).
    private var hidden: Bool { !lifted && controller.floating.contains(id) }
    private var isEditing: Bool { controller.editingID == id }
    static let space = "boardCard"

    var body: some View {
        face
            .opacity(hidden ? 0 : 1)
            .animation(nil, value: hidden)
            .background {
                // Where a dragged card will land.
                RoundedRectangle(cornerRadius: BoardMetrics.cardRadius, style: .continuous)
                    .fill(style.ink.opacity(0.045))
                    .opacity(!lifted && controller.drag?.id == id ? 1 : 0)
            }
            .contentShape(.rect)
            .onHover { h in withAnimation(Motion.animation(.easeOut(duration: 0.15))) { hovering = h } }
            .onChange(of: controller.debugHover, initial: true) { _, v in if v == id { hovering = true } }
            .onTapGesture(coordinateSpace: .named(Self.space)) { location in
                guard !lifted else { return }
                // ⌘-click follows the card's link, as it does in the page.
                if NSEvent.modifierFlags.contains(.command), let url = BoardInline.firstLink(in: card.item.text) {
                    NSWorkspace.shared.open(url)
                    return
                }
                guard !isEditing else { return }
                // The caret goes where the text was clicked (its end, for a click beside it).
                controller.beginEditing(id: id, caret: .point(CGPoint(x: location.x - textOrigin.x, y: location.y - textOrigin.y)))
            }
            .gesture(cardDrag)
            .environment(\.openURL, OpenURLAction { url in controller.linkClicked(url, in: id) })
            .contextMenu {
                if !lifted {
                    Button("Delete Card") { controller.deleteCard(id) }
                }
            }
            .coordinateSpace(.named(Self.space))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(BoardView.content)) } action: { f in
                // Only where the card is now: a view of it leaving another column says nothing.
                guard !lifted, controller.shownColumnID(of: id) == column else { return }
                controller.cardFrames[id] = f
                controller.itemFrameChanged(id)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
    }

    private var face: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                if let state = card.item.checked {
                    BoardCheckbox(checked: state, size: (style.cardSize * 0.95).rounded(), style: style) {
                        controller.toggle(id: id)
                    }
                    .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - (d.height - style.cardFont.capHeight) / 2 }
                }
                text
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named(Self.space)).origin } action: { textOrigin = $0 }
            }
            if !card.details.isEmpty {
                if folded {
                    Text("\(card.details.count) more")
                        .font(Font(style.detailFont))
                        .foregroundStyle(style.muted.opacity(0.8))
                        .padding(.leading, card.item.checked != nil ? style.cardSize + 9 : 0)
                        .transition(.opacity)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(card.details, id: \.uid) { detail in
                            BoardDetailRow(controller: controller, item: detail, column: column, card: id, lifted: lifted)
                        }
                    }
                    .padding(.leading, card.item.checked != nil ? style.cardSize + 9 : 0)
                    .transition(Motion.transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top))))
                }
            }
        }
        .padding(BoardMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: BoardMetrics.cardRadius, style: .continuous)
            shape.fill(style.page).overlay(shape.fill(style.cardFill))
        }
        .overlay {
            RoundedRectangle(cornerRadius: BoardMetrics.cardRadius, style: .continuous)
                .strokeBorder(isEditing ? style.accent.opacity(0.6) : style.ink.opacity(lifted ? 0.1 + 0.04 * lift : hovering ? 0.17 : 0.1),
                              lineWidth: isEditing ? 1.5 : 1)
                .animation(Motion.animation(.easeOut(duration: 0.15)), value: isEditing)
        }
        .overlay(alignment: .topTrailing) {
            if !card.details.isEmpty {
                Button { controller.toggleFolded(id) } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(style.muted)
                        .rotationEffect(.degrees(folded ? -90 : 0))
                        .frame(width: 20, height: 20)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(folded ? "Show Details" : "Hide Details")
                .padding(4)
                .opacity((hovering && !lifted) || folded ? 1 : 0)
            }
        }
        .shadow(color: .black.opacity(hovering && !lifted ? 0.07 : 0), radius: hovering ? 8 : 0, y: hovering ? 3 : 0)
    }

    /// The card's text, or the field editing it: the same font, wrap and line spacing, so the card
    /// keeps its size and the words stay where they were when one takes the other's place.
    @ViewBuilder
    private var text: some View {
        let font = style.cardFont
        Group {
            if isEditing && !lifted {
                BoardTextField(controller: controller, id: id, column: column, place: id, text: card.item.text, font: font,
                               color: style.palette.ink, placeholder: "Card", height: fieldHeight) { fieldHeight = $0 }
                    .alignmentGuide(.firstTextBaseline) { _ in BoardTextField.firstBaseline(for: font) }
            } else {
                Text(card.item.text.isEmpty ? AttributedString(" ") : BoardInline.attributed(card.item.text, font: font, style: style, muted: checked))
                    .font(Font(font))
                    .lineSpacing(1)
                    .fixedSize(horizontal: false, vertical: true)
                    .animation(Motion.animation(.easeOut(duration: 0.18)), value: checked)
            }
        }
        .animation(nil, value: isEditing)
    }

    private var cardDrag: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(BoardView.space))
            .onChanged { value in
                guard !lifted else { return }
                let begins = controller.drag == nil
                if begins {
                    guard !controller.dragSpent else { return }
                    controller.beginCardDrag(id: id, at: value.startLocation)
                }
                guard controller.drag?.id == id else { return }
                // Once the mouse monitor has the drag, it moves the copy (once per move, not twice).
                if begins || controller.dragAnchor == nil { controller.moveDrag(to: value.location) }
                controller.noteDragPointer(value.location)
            }
            .onEnded { _ in
                if controller.dragSpent { controller.dragSpent = false; return }
                if controller.drag?.id == id { controller.endDrag() }
            }
    }
}

/// One of a card's details: a small bullet (or checkbox) and its text, indented by depth.
struct BoardDetailRow: View {
    @ObservedObject var controller: BoardController
    let item: BoardItem
    /// The column it's drawn in (its title's uid).
    let column: Int
    /// The card it's drawn in (its uid).
    let card: Int
    var lifted = false
    @State private var height: CGFloat = 0

    private var style: BoardStyle { controller.style }
    private var isEditing: Bool { !lifted && controller.editingID == item.uid }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            if let checked = item.checked {
                BoardCheckbox(checked: checked, size: (style.detailFont.pointSize * 0.95).rounded(), style: style) { controller.toggle(id: item.uid) }
                    .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - (d.height - style.detailFont.capHeight) / 2 }
            } else {
                Circle().fill(style.muted.opacity(0.7)).frame(width: 3.5, height: 3.5)
                    .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + style.detailFont.capHeight / 2 - 1.75 }
            }
            Group {
                if isEditing {
                    BoardTextField(controller: controller, id: item.uid, column: column, place: card, text: item.text, font: style.detailFont,
                                   color: style.palette.ink, placeholder: "Detail", lineSpacing: 0, height: height) { height = $0 }
                        .alignmentGuide(.firstTextBaseline) { _ in BoardTextField.firstBaseline(for: style.detailFont) }
                } else {
                    Text(item.text.isEmpty ? AttributedString(" ") : BoardInline.attributed(item.text, font: style.detailFont, style: style, muted: item.checked == true))
                        .font(Font(style.detailFont))
                        .foregroundStyle(style.ink.opacity(0.82))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                        .onTapGesture { location in
                            if !lifted { controller.beginEditing(id: item.uid, caret: .point(location)) }
                        }
                }
            }
            .animation(nil, value: isEditing)
        }
        .padding(.leading, CGFloat(max(0, item.depth - 2)) * 12)
    }
}

// MARK: - Small parts

/// Type's checkbox (as `drawCheckbox` draws it in the page), with an animated tick.
struct BoardCheckbox: View {
    let checked: Bool
    let size: CGFloat
    let style: BoardStyle
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .fill(checked ? style.accent : .clear)
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .strokeBorder(checked ? .clear : style.muted, lineWidth: 1.5)
                BoardTick()
                    .trim(from: 0, to: checked ? 1 : 0)
                    .stroke(style.onAccent, style: StrokeStyle(lineWidth: max(1.5, size * 0.12), lineCap: .round, lineJoin: .round))
            }
            .frame(width: size, height: size)
            .scaleEffect(checked ? 1 : 0.96)
            .contentShape(.rect.inset(by: -4))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .animation(Motion.animation(.spring(response: 0.28, dampingFraction: 0.7)), value: checked)
        .accessibilityLabel(checked ? "Checked" : "Unchecked")
    }
}

/// The tick inside a checked box (the same points `drawCheckbox` uses).
struct BoardTick: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + r.width * 0.27, y: r.minY + r.height * 0.48))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.44, y: r.minY + r.height * 0.67))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.74, y: r.minY + r.height * 0.31))
        return p
    }
}

/// The `+` row under a column's cards: it fades in while the column is hovered.
struct BoardAddRow: View {
    let style: BoardStyle
    let shown: Bool
    let emptyColumn: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "plus").font(.system(size: 11, weight: .medium))
                Text("Add card").font(Font(style.detailFont))
                Spacer(minLength: 0)
            }
            .foregroundStyle(style.muted.opacity(hovering ? 1 : 0.8))
            .padding(.horizontal, 10)
            .frame(height: BoardMetrics.addRowHeight)
            .background(RoundedRectangle(cornerRadius: BoardMetrics.cardRadius, style: .continuous).fill(style.ink.opacity(hovering ? 0.045 : 0)))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .opacity(shown ? (emptyColumn && !hovering ? 0.75 : 1) : 0)
        .onHover { h in withAnimation(Motion.animation(.easeOut(duration: 0.15))) { hovering = h } }
        .animation(Motion.animation(.easeOut(duration: 0.15)), value: shown)
    }
}

/// The tile after the last column that adds one.
struct BoardAddColumnTile: View {
    let style: BoardStyle
    let emphasised: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(style.muted)
                .frame(width: BoardMetrics.addTileSize, height: BoardMetrics.addTileSize)
                .background(RoundedRectangle(cornerRadius: BoardMetrics.cardRadius, style: .continuous).fill(style.ink.opacity(hovering ? 0.08 : 0.045)))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .opacity(emphasised || hovering ? 1 : 0.5)
        .onHover { h in withAnimation(Motion.animation(.easeOut(duration: 0.15))) { hovering = h } }
        .help("Add Column")
        .accessibilityLabel("Add Column")
    }
}

/// The ••• menu in a column's header.
struct BoardColumnMenu: View {
    @ObservedObject var controller: BoardController
    let column: BoardColumn
    let index: Int
    let count: Int

    private var id: Int { column.title.uid }

    var body: some View {
        Menu {
            Button("Rename") { controller.renameColumn(id) }
            Divider()
            Button("Move Left") { controller.moveColumn(id, by: -1) }.disabled(index == 0)
            Button("Move Right") { controller.moveColumn(id, by: 1) }.disabled(index >= count - 1)
            Button("Collapse") { controller.toggleCollapsed(id) }
            Divider()
            Button("Delete Column…", role: .destructive) { controller.deleteColumn(id) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(controller.style.muted)
                .frame(width: 24, height: 22)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Column")
    }
}
