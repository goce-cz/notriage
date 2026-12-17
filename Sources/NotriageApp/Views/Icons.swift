import SwiftUI
import NotriageCore

/// The mock's line icons, drawn in a 24x24 box (stroke 2 there, so 1 pt at 12 pt).
enum IconGlyph {
    case push, eye, fail, ok, more
    /// The four-pointed star of an AI summary on the rail.
    case sparkle
    /// A clock face: an entry back from a snooze.
    case clock
    case symbol(String)   // SF Symbol for kinds the mock has no icon for

    static func of(_ kind: TimelineKind) -> IconGlyph {
        switch kind {
        case .pushed: return .push
        case .reviewRequested, .readyForReview: return .eye
        case .ciFailed, .changesRequested: return .fail
        case .ciPassed, .approved: return .ok
        case .merged: return .symbol("arrow.triangle.merge")
        case .closed: return .symbol("xmark.circle")
        case .reopened: return .symbol("arrow.uturn.backward")
        case .comment: return .more
        }
    }

    func tint(_ p: Palette) -> Color {
        switch self {
        case .eye, .sparkle: return p.acc
        case .fail: return p.red
        case .ok: return p.green
        case .symbol(let name): return name == "arrow.triangle.merge" ? p.acc : (name == "xmark.circle" ? p.red : p.t2)
        case .push, .more, .clock: return p.t2
        }
    }
}

private struct GlyphShape: Shape {
    let glyph: IconGlyph
    func path(in rect: CGRect) -> Path {
        var p = Path()
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        switch glyph {
        case .push:
            p.addEllipse(in: CGRect(x: 12 - 3.5, y: 12 - 3.5, width: 7, height: 7))
            p.move(to: pt(3, 12)); p.addLine(to: pt(8.5, 12))
            p.move(to: pt(15.5, 12)); p.addLine(to: pt(21, 12))
        case .eye:
            p.move(to: pt(2.5, 12))
            p.addCurve(to: pt(12, 6), control1: pt(2.5, 12), control2: pt(6, 6))
            p.addCurve(to: pt(21.5, 12), control1: pt(18, 6), control2: pt(21.5, 12))
            p.addCurve(to: pt(12, 18), control1: pt(21.5, 12), control2: pt(18, 18))
            p.addCurve(to: pt(2.5, 12), control1: pt(6, 18), control2: pt(2.5, 12))
            p.closeSubpath()
            p.addEllipse(in: CGRect(x: 12 - 2.5, y: 12 - 2.5, width: 5, height: 5))
        case .fail:
            p.move(to: pt(7, 7)); p.addLine(to: pt(17, 17))
            p.move(to: pt(17, 7)); p.addLine(to: pt(7, 17))
        case .ok:
            p.move(to: pt(5, 12.5)); p.addLine(to: pt(9.5, 17)); p.addLine(to: pt(19, 7.5))
        case .sparkle:
            p.move(to: pt(12, 4)); p.addLine(to: pt(13.8, 9.2)); p.addLine(to: pt(19, 11)); p.addLine(to: pt(13.8, 12.8))
            p.addLine(to: pt(12, 18)); p.addLine(to: pt(10.2, 12.8)); p.addLine(to: pt(5, 11)); p.addLine(to: pt(10.2, 9.2))
            p.closeSubpath()
        case .clock:
            p.addEllipse(in: CGRect(x: 12 - 9, y: 12 - 9, width: 18, height: 18))
            p.move(to: pt(12, 7)); p.addLine(to: pt(12, 12)); p.addLine(to: pt(15.5, 14))
        case .more, .symbol:
            break
        }
        let s = min(rect.width, rect.height) / 24
        return p.applying(CGAffineTransform(scaleX: s, y: s).translatedBy(x: rect.minX / s, y: rect.minY / s))
    }
}

/// The 22 pt chip with an event icon.
struct EventIcon: View {
    let glyph: IconGlyph
    @Environment(\.palette) private var p

    var body: some View {
        ZStack {
            Circle().fill(p.chip)
            Group {
                switch glyph {
                case .more:
                    HStack(spacing: 1.5) { ForEach(0..<3, id: \.self) { _ in Circle().frame(width: 1.6, height: 1.6) } }
                case .symbol(let name):
                    Image(systemName: name).font(.system(size: 9, weight: .semibold))
                default:
                    GlyphShape(glyph: glyph).stroke(style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round)).frame(width: 12, height: 12)
                }
            }
            .foregroundStyle(glyph.tint(p))
        }
        .frame(width: 22, height: 22)
    }
}

/// Avatar circle with the login's initial, coloured per person.
struct Avatar: View {
    let login: String
    var body: some View {
        ZStack {
            Circle().fill(Palette.avatarColor(login))
            Text(login.prefix(1).uppercased()).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
        }
        .frame(width: 22, height: 22)
        .help(login)
    }
}

/// The small key cap used in the bottom bar.
struct KeyCap: View {
    let text: String
    @Environment(\.palette) private var p
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(p.t1)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .background(RoundedRectangle(cornerRadius: 5).fill(p.chip))
    }
}

/// The bare clock, for the mark on a card back from a snooze.
struct ClockMark: View {
    var size: CGFloat = 11
    var lineWidth: CGFloat = 1
    var body: some View {
        GlyphShape(glyph: .clock).stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)).frame(width: size, height: size)
    }
}

/// The bare AI star, for marks outside the timeline rail (the Address label, "Sent to agent").
struct SparkleMark: View {
    var size: CGFloat = 11
    /// Points; heavier next to bold glyphs (the Address label sits beside Done's bold check).
    var lineWidth: CGFloat = 1
    var body: some View {
        GlyphShape(glyph: .sparkle).stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)).frame(width: size, height: size)
    }
}
