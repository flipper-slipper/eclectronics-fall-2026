import CoreLocation
import Foundation

struct Report: Decodable, Hashable {
    let t: Double
    let lat: Double
    let lon: Double
    let acc: Int
    let key: Int

    var date: Date { Date(timeIntervalSince1970: t) }
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}

struct Item: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let emoji: String
    let image: String?
    let reports: [Report]

    var latest: Report? { reports.last }
}

struct StateResponse: Decodable {
    let items: [Item]
    let fetched_at: Double?
    let error: String?
}

struct BeaconsResponse: Decodable {
    struct Entry: Decodable { let id: String; let tails: [String] }
    let items: [Entry]
}

struct NearbyInfo: Equatable {
    let rssi: Int
    let seen: Date
}

enum Fmt {
    static func ago(_ date: Date, now: Date = .now) -> String {
        let s = now.timeIntervalSince(date)
        if s < 60 { return "Now" }
        let m = Int(s / 60)
        if m < 60 { return "\(m) min ago" }
        let h = m / 60
        if h < 24 { return "\(h) hr ago" }
        return "\(h / 24) d ago"
    }

    static func when(_ date: Date) -> String {
        let cal = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(date) { return "Today at \(time)" }
        if cal.isDateInYesterday(date) { return "Yesterday at \(time)" }
        return "\(date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) at \(time)"
    }

    static func distance(_ meters: CLLocationDistance) -> String {
        let f = MeasurementFormatter()
        f.unitOptions = .naturalScale
        f.numberFormatter.maximumFractionDigits = meters < 1000 ? 0 : 1
        return f.string(from: Measurement(value: meters, unit: UnitLength.meters))
    }
}

extension Data {
    init?(hex: String) {
        var d = Data(capacity: hex.count / 2)
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            guard let b = UInt8(hex[i..<j], radix: 16) else { return nil }
            d.append(b)
            i = j
        }
        self = d
    }
}
