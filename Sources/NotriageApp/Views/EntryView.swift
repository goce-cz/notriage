import SwiftUI
import NotriageCore

/// One entry with its snooze gutter: while snoozing, the row slides right and the option labels
/// stand written vertically in the gap; the label next to the row is the pick.
struct EntrySlot: View {
    let entry: Entry
    let timeline: EntryTimeline
    let format: TimeFormat
    let isSelected: Bool
    let snoozeStep: Int
    let optionLabels: [String]
    var onToggleEarlier: () -> Void = {}
    var onPickSnooze: (Int) -> Void = { _ in }

    private var step: Int { isSelected ? snoozeStep : 0 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if step > 0 {
                SnoozeLabels(labels: optionLabels, step: step, onPick: onPickSnooze)
                    .padding(.leading, 10).padding(.top, 12)
            }
            EntryRow(entry: entry, timeline: timeline, format: format, isSelected: isSelected, onToggleEarlier: onToggleEarlier)
                .offset(x: step > 0 ? CGFloat(step) * Metrics.snoozeLabelWidth + 6 : 0)
        }
        .frame(minHeight: step > 0 ? Metrics.snoozeSlotMinHeight : 0, alignment: .top)
        .animation(.easeOut(duration: 0.16), value: step)
    }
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
                Text(label)
                    .font(.system(size: 12, weight: isPick ? .semibold : .regular))
                    .foregroundStyle(isPick ? p.acc : p.t2)
                    .fixedSize()
                    .frame(width: 120, height: Metrics.snoozeLabelWidth, alignment: .leading)
                    .rotationEffect(.degrees(90))
                    .frame(width: Metrics.snoozeLabelWidth, height: 120, alignment: .center)
                    .contentShape(Rectangle())
                    .onTapGesture { onPick(i + 1) }
            }
        }
        .frame(height: 120, alignment: .top)
    }
}

/// Dot, title, age, the grey reason line, then the timeline.
struct EntryRow: View {
    let entry: Entry
    let timeline: EntryTimeline
    let format: TimeFormat
    let isSelected: Bool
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
                if !timeline.rows.isEmpty {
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
