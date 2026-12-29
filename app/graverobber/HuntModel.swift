import ARKit
import SwiftUI

@MainActor
final class HuntModel: NSObject, ObservableObject {
    @Published var dbm: Double?
    @Published var status = "Connecting to the board"
    @Published var recording = true
    @Published var cellCount = 0
    @Published var range: ClosedRange<Double> = -80 ... -40
    @Published var strongest: Double?
    @Published var strongestDistance: Float?

    let link = BoardLink()
    let session = ARSession()
    private(set) var peak: SIMD3<Float>?
    private var map = SignalMap()
    private var poses = PoseHistory()
    private var filter = OutlierFilter()
    private let trail = TrailLog()
    private var tracking = "Starting the camera"
    private var linkStatus: String? = "Connecting to the board"

    private var mapChanged = false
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
            fail("This device does not support AR")
            return
        }
        session.delegate = self
        let c = ARWorldTrackingConfiguration()
        c.worldAlignment = .gravity
        /* LiDAR distances put the heat on real surfaces. */
        for depth in [ARConfiguration.FrameSemantics.smoothedSceneDepth, .sceneDepth]
        where ARWorldTrackingConfiguration.supportsFrameSemantics(depth) {
            c.frameSemantics = depth
            break
        }
        session.run(c)
        link.start()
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

    func clear() {
        map.clear()
        filter = OutlierFilter()
        mapChanged = true
        lastHandover = 0
        peak = nil
        cellCount = 0
        strongest = nil
        strongestDistance = nil
        range = map.range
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
                linkStatus = "No fox chosen. Open 192.168.77.1 in Safari"
            } else if !r.locked {
                linkStatus = "Searching for the fox"
            } else if (r.age_ms ?? .max) > 1500 {
                linkStatus = "Fox not heard for a moment"
            } else {
                linkStatus = nil
            }
        } else {
            linkStatus = "Board not found. Check the cable, and allow Local Network for graverobber in Settings"
        }
        if linkStatus != nil { dbm = nil }
        refreshStatus()
    }

    private func refreshStatus() {
        let s = linkStatus ?? (tracking.isEmpty ? (recording ? "Mapping" : "Paused") : tracking)
        if s != status { status = s }
    }

    private func add(_ r: Reading, at time: TimeInterval) {
        guard let level = r.mean_dbm else { return }
        dbm = level
        let ok = filter.accept(level)
        let place = poses.position(at: time)
        trail.add(time: time, place: place, reading: r, accepted: ok, status: tracking)
        guard ok, recording, tracking.isEmpty, let p = place else { return }
        _ = map.add(level, at: p)
        mapChanged = true
        cellCount = map.cells.count
        let newRange = map.steadyRange()
        if newRange != range { range = newRange }
        if let best = map.strongest {
            strongest = best.dbm
            peak = SignalMap.center(of: best.cell)
        }
    }

    fileprivate func frame(_ position: SIMD3<Float>, _ time: TimeInterval, _ state: ARCamera.TrackingState) {
        switch state {
        case .normal: tracking = ""
        case .notAvailable: tracking = "Tracking lost"
        case .limited(let why):
            switch why {
            case .initializing: tracking = "Move the phone slowly to start"
            case .excessiveMotion: tracking = "Moving too fast"
            case .insufficientFeatures: tracking = "Too dark or too plain to track"
            case .relocalizing: tracking = "Finding its place again"
            @unknown default: tracking = "Tracking limited"
            }
        }
        if tracking.isEmpty { poses.add(position, at: time) } else { poses.clear() }

        guard time - lastUpkeep > 0.2 else { return }
        lastUpkeep = time
        refreshStatus()
        if let peak { strongestDistance = simd_distance(peak, position) }
        trail.flush()
    }

    func fail(_ message: String) {
        tracking = message
        poses.clear()
        refreshStatus()
    }
}

extension HuntModel: ARSessionDelegate {
    /* With no delegate queue set, ARSession calls this on the main queue. */
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let m = frame.camera.transform.columns.3
        let p = SIMD3<Float>(m.x, m.y, m.z), t = frame.timestamp, s = frame.camera.trackingState
        MainActor.assumeIsolated { self.frame(p, t, s) }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        let denied = (error as? ARError)?.code == .cameraUnauthorized
        let text = denied ? "Allow the camera for graverobber in Settings" : error.localizedDescription
        MainActor.assumeIsolated { self.fail(text) }
    }
}
