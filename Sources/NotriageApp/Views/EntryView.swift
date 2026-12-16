import AppKit
import SwiftUI
import NotriageCore

/// One entry on its slide axis (see `SlideAxis`): its card in a `SlideSlot`.
struct EntrySlot: View {
    let entry: Entry
    let timeline: EntryTimeline
    let format: TimeFormat
    let isSelected: Bool
    /// Slide position of this entry (0 unless selected).
    let slide: Int
    /// The card's offset as drawn (follows the pointer while dragging).
    let offset: CGFloat
    let isDragging: Bool
    let optionLabels: [String]
    /// The model's reason for setting this entry aside (set-aside cards only; see `EntryRow.aiNote`).
    var aiNote: String?
    var onToggleEarlier: () -> Void = {}
    /// A click on a label in the gap: an option (n > 0) or Done (-1).
    var onPickSlide: (Int) -> Void = { _ in }
    var onTap: (_ clickCount: Int) -> Void = { _ in }
    var drag = SlideDragHandlers()

    var body: some View {
        SlideSlot(slide: slide, offset: offset, isDragging: isDragging, optionLabels: optionLabels,
                  onPickSlide: onPickSlide, onTap: onTap, drag: drag) {
            EntryRow(entry: entry, timeline: timeline, format: format, isSelected: isSelected, aiNote: aiNote, onToggleEarlier: onToggleEarlier)
        }
    }
}

/// Anything that moves on the slide axis (see `SlideAxis`): an entry card, or the set-aside row (which acts on every
/// set-aside entry). Snoozing, the content slides right and the option labels stand written vertically in the gap on
/// its left, the one next to it being the pick; done pending, it slides left and "Done" stands in the gap on its
/// right. A drag moves it with the pointer through the same states.
struct SlideSlot<Content: View>: View {
    /// Slide position (0 unless focused).
    let slide: Int
    /// The content's offset as drawn (follows the pointer while dragging).
    let offset: CGFloat
    let isDragging: Bool
    let optionLabels: [String]
    /// Space above the labels, from the slot's top edge.
    var labelTop: CGFloat = 6
    /// A click on a label in the gap: an option (n > 0) or Done (-1).
    var onPickSlide: (Int) -> Void = { _ in }
    var onTap: (_ clickCount: Int) -> Void = { _ in }
    var drag = SlideDragHandlers()
    @ViewBuilder var content: () -> Content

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
                DoneLabel(onPick: { onPickSlide(-1) })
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

/// The done side of the gap: "Done" with a check, in the ready (green) tone, written vertically like the options.
struct DoneLabel: View {
    var onPick: () -> Void = {}
    @Environment(\.palette) private var p

    var body: some View {
        // The check stays upright above the turned word (turned, it would read as a chevron).
        VStack(spacing: 2) {
            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(p.green)
                .frame(width: Metrics.snoozeLabelWidth, height: 14)
            VerticalLabel(text: "Done", weight: .semibold, color: p.green)
        }
        .frame(height: VerticalLabel.length, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture(perform: onPick)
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
    /// Why the model set this entry aside: one small muted line under the reason line, marked AI. nil or empty: no line.
    var aiNote: String?
    var onToggleEarlier: () -> Void = {}
    @Environment(\.palette) private var p

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(p.tone(entry.tone)).frame(width: 8, height: 8).padding(.top, 6)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(entry.title).font(.system(size: 14, weight: .medium)).foregroundStyle(p.t1)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text(format.age(entry.updatedAt)).font(.system(size: 12)).monospacedDigit().foregroundStyle(p.t2).fixedSize()
                }
                Text("\(entry.reason) · \(entry.ref)").font(.system(size: 13)).foregroundStyle(p.t2)
                    .fixedSize(horizontal: false, vertical: true)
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
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
    }
}
