import Foundation

// Readings of the glucose sensor the watch reads itself, and their overlay on the phone's snapshot. Foundation only: the
// watch app, its widget and the phone app compile it.

struct DirectSensorReading: Codable, Equatable, Sendable {
    enum Range: String, Codable, Sendable {
        case inRange
        /// the sensor's lower limit stands for a lower value
        case belowRange
        /// the sensor's upper limit stands for a higher value
        case aboveRange
    }

    /// from the sensor's clock
    let date: Date
    /// 40...400, clamped by the sensor's driver
    let mgdl: Int
    /// -3...3, 0 is flat; nil without a trend
    let trend: Int?
    let range: Range
    /// right after a calibration
    let displayOnly: Bool

    /// The sensor's own value: not its limit in place of one, and not only to be shown.
    var isUsable: Bool { range == .inRange && !displayOnly }

    /// two readings at most this far apart are the same one, as in the phone's glucose storage
    static let sameReading: TimeInterval = 45

    func isSameReading(as date: Date) -> Bool {
        abs(self.date.timeIntervalSince(date)) <= Self.sameReading
    }
}

/// The last 3 h of readings, newest first. Health values: kept in the App Group file only.
struct DirectSensorSeries: Codable, Equatable, Sendable {
    static let kept: TimeInterval = 3 * 60 * 60

    private(set) var readings: [DirectSensorReading]
    /// the newest reading that came as a live one
    private(set) var lastLiveDate: Date?

    init() {
        readings = []
        lastLiveDate = nil
    }

    /// - Returns: false when the reading is already kept, or too old to keep
    @discardableResult mutating func add(live reading: DirectSensorReading, now: Date) -> Bool {
        lastLiveDate = max(lastLiveDate ?? reading.date, reading.date)
        return insert([reading], now: now).isEmpty == false
    }

    /// - Returns: the readings that were new, newest first
    @discardableResult mutating func add(backfill readings: [DirectSensorReading], now: Date) -> [DirectSensorReading] {
        insert(readings, now: now)
    }

    var newest: DirectSensorReading? { readings.first }

    /// Whether the watch read the reading of that time itself.
    func has(readingAt date: Date) -> Bool {
        readings.contains { abs($0.date.timeIntervalSince(date)) <= DirectSensorReading.sameReading }
    }

    /// The reading a delta is taken from: 2.5 to 7.5 minutes before `reading`, the nearest to 5.
    func previous(to reading: DirectSensorReading) -> DirectSensorReading? {
        let cycle: TimeInterval = 5 * 60
        return readings
            .map { (reading: $0, offBy: abs(reading.date.timeIntervalSince($0.date) - cycle)) }
            .filter { $0.offBy <= cycle / 2 }
            .min { $0.offBy < $1.offBy }?
            .reading
    }

    private mutating func insert(_ new: [DirectSensorReading], now: Date) -> [DirectSensorReading] {
        let oldest = now.addingTimeInterval(-Self.kept)
        var added: [DirectSensorReading] = []
        for reading in new where reading.date > oldest {
            guard !readings.contains(where: { $0.isSameReading(as: reading.date) }) else { continue }
            readings.append(reading)
            added.append(reading)
        }
        readings.removeAll { $0.date <= oldest }
        readings.sort { $0.date > $1.date }
        return added.sorted { $0.date > $1.date }
    }
}

extension ComplicationSnapshot {
    /// The snapshot with the direct readings laid over it, for drawing only. When the newest direct reading is more than
    /// `sameReading` newer than the phone's, the glucose, its trend, delta and date are the direct ones, and the direct
    /// readings after the phone's newest go in front of `readings`; everything else stays the phone's, with its
    /// reading's date in `phoneGlucoseDate`. Without direct readings, or with older ones, the phone's stay. `glucoseSource`
    /// is the watch when it read the shown reading itself, also when the phone's copy of it is drawn.
    /// - Parameter direct: nil while the watch does not read the sensor itself: `self` then
    func withDirect(_ direct: DirectSensorSeries?, now: Date) -> ComplicationSnapshot {
        guard let direct else { return self }
        guard let newest = direct.newest,
              newest.date.timeIntervalSince(glucoseDate) > DirectSensorReading.sameReading,
              now.timeIntervalSince(newest.date) < DirectSensorSeries.kept
        else {
            var phones = self
            phones.glucoseSource = direct.has(readingAt: glucoseDate) ? .watch : .phone
            return phones
        }

        let phoneNewest = readings?.dates.first ?? glucoseDate
        let newer = direct.readings.filter { $0.date.timeIntervalSince(phoneNewest) > DirectSensorReading.sameReading }
        return ComplicationSnapshot(
            bg: Self.directText(mgdl: newest.mgdl, mmol: mmol, forceSign: false),
            direction: Self.directArrow(newest.trend),
            change: change(to: newest, in: direct),
            iob: iob,
            cob: cob,
            eventual: eventual,
            glucose: Int16(clamping: newest.mgdl),
            glucoseDate: newest.date,
            loopDate: loopDate,
            mmol: mmol,
            readings: Series(
                dates: newer.map(\.date) + (readings?.dates ?? []),
                values: newer.map { Int16(clamping: $0.mgdl) } + (readings?.values ?? [])
            ),
            predictions: predictions,
            lowThreshold: lowThreshold,
            highThreshold: highThreshold,
            sentAt: sentAt,
            nextPlannedPush: nextPlannedPush,
            glucoseSource: .watch,
            phoneGlucoseDate: glucoseDate
        )
    }

    /// Against the direct reading a cycle earlier, else the phone's newest when it is that; empty without either.
    private func change(to newest: DirectSensorReading, in direct: DirectSensorSeries) -> String {
        let previous: Int
        if let reading = direct.previous(to: newest) {
            previous = reading.mgdl
        } else if abs(newest.date.timeIntervalSince(glucoseDate) - 5 * 60) <= 2.5 * 60 {
            previous = Int(glucose)
        } else {
            return ""
        }
        return Self.directText(mgdl: newest.mgdl - previous, mmol: mmol, forceSign: true)
    }

    /// "5.6" or "101", rounded half up, as the phone formats the snapshot's glucose and delta.
    static func directText(mgdl: Int, mmol: Bool, forceSign: Bool) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = mmol ? 1 : 0
        formatter.maximumFractionDigits = mmol ? 1 : 0
        if forceSign {
            formatter.positivePrefix = formatter.plusSign
        }
        formatter.roundingMode = .halfUp
        // `GlucoseUnits.exchangeRate`
        let value = mmol ? Decimal(mgdl) * Decimal(sign: .plus, exponent: -4, significand: 555) : Decimal(mgdl)
        return formatter.string(from: value as NSNumber) ?? ""
    }

    /// the arrows of the phone's `BloodGlucose.Direction`
    static func directArrow(_ trend: Int?) -> String? {
        switch trend {
        case 3: return "↑↑"
        case 2: return "↑"
        case 1: return "↗︎"
        case 0: return "→"
        case -1: return "↘︎"
        case -2: return "↓"
        case -3: return "↓↓"
        default: return nil
        }
    }
}
