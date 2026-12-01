import AppKit

/// One throw of the fetch ball along the bottom of the screen: an arc, two bounces, then a roll.
struct FetchThrow: Equatable {
    static let flightTime: TimeInterval = 0.8
    private static let bounceTimes: (TimeInterval, TimeInterval) = (0.4, 0.25)
    private static let rollTime: TimeInterval = 0.5
    /// Share of the throw distance covered after landing (bounces plus roll).
    private static let carry: CGFloat = 0.30

    let startX: CGFloat
    let startHeight: CGFloat
    let direction: CGFloat
    let distance: CGFloat

    var peak: CGFloat { min(160, 60 + 0.25 * distance) }
    var landingX: CGFloat { startX + direction * distance }
    var restX: CGFloat { startX + direction * distance * (1 + Self.carry) }
    var duration: TimeInterval { Self.flightTime + Self.bounceTimes.0 + Self.bounceTimes.1 + Self.rollTime }

    /// Ball x and height above the ground `t` seconds after the throw.
    func position(at t: TimeInterval) -> (x: CGFloat, height: CGFloat) {
        let b1 = 0.18 * distance, b2 = 0.07 * distance, roll = 0.05 * distance
        func arc(_ u: CGFloat) -> CGFloat { 4 * u * (1 - u) }
        var t = max(0, t)
        if t < Self.flightTime {
            let u = CGFloat(t / Self.flightTime)
            return (startX + direction * distance * u, startHeight * (1 - u) + peak * arc(u))
        }
        t -= Self.flightTime
        if t < Self.bounceTimes.0 {
            let u = CGFloat(t / Self.bounceTimes.0)
            return (landingX + direction * b1 * u, peak * 0.22 * arc(u))
        }
        t -= Self.bounceTimes.0
        if t < Self.bounceTimes.1 {
            let u = CGFloat(t / Self.bounceTimes.1)
            return (landingX + direction * (b1 + b2 * u), peak * 0.07 * arc(u))
        }
        t -= Self.bounceTimes.1
        let u = CGFloat(min(1, t / Self.rollTime))
        return (landingX + direction * (b1 + b2 + roll * (1 - (1 - u) * (1 - u))), 0)
    }

    /// Fit the throw so the ball comes to rest at least `margin` inside the screen.
    private static func fitted(startX: CGFloat, startHeight: CGFloat, direction: CGFloat, distance: CGFloat,
                               minX: CGFloat, maxX: CGFloat, margin: CGFloat = 24) -> FetchThrow {
        let room = max(0, (direction > 0 ? maxX - startX : startX - minX) - margin)
        return FetchThrow(startX: startX, startHeight: startHeight, direction: direction,
                          distance: min(distance, room / (1 + carry)))
    }

    /// The dog's throw: toward the side with more room, 180–420 points away.
    static func fromDog(x: CGFloat, height: CGFloat, minX: CGFloat, maxX: CGFloat, random: Double) -> FetchThrow {
        let direction: CGFloat = maxX - x >= x - minX ? 1 : -1
        return fitted(startX: x, startHeight: height, direction: direction,
                      distance: 180 + 240 * CGFloat(random), minX: minX, maxX: maxX)
    }

    /// The user's throw after dragging the ball: release speed sets direction and distance.
    static func fromRelease(x: CGFloat, height: CGFloat, velocityX: CGFloat, minX: CGFloat, maxX: CGFloat) -> FetchThrow {
        let direction: CGFloat = abs(velocityX) < 40 ? (maxX - x >= x - minX ? 1 : -1) : (velocityX > 0 ? 1 : -1)
        return fitted(startX: x, startHeight: height, direction: direction,
                      distance: min(500, max(120, abs(velocityX) * 0.4)), minX: minX, maxX: maxX)
    }
}

/// A small floating window holding the ball, so it can fly across the screen and be thrown again.
private final class BallPanel: NSPanel {
    static let size: CGFloat = 28

    init(view: NSView) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.size, height: Self.size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = view
    }
}

private final class BallView: NSView {
    var onDragBegan: (() -> Void)?
    var onDragMoved: ((NSPoint) -> Void)?
    var onDragEnded: ((NSPoint, CGFloat) -> Void)?
    var isDraggable = false
    private var samples: [(point: NSPoint, time: TimeInterval)] = []

    override func draw(_ dirtyRect: NSRect) {
        let r: CGFloat = 7
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        NSColor(srgbRed: 0.81, green: 0.86, blue: 0.37, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)).fill()
        let seam = NSBezierPath()
        seam.move(to: NSPoint(x: center.x - 5, y: center.y + 2))
        seam.curve(to: NSPoint(x: center.x + 5, y: center.y + 2), controlPoint1: NSPoint(x: center.x - 2, y: center.y - 2),
                   controlPoint2: NSPoint(x: center.x + 2, y: center.y - 2))
        seam.lineWidth = 1.3
        seam.lineCapStyle = .round
        NSColor.white.setStroke()
        seam.stroke()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        if isDraggable { addCursorRect(bounds, cursor: .openHand) }
    }

    override func mouseDown(with event: NSEvent) {
        guard isDraggable else { return }
        samples = [(NSEvent.mouseLocation, event.timestamp)]
        onDragBegan?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDraggable else { return }
        let point = NSEvent.mouseLocation
        samples.append((point, event.timestamp))
        samples = samples.filter { event.timestamp - $0.time <= 0.12 }
        onDragMoved?(point)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDraggable, let first = samples.first else { return }
        let point = NSEvent.mouseLocation
        let elapsed = max(0.016, event.timestamp - first.time)
        onDragEnded?(point, (point.x - first.point.x) / CGFloat(elapsed))
        samples = []
    }
}

