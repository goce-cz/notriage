import CoreGraphics

/// A step left of rest on the slide axis: what confirming it does.
enum LeftStep: Equatable {
    /// "Address with agent": hand the entry to a coding-agent thread (the thread picker).
    case address
    /// "Copy for agent": the hand-off message on the pasteboard.
    case copy
    /// Mark the entry done. Always the far end, so a careless long swipe left is Done.
    case done

    /// The steps that exist, nearest first: address while "Address" is on with a provider available; copy whenever
    /// "Address" is on in settings (it needs no provider); done always, last.
    static func available(address: Bool, copy: Bool) -> [LeftStep] {
        (address ? [.address] : []) + (copy ? [.copy] : []) + [.done]
    }
}

/// The one horizontal axis an entry's card moves on, shared by the keys, a pointer drag and a trackpad swipe:
///
///     done (-3) <- copy (-2) <- address (-1) <- rest (0) -> option 1 -> option 2 -> ...
///
/// Left of rest are the `LeftStep`s that exist (`LeftStep.available`), nearest first: address (when on with a
/// provider), then copy (when Address is on in settings), then done, always the far end. Without a provider it is
/// copy (-1), done (-2); with Address off only done (-1) is there. Anything past the last step is that step, so a
/// drag or swipe left as far as it goes is Done. Positions are card offsets in points. The keyboard puts the card exactly at
/// `offset(forSlide:)`; a drag moves it 1:1 with the pointer and the slide position is the furthest step whose rest
/// offset the card has reached, so a drag paused at a step looks exactly like the keyboard at that step. Pure, so the
/// self check covers it.
enum SlideAxis {
    /// One step: the width of one vertical label in the gap.
    static let step = Metrics.snoozeLabelWidth
    /// Extra room between the outermost label and the card.
    static let lead: CGFloat = 6
    /// A drag must move this far before it decides between horizontal (card) and vertical (ignored).
    static let minimumDrag: CGFloat = 6
    /// Horizontal means |dx| at least this many times |dy|.
    static let horizontalRatio: CGFloat = 1.5

    /// The step at slide position `slide` (negative), nil at rest, on the snooze side or past the last step.
    static func leftStep(at slide: Int, _ steps: [LeftStep]) -> LeftStep? {
        guard slide < 0, steps.indices.contains(-slide - 1) else { return nil }
        return steps[-slide - 1]
    }

    /// The slide position of `step`, nil when it does not exist.
    static func slide(of step: LeftStep, _ steps: [LeftStep]) -> Int? {
        steps.firstIndex(of: step).map { -($0 + 1) }
    }

    /// The card's offset at rest position `slide`: 0, n steps + lead to the right, or n steps + lead to the left.
    static func offset(forSlide slide: Int) -> CGFloat {
        guard slide != 0 else { return 0 }
        return CGFloat(slide) * step + (slide > 0 ? lead : -lead)
    }

    /// The slide position of a card at offset `x`: the furthest step it has fully uncovered. Left, never past the last
    /// step (done): however far a drag goes, it ends there.
    static func slide(forOffset x: CGFloat, optionCount: Int, leftSteps: Int = 1) -> Int {
        if optionCount > 0, x >= offset(forSlide: 1) { return min(optionCount, Int(((x - lead) / step).rounded(.down))) }
        if x <= offset(forSlide: -1) { return -min(max(1, leftSteps), Int(((-x - lead) / step).rounded(.down))) }
        return 0
    }

    /// Where the card is drawn for a pointer at offset `x`: 1:1 between the leftmost step (done) and the
    /// last option, with resistance past either end.
    static func visualOffset(forOffset x: CGFloat, optionCount: Int, leftSteps: Int = 1) -> CGFloat {
        let high = offset(forSlide: max(0, optionCount))
        let low = offset(forSlide: -max(1, leftSteps))
        if x > high { return high + resisted(x - high) }
        if x < low { return low - resisted(low - x) }
        return x
    }

