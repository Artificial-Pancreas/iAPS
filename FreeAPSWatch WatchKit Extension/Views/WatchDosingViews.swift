import SwiftUI

// The pump's basal and the loop's latest automatic bolus, as the main page and the session's status line show them.

/// The temp basal's rate in the insulin colour, the scheduled rate grey (the profile's value, not one the pump
/// confirmed), or "Suspended".
struct WatchBasalText: View {
    let basal: WatchDosingGlance.Basal

    var body: some View {
        Group {
            switch basal {
            case let .temp(rate):
                Text(rate + " U/h")
                    .foregroundStyle(Color.insulin)
            case let .scheduled(rate):
                Text(rate + " U/h")
                    .foregroundStyle(Color.secondary)
            case .suspended:
                Text("Suspended")
                    .foregroundStyle(Color.loopYellow)
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }
}

/// The bolus mark of the charts, the amount and the age.
struct WatchBolusText: View {
    let bolus: WatchDosingGlance.Bolus

    @ScaledMetric(relativeTo: .footnote) private var markSize: CGFloat = 7

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Image(systemName: "arrowtriangle.down.fill")
                .font(.system(size: markSize, weight: .bold))
                .foregroundStyle(Color.insulin)
            Text(bolus.amount + " U")
            Text(bolus.age)
                .foregroundStyle(Color.secondary)
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }
}

/// The basal, then the bolus where it fits; nothing when neither is known.
struct WatchDosingLine: View {
    let glance: WatchDosingGlance

    var body: some View {
        if !glance.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    if let basal = glance.basal { WatchBasalText(basal: basal) }
                    if let bolus = glance.bolus { WatchBolusText(bolus: bolus) }
                }
                HStack(spacing: 8) {
                    if let basal = glance.basal {
                        WatchBasalText(basal: basal)
                    } else if let bolus = glance.bolus {
                        WatchBolusText(bolus: bolus)
                    }
                }
            }
            .font(.footnote.weight(.medium))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
