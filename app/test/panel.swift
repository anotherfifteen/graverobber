// Draws the labels and panels over the heat test picture, on a Mac:
// mkdir -p /tmp/gr && cp test/panel.swift /tmp/gr/main.swift
// swiftc -o /tmp/gr/panel /tmp/gr/main.swift graverobber/FindPanel.swift && /tmp/gr/panel /tmp/gr/heat.png /tmp/gr/panel.png
import AppKit
import SwiftUI

let states: [FindState] = [
    FindState(stage: .found(meters: 4.2, degrees: 52, radius: 1.8, rise: -2.6), dbm: -61),
    FindState(stage: .found(meters: 2.9, degrees: 6, radius: 1.4), dbm: -48),
    FindState(stage: .nearby(radius: 1.4), dbm: -39),
    FindState(stage: .searching, dbm: -66),
    FindState(stage: .problem(title: "Board not found", detail: "Check the cable, and allow Local Network for graverobber in Settings."))
]
assert(!states[0].onTarget && states[1].onTarget)
let photo = NSImage(contentsOfFile: CommandLine.arguments[1])!
/* Glass cannot be drawn outside a window, so a flat stand-in is used. */
let stand = Color(red: 0.13, green: 0.14, blue: 0.16).opacity(0.86)
let sheet = HStack(alignment: .top, spacing: 20) {
    VStack {
        HStack { FoxLabel(state: states[0]).background(stand, in: Capsule()); Spacer() }
        Spacer()
        FindPanel(state: states[0]).background(stand, in: RoundedRectangle(cornerRadius: 34))
    }
    .padding(16).frame(width: 440, height: 956)
    .background(Image(nsImage: photo).resizable()).clipped()
    VStack(spacing: 16) {
        ForEach(1..<states.count, id: \.self) { i in
            VStack(alignment: .leading) {
                FoxLabel(state: states[i]).background(stand, in: Capsule())
                FindPanel(state: states[i]).background(stand, in: RoundedRectangle(cornerRadius: 34))
            }
        }
    }
    .padding(16).frame(width: 440)
}
.padding(20).background(Color(red: 0.3, green: 0.25, blue: 0.35)).environment(\.colorScheme, .dark).foregroundStyle(.white)
MainActor.assumeIsolated {
    let r = ImageRenderer(content: sheet)
    r.scale = 1.2
    let png = NSBitmapImageRep(cgImage: r.cgImage!).representation(using: .png, properties: [:])!
    try! png.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
}
print("panel drawn")
