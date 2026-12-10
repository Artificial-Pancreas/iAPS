import Foundation

public struct IOBEntry: Codable, Equatable, Sendable {
    public let iob: Decimal
    public let activity: Decimal
    public let basaliob: Decimal
    public let bolusiob: Decimal
    public let netbasalinsulin: Decimal
    public let bolusinsulin: Decimal
    public let iobWithZeroTemp: WithZeroTemp?
    public let lastBolusTime: UInt64?
    public let lastTemp: LastTemp?
    public var time: Date?

    public init(
        iob: Decimal,
        activity: Decimal,
        basaliob: Decimal,
        bolusiob: Decimal,
        netbasalinsulin: Decimal,
        bolusinsulin: Decimal,
        iobWithZeroTemp: WithZeroTemp?,
        lastBolusTime: UInt64?,
        lastTemp: LastTemp?,
        time: Date? = nil
    ) {
        self.iob = iob
        self.activity = activity
        self.basaliob = basaliob
        self.bolusiob = bolusiob
        self.netbasalinsulin = netbasalinsulin
        self.bolusinsulin = bolusinsulin
        self.iobWithZeroTemp = iobWithZeroTemp
        self.lastBolusTime = lastBolusTime
        self.lastTemp = lastTemp
        self.time = time
    }

    public struct WithZeroTemp: Codable, Equatable, Sendable {
        public let iob: Decimal
        public let activity: Decimal
        public let basaliob: Decimal
        public let bolusiob: Decimal
        public let netbasalinsulin: Decimal
        public let bolusinsulin: Decimal
        public let time: Date

        public init(
            iob: Decimal,
            activity: Decimal,
            basaliob: Decimal,
            bolusiob: Decimal,
            netbasalinsulin: Decimal,
            bolusinsulin: Decimal,
            time: Date
        ) {
            self.iob = iob
            self.activity = activity
            self.basaliob = basaliob
            self.bolusiob = bolusiob
            self.netbasalinsulin = netbasalinsulin
            self.bolusinsulin = bolusinsulin
            self.time = time
        }
    }

    public struct LastTemp: Codable, Equatable, Sendable {
        public let rate: Decimal?
        public let timestamp: Date?
        public let started_at: Date?
        public let date: Decimal
        public let duration: Decimal?

        public init(rate: Decimal?, timestamp: Date?, started_at: Date?, date: Decimal, duration: Decimal?) {
            self.rate = rate
            self.timestamp = timestamp
            self.started_at = started_at
            self.date = date
            self.duration = duration
        }
    }
}
