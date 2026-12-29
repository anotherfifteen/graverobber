import Foundation
import simd

/// Where the transmitter probably is.
struct FoxEstimate {
    let center: SIMD3<Float>
    /// The model puts 80% of its belief within this distance, in meters.
    let radius: Float
}

/// Estimates the transmitter's position from signal strength alone.
///
/// Tries every point of a grid as the source and scores how well
/// "level = power at 1 m - 10 n log10(distance)" explains the readings. The
/// spread of the good candidates gives the radius, so a short or straight
/// walk gives an honestly large circle.
///
/// The constants are typical indoor figures (rules of thumb), not
/// measurements of this room: n from 2 to 4, and about -40 dBm at 1 m, give or
/// take 10 dB. The scatter from walls and reflections is judged from the
/// readings, between 4 and 14 dB, so a messy room gives a larger circle.
enum FoxLocator {
    private static let block: Float = 0.5
    private static let scatters = [4.0, 6.0, 8.0, 11.0, 14.0]
    /// Reflections stay alike over about 1 m, so each block carries less
    /// than one block's worth of news. Set from the simulation in test/.
    private static let news = 0.4
    private static let reference = (mean: -40.0, spread: 10.0)
    private static let exponents = [2.0, 2.5, 3.0, 3.5, 4.0]
    private static let reach: Float = 8

    /// Points are x, y, z in meters and the level in dBm.
    static func locate(_ points: [SIMD4<Float>]) -> FoxEstimate? {
        /* Neighboring readings share the same reflections, so merge them.
           Otherwise the circle would come out far too small. */
        var blocks: [Cell: (sum: SIMD4<Float>, n: Float)] = [:]
        for p in points {
            let c = Cell(x: Int32((p.x / block).rounded(.down)), y: Int32((p.y / block).rounded(.down)),
                         z: Int32((p.z / block).rounded(.down)))
            let old = blocks[c] ?? (.zero, 0)
            blocks[c] = (old.sum + p, old.n + 1)
        }
        var data = blocks.values.map { $0.sum / $0.n }
        guard data.count >= 6 else { return nil }
        data.sort { ($0.x, $0.y, $0.z) < ($1.x, $1.y, $1.z) }
        if data.count > 150 {
            let step = Double(data.count) / 150
            data = (0..<150).map { data[Int(Double($0) * step)] }
        }

        var lo = SIMD3(data[0].x, data[0].y, data[0].z), hi = lo
        for p in data {
            lo = simd_min(lo, SIMD3(p.x, p.y, p.z))
            hi = simd_max(hi, SIMD3(p.x, p.y, p.z))
        }
        lo -= SIMD3(reach, 1.5, reach)
        hi += SIMD3(reach, 1.5, reach)
        let step = max(0.5, max(hi.x - lo.x, hi.z - lo.z) / 48)

        let prior = 1 / (reference.spread * reference.spread)
        let count = Double(data.count)
        var places: [SIMD3<Float>] = [], scores: [Double] = []
        var logs = [Double](repeating: 0, count: data.count)
        for x in stride(from: lo.x, through: hi.x, by: step) {
            for z in stride(from: lo.z, through: hi.z, by: step) {
                for y in stride(from: lo.y, through: hi.y, by: 0.75) {
                    let s = SIMD3(x, y, z)
                    for (i, p) in data.enumerated() {
                        logs[i] = 10 * log10(Double(max(simd_distance(SIMD3(p.x, p.y, p.z), s), 0.3)))
                    }
                    var best = -Double.infinity
                    var terms: [Double] = []
                    for n in exponents {
                        var sum = 0.0, squares = 0.0
                        for (i, p) in data.enumerated() {
                            let r = Double(p.w) + n * logs[i] - reference.mean
                            sum += r
                            squares += r * r
                        }
                        for scatter in scatters {
                            /* The unknown power is integrated out. */
                            let precision = news / (scatter * scatter)
                            let spread = count * precision + prior
                            let fit = squares * precision - (sum * precision) * (sum * precision) / spread
                            let score = -0.5 * fit - news * count * log(scatter) - 0.5 * log(spread)
                            terms.append(score)
                            best = max(best, score)
                        }
                    }
                    places.append(s)
                    scores.append(best + log(terms.reduce(0) { $0 + exp($1 - best) }))
                }
            }
        }
        let top = scores.max() ?? 0
        scores = scores.map { exp($0 - top) }
        let all = scores.reduce(0, +)
        guard all > 0, all.isFinite else { return nil }
        var center = SIMD3<Double>()
        for (p, s) in zip(places, scores) { center += SIMD3<Double>(p) * (s / all) }
        let c = SIMD3<Float>(center)
        let byDistance = zip(places, scores).map { (simd_distance($0, c), $1 / all) }.sorted { $0.0 < $1.0 }
        var held = 0.0
        for (d, s) in byDistance {
            held += s
            if held >= 0.8 { return FoxEstimate(center: c, radius: max(d, 0.75)) }
        }
        return nil
    }
}
