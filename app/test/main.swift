// Runs on a Mac:
// swiftc -o /tmp/grtest test/main.swift graverobber/SignalCore.swift && /tmp/grtest
import Foundation
import simd

func check(_ ok: Bool, _ what: String) {
    if !ok { print("FAILED: \(what)"); exit(1) }
}

var f = OutlierFilter()
for v in [-64.0, -63, -64, -65] { check(f.accept(v), "steady") }
check(!f.accept(-80), "single weak frame is dropped")
check(f.accept(-64), "steady after a drop")
check(!f.accept(-45), "first reading of a jump waits")
check(f.accept(-46), "second reading of a jump is accepted")
check(f.accept(-45), "new level holds")

var h = PoseHistory()
for i in 0...10 { h.add([Float(i) * 0.1, 0, 0], at: Double(i) * 0.1) }
check(abs(h.position(at: 0.55)!.x - 0.55) < 1e-4, "interpolation")
check(h.position(at: -1) == nil, "before history")
check(h.position(at: 1.05) != nil && h.position(at: 1.5) == nil, "after history")
h.add([5, 0, 0], at: 2.0)
check(h.position(at: 1.5) == nil, "gap in tracking")

var m = SignalMap()
check(SignalMap.cell(at: [-0.01, 0, 0]).x == -1, "negative side of the origin")
for v in [-60.0, -61, -90] { _ = m.add(v, at: [0.1, 0.1, 0.1]) }
_ = m.add(-30, at: [2, 0, 0])
check(m.level(SignalMap.cell(at: [0.1, 0.1, 0.1])) == -61, "median")
check(m.strongest?.dbm == -61, "one reading cannot be the strongest")
check(m.range.contains(-61) && m.range.upperBound <= -50, "one reading does not stretch the scale: \(m.range)")
var flat = SignalMap()
_ = flat.add(-62, at: .zero)
check(flat.range.upperBound - flat.range.lowerBound >= 20 && flat.range.contains(-62), "flat range")
var w = SignalMap()
_ = w.add(-50, at: .zero)
let first = w.steadyRange()
for _ in 0..<3 { _ = w.add(-90, at: [1, 0, 0]) }
let wider = w.steadyRange()
check(wider.lowerBound < first.lowerBound && wider.upperBound == first.upperBound, "scale only widens")
check(w.points.count == 1, "cubes with few readings wait")
check(m.csv.split(separator: "\n").count == 3, "csv rows")

let json = #"{"v":1,"fox_set":true,"locked":true,"channel":11,"seq":4,"mean_dbm":-63.5,"peak_dbm":-63,"frames":2,"age_ms":277}"#
check(try! JSONDecoder().decode(Reading.self, from: Data(json.utf8)).mean_dbm == -63.5, "json")
let none = #"{"v":1,"fox_set":true,"locked":false,"channel":0,"seq":0,"mean_dbm":null,"peak_dbm":null,"frames":0,"age_ms":null}"#
check(try! JSONDecoder().decode(Reading.self, from: Data(none.utf8)).mean_dbm == nil, "json without a reading")
print("signal tests passed")