    /// Diminishing travel past an end: starts at about a third of the pointer's, never more than one step.
    static func resisted(_ d: CGFloat) -> CGFloat {
        guard d > 0 else { return 0 }
        return step * (1 - 1 / (1 + d / (step * 3)))
    }

    enum Axis: Equatable { case undecided, horizontal, vertical }

    /// Whether a drag so far is the card's (mostly horizontal), not ours (vertical), or too short to tell.
    static func axis(_ dx: CGFloat, _ dy: CGFloat) -> Axis {
        guard (dx * dx + dy * dy).squareRoot() >= minimumDrag else { return .undecided }
        return abs(dx) >= abs(dy) * horizontalRatio ? .horizontal : .vertical
    }
}

/// A double click on an entry opens it, unless the click was on a link in a comment (which opens the link).
/// The link check is by time: a link opened within this window means the click pair was on a link.
enum DoubleClick {
    static let linkWindow: Double = 0.8
    static func opensEntry(clickCount: Int, secondsSinceLinkOpened: Double?) -> Bool {
        guard clickCount == 2 else { return false }
        if let t = secondsSinceLinkOpened, t >= 0, t < linkWindow { return false }
        return true
    }
}

/// Two-finger horizontal trackpad swipes (scroll wheel events with phases) turned into a drag on the slide axis.
/// A gesture is decided after `SlideAxis.minimumDrag` points: mostly horizontal and allowed to start (over an entry,
/// not over a sideways-scrolling code block or table) becomes a drag, and every later event of it, momentum included,
/// is ours; anything else passes through untouched, so vertical scrolling of the list is never taken.
struct SwipeTracker {
    enum Phase: Equatable { case began, changed, ended, cancelled, other }
    enum Output: Equatable {
        case pass                // not ours: let the scroll view have it
        case consume             // ours, nothing to do
        case begin(CGFloat)      // start a drag, card at this translation
        case move(CGFloat)
        case end(CGFloat)        // let go at this translation
        case cancel
    }
    private enum Mode { case idle, deciding, horizontal, passing, swallowing }
    private var mode = Mode.idle
    private var dx: CGFloat = 0
    private var dy: CGFloat = 0
    private var swallowMomentum = false

    var isDragging: Bool { mode == .horizontal }

    /// `dx` in the direction the fingers move (right positive); `canStart` is only read on `.began`.
    mutating func feed(phase: Phase, momentum: Bool, dx ddx: CGFloat, dy ddy: CGFloat, canStart: Bool) -> Output {
        if momentum { return swallowMomentum ? .consume : .pass }
        switch phase {
        case .began:
            swallowMomentum = false
            dx = ddx
            dy = ddy
            mode = canStart ? .deciding : .passing
            return mode == .deciding ? decide() : .pass
        case .changed:
            switch mode {
            case .deciding:
                dx += ddx
                dy += ddy
                return decide()
            case .horizontal:
                dx += ddx
                return .move(dx)
            case .swallowing:
                return .consume
            case .idle, .passing:
                return .pass
            }
        case .ended, .cancelled:
            let was = mode
            mode = .idle
            if was == .swallowing { return .consume }
            guard was == .horizontal else { return .pass }
            swallowMomentum = true
            return phase == .ended ? .end(dx) : .cancel
        case .other:
            return mode == .horizontal || mode == .swallowing ? .consume : .pass
        }
    }

    /// Esc during a swipe: the rest of this gesture (and its momentum) is still ours, but does nothing.
    mutating func abandon() {
        guard mode == .horizontal else { return }
        mode = .swallowing
        swallowMomentum = true
    }

    private mutating func decide() -> Output {
        switch SlideAxis.axis(dx, dy) {
        case .horizontal:
            mode = .horizontal
            return .begin(dx)
        case .vertical:
            mode = .passing
            return .pass
        case .undecided:
            return .pass
        }
    }
}
