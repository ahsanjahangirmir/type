import AppKit
import SwiftUI

/// A board: flush columns with hairline dividers, calm cards, controls that fade in on hover, and
/// a custom drag that parts the cards around where the lifted one will land.
struct BoardView: View {
    @ObservedObject var controller: BoardController

    @State private var rail = RailMetrics.zero
    @State private var railActive = false
    @State private var railFade: Task<Void, Never>?
    @State private var hovering = false

    private var style: BoardStyle { controller.style }

    var body: some View {
        if let board = controller.board {
            ZStack(alignment: .topLeading) {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(columnEntries(board)) { entry in
                            switch entry {
                            case .column(let index, let column, _):
                                BoardColumnView(controller: controller, column: column, index: index, count: board.columns.count)
                                    .transition(columnTransition(column))
                            case .gap(let width):
                                Color.clear
                                    .frame(width: width)
                                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(BoardView.content)) } action: { controller.gapFrame = $0 }
                            }
                        }
                        BoardAddColumnTile(style: style, emphasised: hovering) { controller.addColumn() }
                            .padding(.leading, 14)
                            .padding(.top, (BoardMetrics.headerHeight - BoardMetrics.addTileSize) / 2)
                            .padding(.trailing, 24)
                    }
                    .coordinateSpace(.named(BoardView.content))
                    .frame(maxHeight: .infinity, alignment: .top)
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
                .onScrollPhaseChange { _, phase in
                    railFade?.cancel()
                    if phase.isScrolling {
                        railActive = true
                    } else {
                        railFade = Task {
                            try? await Task.sleep(for: .milliseconds(800))
                            guard !Task.isCancelled else { return }
                            railActive = false
                        }
                    }
                }

