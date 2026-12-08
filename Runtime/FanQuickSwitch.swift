// FanQuickSwitch.swift — LiveStore Phase 3 Wave 3
//
// SPEC-TEST REFERENCE ONLY (Phase 7 Wave 3 convergence decision):
// the production fan is the vendored UIKit controller in
// `Runtime/MultitaskSupport/LCFanQuickSwitch.swift`, wired inside
// the dock. This pure machine is NOT wired into production and
// must not be — it is retained solely so `RuntimeTests` can pin
// the three-stage gesture spec (summon travel, per-stop angle,
// arc-edge return) in fast unit tests. If the production
// controller's geometry or stage thresholds change, update this
// machine and its tests in the same commit, or delete both.
//
// Pure three-stage fan quick-switch state machine. The decision logic is
// a faithful port of base `FanQuickSwitchController`
// (`LiveContainerSwiftUI/MultitaskSupport/LCFanQuickSwitch.swift:640-1060`)
// with the UIKit view and the dock manager removed:
//
// - The controller's `dockManager` calls (`minimizeAllWindows`,
//   `bringMultitaskViewToFront`) become `FanOutcome` values the caller
//   (Wave L manager / Phase 7 view) executes.
// - The controller's `pill` calls (`setPullDeform`, `resetPullDeform`)
//   become `revealProgress` / `spreadProgress` values the view applies,
//   and a `.resetPill` outcome when a gesture ends with no session.
// - Haptics become `FanHaptic` values the caller plays; the machine
//   itself never touches `UIFeedbackGenerator` (testable on simulator).
// - Geometry (`fanRadius`, `selectedPush`, `arcRadius`, `arcHalfSpan`,
//   `scale`) is copied verbatim from `LCDockQuickSwitchView`.
//
// Stages (user-corrected gesture model, 2026-12-03):
// - Stage A: the fan renders progressively by inward swipe distance;
//   one light haptic at full render (32pt); release before that springs
//   back to the edge pill, never Home.
// - Stage B: after full summon, swipe up/down to select (45pt per stop),
//   release to open; a fast release flick-projects up to two stops.
// - Stage C: swipe past the fan to the arc edge (arc radius, ~259pt on a
//   phone); only a release there returns Home.
//
// The machine is a value type: `configure(...)` supplies the session
// inputs (stops, front app, pivot, screen width, icon size), then
// `handle(phase:travel:velocity:onRight:)` processes gesture events.

import CoreGraphics
import Foundation

/// A fan gesture event phase (base `LCQuickSwitchPhase`).
public enum FanGesturePhase: Sendable, Equatable {
    case began
    case changed
    case ended
    case cancelled
}

/// A haptic the caller should play (base `FanQuickSwitchController`'s
/// feedback generators, by weight).
public enum FanHaptic: Sendable, Equatable {
    /// Light tick: Stage A arrival (fan fully summoned).
    case arrivalLight
    /// Heavy tick: Stage C arc edge reached.
    case arcEdgeHeavy
    /// Selection tick: the highlight stepped to another stop.
    case selectionChanged
    /// Soft ratchet: a fine tooth while sliding (~12pt).
    case ratchetSoft
    /// Medium bump: pushing against either end of the list.
    case endBumpMedium
}

/// What a fan gesture event resolves to.
public enum FanOutcome: Sendable, Equatable {
    /// No resolution yet (gesture continues).
    case none
    /// No session was live; the caller should reset the pill deform.
    case resetPill
    /// Spring back to the edge pill (Stage A release / cancel).
    /// Carries the inward velocity for the spring animation.
    case springBack(inwardVelocity: CGFloat)
    /// Open the app at this stop (Stage B release).
    case openApp(uuid: String)
    /// Return Home (Stage C release at the arc edge).
    case returnHome
}

