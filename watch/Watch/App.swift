import CoreMotion
import SwiftUI
import WatchKit

/// Sends how far the wrist turned to receiver.py. One request is in flight at a
/// time and motion adds up while it travels, so a slow link never builds a queue.
final class Wrist: NSObject, ObservableObject, WKExtendedRuntimeSessionDelegate {
    @Published var running = false
    @Published var status = "Stopped"

    private let motion = CMMotionManager()
    private var session: WKExtendedRuntimeSession?
    private var url: URL?
    private var dx = 0.0, dy = 0.0  // degrees not yet sent
    private var click = false
    private var busy = false
    private var last: TimeInterval = 0
    private var roundTrip = 0.0

    func start(_ host: String) {
        guard motion.isDeviceMotionAvailable else { status = "No motion sensor"; return }
        guard let url = URL(string: "http://\(host):5006/") else { status = "Bad address"; return }
        self.url = url
        running = true
        status = "Connecting"
        last = 0
        session = WKExtendedRuntimeSession()  // keeps going if the screen dims
        session?.delegate = self
        session?.start()
        motion.deviceMotionUpdateInterval = 1.0 / 50
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            if let data = data { self?.moved(data) }
        }
    }

    func stop() {
        running = false
        motion.stopDeviceMotionUpdates()
        session?.invalidate()
        session = nil
        status = "Stopped"
    }

    func press() {
        click = true
        WKInterfaceDevice.current().play(.click)
        send()
    }

    private func moved(_ data: CMDeviceMotion) {
        let dt = last > 0 ? min(data.timestamp - last, 0.1) : 0
        last = data.timestamp
        let w = data.rotationRate, g = data.gravity
        // Turning about "up" is left and right, whichever way the wrist is rolled.
        let turn = w.x * g.x + w.y * g.y + w.z * g.z
        // The forearm lies along the watch's x axis; up and down turns about the
        // axis across it, which is gravity x forearm.
        let across = (y: g.z, z: -g.y)
        let length = max((across.y * across.y + across.z * across.z).squareRoot(), 0.2)
        let tip = (w.y * across.y + w.z * across.z) / length
        let degrees = 180 / Double.pi
        if abs(turn) > 0.04 { dx += turn * dt * degrees }  // ignore a resting hand's noise
        if abs(tip) > 0.04 { dy -= tip * dt * degrees }
        send()
    }

    private func send() {
        guard running, !busy, let url = url, click || abs(dx) + abs(dy) > 0.05 || status == "Connecting"
        else { return }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = "POST"
        request.httpBody = try? JSONSerialization.data(
            withJSONObject: ["dx": dx, "dy": dy, "click": click, "rtt": roundTrip])
        dx = 0
        dy = 0
        click = false
        busy = true
        let sent = Date()
        URLSession.shared.dataTask(with: request) { [weak self] _, response, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.busy = false
                self.roundTrip = Date().timeIntervalSince(sent) * 1000
                if !self.running { return }
                if let error = error {
                    self.status = error.localizedDescription
                } else {
                    self.status = String(format: "Delay %.0f ms", self.roundTrip)
                }
            }
        }.resume()
    }

    func extendedRuntimeSessionDidStart(_ session: WKExtendedRuntimeSession) {}
    func extendedRuntimeSessionWillExpire(_ session: WKExtendedRuntimeSession) {}
    func extendedRuntimeSession(_ session: WKExtendedRuntimeSession,
                                didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason,
                                error: Error?) {}
}

@main
struct WatchApp: App {
    @StateObject private var wrist = Wrist()
    @AppStorage("host") private var host = "192.168.1."

    var body: some Scene {
        WindowGroup {
            ScrollView {
                VStack(spacing: 8) {
                    Button("Click") { wrist.press() }.disabled(!wrist.running)
                    Button(wrist.running ? "Stop" : "Start") {
                        if wrist.running { wrist.stop() } else { wrist.start(host) }
                    }
                    Text(wrist.status).font(.footnote)
                    TextField("PC address", text: $host)
                }
            }
        }
    }
}