                lifted(board)
            }
            .coordinateSpace(.named(BoardView.space))
            .overlay(alignment: .bottom) {
                BoardHairline(metrics: rail, active: railActive || controller.drag != nil, ink: style.ink) { offset, animated in
                    if animated {
                        withAnimation(.smooth(duration: 0.28)) { controller.scrollPosition.scrollTo(x: offset) }
                    } else {
                        controller.scrollPosition.scrollTo(x: offset)
                    }
                }
                .padding(.horizontal, BoardMetrics.columnInset)
            }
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

    // MARK: Columns, with the gap a dragged column would land in

    private enum ColumnEntry: Identifiable {
        case column(Int, BoardColumn, id: Int)
        case gap(CGFloat)
        var id: Int {
            switch self {
            case .column(_, _, let id): id
            case .gap: Int.min
            }
        }
    }

    private func columnEntries(_ board: Board) -> [ColumnEntry] {
        var entries: [ColumnEntry] = []
        let dragged = controller.drag?.kind == .column ? controller.drag : nil
        for (i, c) in board.columns.enumerated() where controller.id(ofLine: c.title.line) != dragged?.id {
            entries.append(.column(i, c, id: controller.id(ofLine: c.title.line)))
        }
        if let dragged {
            entries.insert(.gap(dragged.origin.width), at: min(dragged.index, entries.count))
        }
        return entries
    }

    private func columnTransition(_ column: BoardColumn) -> AnyTransition {
        if controller.justDropped == controller.id(ofLine: column.title.line) { return .identity }
        return Motion.transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 40)),
                                             removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .top))))
    }

    // MARK: The lifted copy

    @ViewBuilder
    private func lifted(_ board: Board) -> some View {
        if let d = controller.drag {
            let origin = d.settleFrame?.origin ?? CGPoint(x: d.pointer.x - d.grab.width, y: d.pointer.y - d.grab.height)
            let lift = !d.settling && !Motion.reduced
            Group {
                switch d.kind {
                case .card:
                    if let line = controller.line(ofID: d.id), let place = board.card(holding: line) {
                        BoardCardView(controller: controller, card: place.card, lifted: true)
                            .frame(width: d.origin.width)
                    }
                case .column:
                    if let column = board.columns.first(where: { controller.id(ofLine: $0.title.line) == d.id }),
                       let index = board.columns.firstIndex(of: column) {
                        BoardColumnView(controller: controller, column: column, index: index, count: board.columns.count, lifted: true)
                            .frame(width: d.origin.width, height: d.origin.height, alignment: .top)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(style.page))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
            .scaleEffect(lift ? 1.03 : 1)
            .shadow(color: .black.opacity(lift ? 0.16 : 0), radius: lift ? 18 : 0, y: lift ? 10 : 0)
            .shadow(color: .black.opacity(lift ? 0.06 : 0), radius: 3, y: 1)
            .offset(x: origin.x, y: origin.y)
            .allowsHitTesting(false)
            .zIndex(10)
        }
    }
}

// MARK: - Column

struct BoardColumnView: View {
    @ObservedObject var controller: BoardController
    let column: BoardColumn
    let index: Int
    let count: Int
    var lifted = false

    @State private var hovering = false
    @State private var titleHeight: CGFloat = 22
    @State private var available: CGFloat = 0
    @State private var content: CGFloat = 0

    private var style: BoardStyle { controller.style }
    private var id: Int { controller.id(ofLine: column.title.line) }
    private var collapsed: Bool { controller.collapsedColumns.contains(id) }

    var body: some View {
        Group {
            if collapsed { collapsedStrip } else { expanded }
        }
        .frame(width: collapsed ? BoardMetrics.collapsedWidth : BoardMetrics.columnWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .contentShape(.rect)
        .overlay(alignment: .trailing) {
            if !lifted {
                Rectangle().fill(style.rule.opacity(0.9)).frame(width: 1).padding(.vertical, 6)
            }
        }
        .onHover { h in withAnimation(Motion.animation(.easeOut(duration: 0.15))) { hovering = h } }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(BoardView.content)) } action: { f in
            if !lifted { controller.columnFrames[id] = f }
        }
    }

    // MARK: Expanded

    private var expanded: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: BoardMetrics.cardSpacing) {
                    ForEach(cardEntries) { entry in
                        switch entry {
                        case .card(let card, _):
                            BoardCardView(controller: controller, card: card)
                                .transition(cardTransition(card))
                        case .gap(let height):
                            RoundedRectangle(cornerRadius: BoardMetrics.cardRadius, style: .continuous)
                                .fill(style.ink.opacity(0.035))
                                .frame(height: height)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(BoardView.content)) } action: { controller.gapFrame = $0 }
                        }
                    }
                    BoardAddRow(style: style, shown: hovering || column.cards.isEmpty, emptyColumn: column.cards.isEmpty) {
                        controller.addCard(toColumn: index)
                    }
                }
                .padding(.horizontal, BoardMetrics.columnInset)
                .padding(.top, 2)
                .padding(.bottom, 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    content = h
                    if !lifted { controller.columnContentHeight(h, column: id) }
                }
            }
            .scrollIndicators(.never)
            .hairlineScroll(ink: style.ink, hitWidth: 8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { available = $0 }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if controller.editingID == id {
                BoardTextField(controller: controller, id: id, text: column.title.text, font: style.titleFont,
                               color: style.palette.ink, placeholder: "Untitled", height: $titleHeight)
                    .frame(height: titleHeight)
                    .alignmentGuide(.firstTextBaseline) { _ in BoardTextField.firstBaseline(for: style.titleFont) }
            } else {
                Text(column.title.text.isEmpty ? "Untitled" : BoardInline.attributed(column.title.text, font: style.titleFont, style: style))
                    .font(Font(style.titleFont))
                    .foregroundStyle(column.title.text.isEmpty ? style.muted.opacity(0.7) : style.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .onTapGesture { controller.beginEditing(line: column.title.line) }
                Text("\(column.cards.count)")
                    .font(.system(size: max(10, style.fontSize * 0.68), weight: .medium).monospacedDigit())
                    .foregroundStyle(style.muted.opacity(0.75))
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 4)
            BoardColumnMenu(controller: controller, column: column, index: index, count: count)
                .opacity(hovering && !lifted ? 1 : 0)
        }
        .padding(.leading, BoardMetrics.columnInset + 2)
        .padding(.trailing, BoardMetrics.columnInset - 4)
        .frame(height: BoardMetrics.headerHeight)
        .contentShape(.rect)
        .gesture(columnDrag)
        .animation(Motion.animation(.snappy(duration: 0.2)), value: column.cards.count)
    }

    private var columnDrag: some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(BoardView.space))
            .onChanged { value in
                guard controller.editingID != id else { return }
                if controller.drag == nil {
                    guard !controller.dragSpent else { return }
                    controller.beginColumnDrag(column, at: value.startLocation)
                }
                controller.moveDrag(to: value.location)
            }
            .onEnded { _ in
                if controller.dragSpent { controller.dragSpent = false; return }
                controller.endDrag()
            }
    }

    // MARK: Collapsed

    private var collapsedStrip: some View {
        VStack(spacing: 10) {
            Button { controller.toggleCollapsed(column) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(style.muted)
                    .frame(width: 22, height: 22)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Expand Column")
            Text("\(column.cards.count)")
                .font(.system(size: max(10, style.fontSize * 0.68), weight: .medium).monospacedDigit())
                .foregroundStyle(style.muted.opacity(0.75))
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
        .contentShape(.rect)
        .onTapGesture { controller.toggleCollapsed(column) }
        .gesture(columnDrag)
    }

    // MARK: Cards, with the gap a dragged card would land in

    private enum CardEntry: Identifiable {
        case card(BoardCard, id: Int)
        case gap(CGFloat)
        var id: Int {
            switch self {
            case .card(_, let id): id
            case .gap: Int.min
            }
        }
    }

    private var cardEntries: [CardEntry] {
        let drag = controller.drag?.kind == .card ? controller.drag : nil
        var entries: [CardEntry] = column.cards
            .filter { controller.id(ofLine: $0.item.line) != drag?.id }
            .map { .card($0, id: controller.id(ofLine: $0.item.line)) }
        if let drag, drag.column == index {
            entries.insert(.gap(drag.origin.height), at: min(drag.index, entries.count))
        }
        return entries
    }

    private func cardTransition(_ card: BoardCard) -> AnyTransition {
        if controller.justDropped == controller.id(ofLine: card.item.line) { return .identity }
        return Motion.transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.94, anchor: .top)),
                                             removal: .opacity.combined(with: .scale(scale: 0.9))))
    }
}

