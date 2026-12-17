import AppKit
import SwiftUI
import NotriageCore

/// One entry on its slide axis (see `SlideAxis`): its card in a `SlideSlot`.
struct EntrySlot: View {
    let entry: Entry
    let timeline: EntryTimeline
    let format: TimeFormat
    let isSelected: Bool
    /// Marked for a multi-entry action (see `UIState.marked`); a card can be focused and marked.
    var isMarked = false
    /// Slide position of this entry (0 unless selected).
    let slide: Int
    /// The card's offset as drawn (follows the pointer while dragging).
    let offset: CGFloat
    let isDragging: Bool
    let optionLabels: [String]
    /// The steps left of rest, nearest first (address and copy when they exist, then done).
    var leftSteps: [LeftStep] = [.done]
    /// The model's reason for setting this entry aside (set-aside cards only; see `EntryRow.aiNote`).
    var aiNote: String?
    /// The provider the entry was handed to ("Sent to agent"), until it is marked done.
    var agentMark: AgentProvider?
    /// Back from a snooze that ran out on its own (the clock mark next to the age).
    var snoozeReturn: SnoozeReturn?
    var onToggleEarlier: () -> Void = {}
    /// A click on a label in the gap: an option (n > 0) or a left step (n < 0: Address, Copy, Done).
    var onPickSlide: (Int) -> Void = { _ in }
    var onTap: (_ clickCount: Int) -> Void = { _ in }
    /// A long press on the card (toggles its mark); nil: no long press.
    var onLongPress: (() -> Void)?
    var drag = SlideDragHandlers()

    var body: some View {
        SlideSlot(slide: slide, offset: offset, isDragging: isDragging, optionLabels: optionLabels, leftSteps: leftSteps,
                  onPickSlide: onPickSlide, onTap: onTap, onLongPress: onLongPress, drag: drag) {
            EntryRow(entry: entry, timeline: timeline, format: format, isSelected: isSelected, isMarked: isMarked, aiNote: aiNote,
                     agentMark: agentMark, snoozeReturn: snoozeReturn, onToggleEarlier: onToggleEarlier)
        }
    }
}

/// Anything that moves on the slide axis (see `SlideAxis`): an entry card, or the set-aside row (which acts on every
/// set-aside entry). Snoozing, the content slides right and the option labels stand written vertically in the gap on
/// its left, the one next to it being the pick. Left of rest it slides left through the steps that exist: address
/// pending, "Address with agent" stands in the gap on its right; copy pending, one step further, with "Copy for agent"
/// next to it and "Address" beyond; done pending, at the far end, with "Done" next to it. A drag moves it with the
/// pointer through the same states; dragged further than the last step it stays done.
struct SlideSlot<Content: View>: View {
    /// Slide position (0 unless focused).
    let slide: Int
    /// The content's offset as drawn (follows the pointer while dragging).
    let offset: CGFloat
    let isDragging: Bool
    let optionLabels: [String]
    /// The steps left of rest, nearest first.
    var leftSteps: [LeftStep] = [.done]
    /// Space above the labels, from the slot's top edge.
    var labelTop: CGFloat = 6
    /// A click on a label in the gap: an option (n > 0) or a left step (n < 0).
    var onPickSlide: (Int) -> Void = { _ in }
    var onTap: (_ clickCount: Int) -> Void = { _ in }
    /// Held still for `longPressDuration`: fires while the button is still down. A press that moves first is a drag or
    /// a click; one that moves after firing becomes a drag, and the model undoes what the long press did.
    var onLongPress: (() -> Void)?
    var drag = SlideDragHandlers()
    @ViewBuilder var content: () -> Content

    static var longPressDuration: Double { 0.4 }

