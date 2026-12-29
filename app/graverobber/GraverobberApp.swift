import SwiftUI

@main
struct GraverobberApp: App {
    var body: some Scene {
        WindowGroup { HuntView() }
    }
}

struct HuntView: View {
    @StateObject private var model = HuntModel()
    @Environment(\.scenePhase) private var phase
    @State private var confirmClear = false
    @State private var export: ExportFile?

    var body: some View {
        ZStack {
            HeatView(model: model).ignoresSafeArea()
            VStack {
                readout
                Spacer()
                controls
            }
            .padding()
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onChange(of: phase) { _, now in
            if now == .active { model.link.start() } else if now == .background { model.link.stop() }
        }
        .confirmationDialog("Clear the whole map?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear map", role: .destructive) { model.clear() }
        }
        .sheet(item: $export) { ShareSheet(url: $0.url) }
    }

    private static let legend = Palette.stops.map {
        Color(red: Double($0.x), green: Double($0.y), blue: Double($0.z))
    }

    private var readout: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(model.dbm.map { String(format: "%.0f", $0) } ?? "--")
                    .font(.system(size: 52, weight: .bold)).monospacedDigit()
                Text("dBm").foregroundStyle(.secondary)
                Spacer()
                if let s = model.strongest, let d = model.strongestDistance {
                    VStack(alignment: .trailing) {
                        Text("Strongest \(s, specifier: "%.0f") dBm")
                        Text("\(d, specifier: "%.1f") m away").foregroundStyle(.secondary)
                    }
                    .font(.subheadline).monospacedDigit()
                }
            }
            Text(model.status).font(.subheadline)
            if let e = model.estimate {
                Text("\(model.direction). Likely within \(e.radius, specifier: "%.1f") m of the cross.")
                    .font(.subheadline)
            } else if model.cellCount > 0 {
                Text("Walk around the room to narrow it down.").font(.subheadline).foregroundStyle(.secondary)
            }
            LinearGradient(colors: Self.legend, startPoint: .leading, endPoint: .trailing)
                .frame(height: 8).clipShape(Capsule())
            HStack {
                Text("\(model.range.lowerBound, specifier: "%.0f") weak")
                Spacer()
                Text("strong \(model.range.upperBound, specifier: "%.0f")")
            }
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding()
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 18))
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button(model.recording ? "Pause" : "Resume") { model.recording.toggle() }
            Button("Export") { export = model.exportCSV().map(ExportFile.init) }
                .disabled(model.cellCount == 0)
            Button("Clear", role: .destructive) { confirmClear = true }
                .disabled(model.cellCount == 0)
        }
        .buttonStyle(.bordered).controlSize(.large)
        .padding(10)
        .background(.black.opacity(0.55), in: Capsule())
    }
}

struct ExportFile: Identifiable {
    let url: URL
    var id: URL { url }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}