// MARK: - Card

struct BoardCardView: View {
    @ObservedObject var controller: BoardController
    let card: BoardCard
    var lifted = false

    @State private var hovering = false
    @State private var fieldHeight: CGFloat = 20

    private var style: BoardStyle { controller.style }
    private var id: Int { controller.id(ofLine: card.item.line) }
    private var folded: Bool { controller.foldedCards.contains(id) }
    private var checked: Bool { card.item.checked == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                if let state = card.item.checked {
                    BoardCheckbox(checked: state, size: (style.cardSize * 0.95).rounded(), style: style) {
                        controller.toggle(card.item)
                    }
                    .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - (d.height - style.cardFont.capHeight) / 2 }
                }
                text(card.item, font: style.cardFont, muted: checked, height: $fieldHeight)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
                        ForEach(card.details, id: \.line) { detail in
                            BoardDetailRow(controller: controller, item: detail)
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
                .strokeBorder(isEditing && !lifted ? style.accent.opacity(0.6) : style.ink.opacity(lifted ? 0.14 : hovering ? 0.17 : 0.1),
                              lineWidth: isEditing && !lifted ? 1.5 : 1)
                .animation(Motion.animation(.easeOut(duration: 0.15)), value: isEditing)
        }
        .overlay(alignment: .topTrailing) {
            if !card.details.isEmpty {
                Button { controller.toggleFolded(card) } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(style.muted)
                        .rotationEffect(.degrees(folded ? -90 : 0))
                        .frame(width: 20, height: 20)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(folded ? "Show Details" : "Hide Details")
                .padding(4)
                .opacity(hovering || folded ? 1 : 0)
            }
        }
        .shadow(color: .black.opacity(hovering && !lifted ? 0.07 : 0), radius: hovering ? 8 : 0, y: hovering ? 3 : 0)
        .contentShape(.rect)
        .onHover { h in withAnimation(Motion.animation(.easeOut(duration: 0.15))) { hovering = h } }
        .onChange(of: controller.debugHover, initial: true) { _, v in if v == id { hovering = true } }
        .onTapGesture { if !isEditing { controller.beginEditing(line: card.item.line) } }
        .gesture(cardDrag)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(BoardView.content)) } action: { f in
            if !lifted { controller.cardFrames[id] = f }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var isEditing: Bool { controller.editingID == id }

    @ViewBuilder
    private func text(_ item: BoardItem, font: NSFont, muted: Bool, height: Binding<CGFloat>) -> some View {
        if controller.isEditing(item) && !lifted {
            BoardTextField(controller: controller, id: controller.id(ofLine: item.line), text: item.text, font: font,
                           color: style.palette.ink, placeholder: "Card", height: height)
                .frame(height: height.wrappedValue)
                .alignmentGuide(.firstTextBaseline) { _ in BoardTextField.firstBaseline(for: font) }
        } else {
            Text(item.text.isEmpty ? AttributedString(" ") : BoardInline.attributed(item.text, font: font, style: style, muted: muted))
                .font(Font(font))
                .lineSpacing(1)
                .fixedSize(horizontal: false, vertical: true)
                .animation(Motion.animation(.easeOut(duration: 0.18)), value: muted)
        }
    }

    private var cardDrag: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(BoardView.space))
            .onChanged { value in
                guard !isEditing, !lifted else { return }
                if controller.drag == nil {
                    guard !controller.dragSpent else { return }
                    controller.beginCardDrag(card, at: value.startLocation)
                }
                controller.moveDrag(to: value.location)
            }
            .onEnded { _ in
                if controller.dragSpent { controller.dragSpent = false; return }
                controller.endDrag()
            }
    }
}

