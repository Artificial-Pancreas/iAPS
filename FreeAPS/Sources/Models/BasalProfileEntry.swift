import Foundation
import LoopKit

struct BasalProfileEntry: JSON, Equatable {
    let start: String
    let minutes: Int
    let rate: Decimal
}

extension [BasalProfileEntry] {
    static let initial: [BasalProfileEntry] = [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: 1)]

    /// A schedule that can be saved and given to a pump: starts at midnight, times ascending within the day, and
    /// every rate above 0 (the algorithm does not work with a 0 U/hr basal rate, whatever the pump accepts).
    var isValidSchedule: Bool {
        (try? checkSchedule()) != nil
    }

    func checkSchedule() throws {
        guard let first, first.minutes == 0,
              zip(self, dropFirst()).allSatisfy({ $0.minutes < $1.minutes }),
              allSatisfy({ $0.minutes < 24 * 60 && $0.rate >= 0 && $0.rate.isFinite })
        else { throw BasalScheduleError.invalidProfile }
        guard allSatisfy({ $0.rate > 0 }) else { throw BasalScheduleError.zeroRate }
    }

    /// The pump's rates above 0, lowest first, each with what it delivers in real units at this concentration.
    /// The pump is sent `rate / concentration`, so that is the value that has to be one of its supported rates.
    private static func deliverableRates(
        _ supportedBasalRates: [Double],
        concentration: Double
    ) -> [(pump: Double, real: Decimal)] {
        guard concentration > 0, concentration.isFinite else { return [] }
        return supportedBasalRates.filter { $0 > 0 }.sorted()
            .map { (pump: $0, real: (Decimal($0) * Decimal(concentration)).roundedBasalRate) }
    }

    /// The profile with every rate moved to the nearest one the pump can deliver at this insulin concentration
    /// (the lower of two equally near). Never 0: a small rate goes to the pump's lowest one above 0.
    /// A rate above the pump's highest one is left as it is: lowering it is not rounding, `checkedForPump` refuses it.
    func roundedForPump(supportedBasalRates: [Double], concentration: Double) -> [BasalProfileEntry] {
        let rates = Self.deliverableRates(supportedBasalRates, concentration: concentration)
        guard let highest = rates.last else { return self }
        return map { entry in
            let wanted = entry.rate.roundedBasalRate
            guard wanted <= highest.real,
                  let nearest = rates.min(by: { abs($0.real - wanted) < abs($1.real - wanted) })
            else { return entry }
            return BasalProfileEntry(start: entry.start, minutes: entry.minutes, rate: nearest.real)
        }
    }

    /// `roundedForPump`, refusing what must not be sent at all: a profile that is not a valid schedule, a rate above
    /// the pump's highest one, and entries the pump has no place for (it would drop them and report success).
    func checkedForPump(
        supportedBasalRates: [Double],
        concentration: Double,
        minimumEntryDuration: TimeInterval? = nil,
        maximumEntryCount: Int? = nil
    ) throws -> [BasalProfileEntry] {
        guard concentration > 0, concentration.isFinite else { throw BasalScheduleError.invalidConcentration }
        try checkSchedule()
        if let highest = Self.deliverableRates(supportedBasalRates, concentration: concentration).last?.real,
           let tooHigh = first(where: { $0.rate.roundedBasalRate > highest })
        {
            throw BasalScheduleError.rateTooHigh(rate: tooHigh.rate, maximum: highest)
        }
        if let maximumEntryCount, count > maximumEntryCount {
            throw BasalScheduleError.tooManyEntries(maximum: maximumEntryCount)
        }
        if let minimumEntryDuration {
            let step = Int(minimumEntryDuration / 60)
            if step > 1, contains(where: { $0.minutes % step != 0 }) {
                throw BasalScheduleError.entryBetweenSteps(minutes: step)
            }
        }
        return roundedForPump(supportedBasalRates: supportedBasalRates, concentration: concentration)
    }

    /// What the pump is sent for this profile. A rate the pump can deliver is sent as the pump's own value for it,
    /// not as a division: `0.0025 / 0.1` is just under 0.025, and a pump that truncates would run the step below.
    func pumpScheduleItems(supportedBasalRates: [Double], concentration: Double) -> [RepeatingScheduleValue<Double>] {
        let rates = Self.deliverableRates(supportedBasalRates, concentration: concentration)
        return map { entry in
            let rate = entry.rate.roundedBasalRate
            return RepeatingScheduleValue(
                startTime: TimeInterval(entry.minutes * 60),
                value: rates.first { $0.real == rate }?.pump ?? entry.toLoopKit(concentration: concentration).value
            )
        }
    }

    /// Whether the pump can deliver every rate as it is saved (false: the profile has to be saved again)
    func isDeliverable(supportedBasalRates: [Double], concentration: Double) -> Bool {
        guard isValidSchedule else { return false }
        let rounded = roundedForPump(supportedBasalRates: supportedBasalRates, concentration: concentration)
        return sameSchedule(as: rounded)
    }

    /// The same times and rates (not the `start` strings, which come in more than one format)
    func sameSchedule(as other: [BasalProfileEntry]) -> Bool {
        count == other.count && zip(self, other).allSatisfy {
            $0.minutes == $1.minutes && $0.rate.roundedBasalRate == $1.rate.roundedBasalRate
        }
    }

    /// The profile's rate at `date`: the last entry starting at or before that time of day.
    /// A profile that does not start at midnight wraps: before its first entry the last one applies. Nil for an empty profile.
    func scheduledRate(at date: Date, calendar: Calendar = .current) -> Decimal? {
        let time = calendar.dateComponents([.hour, .minute], from: date)
        let minutes = (time.hour ?? 0) * 60 + (time.minute ?? 0)
        let entries = sorted { $0.minutes < $1.minutes }
        return (entries.last { $0.minutes <= minutes } ?? entries.last)?.rate
    }
}

