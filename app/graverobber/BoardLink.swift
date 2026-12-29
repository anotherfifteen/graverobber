import Foundation
import QuartzCore

/// Polls the ESP32-S3 over the USB cable.
@MainActor
final class BoardLink {
    /// Called with each new reading and the time it was measured, on the
    /// same clock as ARKit frames.
    var onReading: ((Reading, TimeInterval) -> Void)?
    var onStatus: ((Reading?) -> Void)?

    private let base = URL(string: "http://192.168.77.1")!
    private let session: URLSession
    private var task: Task<Void, Never>?
    private var lastSeq: Int?

    init() {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 1.5
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: c)
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            var fails = 0
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    try await self.poll()
                    fails = 0
                } catch {
                    fails += 1
                    if fails >= 3 { self.onStatus?(nil) }
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func poll() async throws {
        let sent = CACurrentMediaTime()
        let (data, _) = try await session.data(from: base.appending(path: "rssi"))
        let got = CACurrentMediaTime()
        let r = try JSONDecoder().decode(Reading.self, from: data)
        onStatus?(r)
        guard r.mean_dbm != nil, let age = r.age_ms, r.seq != lastSeq else { return }
        lastSeq = r.seq
        /* age_ms counts from the end of a 100 ms window, so its middle is
           50 ms earlier. The reply left the board about half a trip ago. */
        let measured = got - (got - sent) / 2 - Double(age) / 1000 - 0.05
        onReading?(r, measured)
    }
}