    private let axis = State(initialValue: SlideAxis.Axis.undecided)
    @GestureState private var gestureActive = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            if slide > 0 {
                SnoozeLabels(labels: optionLabels, step: slide, onPick: onPickSlide)
                    .padding(.leading, 10).padding(.top, labelTop)
                    .frame(maxWidth: .infinity, maxHeight: 0, alignment: .topLeading)
                    .transition(.opacity)
            }
            if slide < 0 {
                LeftLabels(steps: leftSteps, step: -slide, onPick: onPickSlide)
                    .padding(.trailing, 10).padding(.top, labelTop)
                    .frame(maxWidth: .infinity, maxHeight: 0, alignment: .topTrailing)
                    .transition(.opacity)
            }
            content()
                .offset(x: offset)
        }
        // The labels take no room of their own: the slot keeps the content's height, so sliding never moves the
        // rows below, and a label longer than a short card (or the set-aside row) is cut at its bottom edge.
        .clipped()
        // Keys and the snap on release animate; while the pointer drives the card it follows 1:1.
        .animation(isDragging ? nil : .easeOut(duration: 0.16), value: offset)
        .animation(isDragging ? nil : .easeOut(duration: 0.16), value: slide)
        .contentShape(Rectangle())
        // One plain tap gesture: a double click is read from the click count of the second click, so single
        // clicks are never held back waiting to see whether a second one comes (as `count: 2` would).
        .onTapGesture { onTap(currentClickCount()) }
        // Alongside the tap and the drag, never instead of them: it fails as soon as the pointer moves as far as a
        // drag needs to start.
        .simultaneousGesture(
            LongPressGesture(minimumDuration: Self.longPressDuration, maximumDistance: SlideAxis.minimumDrag)
                .onEnded { _ in onLongPress?() },
            including: onLongPress == nil ? .subviews : .all
        )
        // On macOS a mouse drag never scrolls a ScrollView (scrolling is wheel and trackpad events), so this does
        // not compete with the list; vertical drags are ignored all the same, and children with their own gestures
        // (links, "Show more", the earlier-events row, labels, sideways code blocks) keep theirs.
        .gesture(
            DragGesture(minimumDistance: SlideAxis.minimumDrag, coordinateSpace: .global)
                .updating($gestureActive) { _, active, _ in active = true }
                .onChanged { v in
                    if axis.wrappedValue == .undecided {
                        axis.wrappedValue = SlideAxis.axis(v.translation.width, v.translation.height)
                        if axis.wrappedValue == .horizontal { drag.began() }
                    }
                    if axis.wrappedValue == .horizontal { drag.changed(v.translation.width) }
                }
                .onEnded { v in
                    if axis.wrappedValue == .horizontal { drag.ended(v.translation.width) }
                    axis.wrappedValue = .undecided
                }
        )
        .onChange(of: gestureActive) { _, active in
            guard !active else { return }
            // Ended normally: onEnded has run (or runs in this same pass) and the model's drag is gone, so this is
            // a no-op. Cancelled without an end: the card goes back to rest.
            axis.wrappedValue = .undecided
            DispatchQueue.main.async { drag.abandoned() }
        }
    }

    private func currentClickCount() -> Int {
        guard let e = NSApp.currentEvent, e.type == .leftMouseUp || e.type == .leftMouseDown else { return 1 }
        return e.clickCount
    }
}

/// What a drag on an entry reports to the model.
struct SlideDragHandlers {
    var began: () -> Void = {}
    var changed: (CGFloat) -> Void = { _ in }
    var ended: (CGFloat) -> Void = { _ in }
    var abandoned: () -> Void = {}
}

struct SnoozeLabels: View {
    let labels: [String]
    let step: Int
    var onPick: (Int) -> Void = { _ in }
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(labels.prefix(step).enumerated()), id: \.offset) { i, label in
                let isPick = i + 1 == step
                VerticalLabel(text: label, weight: isPick ? .semibold : .regular, color: isPick ? p.acc : p.t2)
                    .onTapGesture { onPick(i + 1) }
            }
        }
        .frame(height: VerticalLabel.length, alignment: .top)
    }
}

/// The left side of the gap, read from the card outwards: the steps reached, the furthest ("Done", "Copy for agent")
/// next to the card, the first ("Address with agent") at the far edge. The one next to the card is the pick; passed
/// ones are quieter.
struct LeftLabels: View {
    /// The steps that exist, nearest first.
    var steps: [LeftStep] = [.done]
    /// How many steps left: 1 the first step pending, 2 the next, …
    let step: Int
    var onPick: (Int) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(steps.prefix(step).enumerated()).reversed(), id: \.offset) { i, s in
                let isPick = i + 1 == step
                let pick = { onPick(-(i + 1)) }
                switch s {
                case .done: DoneLabel(isPick: isPick, onPick: pick)
                case .address: AddressLabel(isPick: isPick, onPick: pick)
                case .copy: CopyLabel(isPick: isPick, onPick: pick)
                }
            }
        }
    }
}

