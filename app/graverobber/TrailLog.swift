import Foundation
import simd

/// Every reading of each run, in order, for finding faults and tuning the
/// circle. Stays on the phone, which keeps the latest 30 runs.
final class TrailLog {
    private let handle: FileHandle?
    private var waiting = ""
    private var start: TimeInterval?

    init() {
        let files = FileManager.default
        let folder = files.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("scans")
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("trail-") }.sorted()
        for name in old.dropLast(29) { try? files.removeItem(at: folder.appendingPathComponent(name)) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let url = folder.appendingPathComponent("trail-\(f.string(from: Date())).csv")
        FileManager.default.createFile(atPath: url.path, contents: Data("t_s,x_m,y_m,z_m,mean_dbm,peak_dbm,frames,accepted,tracking\n".utf8))
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
    }

    deinit { try? handle?.close() }

    func add(time: TimeInterval, place: SIMD3<Float>?, reading r: Reading, accepted: Bool, status: String) {
        let t0 = start ?? time
        start = t0
        let p = place.map { String(format: "%.3f,%.3f,%.3f", $0.x, $0.y, $0.z) } ?? ",,"
        waiting += String(format: "%.3f,", time - t0) + p
            + String(format: ",%.1f,%d,%d,%d,", r.mean_dbm ?? 0, r.peak_dbm ?? 0, r.frames, accepted ? 1 : 0)
            + (status.isEmpty ? "ok" : status) + "\n"
    }

    /// Notes that the phone was held against the router at this moment.
    func markRouter(time: TimeInterval, place p: SIMD3<Float>, estimate e: FoxEstimate?) {
        let t0 = start ?? time
        start = t0
        waiting += String(format: "%.3f,%.3f,%.3f,%.3f,,,,,ROUTER", time - t0, p.x, p.y, p.z)
        if let e { waiting += String(format: ",%.3f,%.3f,%.3f,%.3f", e.center.x, e.center.y, e.center.z, e.radius) }
        waiting += "\n"
        flush()
    }

    func flush() {
        guard !waiting.isEmpty else { return }
        try? handle?.write(contentsOf: Data(waiting.utf8))
        waiting = ""
    }
}
