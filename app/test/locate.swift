// Checks the circle against made-up rooms, on a Mac:
// mkdir -p /tmp/gr && cp test/locate.swift /tmp/gr/main.swift
// swiftc -O -o /tmp/gr/locate /tmp/gr/main.swift graverobber/FoxLocator.swift graverobber/SignalCore.swift && /tmp/gr/locate
import Foundation
import simd

struct Dice: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 {
        s &+= 0x9E3779B97F4A7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
var g = Dice(s: 7)
func normal() -> Double {
    sqrt(-2 * log(Double.random(in: 1e-9..<1, using: &g))) * cos(2 * .pi * Double.random(in: 0..<1, using: &g))
}

/// Walks a path past a random transmitter. Scatter is smooth over about 1 m,
/// as real shadowing is, so the test is harder than the locator assumes.
func trial(_ path: (Float) -> SIMD3<Float>, _ steps: Int, _ db: Double) -> (error: Float, radius: Float, ms: Double)? {
    let fox = SIMD3<Float>(.random(in: -4...4, using: &g), .random(in: 0.3...2, using: &g), .random(in: -4...4, using: &g))
    let n = Double.random(in: 2...3.5, using: &g), power = Double.random(in: -50 ... -30, using: &g)
    let waves = (0..<24).map { _ -> (SIMD3<Double>, Double) in
        let k = SIMD3(normal(), normal(), normal()) * 1.4
        return (k, Double.random(in: 0..<(2 * .pi), using: &g))
    }
    let points = (0..<steps).map { i -> SIMD4<Float> in
        let p = path(Float(i) / Float(steps - 1)), q = SIMD3<Double>(p)
        let shadow = waves.reduce(0) { $0 + cos(simd_dot($1.0, q) + $1.1) } * db * sqrt(2 / 24)
        let level = power - 10 * n * log10(Double(max(simd_distance(p, fox), 0.3))) + shadow + normal()
        return SIMD4(p, Float(level))
    }
    let t = DispatchTime.now().uptimeNanoseconds
    guard let e = FoxLocator.locate(points) else { return nil }
    return (simd_distance(e.center, fox), e.radius, Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6)
}
func report(_ name: String, _ steps: Int, _ db: Double, _ path: @escaping (Float) -> SIMD3<Float>) -> (inside: Double, radius: Float) {
    let r = (0..<120).compactMap { _ in trial(path, steps, db) }
    let e = r.map(\.error).sorted(), q = r.map(\.radius).sorted()
    let inside = Double(r.filter { $0.error <= $0.radius }.count) / Double(r.count)
    print(String(format: "%@: typical error %.1f m, typical circle %.1f m, inside the circle %.0f%%, %.0f ms",
                 name, e[e.count / 2], q[q.count / 2], inside * 100, r.map(\.ms).max()!))
    return (inside, q[q.count / 2])
}
let loop: (Float) -> SIMD3<Float> = { SIMD3(3 * cos($0 * 6.28), 1.3 + 0.3 * sin($0 * 20), 3 * sin($0 * 6.28)) }
let line: (Float) -> SIMD3<Float> = { SIMD3(3 * $0 - 1.5, 1.3, 0) }
let easy = report("lap of the room, 4 dB scatter", 90, 4, loop)
let hard = report("lap of the room, 8 dB scatter", 90, 8, loop)
let short = report("short straight walk, 4 dB", 20, 4, line)
if min(easy.inside, hard.inside, short.inside) < 0.65 { print("FAILED: the circle is too confident"); exit(1) }
if short.radius < easy.radius * 1.3 { print("FAILED: the circle does not shrink with a better walk"); exit(1) }
if FoxLocator.locate([SIMD4(0, 0, 0, -50)]) != nil { print("FAILED: guessed from one place"); exit(1) }
print("locator tests passed")