/// One processed gesture event.
public struct FanQuickSwitchEvent: Sendable, Equatable {
    /// Haptics to play for this event, in order.
    public var haptics: [FanHaptic]
    /// Currently highlighted stop index, if a session is live.
    public var highlightIndex: Int?
    /// Fractional highlight position (for the view layout).
    public var highlightPosition: Double
    /// Raw reveal progress 0...1 (inward pull over the summon travel).
    public var revealProgress: CGFloat
    /// Eased spread progress 0...1 (smoothed, for the fan spread).
    public var spreadProgress: CGFloat
    /// The event's resolution.
    public var outcome: FanOutcome
    /// Whether a session is live after this event.
    public var isActive: Bool
}

/// Three-stage fan quick-switch state machine (pure logic, no UIKit).
public struct FanQuickSwitchMachine: Sendable {

    /// Inward pull (pt) that fully summons the fan (Stage A).
    public static let summonPullTravel: CGFloat = 32
    /// Slide distance (pt) per stop (Stage B gearing).
    public static let travelPerStop: CGFloat = 45
    /// Release speed (pt/s) above which the flick projection applies.
    public static let flickSpeedThreshold: CGFloat = 250
    /// Flick momentum window (s) and cap (stops).
    public static let flickWindow: CGFloat = 0.18
    public static let flickCap: Double = 2
    /// Ratchet tooth spacing (pt).
    public static let ratchetSpacing: CGFloat = 12
    /// One-pole visual smoothing per event.
    public static let visualSmoothing: CGFloat = 0.55
    /// Angle between stops; max fan half-angle is 2.4 stops.
    public static let fanAnglePerStop: CGFloat = 20 * .pi / 180
    public static let fanMaxAngle: CGFloat = 2.4 * fanAnglePerStop
    /// Selected-stop scale and arc-line gap (pt).
    public static let selectedScale: CGFloat = 1.6
    public static let arcGap: CGFloat = 10

    // MARK: - Geometry (verbatim from LCDockQuickSwitchView)

    /// Fan radius: three quarters of the pill-to-middle distance.
    public static func fanRadius(pivotX: CGFloat, width: CGFloat) -> CGFloat {
        0.75 * abs(pivotX - width / 2)
    }

    /// An icon's scale at a distance from the centre, in stop units.
    public static func scale(at d: Double) -> Double {
        0.55 + 1.05 * exp(-(d * d) / 0.98)
    }

    /// How far the centre stop is pushed outward so its enlarged icon
    /// clears its neighbours.
    public static func selectedPush(radius: CGFloat, iconSize: CGFloat) -> CGFloat {
        let need = (selectedScale + CGFloat(scale(at: 1))) / 2 * iconSize + 6
        let chord = 2 * radius * sin(fanAnglePerStop / 2)
        guard need > chord else { return 0 }
        let a = radius * (1 - cos(fanAnglePerStop))
        let b = radius * sin(fanAnglePerStop)
        return sqrt(max(need * need - b * b, 0)) - a
    }

    /// The arc line's radius: also the Stage C gesture boundary.
    public static func arcRadius(fanRadius: CGFloat, iconSize: CGFloat) -> CGFloat {
        fanRadius + selectedPush(radius: fanRadius, iconSize: iconSize)
            + iconSize * selectedScale / 2 + arcGap
    }

    /// The arc's half-span from the number of background icons.
    public static func arcHalfSpan(iconCount: Int) -> CGFloat {
        guard iconCount > 1 else { return fanAnglePerStop / 2 }
        return min(CGFloat(iconCount - 1) / 2 * fanAnglePerStop, fanMaxAngle)
    }

    /// Ease-out cubic (fan morph visuals).
    public static func easeOutCubic(_ t: CGFloat) -> CGFloat {
        let c = min(max(t, 0), 1)
        return 1 - pow(1 - c, 3)
    }

    // MARK: - Session

    /// Session inputs, supplied by `configure` before a gesture.
    public struct SessionConfig: Sendable, Equatable {
        /// (uuid, name) per stop, in dock order. No Home stop.
        public var stops: [(uuid: String, name: String)]
        /// UUID of the app in front when the session began, if any.
        public var frontUUID: String?
        /// Pill centre X (pt).
        public var pivotX: CGFloat
        /// Screen width (pt).
        public var screenWidth: CGFloat
        /// Dock icon size (pt).
        public var iconSize: CGFloat