/// The done step of the gap (the far end): "Done" with a check, in the ready (green) tone, written vertically like the options.
struct DoneLabel: View {
    /// The card stops here (Done is the last step, so it is always the pick when drawn; kept for symmetry).
    var isPick = true
    var onPick: () -> Void = {}
    @Environment(\.palette) private var p

    var body: some View {
        // The check stays upright above the turned word (turned, it would read as a chevron).
        VStack(spacing: 2) {
            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(isPick ? p.green : p.t2)
                .frame(width: Metrics.snoozeLabelWidth, height: 14)
            VerticalLabel(text: "Done", weight: isPick ? .semibold : .regular, color: isPick ? p.green : p.t2)
        }
        .frame(height: VerticalLabel.length, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture(perform: onPick)
    }
}

/// The first step left: hand the entry to a coding-agent thread. Accent tone, written vertically like the others.
struct AddressLabel: View {
    static let text = "Address with agent"
    /// The card stops here (else it went on to Copy or Done and this is a passed step, drawn quieter).
    var isPick = true
    var onPick: () -> Void = {}
    @Environment(\.palette) private var p

    var body: some View {
        VStack(spacing: 2) {
            // At 13 pt with a 1.4-pt line the star matches the size and weight of the bold check and the copy glyph
            // above the other labels.
            SparkleMark(size: 13, lineWidth: 1.4).foregroundStyle(isPick ? p.acc : p.t2)
                .frame(width: Metrics.snoozeLabelWidth, height: 14)
            VerticalLabel(text: Self.text, weight: isPick ? .semibold : .regular, color: isPick ? p.acc : p.t2)
        }
        .frame(height: VerticalLabel.length, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture(perform: onPick)
    }
}

/// The step after address (the first step without an agent installed): the hand-off message to the pasteboard.
struct CopyLabel: View {
    static let text = "Copy for agent"
    /// The card stops here (else it went on to Done and this is a passed step, drawn quieter).
    var isPick = true
    var onPick: () -> Void = {}
    @Environment(\.palette) private var p

    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: "doc.on.doc").font(.system(size: 10, weight: .semibold)).foregroundStyle(isPick ? p.acc : p.t2)
                .frame(width: Metrics.snoozeLabelWidth, height: 14)
            VerticalLabel(text: Self.text, weight: isPick ? .semibold : .regular, color: isPick ? p.acc : p.t2)
        }
        .frame(height: VerticalLabel.length, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture(perform: onPick)
    }
}

/// "Sent to agent · Claude": a small muted mark under the reason line of an entry handed to an agent.
struct AgentMarkLine: View {
    let provider: AgentProvider
    @Environment(\.palette) private var p

    static func text(_ provider: AgentProvider) -> String { "Sent to agent · \(provider.displayName)" }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            SparkleMark(size: 11)
            Text(Self.text(provider)).font(.system(size: 12))
        }
        .foregroundStyle(p.t2)
        .padding(.top, 2)
    }
}

/// Next to the age of a card back from a snooze that ran out: a clock, then (`showsText`, when there is room) when it
/// was snoozed, "from yesterday". The tooltip has the full facts. Muted, like the age.
struct SnoozeReturnMark: View {
    let snoozeReturn: SnoozeReturn
    let format: TimeFormat
    var showsText = true
    @Environment(\.palette) private var p

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            ClockMark(size: 11).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1.5 }
            if showsText {
                Text(snoozedFromPhrase(snoozeReturn.snoozedAt, now: format.now, calendar: format.calendar)).font(.system(size: 12))
            }
        }
        .fixedSize()
        .foregroundStyle(p.t2)
        .contentShape(Rectangle())
        .help(snoozeReturnTooltip(snoozeReturn, now: format.now, calendar: format.calendar))
    }
}

/// A label turned 90 degrees, reading top to bottom, one step wide.
struct VerticalLabel: View {
    static let length: CGFloat = 120
    let text: String
    var weight: Font.Weight = .regular
    var color: Color

    var body: some View {
        Text(text).font(.system(size: 12, weight: weight))
            .foregroundStyle(color)
            .fixedSize()
        .frame(width: Self.length, height: Metrics.snoozeLabelWidth, alignment: .leading)
        .rotationEffect(.degrees(90))
        .frame(width: Metrics.snoozeLabelWidth, height: Self.length, alignment: .center)
        .contentShape(Rectangle())
    }
}

