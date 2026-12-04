import Foundation

/// Works out average miles per kWh since the last charge.
///
/// Neither Kia nor ABRP reports this directly, so every fetch is compared with
/// an "anchor": the odometer and battery level saved the last time the car was
/// seen charging (or its battery level went up). Energy used is the drop in
/// battery level times the battery's usable capacity — or, for the ID.4, the
/// drop in ABRP's reported energy (kWh) when it sends that. It includes
/// everything the car spent, climate and overnight drain too, like the car's
/// own "since charge" figure.
enum Efficiency {
    struct Anchor: Codable {
        var odometerMiles: Double
        var batteryPercent: Double
        var energyKWh: Double?
        var date: Date
        /// False when the app had to restart counting without seeing a charge
        /// (see `maximumMilesPerKWh`). Missing means true, for older anchors.
        var fromCharge: Bool?
    }

    /// Battery levels are whole percents, so wait for enough miles that one
    /// percent doesn't swing the average much.
    static let minimumMiles = 10.0

    /// Neither car can really beat this. A higher figure means a charge
    /// happened that the app never saw (e.g. charged back up to about where
    /// it started between refreshes), so the miles span more than one charge.
    static let maximumMilesPerKWh = 5.5
    /// Only trust that check once there are enough miles to be sure.
    static let missedChargeCheckMiles = 30.0

    static let defaultID4Capacity = 77.0   // 2021 ID.4 Pro S usable
    static let defaultEV3Capacity = 81.4   // EV3 long-range pack

    static func capacity(for anchorKey: String) -> Double {
        let isID4 = anchorKey == Keys.id4Anchor
        let stored = Keychain.string(isID4 ? Keys.id4CapacityKWh : Keys.ev3CapacityKWh).flatMap(Double.init)
        return stored ?? (isID4 ? defaultID4Capacity : defaultEV3Capacity)
    }

    /// Last reading seen, so a charge between fetches can still be caught.
    struct LastSeen: Codable {
        var batteryPercent: Double
        var odometerMiles: Double
    }

    static func apply(to car: inout CarStatus, anchorKey: String) {
        guard let odometer = car.odometerMiles, let percent = car.batteryPercent else { return }
        let current = Anchor(odometerMiles: odometer, batteryPercent: percent, energyKWh: car.energyKWh, date: .now)
        let lastSeenKey = anchorKey + ".lastSeen"
        let lastSeen = Keychain.codable(LastSeen.self, lastSeenKey)
        Keychain.set(codable: LastSeen(batteryPercent: percent, odometerMiles: odometer), for: lastSeenKey)

        // Widgets refresh on iOS's schedule, not ours, so the app often never
        // sees the car mid-charge. Being plugged in (which lasts until someone
        // unplugs) or any rise since the last reading also counts as a charge.
        let chargedSinceLastLook = car.isCharging == true
            || car.isPluggedIn == true
            || (lastSeen.map { percent > $0.batteryPercent } ?? false)

        guard let anchor = Keychain.codable(Anchor.self, anchorKey),
              !chargedSinceLastLook,
              percent <= anchor.batteryPercent,          // went up → it charged since
              odometer >= anchor.odometerMiles else {
            Keychain.set(codable: current, for: anchorKey)
            car.milesSinceCharge = 0
            return
        }

        let miles = odometer - anchor.odometerMiles
        car.milesSinceCharge = miles
        car.startPercent = anchor.batteryPercent
        car.countingSince = anchor.fromCharge == false ? anchor.date : nil
        guard miles >= minimumMiles else { return }

        let used: Double
        if let then = anchor.energyKWh, let now = car.energyKWh, then > now {
            used = then - now
        } else {
            used = (anchor.batteryPercent - percent) / 100 * capacity(for: anchorKey)
        }
        guard used > 0 else { return }

        if miles >= missedChargeCheckMiles, miles / used > maximumMilesPerKWh {
            // Too good to be true: start counting again from here.
            var restart = current
            restart.fromCharge = false
            Keychain.set(codable: restart, for: anchorKey)
            car.milesSinceCharge = 0
            car.startPercent = percent
            car.countingSince = restart.date
            return
        }
        car.kwhPerMile = used / miles
    }

    /// What the calculation is counting from, for Diagnostics.
    static func diagnostics() -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        func describe(_ name: String, _ key: String, _ car: CarStatus?) -> String {
            var lines = ["\(name)"]
            if let a = Keychain.codable(Anchor.self, key) {
                lines.append("  start: \(f.string(from: a.date))\(a.fromCharge == false ? " (restarted, not a charge)" : "")")
                lines.append("  start odometer: \(String(format: "%.1f", a.odometerMiles)) mi")
                lines.append("  start battery: \(a.batteryPercent)%" + (a.energyKWh.map { String(format: ", %.2f kWh", $0) } ?? ""))
            } else {
                lines.append("  no start saved yet")
            }
            if let s = Keychain.codable(LastSeen.self, key + ".lastSeen") {
                lines.append("  last seen: \(s.batteryPercent)% at \(String(format: "%.1f", s.odometerMiles)) mi")
            }
            if let car {
                lines.append("  now: \(car.batteryPercent.map { "\($0)%" } ?? "?")"
                             + (car.energyKWh.map { String(format: ", %.2f kWh", $0) } ?? "")
                             + (car.odometerMiles.map { String(format: " at %.1f mi", $0) } ?? ""))
                if let k = car.kwhPerMile { lines.append(String(format: "  result: %.2f mi/kWh (%.3f kWh/mi)", 1 / k, k)) }
            }
            lines.append("  usable capacity used: \(capacity(for: key)) kWh")
            return lines.joined(separator: "\n")
        }
        let snap = Snapshot.cached
        return describe("ID.4", Keys.id4Anchor, snap?.id4) + "\n\n" + describe("EV3", Keys.ev3Anchor, snap?.ev3)
    }

    /// Manual correction: "it was at `percent` when last charged, `milesAgo` miles back."
    /// Returns false when there's no odometer reading yet to count back from.
    @discardableResult
    static func setLastCharge(percent: Double, milesAgo: Double, currentOdometer: Double?, anchorKey: String) -> Bool {
        guard let currentOdometer, milesAgo >= 0, milesAgo <= currentOdometer, (0...100).contains(percent) else { return false }
        Keychain.set(codable: Anchor(odometerMiles: currentOdometer - milesAgo, batteryPercent: percent,
                                     energyKWh: nil, date: .now, fromCharge: true), for: anchorKey)
        return true
    }
}
