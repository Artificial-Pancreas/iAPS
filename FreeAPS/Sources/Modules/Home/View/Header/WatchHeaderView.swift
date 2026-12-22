import SwiftUI

/// What Home's watch row shows: whether the watch is in touch, and the watch app's heart rate and steps of the last
/// hour while fresh (`WatchActivityGlance`: a heart rate up to `WatchActivityHistory.heartRateFreshFor` old, the
/// last hour's steps as the watch reported them up to `WatchActivityGlance.reportedStepsFreshFor` after it read
/// them, or from an older watch app while its day counts reach both ends of the hour within
/// `WatchActivityHistory.stepTolerance`). Nil before the first contact from the watch.
struct WatchHeaderGlance: Equatable, Sendable {
    /// A watch in touch reaches the phone at least with every 30-minute fallback refresh, which may run up to its
    /// 15-minute overdue margin late; past that the symbol turns orange.
    static let silentAfter: TimeInterval = .minutes(45)
    /// the steps are the last hour's
    static let stepsUnit = "/h"

    enum Contact: Equatable, Sendable {
        case recent
        case silent
    }

    let contact: Contact
    /// "72"; nil unless fresh
    let heartRate: String?
    /// "1,240"; nil unless fresh
    let stepsLastHour: String?

    /// - Parameter lastContact: the newest state request, activity sample, workout sample or pull from the watch
    init?(lastContact: Date?, activity: WatchActivityHistory, now: Date, locale: Locale = .current) {
        guard let lastContact else { return nil }
        // a contact ahead of now (another clock) is recent
        contact = now.timeIntervalSince(lastContact) >= Self.silentAfter ? .silent : .recent
        let glance = WatchActivityGlance(history: activity, now: now)
        heartRate = glance?.heartRate.map(Self.heartRateText)
        stepsLastHour = glance?.stepsLastHour.map { Self.stepsText($0, locale: locale) }
    }

    static func heartRateText(_ beatsPerMinute: Double) -> String {
        "\(Int(beatsPerMinute.rounded()))"
    }

    static func stepsText(_ steps: Int, locale: Locale) -> String {
        steps.formatted(.number.locale(locale))
    }
}

/// The phone-side switch for Home's watch row; UserDefaults, on unless turned off.
enum WatchHeaderSettings {
    static let showsRowKey = "home.watchRow.shown"
}

/// The watch symbol's blink on a contact: two short pulses grey to green and back, about 0.74 s in all.
enum WatchContactBlink {
    static let up: TimeInterval = 0.12
    static let down: TimeInterval = 0.2
    static let pause: TimeInterval = 0.1
    static let duration = 2 * (up + down) + pause

    /// Whether a contact arriving at `arrivedAt` (after `previous`) starts a blink: one per new arrival, none while the
    /// blink started at `lastStart` still runs, so a burst of messages blinks once.
    static func starts(arrivedAt: Date?, previous: Date?, lastStart: Date?) -> Bool {
        guard let arrivedAt, arrivedAt != previous else { return false }
        guard let lastStart else { return true }
        let since = arrivedAt.timeIntervalSince(lastStart)
        return since < 0 || since >= duration
    }
}

/// Home's watch row, between the CGM and the pump: the heart rate and the steps of the last hour leading, in columns
/// (symbols, right-aligned numbers, the steps' unit), the watch symbol trailing with a running workout's symbol above
/// it (`WorkoutIndicatorView`). The watch symbol is grey, blinks green on a contact
/// from the watch (`WatchContactBlink`) and is orange once the watch has been silent for
/// `WatchHeaderGlance.silentAfter`. Draws nothing before the first contact.
struct WatchHeaderView: View {
    @Environment(AppUIState.self) private var appUIState

    let timerDate: Date

    /// counts the blinks started; each change plays one
    @State private var blinks = 0
    @State private var blinkStart: Date?
    @ScaledMetric(relativeTo: .body) private var symbolWidth: CGFloat = 16

    private static let font = Font.custom("StatusFont", size: 14)
    private static let watchSymbolSize: CGFloat = 20

    var body: some View {
        let contact = appUIState.watchContact
        Group {
            if let glance = WatchHeaderGlance(
                lastContact: contact.lastContact,
                activity: appUIState.watchActivity,
                now: timerDate
            ) {
                HStack(alignment: .center, spacing: 6) {
                    if glance.heartRate != nil || glance.stepsLastHour != nil {
                        Grid(alignment: .trailing, horizontalSpacing: 3, verticalSpacing: 2) {
                            if let heartRate = glance.heartRate {
                                row(symbol: "heart.fill", value: heartRate, unit: nil)
                            }
                            if let steps = glance.stepsLastHour {
                                row(symbol: "shoeprints.fill", value: steps, unit: WatchHeaderGlance.stepsUnit)
                            }
                        }
                    }
                    watchSymbol(silent: glance.contact == .silent)
                        // above the symbol without taking space, so the row keeps its place
                        .overlay(alignment: .top) {
                            WorkoutIndicatorView(timerDate: timerDate)
                                .fixedSize()
                                .alignmentGuide(.top) { $0[.bottom] + 2 }
                        }
                }
                .font(Self.font)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
            }
        }
        .onChange(of: contact.arrivedAt) { previous, arrivedAt in
            guard WatchContactBlink.starts(arrivedAt: arrivedAt, previous: previous, lastStart: blinkStart) else { return }
            blinkStart = arrivedAt
            blinks += 1
        }
    }

    private func row(symbol: String, value: String, unit: String?) -> some View {
        GridRow {
            Image(systemName: symbol)
                .imageScale(.small)
                .foregroundStyle(.secondary)
                .frame(width: symbolWidth)
            Text(value)
            if let unit {
                Text(unit)
                    .foregroundStyle(.secondary)
                    .gridColumnAlignment(.leading)
            }
        }
    }

    /// Grey (orange when silent) at rest; a green copy over it lights up for the blink, so the symbol never fades.
    private func watchSymbol(silent: Bool) -> some View {
        let symbol = Image(systemName: "applewatch").font(.system(size: Self.watchSymbolSize))
        return symbol
            .foregroundStyle(silent ? Color.orange : Color.secondary)
            .overlay {
                symbol
                    .foregroundStyle(Color.green)
                    .keyframeAnimator(initialValue: 0.0, trigger: blinks) { content, glow in
                        content.opacity(glow)
                    } keyframes: { _ in
                        LinearKeyframe(1.0, duration: WatchContactBlink.up)
                        LinearKeyframe(0.0, duration: WatchContactBlink.down)
                        LinearKeyframe(0.0, duration: WatchContactBlink.pause)
                        LinearKeyframe(1.0, duration: WatchContactBlink.up)
                        LinearKeyframe(0.0, duration: WatchContactBlink.down)
                    }
            }
    }
}
