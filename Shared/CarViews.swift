import SwiftUI

extension CarStatus {
    var percentText: String { batteryPercent.map { "\(Int($0.rounded()))%" } ?? "—" }
    var rangeText: String? { rangeMiles.map { "\(rangeIsEstimate == true ? "~" : "")\(Int($0.rounded())) mi" } }

    /// "3.4 mi/kWh", or nil until there are enough miles since the last charge.
    var efficiencyText: String? {
        kwhPerMile.flatMap { $0 > 0 ? String(format: "%.1f mi/kWh", 1 / $0) : nil }
    }

    /// "since charge at 96%", or "since Dec 4 at 46%" when counting restarted without a charge.
    private var sinceText: String {
        let at = startPercent.map { " at \(Int($0.rounded()))%" } ?? ""
        if let date = countingSince {
            return "since \(date.formatted(.dateTime.month(.abbreviated).day()))\(at)"
        }
        return "since charge\(at)"
    }

    var sinceChargeText: String? {
        guard let miles = milesSinceCharge else { return nil }
        let m = Int(miles.rounded())
        if let e = efficiencyText { return "\(e) over \(m) mi \(sinceText)" }
        if odometerMiles != nil && isCharging != true && m < Int(Efficiency.minimumMiles) {
            return "mi/kWh shows after \(Int(Efficiency.minimumMiles)) mi \(sinceText) (\(m) so far)"
        }
        return nil
    }

    var stateText: String {
        if isCharging == true {
            if let m = chargeMinutesLeft { return "Charging · \(m / 60)h \(m % 60)m left" }
            return "Charging"
        }
        if isPluggedIn == true { return "Plugged in" }
        return "Not plugged in"
    }

    var stateIcon: String {
        if isCharging == true { return "bolt.fill" }
        if isPluggedIn == true { return "powerplug.fill" }
        return "car.fill"
    }

    var batteryColor: Color {
        guard let p = batteryPercent else { return .secondary }
        if p < 20 { return .red }
        if p < 40 { return .orange }
        return .green
    }
}

/// A horizontal battery bar with the percentage inside.
struct BatteryBar: View {
    let car: CarStatus
    var height: CGFloat = 22

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: height / 3)
                    .fill(.quaternary)
                RoundedRectangle(cornerRadius: height / 3)
                    .fill(car.batteryColor.gradient)
                    .frame(width: geo.size.width * CGFloat(min(max((car.batteryPercent ?? 0) / 100, 0), 1)))
            }
        }
        .frame(height: height)
    }
}
