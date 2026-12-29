import ARKit
import SwiftUI

@MainActor
final class HuntModel: NSObject, ObservableObject {
    @Published private(set) var state = FindState()
    @Published var recording = true { didSet { refresh() } }
    @Published private(set) var cellCount = 0
    @Published private(set) var range: ClosedRange<Double> = -80 ... -40

    /// The likely position, once the circle is small enough to be useful.
    private(set) var estimate: FoxEstimate?
    let link = BoardLink()
    let session = ARSession()
    private(set) var peak: SIMD3<Float>?
    private var map = SignalMap()
    private var poses = PoseHistory()
    private var filter = OutlierFilter()
    private var trail = TrailLog()
    private typealias Notice = (title: String, detail: String)
    private var tracking: Notice? = ("Starting", "Getting the camera ready.")
    private var linkProblem: Notice? = ("Connecting", "Looking for the board.")
    private var dbm: Double?
    private var camera = matrix_identity_float4x4
    /// Keeps counting past 360 so that the arrow takes the short way round.
    private var turn = 0.0
    private var lastRefresh: TimeInterval = 0

    private var mapChanged = false
    private var unsolved = false
    private var solving: Task<Void, Never>?
    private var lastSolve: TimeInterval = 0
    private var lastHandover: TimeInterval = 0
    private var started = false
    private var lastUpkeep: TimeInterval = 0

    override init() {
        super.init()
        link.onStatus = { [weak self] in self?.boardStatus($0) }
        link.onReading = { [weak self] in self?.add($0, at: $1) }
    }

    func start() {
        guard !started else { return }
        started = true
        guard ARWorldTrackingConfiguration.isSupported else {
            fail("Not supported", "This device cannot run AR.")
            return
        }
        session.delegate = self
        session.run(Self.configuration())
        link.start()
    }

    private static func configuration() -> ARWorldTrackingConfiguration {
        let c = ARWorldTrackingConfiguration()
        c.worldAlignment = .gravity
        /* LiDAR distances put the heat on real surfaces. */
        for depth in [ARConfiguration.FrameSemantics.smoothedSceneDepth, .sceneDepth]
        where ARWorldTrackingConfiguration.supportsFrameSemantics(depth) {
            c.frameSemantics = depth
            break
        }
        return c
    }

    /// The readings for the heat view, if they changed. At most three times
    /// a second, because rebuilding the field is the heaviest step.
    func takePoints() -> [SIMD4<Float>]? {
        let now = CACurrentMediaTime()
        guard mapChanged, now - lastHandover > 0.33 else { return nil }
        mapChanged = false
        lastHandover = now
        return map.points
    }

    /// Starts a new scan, with a new origin and its own log.
    func startOver() {
        if ARWorldTrackingConfiguration.isSupported {
            session.run(Self.configuration(), options: [.resetTracking, .removeExistingAnchors])
        }
        poses.clear()
        trail.flush()
        trail = TrailLog()
        clear()
    }

    private func clear() {
        map.clear()
        filter = OutlierFilter()
        mapChanged = true
        lastHandover = 0
        peak = nil
        solving?.cancel()
        solving = nil
        unsolved = false
        estimate = nil
        cellCount = 0
        range = map.range
        refresh()
    }

    /// Call with the phone held against the router. Records its true position
    /// and says how far off the circle was.
    func markRouter() -> String {
        guard tracking == nil else { return "The phone is not tracking its position right now. Try again in a moment." }
        let here = SIMD3(camera.columns.3.x, camera.columns.3.y, camera.columns.3.z)
        trail.markRouter(time: session.currentFrame?.timestamp ?? CACurrentMediaTime(), place: here, estimate: estimate)
        guard let e = estimate else { return "Position saved. There was no circle yet to compare it with." }
        let off = simd_distance(e.center, here), across = simd_length(SIMD2(e.center.x - here.x, e.center.z - here.z))
        return String(format: "The dot was %.1f m off (%.1f m sideways). The router was %@ the circle.",
                      off, across, off <= e.radius ? "inside" : "outside")
    }

