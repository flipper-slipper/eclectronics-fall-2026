import AppKit
import CoreBluetooth
import CoreLocation
import Foundation
import MapKit

/// Talks to the local decrypt server (findmy_ui/server.py), which holds the private keys.
/// Starts that server itself if it isn't running, and stops it again on quit.
@MainActor
final class Store: NSObject, ObservableObject {
    @Published var items: [Item] = []
    @Published var updatedAt: Date?
    @Published var error: String?
    @Published var loading = false
    @Published var nearby: [String: NearbyInfo] = [:]
    @Published var places: [String: String] = [:]   // "lat,lon" -> place name
    @Published var myLocation: CLLocation?
    @Published var bluetoothOn = false
    @Published var images: [String: NSImage] = [:]

    static let port = 8090
    private let base = URL(string: "http://127.0.0.1:\(Store.port)")!
    private var server: Process?
    private var timer: Timer?
    private var central: CBCentralManager?
    private var tails: [Data: String] = [:]
    private let locator = CLLocationManager()

    /// Folder holding .venv, fetch_locations.py and findmy_ui/ (change with: defaults write local.haystack.app projectDir <path>)
    var projectDir: URL {
        if let p = UserDefaults.standard.string(forKey: "projectDir") { return URL(fileURLWithPath: (p as NSString).expandingTildeInPath) }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads/wallet-tracker")
    }

    func start() {
        locator.delegate = self
        locator.requestWhenInUseAuthorization()
        locator.startUpdatingLocation()
        Task {
            await ensureServer()
            await loadBeacons()
            await refresh()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { await self?.refresh() }
        }
    }

    func stop() {
        server?.terminate()
        server = nil
    }

    // MARK: server

    private func serverUp() async -> Bool {
        var req = URLRequest(url: base.appending(path: "api/beacons"))
        req.timeoutInterval = 2
        return (try? await URLSession.shared.data(for: req)) != nil
    }

    private func ensureServer() async {
        if await serverUp() { return }
        if server?.isRunning == true { await waitForServer(); return }
        let py = projectDir.appending(path: ".venv/bin/python")
        let script = projectDir.appending(path: "findmy_ui/server.py")
        guard FileManager.default.isExecutableFile(atPath: py.path), FileManager.default.fileExists(atPath: script.path) else {
            error = "Can't find \(script.path). Set the folder with: defaults write local.haystack.app projectDir <path>"
            return
        }
        let logDir = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/Haystack")
        try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        let log = logDir.appending(path: "server.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let p = Process()
        p.executableURL = py
        p.arguments = ["-u", script.path, "--no-ble", "--port", String(Store.port)]
        p.currentDirectoryURL = projectDir
        if let h = try? FileHandle(forWritingTo: log) { p.standardOutput = h; p.standardError = h }
        do { try p.run() } catch {
            self.error = "Couldn't start the decrypt server: \(error.localizedDescription)"
            return
        }
        server = p
        await waitForServer()
    }

    private func waitForServer() async {
        for _ in 0..<120 {
            if await serverUp() { return }
            try? await Task.sleep(for: .milliseconds(500))
        }
        error = "The decrypt server didn't start. See ~/Library/Logs/Haystack/server.log"
    }

    // MARK: data

    func refresh(force: Bool = false) async {
        loading = true
        defer { loading = false }
        var comps = URLComponents(url: base.appending(path: "api/state"), resolvingAgainstBaseURL: false)!
        if force { comps.queryItems = [.init(name: "force", value: "1")] }
        var req = URLRequest(url: comps.url!)
        req.timeoutInterval = 150
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let s = try JSONDecoder().decode(StateResponse.self, from: data)
            items = s.items
            error = s.error
            updatedAt = s.fetched_at.map { Date(timeIntervalSince1970: $0) }
            for it in items {
                if images[it.id] == nil, let path = it.image { await loadImage(it.id, path) }
                if let r = it.latest { await lookupPlace(r) }
            }
        } catch {
            if !(await serverUp()) {
                self.error = "Starting the decrypt server…"
                await ensureServer()
                if await serverUp() { await refresh(force: force); return }
            }
            self.error = "Can't reach the decrypt server on port \(Store.port)."
        }
        if tails.isEmpty { await loadBeacons() }
    }

    private func loadBeacons() async {
        guard let (data, _) = try? await URLSession.shared.data(from: base.appending(path: "api/beacons")),
              let b = try? JSONDecoder().decode(BeaconsResponse.self, from: data) else { return }
        var t: [Data: String] = [:]
        for e in b.items { for h in e.tails { if let d = Data(hex: h) { t[d] = e.id } } }
        tails = t
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) }
    }

    private func loadImage(_ id: String, _ path: String) async {
        guard let url = URL(string: path, relativeTo: base),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let img = NSImage(data: data) else { return }
        images[id] = img
    }

    static func placeKey(_ r: Report) -> String { String(format: "%.4f,%.4f", r.lat, r.lon) }

    private func lookupPlace(_ r: Report) async {
        let key = Store.placeKey(r)
        guard places[key] == nil,
              let req = MKReverseGeocodingRequest(location: CLLocation(latitude: r.lat, longitude: r.lon)),
              let item = try? await req.mapItems.first else { return }
        let name = item.name ?? item.address?.shortAddress
        if let name { places[key] = name }
    }

    func place(for r: Report) -> String? { places[Store.placeKey(r)] }

    /// Where to show an item: with you (your location, now) while it's heard over Bluetooth, else its newest report.
    func shown(_ item: Item, now: Date = .now) -> Report? {
        if let n = isNearby(item.id, now: now), let me = myLocation {
            return Report(t: n.seen.timeIntervalSince1970, lat: me.coordinate.latitude, lon: me.coordinate.longitude,
                          acc: max(5, Int(me.horizontalAccuracy)), key: -1)
        }
        return item.latest
    }

    func isNearby(_ id: String, now: Date = .now) -> NearbyInfo? {
        guard let n = nearby[id], now.timeIntervalSince(n.seen) < 60 else { return nil }
        return n
    }

    func distance(to r: Report) -> String? {
        guard let me = myLocation else { return nil }
        return Fmt.distance(me.distance(from: CLLocation(latitude: r.lat, longitude: r.lon)))
    }
}

// MARK: Bluetooth "Nearby"

extension Store: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            bluetoothOn = central.state == .poweredOn
            if central.state == .poweredOn {
                central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        // Find My advert: 4C 00 | 12 19 | status | key[6..27] (22 bytes) | key[0]>>6 | hint
        guard let md = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data, md.count >= 27 else { return }
        let b = [UInt8](md)
        guard b[0] == 0x4C, b[1] == 0x00, b[2] == 0x12, b[3] == 0x19 else { return }
        let tail = Data(b[5..<27])
        let rssi = RSSI.intValue
        MainActor.assumeIsolated {
            if let id = tails[tail] { nearby[id] = NearbyInfo(rssi: rssi, seen: .now) }
        }
    }
}

// MARK: my location (for distance)

extension Store: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let loc = locations.last
        MainActor.assumeIsolated { myLocation = loc }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
