import ARKit
import RealityKit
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
    private(set) weak var view: ARView?
    private var map = SignalMap()
    private var poses = PoseHistory()
    private var filter = OutlierFilter()
    private var tracking = "Starting the camera"
    private var linkStatus: String? = "Connecting to the board"

    private let root = AnchorEntity(world: .zero)
    private var balls: [Cell: ModelEntity] = [:]
    private let ballMesh = MeshResource.generateSphere(radius: 0.035)
    private lazy var beacon: ModelEntity = {
        let e = ModelEntity(mesh: .generateBox(size: 0.16, cornerRadius: 0.02),
                            materials: [UnlitMaterial(color: .white.withAlphaComponent(0.35))])
        e.isEnabled = false
        return e
    }()
    private var lastUpkeep: TimeInterval = 0

    override init() {
        super.init()
        link.onStatus = { [weak self] in self?.boardStatus($0) }
        link.onReading = { [weak self] in self?.add($0, at: $1) }
    }

    func attach(_ view: ARView) {
        self.view = view
        view.session.delegate = self
        view.scene.addAnchor(root)
        root.addChild(beacon)
        run(reset: false)
        link.start()
    }

    func run(reset: Bool) {
        guard let view else { return }
        guard ARWorldTrackingConfiguration.isSupported else {
            tracking = "This device does not support AR"
            refreshStatus()
            return
        }
        let c = ARWorldTrackingConfiguration()
        c.worldAlignment = .gravity
        c.planeDetection = [.horizontal, .vertical]
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            /* LiDAR room mesh: hides markers that are behind walls. */
            c.sceneReconstruction = .mesh
            view.environment.sceneUnderstanding.options.insert(.occlusion)
        }
        view.session.run(c, options: reset ? [.resetTracking, .removeExistingAnchors, .resetSceneReconstruction] : [])
    }

    func clear() {
        map.clear()
        filter = OutlierFilter()
        balls.values.forEach { $0.removeFromParent() }
        balls.removeAll()
        beacon.isEnabled = false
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
        guard filter.accept(level), recording, tracking.isEmpty,
              let p = poses.position(at: time) else { return }
        let cell = map.add(level, at: p)
        cellCount = map.cells.count

        let newRange = map.range
        if newRange != range {
            range = newRange
            for c in balls.keys { paint(c) }
        }
        if balls[cell] == nil {
            let ball = ModelEntity(mesh: ballMesh)
            ball.position = SignalMap.center(of: cell)
            root.addChild(ball)
            balls[cell] = ball
        }
        paint(cell)

        if let best = map.strongest {
            strongest = best.dbm
            beacon.position = SignalMap.center(of: best.cell)
            beacon.isEnabled = true
        }
    }

    private func paint(_ cell: Cell) {
        guard let level = map.level(cell), let ball = balls[cell] else { return }
        ball.model?.materials = [Palette.material(level, in: range)]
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
        /* Markers right at the lens would block the view. */
        for (cell, ball) in balls {
            ball.isEnabled = simd_distance(SignalMap.center(of: cell), position) > 0.4
        }
        if beacon.isEnabled { strongestDistance = simd_distance(beacon.position, position) }
    }

    fileprivate func fail(_ message: String) {
        tracking = message
        poses.clear()
        refreshStatus()
    }
}

extension HuntModel: ARSessionDelegate {
    /* ARView calls its session delegate on the main queue. */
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

/// Dark purple (weak) through orange to pale yellow (strong). Brightness
/// rises steadily, so it also reads correctly with color blindness.
enum Palette {
    private static let stops: [SIMD3<Double>] = [
        [0.23, 0.10, 0.42], [0.55, 0.16, 0.50], [0.87, 0.28, 0.41],
        [0.98, 0.55, 0.25], [0.99, 0.93, 0.60]
    ]
    private static var cache: [Int: UnlitMaterial] = [:]

    static func rgb(_ f: Double) -> SIMD3<Double> {
        let x = min(max(f, 0), 1) * Double(stops.count - 1)
        let i = min(Int(x), stops.count - 2)
        return stops[i] + (stops[i + 1] - stops[i]) * (x - Double(i))
    }

    static var gradient: [Color] {
        stops.map { Color(red: $0.x, green: $0.y, blue: $0.z) }
    }

    @MainActor static func material(_ dbm: Double, in r: ClosedRange<Double>) -> UnlitMaterial {
        let f = (dbm - r.lowerBound) / (r.upperBound - r.lowerBound)
        let step = Int((min(max(f, 0), 1) * 31).rounded())
        if let m = cache[step] { return m }
        let c = rgb(Double(step) / 31)
        let m = UnlitMaterial(color: UIColor(red: c.x, green: c.y, blue: c.z, alpha: 1))
        cache[step] = m
        return m
    }
}