/// One of a card's details: a small bullet (or checkbox) and its text, indented by depth.
struct BoardDetailRow: View {
    @ObservedObject var controller: BoardController
    let item: BoardItem
    @State private var height: CGFloat = 16

    private var style: BoardStyle { controller.style }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            if let checked = item.checked {
                BoardCheckbox(checked: checked, size: (style.detailFont.pointSize * 0.95).rounded(), style: style) { controller.toggle(item) }
                    .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - (d.height - style.detailFont.capHeight) / 2 }
            } else {
                Circle().fill(style.muted.opacity(0.7)).frame(width: 3.5, height: 3.5)
                    .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + style.detailFont.capHeight / 2 - 1.75 }
            }
            if controller.isEditing(item) {
                BoardTextField(controller: controller, id: controller.id(ofLine: item.line), text: item.text, font: style.detailFont,
                               color: style.palette.ink, placeholder: "Detail", height: $height)
                    .frame(height: height)
            } else {
                Text(item.text.isEmpty ? AttributedString(" ") : BoardInline.attributed(item.text, font: style.detailFont, style: style, muted: item.checked == true))
                    .font(Font(style.detailFont))
                    .foregroundStyle(style.ink.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                    .onTapGesture { controller.beginEditing(line: item.line) }
            }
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

    var body: some View {
        Menu {
            Button("Rename") { controller.renameColumn(index) }
            Divider()
            Button("Move Left") { controller.moveColumn(index, by: -1) }.disabled(index == 0)
            Button("Move Right") { controller.moveColumn(index, by: 1) }.disabled(index >= count - 1)
            Button("Collapse") { controller.toggleCollapsed(column) }
            Divider()
            Button("Delete Column…", role: .destructive) { controller.deleteColumn(index) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(controller.style.muted)
                .frame(width: 24, height: 22)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Column")
    }
}