/// Runs a game of fetch: the throw, the chase, carrying the ball home, and throwing it again.
@MainActor
final class FetchController {
    struct Geometry {
        /// Where the ball leaves the dog's mouth.
        var mouth: NSPoint
        /// The ground line under the dogs.
        var groundY: CGFloat
        var minX: CGFloat
        var maxX: CGFloat
    }

    static let lingerTime: TimeInterval = 30

    /// Distance from the dogs' left edge to the guide's mouth, facing left or right.
    static let mouthOffset: (left: CGFloat, right: CGFloat) = (110, 160)

    private let state: AppState
    private let geometry: () -> Geometry?
    private let view = BallView()
    private lazy var panel = BallPanel(view: view)
    private var flight: FetchThrow?
    private var flightStart: Date?
    private var groundY: CGFloat = 0
    private var chasing = false
    private var timer: Timer?
    private var lingerTask: Task<Void, Never>?

    /// True from the throw until the dog is home with the ball.
    private(set) var isPlaying = false

    init(state: AppState, geometry: @escaping () -> Geometry?) {
        self.state = state
        self.geometry = geometry
        view.onDragBegan = { [weak self] in self?.lingerTask?.cancel() }
        view.onDragMoved = { [weak self] point in self?.moveBall(center: point) }
        view.onDragEnded = { [weak self] point, velocity in self?.throwAgain(from: point, velocityX: velocity) }
        state.roamer.onFetchArrived = { [weak self] in self?.pickUp() }
        state.roamer.onFetchReturned = { [weak self] in self?.dropAtHome() }
    }

    /// The dog throws the ball from its mouth.
    func throwFromDog() {
        guard let geometry = geometry() else { return }
        groundY = geometry.groundY
        let height = max(0, geometry.mouth.y - groundY)
        launch(FetchThrow.fromDog(x: geometry.mouth.x, height: height, minX: geometry.minX, maxX: geometry.maxX,
                                  random: .random(in: 0...1)))
    }

    /// Stop the game: the ball disappears and the dog heads home.
    func cancel() {
        guard isPlaying || panel.isVisible else { return }
        stopTimer()
        lingerTask?.cancel()
        flight = nil
        chasing = false
        isPlaying = false
        view.isDraggable = false
        panel.orderOut(nil)
        state.carryingBall = false
        if case .fetch = state.roamer.behavior { state.roamer.returnHome() }
    }

    // MARK: - Flight

    private func launch(_ flight: FetchThrow) {
        lingerTask?.cancel()
        self.flight = flight
        flightStart = Date()
        chasing = false
        isPlaying = true
        view.isDraggable = false
        panel.alphaValue = 1
        state.fetchThrown()
        place(flight.position(at: 0))
        panel.orderFrontRegardless()
        startTimer()
    }

    private func throwAgain(from point: NSPoint, velocityX: CGFloat) {
        guard let geometry = geometry() else { return }
        groundY = geometry.groundY
        launch(FetchThrow.fromRelease(x: point.x, height: max(0, point.y - groundY), velocityX: velocityX,
                                      minX: geometry.minX, maxX: geometry.maxX))
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard let flight, let flightStart else { stopTimer(); return }
        let t = Date().timeIntervalSince(flightStart)
        place(flight.position(at: t))
        // Start running once the ball first hits the ground.
        if !chasing, t >= FetchThrow.flightTime {
            chasing = true
            let mouth = flight.direction > 0 ? Self.mouthOffset.right : Self.mouthOffset.left
            state.roamer.start(.fetch(targetX: flight.restX - mouth), forced: true)
        }
        if t >= flight.duration { stopTimer() }
    }

    private func place(_ position: (x: CGFloat, height: CGFloat)) {
        moveBall(center: NSPoint(x: position.x, y: groundY + 7 + position.height))
    }

    private func moveBall(center: NSPoint) {
        let size = BallPanel.size
        panel.setFrameOrigin(NSPoint(x: center.x - size / 2, y: center.y - size / 2))
    }

    // MARK: - Pick up and drop

    private func pickUp() {
        stopTimer()
        flight = nil
        panel.orderOut(nil)
        state.carryingBall = true
        state.playSound(.yip)
    }

    private func dropAtHome() {
        state.carryingBall = false
        isPlaying = false
        chasing = false
        state.fetchReturned()
        guard let geometry = geometry() else { return }
        groundY = geometry.groundY
        let side: CGFloat = geometry.mouth.x - geometry.minX > 40 ? -18 : 18
        place((geometry.mouth.x + side, 0))
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        view.isDraggable = true
        view.window?.invalidateCursorRects(for: view)
        lingerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.lingerTime))
            guard !Task.isCancelled, let self else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.6
                self.panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, !self.isPlaying else { return }
                    self.view.isDraggable = false
                    self.panel.orderOut(nil)
                }
            })
        }
    }
}