        public init(
            stops: [(uuid: String, name: String)],
            frontUUID: String? = nil,
            pivotX: CGFloat,
            screenWidth: CGFloat,
            iconSize: CGFloat = 54
        ) {
            self.stops = stops
            self.frontUUID = frontUUID
            self.pivotX = pivotX
            self.screenWidth = screenWidth
            self.iconSize = iconSize
        }

        public static func == (lhs: SessionConfig, rhs: SessionConfig) -> Bool {
            lhs.frontUUID == rhs.frontUUID
                && lhs.pivotX == rhs.pivotX
                && lhs.screenWidth == rhs.screenWidth
                && lhs.iconSize == rhs.iconSize
                && lhs.stops.count == rhs.stops.count
                && zip(lhs.stops, rhs.stops).allSatisfy { $0.uuid == $1.uuid && $0.name == $1.name }
        }
    }

    private var config: SessionConfig?
    private var isActive = false
    private var stops: [(uuid: String, name: String)] = []
    private var startIndex = 0
    private var lastStep = 0
    private var position: Double = 0
    private var pastStart = false
    private var pastEnd = false
    private var frontIndex: Int?
    private var summonTravelY: CGFloat = 0
    private var arcEdgeDistance: CGFloat = 0
    private var wasSummoned = false
    private var wasAtArcEdge = false
    private var visualProgress: CGFloat = 0
    private var visualProgressSeeded = false
    private var lastRatchetY: CGFloat = 0

    public init() {}

    /// Supply the session inputs. Call whenever the running-apps list,
    /// the front app, or the handle position changes.
    public mutating func configure(_ config: SessionConfig) {
        self.config = config
    }

    /// Process one gesture event. `onRight` is whether the pill sits on
    /// the screen's right edge.
    public mutating func handle(
        phase: FanGesturePhase,
        travel: CGPoint,
        velocity: CGPoint,
        onRight: Bool
    ) -> FanQuickSwitchEvent {
        let inward = onRight ? -travel.x : travel.x
        let progress = min(max(inward / Self.summonPullTravel, 0), 1)
        // No session (begin bailed — e.g. the last app left mid-pull):
        // nothing to end or settle; the caller resets the pill.
        if !isActive && (phase == .ended || phase == .cancelled) {
            return event(haptics: [], outcome: .resetPill, reveal: progress)
        }
        switch phase {
        case .began:
            beginSession()
            return update(travel: travel, progress: progress, inward: inward)
        case .changed:
            return update(travel: travel, progress: progress, inward: inward)
        case .ended:
            guard isActive else { return event(haptics: [], outcome: .none, reveal: progress) }
            // Stage C: released at the arc edge — the ONLY release that
            // returns Home. The terminal event reports the post-dismiss
            // state (session closed, no highlight); dismiss first so
            // `isActive`/`highlightIndex` in the returned event are
            // already settled.
            if inward >= arcEdgeDistance {
                dismiss()
                return event(haptics: [], outcome: .returnHome, reveal: progress)
            }
            // Stage A: released before the fan distance — spring back.
            // Never Home.
            guard inward >= Self.summonPullTravel else {
                dismiss()
                let outcome: FanOutcome = .springBack(
                    inwardVelocity: onRight ? -velocity.x : velocity.x
                )
                return event(haptics: [], outcome: outcome, reveal: progress)
            }
            // Stage B: summoned — release on the selected app. Flick
            // projection: a fast release commits the stop the slide was
            // heading to, capped at two stops.
            if abs(velocity.y) > Self.flickSpeedThreshold {
                let momentum = -velocity.y / Self.travelPerStop * Self.flickWindow
                let projected = position + min(max(Double(momentum), -Self.flickCap), Self.flickCap)
                lastStep = min(max(Int(projected.rounded()), 0), stops.count - 1)
            }
            let stop = stops[lastStep]
            dismiss()
            // Releasing on the app already in front is a no-op by design
            // (the caller no-ops it); anything else comes forward.
            return event(haptics: [], outcome: .openApp(uuid: stop.uuid), reveal: progress)
        case .cancelled:
            dismiss()
            return event(haptics: [], outcome: .springBack(inwardVelocity: 0), reveal: progress)
        }
    }