/// Dot, title, age, the grey reason line, (for a set-aside entry) the model's reason with the AI mark, then the timeline.
struct EntryRow: View {
    let entry: Entry
    let timeline: EntryTimeline
    let format: TimeFormat
    let isSelected: Bool
    var isMarked = false
    /// Why the model set this entry aside: one small muted line under the reason line, marked AI. nil or empty: no line.
    var aiNote: String?
    /// The provider the entry was handed to: one small muted line under the reason line.
    var agentMark: AgentProvider?
    /// Back from a snooze that ran out: a clock next to the age (see `SnoozeReturnMark`).
    var snoozeReturn: SnoozeReturn?
    var onToggleEarlier: () -> Void = {}
    @Environment(\.palette) private var p

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(p.tone(entry.tone)).frame(width: 8, height: 8).padding(.top, 6)
            VStack(alignment: .leading, spacing: 1) {
                if let snoozeReturn {
                    // Back from a snooze: the clock with "from yesterday" while the title still fits on its line
                    // beside it, else the clock alone.
                    ViewThatFits(in: .horizontal) {
                        titleRow(SnoozeReturnMark(snoozeReturn: snoozeReturn, format: format, showsText: true), titleOnOneLine: true)
                        titleRow(SnoozeReturnMark(snoozeReturn: snoozeReturn, format: format, showsText: false), titleOnOneLine: false)
                    }
                } else {
                    titleRow(EmptyView(), titleOnOneLine: false)
                }
                Text("\(entry.reason) · \(entry.ref)").font(.system(size: 13)).foregroundStyle(p.t2)
                    .fixedSize(horizontal: false, vertical: true)
                if let agentMark { AgentMarkLine(provider: agentMark) }
                if let aiNote, !aiNote.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        AIMark()
                        Text(aiNote).font(.system(size: 12)).foregroundStyle(p.t2)
                            .lineLimit(1).truncationMode(.tail)
                            .help(aiNote)
                    }
                    .padding(.top, 3)
                }
                if let note = timeline.emptyNote {
                    Text(note).font(.system(size: 12)).foregroundStyle(p.t2).padding(.top, 6)
                }
                if !timeline.isEmpty {
                    TimelineView(timeline: timeline, format: format, onToggleEarlier: onToggleEarlier).padding(.top, 10)
                }
            }
        }
        .padding(.vertical, 9).padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 9).fill(isSelected ? p.sel : Color.clear))
        // Marked: a quiet accent tint and edge over whatever the focus draws, and a check badge on the leading edge.
        .overlay {
            if isMarked {
                RoundedRectangle(cornerRadius: 9).fill(p.acc.opacity(isSelected ? 0.10 : 0.07))
                RoundedRectangle(cornerRadius: 9).strokeBorder(p.acc.opacity(0.55), lineWidth: 1)
            }
        }
        .overlay(alignment: .topLeading) {
            if isMarked { MarkBadge().offset(x: -5, y: 10) }
        }
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
    }

    /// Title, then at the trailing edge `mark` (the snooze clock, or nothing) and the age. `titleOnOneLine`: the title at
    /// its full width, so the row only fits where it stays on one line.
    private func titleRow<Mark: View>(_ mark: Mark, titleOnOneLine: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(entry.title).font(.system(size: 14, weight: .medium)).foregroundStyle(p.t1)
                .fixedSize(horizontal: titleOnOneLine, vertical: true)
            Spacer(minLength: 0)
            mark
            Text(format.age(entry.updatedAt)).font(.system(size: 12)).monospacedDigit().foregroundStyle(p.t2).fixedSize()
        }
    }
}

/// The check on a marked card's leading edge: a small accent disc with a check, ringed in the panel background so it
/// stands clear of the card's edge.
struct MarkBadge: View {
    static let size: CGFloat = 14
    @Environment(\.palette) private var p

    var body: some View {
        ZStack {
            Circle().fill(p.acc)
            Image(systemName: "checkmark").font(.system(size: 7.5, weight: .heavy)).foregroundStyle(p.bg)
        }
        .frame(width: Self.size, height: Self.size)
        .background(Circle().fill(p.bg).padding(-1.5))
    }
}
