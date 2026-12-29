// Replays saved scans that have router marks and compares ways of reducing
// each cube to one level, on a Mac:
// mkdir -p /tmp/gr && cp test/replay.swift /tmp/gr/main.swift
// swiftc -O -o /tmp/gr/replay /tmp/gr/main.swift graverobber/FoxLocator.swift graverobber/SignalCore.swift
// /tmp/gr/replay [-skip from:to]... scan.csv...
import Foundation
import simd

var skip: [ClosedRange<Double>] = [], files: [String] = []
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    if a == "-skip" {
        let p = args.removeFirst().split(separator: ":").map { Double($0)! }
        skip.append(p[0] ... p[1])
    } else { files.append(a) }
}
func quantile(_ v: [Double], _ q: Double) -> Double {
    let s = v.sorted(), x = q * Double(s.count - 1), i = Int(x)
    return i + 1 < s.count ? s[i] + (s[i + 1] - s[i]) * (x - Double(i)) : s[i]
}
let ways: [(String, Double)] = [("median", 0.5), ("70%", 0.7), ("80%", 0.8), ("90%", 0.9), ("max", 1)]
var totals = [Double](repeating: 0, count: ways.count), marks = 0
for f in files {
    let rows = try! String(contentsOfFile: f, encoding: .utf8).split(separator: "\n").dropFirst()
        .map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }.filter { $0.count >= 9 }
    // A long gap means AR was interrupted, so positions before and after do not match.
    var parts: [[[String]]] = [], last = -100.0
    for r in rows {
        let t = Double(r[0])!
        if t - last > 5 { parts.append([]) }
        parts[parts.count - 1].append(r)
        last = t
    }
    for part in parts {
        for m in part where m[8] == "ROUTER" {
            let here = SIMD3(Float(m[1])!, Float(m[2])!, Float(m[3])!), at = Double(m[0])!
            for (name, until) in [("before mark", at), ("whole part", Double.infinity)] {
                var cells: [Cell: [Double]] = [:]
                for r in part where r[8] == "ok" && r[7] == "1" && !r[1].isEmpty {
                    let t = Double(r[0])!
                    if t > until || skip.contains(where: { $0.contains(t) }) { continue }
                    cells[SignalMap.cell(at: SIMD3(Float(r[1])!, Float(r[2])!, Float(r[3])!)), default: []].append(Double(r[4])!)
                }
                var line = "mark \(Int(at)) s, \(name), \(cells.count) cubes:"
                for (i, w) in ways.enumerated() {
                    let pts = cells.map { SIMD4(SignalMap.center(of: $0.key), Float(quantile($0.value, w.1))) }
                    if let e = FoxLocator.locate(pts) {
                        let d = simd_distance(e.center, here)
                        line += String(format: "  %@ %.1f/%.1f", w.0, d, e.radius)
                        totals[i] += Double(d)
                    } else { line += "  \(w.0) none" }
                }
                marks += 1
                print(line)
            }
        }
    }
}
print("average error:", zip(ways, totals).map { String(format: "%@ %.2f m", $0.0, $1 / Double(max(marks, 1))) }.joined(separator: ", "))
