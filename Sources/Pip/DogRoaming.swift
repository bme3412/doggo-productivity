import AppKit
import Combine

/// Moves the dogs along the bottom of the screen: idle strolls, pacing on a focus walk,
/// greeting you when you come back, and chasing a thrown ball. Positions are offsets from
/// the dogs' saved home spot and are never persisted.
@MainActor
final class DogRoamer: ObservableObject {
    enum Behavior: Equatable {
        case stroll
        case walkPace
        case greet(mouseX: CGFloat)
        /// `targetX` is where the dog's left edge should end up so its mouth reaches the ball.
        case fetch(targetX: CGFloat)

        /// Trot speed in points per second.
        var speed: CGFloat {
            switch self {
            case .stroll, .greet: return 90
            case .walkPace: return 50
            case .fetch: return 160
            }
        }
    }

    /// Where the dog may go: its home x and the allowed range for the dog's left edge.
    struct Bounds: Equatable {
        var homeX: CGFloat
        var minX: CGFloat
        var maxX: CGFloat
        var dogWidth: CGFloat
    }

    static let strollRadius: CGFloat = 350
    static let greetRadius: CGFloat = 400
    static let paceRadius: CGFloat = 160

    /// Not published: the panel moves through `onMove`, so the views don't redraw 30 times a second.
    private(set) var offset: CGFloat = 0
    @Published private(set) var facingRight = false
    @Published private(set) var isMoving = false
    private(set) var behavior: Behavior?

    /// Supplied by the panel owner: the current home and screen limits.
    var bounds: () -> Bounds? = { nil }
    /// Whether the dog may move right now; when false it freezes in place.
    var canMove: (_ forced: Bool) -> Bool = { _ in true }
    var onMove: ((CGFloat) -> Void)?
    var onMovingChanged: (() -> Void)?
    /// Called when the dog reaches a fetch target, before it heads home.
    var onFetchArrived: (() -> Void)?
    /// Called when the dog is back home after a fetch.
    var onFetchReturned: (() -> Void)?

    private enum Phase { case going, waiting(until: Date), returning }
    private var phase: Phase = .going
    private var target: CGFloat = 0
    private var leg = 0
    private var forced = false
    private var timer: Timer?
    private var lastTick: Date?

    var isRoaming: Bool { behavior != nil }

    // MARK: - Targets

    /// Absolute x for the dog's left edge, clamped to the screen and to a radius around home.
    static func target(for behavior: Behavior, bounds: Bounds, random: Double, leg: Int = 0) -> CGFloat {
        let home = bounds.homeX
        let raw: CGFloat
        switch behavior {
        case .stroll:
            // Go at least a little way, to one side or the other.
            let distance = 80 + (strollRadius - 80) * abs(random * 2 - 1)
            raw = home + (random < 0.5 ? -distance : distance)
        case .walkPace:
            raw = home + (leg.isMultiple(of: 2) ? -paceRadius : paceRadius)
        case .greet(let mouseX):
            raw = min(max(mouseX - bounds.dogWidth / 2, home - greetRadius), home + greetRadius)
        case .fetch(let targetX):
            raw = targetX
        }
        return min(max(raw, bounds.minX), max(bounds.minX, bounds.maxX))
    }

    // MARK: - Control

    /// Start a behavior. `forced` (from Try a mood) ignores the roaming preference.
    func start(_ behavior: Behavior, forced: Bool = false) {
        guard let bounds = bounds() else { return }
        self.behavior = behavior
        self.forced = forced
        leg = 0
        phase = .going
        target = Self.target(for: behavior, bounds: bounds, random: Double.random(in: 0...1)) - bounds.homeX
        startTimer()
    }

    /// Head back to the home spot, then stop.
    func returnHome() {
        guard behavior != nil else { return }
        phase = .returning
        target = 0
        startTimer()
    }

    /// Snap back to home immediately, e.g. after the user drags the dogs to a new spot.
    func reset() {
        timer?.invalidate()
        timer = nil
        lastTick = nil
        behavior = nil
        if offset != 0 { offset = 0 }
        if facingRight { facingRight = false }
        setMoving(false)
    }

    // MARK: - Ticking

    private func startTimer() {
        guard timer == nil else { return }
        lastTick = nil
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick(at: Date()) }
        }
        timer.tolerance = 0.005
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick(at now: Date) {
        let dt = min(0.1, lastTick.map { now.timeIntervalSince($0) } ?? 1.0 / 30.0)
        lastTick = now
        guard let behavior else { reset(); return }
        guard canMove(forced) else {
            setMoving(false)
            return
        }
        if case .waiting(let until) = phase {
            setMoving(false)
            guard now >= until else { return }
            advanceAfterWait(behavior)
            return
        }

        let remaining = target - offset
        let step = behavior.speed * CGFloat(dt)
        if abs(remaining) <= step {
            offset = target
            onMove?(offset)
            arrive(behavior, at: now)
        } else {
            let right = remaining > 0
            if facingRight != right { facingRight = right }
            offset += right ? step : -step
            setMoving(true)
            onMove?(offset)
        }
    }

    private func arrive(_ behavior: Behavior, at now: Date) {
        setMoving(false)
        if case .returning = phase {
            let wasFetch: Bool
            if case .fetch = behavior { wasFetch = true } else { wasFetch = false }
            reset()
            if wasFetch { onFetchReturned?() }
            return
        }
        switch behavior {
        case .stroll:
            phase = .waiting(until: now.addingTimeInterval(.random(in: 40...120)))
        case .greet:
            phase = .waiting(until: now.addingTimeInterval(20))
        case .walkPace:
            phase = .waiting(until: now.addingTimeInterval(2))
        case .fetch:
            onFetchArrived?()
            returnHome()
        }
    }

    private func advanceAfterWait(_ behavior: Behavior) {
        switch behavior {
        case .walkPace:
            guard let bounds = bounds() else { returnHome(); return }
            leg += 1
            phase = .going
            target = Self.target(for: .walkPace, bounds: bounds, random: 0, leg: leg) - bounds.homeX
        default:
            returnHome()
        }
    }

    private func setMoving(_ moving: Bool) {
        guard isMoving != moving else { return }
        isMoving = moving
        onMovingChanged?()
    }
}
