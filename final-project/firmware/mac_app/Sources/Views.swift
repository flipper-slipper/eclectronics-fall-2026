import MapKit
import SwiftUI

@main
struct HaystackApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = Store()

    var body: some Scene {
        Window("Haystack", id: "main") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 860, minHeight: 560)
                .onAppear {
                    delegate.store = store
                    store.start()
                }
        }
        .defaultSize(width: 1180, height: 760)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Refresh") { Task { await store.refresh(force: true) } }
                    .keyboardShortcut("r")
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var store: Store?
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { store?.stop() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    @State private var selection: String?
    @State private var camera: MapCameraPosition = .automatic
    @State private var showHistory = false

    private var selected: Item? { store.items.first { $0.id == selection } }

    var body: some View {
        NavigationSplitView {
            Sidebar(selection: $selection)
                .navigationSplitViewColumnWidth(min: 250, ideal: 290, max: 360)
        } detail: {
            ZStack(alignment: .bottomLeading) {
                MapPane(selection: $selection, camera: $camera, showHistory: showHistory)
                if let item = selected {
                    ItemCard(item: item, showHistory: $showHistory, center: { focus(item, zoom: true) })
                        .padding(16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .overlay(alignment: .top) {
                if let e = store.error {
                    Label(e, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 10)
                }
            }
            .animation(.snappy, value: selection)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await store.refresh(force: true) }
                } label: {
                    if store.loading { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                }
                .help("Refresh locations (⌘R)")
            }
        }
        .onChange(of: selection) { _, _ in
            showHistory = false
            if let item = selected { focus(item, zoom: true) }
        }
    }

    private func focus(_ item: Item, zoom: Bool) {
        guard let r = store.shown(item) else { return }
        withAnimation(.easeInOut(duration: 0.6)) {
            camera = .region(MKCoordinateRegion(center: r.coordinate, latitudinalMeters: 450, longitudinalMeters: 450))
        }
    }
}

// MARK: sidebar

struct Sidebar: View {
    @EnvironmentObject var store: Store
    @Binding var selection: String?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { ctx in
            List(selection: $selection) {
                Section {
                    ForEach(store.items) { item in
                        ItemRow(item: item, now: ctx.date).tag(item.id)
                    }
                } header: {
                    Text("Items").font(.title2.bold()).foregroundStyle(.primary).padding(.bottom, 4)
                }
                .collapsible(false)
            }
            .listStyle(.sidebar)
            .overlay {
                if store.items.isEmpty {
                    if store.loading { ProgressView() } else {
                        ContentUnavailableView("No Items", systemImage: "tag", description: Text("Add items in findmy_ui/items.json."))
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 6) {
                    Image(systemName: store.bluetoothOn ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                    Text(store.updatedAt.map { "Updated \(Fmt.ago($0, now: ctx.date).lowercased())" } ?? "Not updated yet")
                }
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
        }
    }
}

struct Avatar: View {
    let emoji: String
    var image: NSImage? = nil
    var size: CGFloat = 38
    var body: some View {
        if let image {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                .padding(size * 0.1)
                .frame(width: size, height: size)
                .background(Circle().fill(Color(white: 0.93)))
        } else {
            Text(emoji)
                .font(.system(size: size * 0.55))
                .frame(width: size, height: size)
                .background(Circle().fill(.quaternary))
        }
    }
}

struct ItemRow: View {
    @EnvironmentObject var store: Store
    let item: Item
    let now: Date

    var body: some View {
        HStack(spacing: 10) {
            Avatar(emoji: item.emoji, image: store.images[item.id])
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.headline)
                subtitle.font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                if store.isNearby(item.id, now: now) != nil {
                    Text("Now")
                } else if let r = item.latest {
                    Text(Fmt.ago(r.date, now: now))
                    if let d = store.distance(to: r) { Text(d) }
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var subtitle: some View {
        if store.isNearby(item.id, now: now) != nil {
            Label { Text("Nearby") } icon: { Circle().fill(.green).frame(width: 7, height: 7) }
                .labelStyle(.titleAndIcon)
        } else if let r = item.latest {
            Text(store.place(for: r) ?? String(format: "%.4f, %.4f", r.lat, r.lon))
        } else {
            Text("No location found")
        }
    }
}

// MARK: map

struct MapPane: View {
    @EnvironmentObject var store: Store
    @Binding var selection: String?
    @Binding var camera: MapCameraPosition
    let showHistory: Bool

    var body: some View {
        Map(position: $camera, selection: $selection) {
            UserAnnotation()
            ForEach(store.items) { item in
                if let r = store.shown(item) {
                    if selection == item.id {
                        MapCircle(center: r.coordinate, radius: CLLocationDistance(r.acc))
                            .foregroundStyle(.blue.opacity(0.12))
                            .stroke(.blue.opacity(0.45), lineWidth: 1)
                        if showHistory, item.reports.count > 1 {
                            MapPolyline(coordinates: item.reports.map(\.coordinate))
                                .stroke(.blue.opacity(0.6), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                            ForEach(item.reports.dropLast(), id: \.self) { p in
                                Annotation("", coordinate: p.coordinate, anchor: .center) {
                                    Circle().fill(.blue).frame(width: 9, height: 9)
                                        .overlay(Circle().stroke(.white, lineWidth: 2))
                                        .help(Fmt.when(p.date))
                                }
                            }
                        }
                    }
                    Annotation(item.name, coordinate: r.coordinate, anchor: .bottom) {
                        Pin(emoji: item.emoji, image: store.images[item.id], selected: selection == item.id, stale: Date.now.timeIntervalSince(r.date) > 6 * 3600)
                    }
                    .tag(item.id)
                    .annotationTitles(.hidden)
                }
            }
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .including([.university, .library, .cafe, .restaurant, .park, .parking, .publicTransport])))
        .mapControls {
            MapUserLocationButton()
            MapCompass()
            MapPitchToggle()
            MapZoomStepper()
            MapScaleView()
        }
    }
}

struct Pin: View {
    let emoji: String
    let image: NSImage?
    let selected: Bool
    let stale: Bool

    var body: some View {
        VStack(spacing: -5) {
            ZStack {
                Circle().fill(.white).frame(width: 46, height: 46)
                    .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
                Avatar(emoji: emoji, image: image, size: 40).saturation(stale ? 0.3 : 1)
            }
            Triangle().fill(.white).frame(width: 14, height: 9)
                .shadow(color: .black.opacity(0.15), radius: 1, y: 1)
        }
        .scaleEffect(selected ? 1.15 : 1, anchor: .bottom)
        .animation(.spring(duration: 0.3), value: selected)
    }
}

struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: .init(x: r.minX, y: r.minY))
            p.addLine(to: .init(x: r.maxX, y: r.minY))
            p.addLine(to: .init(x: r.midX, y: r.maxY))
            p.closeSubpath()
        }
    }
}

// MARK: item card

struct ItemCard: View {
    @EnvironmentObject var store: Store
    let item: Item
    @Binding var showHistory: Bool
    let center: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { ctx in
            let nearby = store.isNearby(item.id, now: ctx.date)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Avatar(emoji: item.emoji, image: store.images[item.id], size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).font(.title2.bold())
                        if let nearby {
                            Label("Nearby · \(nearby.rssi) dBm", systemImage: "circle.fill")
                                .labelStyle(NearbyLabel())
                                .font(.subheadline.weight(.semibold)).foregroundStyle(.green)
                        } else if let r = item.latest {
                            Text(store.place(for: r) ?? "Location found").font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            Text("No location found").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }

                if let r = store.shown(item, now: ctx.date) {
                    VStack(spacing: 0) {
                        InfoRow("Last seen", r.key < 0 ? "Now · with you"
                                : "\(Fmt.when(r.date)) · \(Fmt.ago(r.date, now: ctx.date))")
                        Divider()
                        InfoRow("Accuracy", "± \(r.acc) m")
                        if r.key >= 0, let d = store.distance(to: r) { Divider(); InfoRow("Distance", d) }
                        Divider()
                        InfoRow("Reports", "\(item.reports.count) in 7 days")
                    }
                    .padding(.horizontal, 12)
                    .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))

                    HStack(spacing: 8) {
                        Button {
                            NSWorkspace.shared.open(URL(string: "maps://?daddr=\(r.lat),\(r.lon)&q=\(item.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")")!)
                        } label: { Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent)
                        Toggle(isOn: $showHistory) {
                            Label("History", systemImage: "clock.arrow.circlepath").frame(maxWidth: .infinity)
                        }
                        .toggleStyle(.button)
                        .disabled(item.reports.count < 2)
                        Button(action: center) { Label("Center", systemImage: "scope").frame(maxWidth: .infinity) }
                    }
                    .controlSize(.large)
                } else {
                    Text("An iPhone has to pass by and upload its location before it appears here.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .frame(width: 360)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
        }
    }
}

struct NearbyLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) { configuration.icon.font(.system(size: 7)); configuration.title }
    }
}

struct InfoRow: View {
    let k: String, v: String
    init(_ k: String, _ v: String) { self.k = k; self.v = v }
    var body: some View {
        HStack {
            Text(k).foregroundStyle(.secondary)
            Spacer()
            Text(v).multilineTextAlignment(.trailing)
        }
        .font(.callout)
        .padding(.vertical, 8)
    }
}
