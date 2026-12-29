import SwiftUI

/// What the panel at the bottom shows. Plain values, so the design can be
/// drawn and checked without a phone.
struct FindState: Equatable {
    enum Stage: Equatable {
        case problem(title: String, detail: String)
        case searching
        /// rise: how far above the phone it is, in meters.
        case found(meters: Double, degrees: Double, radius: Double, rise: Double = 0)
        case nearby(radius: Double)
    }

    var stage: Stage = .searching
    var dbm: Double?
    var paused = false

    /// Close enough to straight ahead, given how large the circle is.
    var onTarget: Bool {
        guard case let .found(meters, degrees, radius, _) = stage else { return false }
        let slack = max(15, atan2(radius, meters) * 180 / .pi * 0.6)
        return abs(remainder(degrees, 360)) < min(slack, 35)
    }

    /// 0 to 1 for the signal icon: -90 dBm is empty and -40 dBm is full.
    var strength: Double { min(max(((dbm ?? -90) + 90) / 50, 0), 1) }
}

struct FindPanel: View {
    let state: FindState
    static let accent = Color(red: 0.36, green: 0.92, blue: 0.78)

    var body: some View {
        HStack(spacing: 18) {
            dial
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: isDistance ? 40 : 24, weight: .semibold, design: .rounded))
                    .contentTransition(.numericText())
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                Text(subtitle)
                    .font(.system(size: isDistance ? 20 : 16, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .animation(.smooth(duration: 0.35), value: state.stage)
        .accessibilityElement(children: .combine)
    }

    private var isDistance: Bool {
        if case .found = state.stage { return true }
        return false
    }

    private var title: String {
        switch state.stage {
        case .problem(let title, _): return title
        case .searching: return state.paused ? "Paused" : "Walk around"
        case .found(let meters, _, _, _): return "\(max(1, Int(meters.rounded()))) m"
        case .nearby: return "Nearby"
        }
    }

    private var subtitle: String {
        switch state.stage {
        case .problem(_, let detail): return detail
        case .searching:
            return state.paused ? "Resume to keep mapping." : "Cover more of the room to find your router."
        case .found(_, let degrees, _, let rise):
            /* About a floor's height, or it is not worth mentioning. */
            let level = rise < -1.8 ? ", below you" : rise > 1.8 ? ", above you" : ""
            if state.onTarget { return "ahead" + level }
            let d = remainder(degrees, 360)
            return (abs(d) > 135 ? "behind you" : d > 0 ? "to your right" : "to your left") + level
        case .nearby(let radius):
            return "Look around you, within about \(max(1, Int(radius.rounded(.up)))) m."
        }
    }

    private var dial: some View {
        ZStack {
            Circle().fill(state.onTarget || isNearby ? Self.accent : .white.opacity(0.14))
            switch state.stage {
            case .problem:
                Image(systemName: "exclamationmark").font(.system(size: 30, weight: .bold))
            case .searching:
                Image(systemName: state.paused ? "pause.fill" : "figure.walk").font(.system(size: 30, weight: .semibold))
            case .found(_, let degrees, _, _):
                Image(systemName: "arrow.up").font(.system(size: 38, weight: .bold))
                    .foregroundStyle(state.onTarget ? .black : .white)
                    .rotationEffect(.degrees(degrees))
            case .nearby:
                Image(systemName: "wifi.router.fill").font(.system(size: 28, weight: .semibold)).foregroundStyle(.black)
            }
        }
        .frame(width: 76, height: 76)
    }

    private var isNearby: Bool {
        if case .nearby = state.stage { return true }
        return false
    }
}

/// The small label at the top: what is being looked for, and its signal.
struct FoxLabel: View {
    let state: FindState

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi", variableValue: state.strength)
                .foregroundStyle(FindPanel.accent)
            Text("My router")
            if let dbm = state.dbm {
                Text("\(Int(dbm.rounded())) dBm").foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .font(.system(size: 17, weight: .semibold, design: .rounded))
        .padding(.horizontal, 18)
        .frame(height: 44)
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// Apple's glass where the system has it, and a blur elsewhere.
    @ViewBuilder func glass<S: Shape>(_ shape: S) -> some View {
        if #available(iOS 26, macOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }
}
