import Foundation
import simd

/// Every reading of the current run, in order, for finding faults. Stays on
/// the phone and is replaced each time the app starts.
final class TrailLog {
    private let handle: FileHandle?
    private var waiting = ""
    private var start: TimeInterval?

    init() {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("graverobber-trail.csv")
        FileManager.default.createFile(atPath: url.path, contents: Data("t_s,x_m,y_m,z_m,mean_dbm,peak_dbm,frames,accepted,tracking\n".utf8))
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
    }

    func add(time: TimeInterval, place: SIMD3<Float>?, reading r: Reading, accepted: Bool, status: String) {
        let t0 = start ?? time
        start = t0
        let p = place.map { String(format: "%.3f,%.3f,%.3f", $0.x, $0.y, $0.z) } ?? ",,"
        waiting += String(format: "%.3f,", time - t0) + p
            + String(format: ",%.1f,%d,%d,%d,", r.mean_dbm ?? 0, r.peak_dbm ?? 0, r.frames, accepted ? 1 : 0)
            + (status.isEmpty ? "ok" : status) + "\n"
    }

    func flush() {
        guard !waiting.isEmpty else { return }
        try? handle?.write(contentsOf: Data(waiting.utf8))
        waiting = ""
    }
}