enum BasalScheduleError: LocalizedError, Equatable {
    case invalidProfile
    case zeroRate
    case invalidConcentration
    case rateTooHigh(rate: Decimal, maximum: Decimal)
    case tooManyEntries(maximum: Int)
    case entryBetweenSteps(minutes: Int)

    var errorDescription: String? {
        switch self {
        case .invalidProfile:
            return NSLocalizedString(
                "The basal profile is not valid: it has to start at 00:00, with times in order.",
                comment: "Basal schedule error"
            )
        case .zeroRate:
            return NSLocalizedString("A basal rate of 0 U/hr can't be saved.", comment: "Basal schedule error")
        case .invalidConcentration:
            return NSLocalizedString("The insulin concentration is not valid.", comment: "Basal schedule error")
        case let .tooManyEntries(maximum):
            return String(
                format: NSLocalizedString(
                    "This pump takes %d basal rates a day at most.",
                    comment: "Basal schedule error: highest number of entries"
                ),
                maximum
            )
        case let .entryBetweenSteps(minutes):
            return String(
                format: NSLocalizedString(
                    "This pump only takes basal rates that start on a multiple of %d minutes.",
                    comment: "Basal schedule error: minutes between possible start times"
                ),
                minutes
            )
        case let .rateTooHigh(rate, maximum):
            return String(
                format: NSLocalizedString(
                    "A basal rate of %@ U/hr is above the highest rate this pump can deliver (%@ U/hr).",
                    comment: "Basal schedule error: rate, pump maximum"
                ),
                "\(rate)",
                "\(maximum)"
            )
        }
    }
}

extension Decimal {
    /// Without the noise of a conversion from Double (0.1 * 3 = 0.30000000000000004). 6 decimals keep apart the
    /// rates of every pump at every concentration (0.025 U/hr steps diluted to a quarter are 0.00625 apart).
    var roundedBasalRate: Decimal {
        var value = self
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 6, .plain)
        return rounded
    }
}

extension BasalProfileEntry {
    private enum CodingKeys: String, CodingKey {
        case start
        case minutes
        case rate
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let start = try container.decode(String.self, forKey: .start)
        let minutes = try container.decode(Int.self, forKey: .minutes)
        let rate = try Decimal(floatLiteral: container.decode(Double.self, forKey: .rate))

        self = BasalProfileEntry(start: start, minutes: minutes, rate: rate)
    }
}

extension BasalProfileEntry {
    /// Builds an entry from a LoopKit schedule value (`startTime` = seconds since midnight).
    init(startTime: TimeInterval, rate: Double) {
        let seconds = Int(startTime)
        self.init(
            start: String(format: "%02d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60),
            minutes: seconds / 60,
            rate: Decimal(rate)
        )
    }

    func toLoopKit(concentration: Double) -> RepeatingScheduleValue<Double> {
        RepeatingScheduleValue(startTime: TimeInterval(minutes * 60), value: Double(rate) / concentration)
    }
}