    func exportCSV() -> URL? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("graverobber-\(f.string(from: Date())).csv")
        do {
            try map.csv.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    // MARK: Readings

    private func boardStatus(_ r: Reading?) {
        if let r {
            if !r.fox_set {
                linkProblem = ("Choose a router", "Open 192.168.77.1 in Safari to set it.")
            } else if !r.locked {
                linkProblem = ("Searching", "Listening for your router.")
            } else if (r.age_ms ?? .max) > 1500 {
                linkProblem = ("Signal lost", "Your router has not been heard for a moment.")
            } else {
                linkProblem = nil
            }
        } else {
            linkProblem = ("Board not found", "Check the cable, and allow Local Network for graverobber in Settings.")
        }
        if linkProblem != nil { dbm = nil }
    }

    /// Rebuilds what the screen shows.
    private func refresh() {
        var next = FindState()
        next.dbm = dbm
        next.paused = !recording
        if let p = linkProblem ?? tracking {
            next.stage = .problem(title: p.title, detail: p.detail)
        } else if let e = estimate {
            let to = e.center - SIMD3(camera.columns.3.x, camera.columns.3.y, camera.columns.3.z)
            let meters = Double(simd_length(to)), radius = Double(e.radius)
            /* A little slack, so the screen does not flicker at the edge. */
            var inside = radius
            if case .nearby = state.stage { inside += 0.4 }
            if meters < inside {
                next.stage = .nearby(radius: radius)
            } else {
                next.stage = .found(meters: meters, degrees: heading(to), radius: radius, rise: Double(to.y))
            }
        }
        if next != state { state = next }
    }

    /// Degrees to turn: positive when the target is to the right, from above.
    private func heading(_ to: SIMD3<Float>) -> Double {
        /* Looking down at the floor, "forward" is the top of the phone. */
        var ahead = -SIMD3(camera.columns.2.x, 0, camera.columns.2.z)
        if simd_length(ahead) < 0.35 { ahead = -SIMD3(camera.columns.0.x, 0, camera.columns.0.z) }
        let raw = Double(atan2(ahead.x * to.z - ahead.z * to.x, ahead.x * to.x + ahead.z * to.z)) * 180 / .pi
        turn += remainder(raw - turn, 360)
        return turn
    }

    private func add(_ r: Reading, at time: TimeInterval) {
        guard let level = r.mean_dbm else { return }
        dbm = level
        let ok = filter.accept(level)
        let place = poses.position(at: time)
        trail.add(time: time, place: place, reading: r, accepted: ok, status: tracking?.title ?? "")
        guard ok, recording, tracking == nil, let p = place else { return }
        _ = map.add(level, at: p)
        mapChanged = true
        unsolved = true
        cellCount = map.cells.count
        let newRange = map.steadyRange()
        if newRange != range { range = newRange }
        peak = map.strongest.map { SignalMap.center(of: $0.cell) }
    }

    fileprivate func frame(_ camera: simd_float4x4, _ time: TimeInterval, _ tracked: ARCamera.TrackingState) {
        let position = SIMD3(camera.columns.3.x, camera.columns.3.y, camera.columns.3.z)
        self.camera = camera
        switch tracked {
        case .normal: tracking = nil
        case .notAvailable: tracking = ("Tracking lost", "Hold the phone up and look around.")
        case .limited(let why):
            switch why {
            case .initializing: tracking = ("Starting", "Move the phone slowly.")
            case .excessiveMotion: tracking = ("Slow down", "The phone is moving too fast.")
            case .insufficientFeatures: tracking = ("Hard to see", "Try more light, or point at something with detail.")
            case .relocalizing: tracking = ("Lost its place", "Point at somewhere you have scanned, or choose Start over.")
            @unknown default: tracking = ("Tracking limited", "Move the phone slowly.")
            }
        }
        if tracking == nil { poses.add(position, at: time) } else { poses.clear() }

        if time - lastRefresh > 0.1 {
            lastRefresh = time
            refresh()
        }
        guard time - lastUpkeep > 0.2 else { return }
        lastUpkeep = time
        trail.flush()
        locate(at: time)
    }

    /// Works out the circle about once a second, off the main thread.
    private func locate(at time: TimeInterval) {
        guard unsolved, solving == nil, time - lastSolve > 1 else { return }
        unsolved = false
        lastSolve = time
        let points = map.points
        solving = Task { [weak self] in
            let found = await Task.detached(priority: .utility) { FoxLocator.locate(points) }.value
            guard let self, !Task.isCancelled else { return }
            self.solving = nil
            self.estimate = found.flatMap { $0.radius <= 4 ? $0 : nil }
        }
    }

    func fail(_ title: String, _ detail: String) {
        tracking = (title, detail)
        poses.clear()
        refresh()
    }
}

extension HuntModel: ARSessionDelegate {
    /* With no delegate queue set, ARSession calls this on the main queue. */
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let p = frame.camera.transform, t = frame.timestamp, s = frame.camera.trackingState
        MainActor.assumeIsolated { self.frame(p, t, s) }
    }

    /// After the app was in the background, wait until ARKit recognizes the
    /// room. Otherwise it would start from a new origin, and new readings
    /// would land in the wrong place among the old ones.
    nonisolated func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool { true }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        MainActor.assumeIsolated { self.fail("Paused", "The camera stopped. Come back to the app to go on.") }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        let denied = (error as? ARError)?.code == .cameraUnauthorized
        let text = denied ? "Allow it for graverobber in Settings." : error.localizedDescription
        MainActor.assumeIsolated { self.fail(denied ? "Camera is off" : "Camera stopped", text) }
    }
}
