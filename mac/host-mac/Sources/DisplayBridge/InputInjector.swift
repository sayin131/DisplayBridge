import ApplicationServices
import CoreGraphics
import Foundation

/// Turns phone touches into mouse events on the virtual display.
///   tap → left click · double tap → double click · drag → left drag
///   long press (≥500 ms, little movement) → right click · two-finger move → scroll
final class InputInjector {
    private enum State { case idle, pending, dragging, scrolling, done }
    private let queue = DispatchQueue(label: "displaybridge.input")
    private var state = State.idle
    private var downPoint = CGPoint.zero, lastPoint = CGPoint.zero
    private var longPressToken = 0
    private var lastTapTime = DispatchTime(uptimeNanoseconds: 0), lastTapPoint = CGPoint.zero
    private var clickCount = 1
    private var lastCount = 1 // the phone sends the fingers' midpoint, which jumps when a finger lands/lifts
    private var scrollRemainder = (x: 0.0, y: 0.0) // keeps sub-pixel finger movement

    /// Returns nil when Accessibility isn't granted (the host then runs view-only).
    init?() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else {
            Log.info("Accessibility not granted: touch input disabled (view-only). Grant it to DisplayBridge.app and restart.")
            return nil
        }
        Log.info("touch input enabled")
    }

    func handle(_ t: Touch, displayID: CGDirectDisplayID) {
        let b = CGDisplayBounds(displayID) // global coordinates, points
        let p = CGPoint(x: b.minX + Double(t.x) / 65535 * b.width, y: b.minY + Double(t.y) / 65535 * b.height)
        queue.async { [self] in process(action: t.action, count: t.pointerCount, p) }
    }

    private func process(action: Int, count: Int, _ p: CGPoint) {
        switch action {
        case 0: // down
            state = .pending
            downPoint = p
            lastPoint = p
            lastCount = count
            post(.mouseMoved, p)
            longPressToken += 1
            let token = longPressToken
            queue.asyncAfter(deadline: .now() + .milliseconds(Config.longPressMs)) { [self] in
                guard token == longPressToken, state == .pending else { return }
                state = .done // right click; ignore the rest of this touch
                post(.rightMouseDown, downPoint, button: .right)
                post(.rightMouseUp, downPoint, button: .right)
            }
        case 1: // move (also sent when a second finger lands or lifts)
            if count >= 2 && (state == .pending || state == .scrolling) {
                if state == .scrolling && count == lastCount { scroll(dx: p.x - lastPoint.x, dy: p.y - lastPoint.y) }
                state = .scrolling
            } else if state == .scrolling {
                // a finger lifted mid-scroll: keep scrolling state until all fingers are up
            } else if state == .pending && distance(p, downPoint) > Config.tapSlopPoints {
                state = .dragging
                post(.leftMouseDown, downPoint)
                post(.leftMouseDragged, p)
            } else if state == .dragging {
                post(.leftMouseDragged, p)
            }
            lastPoint = p
            lastCount = count
        case 2: // up
            if state == .pending { tap(downPoint) }
            if state == .dragging { post(.leftMouseUp, p) }
            state = .idle
            longPressToken += 1
        default: // cancel
            if state == .dragging { post(.leftMouseUp, lastPoint) }
            state = .idle
            longPressToken += 1
        }
    }

    private func tap(_ p: CGPoint) {
        let now = DispatchTime.now()
        let quick = now.uptimeNanoseconds - lastTapTime.uptimeNanoseconds < UInt64(Config.doubleTapMs) * 1_000_000
        clickCount = quick && distance(p, lastTapPoint) < Config.tapSlopPoints * 2 ? clickCount + 1 : 1
        lastTapTime = now
        lastTapPoint = p
        post(.leftMouseDown, p, clicks: clickCount)
        post(.leftMouseUp, p, clicks: clickCount)
    }

    private func scroll(dx: Double, dy: Double) {
        // Content follows the finger (like scrolling on the phone itself).
        let x = dx * Config.scrollGain + scrollRemainder.x, y = dy * Config.scrollGain + scrollRemainder.y
        let ix = x.rounded(.towardZero), iy = y.rounded(.towardZero)
        scrollRemainder = (x - ix, y - iy)
        guard ix != 0 || iy != 0,
              let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                              wheel1: Int32(iy), wheel2: Int32(ix), wheel3: 0) else { return }
        e.location = lastPoint
        e.post(tap: .cghidEventTap)
    }

    private func post(_ type: CGEventType, _ p: CGPoint, button: CGMouseButton = .left, clicks: Int = 1) {
        guard let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        e.post(tap: .cghidEventTap)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }
}
