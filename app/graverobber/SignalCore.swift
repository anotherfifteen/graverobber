import Foundation
import simd

/// One reading from the board, as sent by GET /rssi.
struct Reading: Decodable {
    let fox_set: Bool
    let locked: Bool
    let channel: Int
    let seq: Int
    let mean_dbm: Double?
    let peak_dbm: Int?
    let frames: Int
    let age_ms: Int?
}

/// Remembers where the phone was, so a reading can be placed where it was
/// measured and not where the phone is when the reading arrives.
struct PoseHistory {
    private var poses: [(time: TimeInterval, position: SIMD3<Float>)] = []
    private let span: TimeInterval = 2

    mutating func add(_ position: SIMD3<Float>, at time: TimeInterval) {
        poses.append((time, position))
        while let first = poses.first, time - first.time > span { poses.removeFirst() }
    }

    mutating func clear() { poses.removeAll() }

    /// Position at a past time, or nil if tracking has a gap there.
    func position(at time: TimeInterval) -> SIMD3<Float>? {
        guard let next = poses.firstIndex(where: { $0.time >= time }) else {
            guard let last = poses.last, time - last.time < 0.1 else { return nil }
            return last.position
        }
        guard next > 0 else { return nil }
        let a = poses[next - 1], b = poses[next]
        guard b.time - a.time < 0.25 else { return nil }
        let f = Float((time - a.time) / max(b.time - a.time, 1e-6))
        return a.position + (b.position - a.position) * f
    }
}

/// Drops single weak frames, such as the -80 dBm reading seen among steady
/// -64 dBm ones on the bench. A real change survives, because a second
/// reading near the first one is accepted.
struct OutlierFilter {
    private var recent: [Double] = []
    private var suspect: Double?
    private let limit = 12.0

    mutating func accept(_ dbm: Double) -> Bool {
        if recent.count >= 3, abs(dbm - median(recent)) > limit {
            if let s = suspect, abs(s - dbm) <= limit {
                recent = [s, dbm]
                suspect = nil
                return true
            }
            suspect = dbm
            return false
        }
        suspect = nil
        recent.append(dbm)
        if recent.count > 5 { recent.removeFirst() }
        return true
    }
}

func median(_ values: [Double]) -> Double {
    let s = values.sorted()
    guard !s.isEmpty else { return .nan }
    return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
}

struct Cell: Hashable {
    let x, y, z: Int32
}

/// The room divided into 25 cm cubes. That is about two wavelengths at
/// 2.4 GHz (12.3 cm), so each cube averages over the fine ripple that
/// reflections cause.
struct SignalMap {
    static let size: Float = 0.25
    private static let keep = 25
    private(set) var cells: [Cell: [Double]] = [:]
    private var shown: ClosedRange<Double>?

    static func cell(at p: SIMD3<Float>) -> Cell {
        Cell(x: Int32((p.x / size).rounded(.down)),
             y: Int32((p.y / size).rounded(.down)),
             z: Int32((p.z / size).rounded(.down)))
    }

    static func center(of c: Cell) -> SIMD3<Float> {
        SIMD3(Float(c.x) + 0.5, Float(c.y) + 0.5, Float(c.z) + 0.5) * size
    }

    mutating func add(_ dbm: Double, at p: SIMD3<Float>) -> Cell {
        let c = Self.cell(at: p)
        cells[c, default: []].append(dbm)
        if cells[c]!.count > Self.keep { cells[c]!.removeFirst() }
        return c
    }

    mutating func clear() {
        cells.removeAll()
        shown = nil
    }

    func level(_ c: Cell) -> Double? { cells[c].map(median) }

    /// Strongest cube with at least three readings.
    var strongest: (cell: Cell, dbm: Double)? {
        cells.lazy.filter { $0.value.count >= 3 }
            .map { (cell: $0.key, dbm: median($0.value)) }
            .max { $0.dbm < $1.dbm }
    }

    /// Color scale limits that only ever widen, so that one color keeps
    /// meaning about the same level during a scan.
    mutating func steadyRange() -> ClosedRange<Double> {
        let now = range
        guard let old = shown else {
            if !cells.isEmpty { shown = now }
            return now
        }
        let wide = min(old.lowerBound, now.lowerBound) ... max(old.upperBound, now.upperBound)
        shown = wide
        return wide
    }

    /// Color scale limits in 5 dB steps, never narrower than 20 dB so that
    /// noise does not look like structure.
    var range: ClosedRange<Double> {
        let levels = cells.values.map(median)
        /* Skip cubes with a single reading, unless there is nothing else. */
        let firm = cells.values.filter { $0.count >= 3 }.map(median)
        let use = firm.isEmpty ? levels : firm
        guard let lo = use.min(), let hi = use.max() else { return -80 ... -40 }
        var top = (hi / 5).rounded(.up) * 5
        var bottom = (lo / 5).rounded(.down) * 5
        if top - bottom < 20 {
            let mid = ((top + bottom) / 10).rounded() * 5
            top = mid + 10
            bottom = mid - 10
        }
        return bottom ... top
    }

    /// Center and level of every cube, for the heat view. Cubes with fewer
    /// than three readings wait until there is something firmer to show.
    var points: [SIMD4<Float>] {
        let firm = cells.filter { $0.value.count >= 3 }
        return (firm.isEmpty ? cells : firm)
            .map { SIMD4(Self.center(of: $0.key), Float(median($0.value))) }
    }

    var csv: String {
        var out = "x_m,y_m,z_m,median_dbm,readings\n"
        for (c, v) in cells.sorted(by: { ($0.key.x, $0.key.y, $0.key.z) < ($1.key.x, $1.key.y, $1.key.z) }) {
            let p = Self.center(of: c)
            out += String(format: "%.3f,%.3f,%.3f,%.1f,%d\n", p.x, p.y, p.z, median(v), v.count)
        }
        return out
    }
}