    // MARK: - Private

    private mutating func beginSession() {
        guard !isActive, let config, !config.stops.isEmpty else { return }
        stops = config.stops
        if let frontUUID = config.frontUUID,
           let front = stops.firstIndex(where: { $0.uuid == frontUUID }) {
            frontIndex = front
        } else {
            frontIndex = nil
        }
        let start = frontIndex ?? 0
        startIndex = start
        position = Double(start)
        lastStep = start
        pastStart = false
        pastEnd = false
        wasSummoned = false
        wasAtArcEdge = false
        visualProgress = 0
        visualProgressSeeded = false
        summonTravelY = 0
        let radius = Self.fanRadius(pivotX: config.pivotX, width: config.screenWidth)
        arcEdgeDistance = Self.arcRadius(fanRadius: radius, iconSize: config.iconSize)
        lastRatchetY = 0
        isActive = true
    }

    private mutating func update(
        travel: CGPoint,
        progress: CGFloat,
        inward: CGFloat
    ) -> FanQuickSwitchEvent {
        guard isActive else { return event(haptics: [], outcome: .none, reveal: progress) }
        var haptics: [FanHaptic] = []
        if !visualProgressSeeded {
            visualProgress = progress
            visualProgressSeeded = true
        } else {
            visualProgress += (progress - visualProgress) * Self.visualSmoothing
        }
        let summoned = inward >= Self.summonPullTravel
        let atArcEdge = inward >= arcEdgeDistance
        // Arrival edge: one light tick the moment the fan is fully
        // summoned — and again on each re-entry. The selection
        // re-bases here: only the vertical travel after the summon
        // moves the highlight.
        if summoned && !wasSummoned {
            haptics.append(.arrivalLight)
            summonTravelY = travel.y
        }
        // Arc-edge edge: one heavy tick on entry.
        if atArcEdge && !wasAtArcEdge {
            haptics.append(.arcEdgeHeavy)
        }
        wasSummoned = summoned
        wasAtArcEdge = atArcEdge
        // Stage B: the highlight moves only once summoned, on the
        // vertical travel since the summon.
        let raw: Double
        if summoned {
            raw = Double(startIndex) - Double(travel.y - summonTravelY) / Double(Self.travelPerStop)
        } else {
            raw = Double(startIndex)
        }
        let clamped = min(max(raw, 0), Double(stops.count - 1))
        position = clamped
        let step = Int(clamped.rounded())
        // Haptics run only while summoned — and hush at the arc edge,
        // where the heavy tick already spoke.
        if summoned && !atArcEdge {
            if abs(travel.y - lastRatchetY) >= Self.ratchetSpacing {
                lastRatchetY = travel.y
                haptics.append(.ratchetSoft)
            }
            if step != lastStep {
                haptics.append(.selectionChanged)
            }
            if raw < 0 {
                if !pastStart {
                    pastStart = true
                    haptics.append(.endBumpMedium)
                }
            } else {
                pastStart = false
            }
            if raw > Double(stops.count - 1) {
                if !pastEnd {
                    pastEnd = true
                    haptics.append(.endBumpMedium)
                }
            } else {
                pastEnd = false
            }
        } else {
            // Keep the ratchet's baseline on the finger so the first
            // tooth after the pull completes is a full 12pt away.
            lastRatchetY = travel.y
        }
        lastStep = step
        return event(haptics: haptics, outcome: .none, reveal: progress)
    }

    private mutating func dismiss() {
        isActive = false
        stops = []
        frontIndex = nil
        wasSummoned = false
        wasAtArcEdge = false
        visualProgress = 0
        visualProgressSeeded = false
    }

    private func event(
        haptics: [FanHaptic],
        outcome: FanOutcome,
        reveal: CGFloat
    ) -> FanQuickSwitchEvent {
        FanQuickSwitchEvent(
            haptics: haptics,
            highlightIndex: isActive ? lastStep : nil,
            highlightPosition: position,
            revealProgress: min(max(reveal, 0), 1),
            spreadProgress: Self.easeOutCubic(visualProgress),
            outcome: outcome,
            isActive: isActive
        )
    }
}
