import AppKit
import Core
import SwiftUI

/// Review's decisions in their five seconds, each with its words, a draining
/// bar and Undo. Floats over the bottom of the page, so a decision starting or
/// ending its wait never moves the list under the pointer. The oldest is on
/// top: when it's saved, the rows below stay where they are.
struct ReviewUndo: View {
    let waiting: [PendingDecisions.Pending]
    let words: (UUID) -> String
    let undo: ([UUID]) -> Void

    /// Rows shown before the card scrolls.
    private static let rows = 3
    /// Room left under the list, so its end scrolls clear of a full card.
    static var clearance: CGFloat { CGFloat(rows + 1) * rowHeight + Spacing.l }
    private static var rowHeight: CGFloat { 36 * TextSize.current.scale }

    var body: some View {
        VStack(spacing: 0) {
            if waiting.count > Self.rows {
                HStack(spacing: Spacing.s) {
                    Text("\(waiting.count.formatted()) decided").font(Typeface.detail).foregroundStyle(Palette.inkSecondary)
                    Spacer(minLength: Spacing.s)
                    Button("Undo All") { undo(waiting.map(\.id)) }
                }
                .padding(.horizontal, Spacing.m)
                .frame(height: Self.rowHeight)
                Rule()
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(waiting) { item in row(item) }
                }
            }
            .defaultScrollAnchor(.bottom)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: CGFloat(min(waiting.count, Self.rows)) * Self.rowHeight)
        }
        .background(Palette.surface, in: .rect(cornerRadius: Radius.card))
        .clipShape(.rect(cornerRadius: Radius.card))
        .overlay(Hairline(cornerRadius: Radius.card))
        .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
        .frame(maxWidth: 440 * TextSize.current.scale)
        .padding(Spacing.m)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Decisions you can still undo")
    }

    private func row(_ item: PendingDecisions.Pending) -> some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: item.decision == .notTransfer ? "xmark" : "checkmark")
                .font(Typeface.detail).foregroundStyle(Palette.inkSecondary)
                .accessibilityHidden(true)
            Text(words(item.id))
                .font(Typeface.body).foregroundStyle(Palette.ink).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            DrainBar(until: item.savesAt, track: Palette.rule, fill: Palette.inkSecondary)
                .frame(width: 64 * TextSize.current.scale, height: 3)
                .accessibilityHidden(true)
            Button("Undo") { undo([item.id]) }
                .accessibilityLabel("Undo \(words(item.id))")
        }
        .padding(.horizontal, Spacing.m)
        .frame(height: Self.rowHeight)
    }
}

/// A bar that empties as `until` nears. Core Animation runs it outside the
/// app, so it moves every frame, costs the main thread nothing and doesn't
/// stutter when the page is busy. With Reduce Motion it steps once a second.
private struct DrainBar: NSViewRepresentable {
    let until: Date
    let track: Color
    let fill: Color

    func makeNSView(context: Context) -> Bar { Bar() }

    func updateNSView(_ view: Bar, context: Context) {
        view.until = until
        view.layer?.backgroundColor = track.resolve(in: context.environment).cgColor
        view.fill.backgroundColor = fill.resolve(in: context.environment).cgColor
    }

    final class Bar: NSView {
        let fill = CALayer()
        var until = Date.distantPast { didSet { if until != oldValue { drain() } } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            fill.anchorPoint = .zero
            layer?.addSublayer(fill)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            drain()
        }

        override func setFrameSize(_ size: NSSize) {
            let old = frame.size
            super.setFrameSize(size)
            if size != old { drain() }
        }

        private func drain() {
            layer?.cornerRadius = bounds.height / 2
            fill.cornerRadius = bounds.height / 2
            let left = until.timeIntervalSinceNow
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Where it ends; the animation covers it until then.
            fill.bounds = CGRect(x: 0, y: 0, width: 0, height: bounds.height)
            CATransaction.commit()
            fill.removeAllAnimations()
            guard window != nil, bounds.width > 0, left > 0 else { return }
            let full = bounds.width / PendingDecisions.window
            let animation: CAPropertyAnimation
            if Motion.reduced {
                let steps = CAKeyframeAnimation(keyPath: "bounds.size.width")
                steps.calculationMode = .discrete
                steps.values = stride(from: left, to: 0, by: -1).map { $0 * full }
                animation = steps
            } else {
                let smooth = CABasicAnimation(keyPath: "bounds.size.width")
                smooth.fromValue = left * full
                smooth.toValue = 0
                animation = smooth
            }
            animation.duration = left
            fill.add(animation, forKey: "drain")
        }
    }
}
