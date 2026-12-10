import Foundation

public struct NightTimeConfiguration: Codable, Equatable, Sendable {
    public var startHour: Int
    public var startMinute: Int
    public var endHour: Int
    public var endMinute: Int
    public var enabled: Bool

    public init(startHour: Int, startMinute: Int, endHour: Int, endMinute: Int, enabled: Bool) {
        self.startHour = startHour
        self.startMinute = startMinute
        self.endHour = endHour
        self.endMinute = endMinute
        self.enabled = enabled
    }
}

public extension NightTimeConfiguration {
    static let `default` = NightTimeConfiguration(
        startHour: 23,
        startMinute: 30,
        endHour: 7,
        endMinute: 0,
        enabled: false
    )
}
