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
    @State private var markResult: String?
    @AppStorage("showHeat") private var showHeat = true
    @AppStorage("showScale") private var showScale = false

    var body: some View {
        ZStack {
            HeatView(model: model, showHeat: showHeat).ignoresSafeArea()
            /* Keeps the text readable over a bright scene. */
            LinearGradient(colors: [.black.opacity(0.45), .clear, .clear, .black.opacity(0.55)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea().allowsHitTesting(false)
            VStack(spacing: 14) {
                HStack {
                    FoxLabel(state: model.state).glass(Capsule())
                    Spacer()
                    menu
                }
                Spacer()
                if showScale { scale }
                FindPanel(state: model.state).glass(RoundedRectangle(cornerRadius: 34, style: .continuous))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .sensoryFeedback(.impact(weight: .light), trigger: model.state.onTarget) { _, now in now }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onChange(of: phase) { _, now in
            if now == .active { model.link.start() } else if now == .background { model.link.stop() }
        }
        .confirmationDialog("Start over?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Start a new scan", role: .destructive) { model.startOver() }
        } message: {
            Text("This clears the map. The old scan stays saved on the phone.")
        }
        .alert("Router position", isPresented: .init(get: { markResult != nil }, set: { if !$0 { markResult = nil } })) {
            Button("OK") {}
        } message: {
            Text(markResult ?? "")
        }
        .sheet(item: $export) { ShareSheet(url: $0.url) }
    }

    private var menu: some View {
        Menu {
            Toggle("Heat view", systemImage: "flame", isOn: $showHeat)
            Toggle("Color scale", systemImage: "paintpalette", isOn: $showScale)
            Divider()
            Button("I'm at the router", systemImage: "mappin.and.ellipse") { markResult = model.markRouter() }
            Divider()
            Button(model.recording ? "Pause" : "Resume", systemImage: model.recording ? "pause" : "play") {
                model.recording.toggle()
            }
            Button("Export readings", systemImage: "square.and.arrow.up") {
                export = model.exportCSV().map(ExportFile.init)
            }
            .disabled(model.cellCount == 0)
            Button("Start over", systemImage: "arrow.counterclockwise", role: .destructive) { confirmClear = true }
                .disabled(model.cellCount == 0)
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 18, weight: .bold))
                .frame(width: 44, height: 44).contentShape(Circle())
        }
        .tint(.white)
        .glass(Circle())
        .accessibilityLabel("Options")
    }

    private static let legend = Palette.stops.map {
        Color(red: Double($0.x), green: Double($0.y), blue: Double($0.z))
    }

    private var scale: some View {
        HStack(spacing: 10) {
            Text("\(model.range.lowerBound, specifier: "%.0f")")
            LinearGradient(colors: Self.legend, startPoint: .leading, endPoint: .trailing)
                .frame(height: 6).clipShape(Capsule())
            Text("\(model.range.upperBound, specifier: "%.0f") dBm")
        }
        .font(.system(size: 13, weight: .medium, design: .rounded)).monospacedDigit()
        .padding(.horizontal, 18).frame(height: 36)
        .glass(Capsule())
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
