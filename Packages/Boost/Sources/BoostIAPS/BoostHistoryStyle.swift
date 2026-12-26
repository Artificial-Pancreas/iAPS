import Foundation

/// How the decision history reads, from the current setting: with Boost enabled, Boost's own history (cycles it
/// dosed or stood down in, nothing of iAPS); in log only, Boost against iAPS for every cycle kept.
public enum BoostHistoryStyle: Sendable {
    case boostOnly
    case comparison

    public init(boostEnabled: Bool) {
        self = boostEnabled ? .boostOnly : .comparison
    }

    /// Log-only cycles are left out of Boost's own history.
    public func lists(_ record: BoostDecisionRecord) -> Bool {
        self == .comparison || record.mode != .logOnly
    }

    public var filters: [BoostHistoryFilter] {
        switch self {
        case .boostOnly: return [.all, .smbGiven, .blocked]
        case .comparison: return [.all, .differs, .dosed, .boostSMB]
        }
    }
}

public enum BoostHistoryFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case differs = "Boost ≠ iAPS (SMB)"
    case dosed = "Boost dosed"
    case boostSMB = "Boost SMB > 0 (enacted or not)"
    case smbGiven = "SMB given"
    case blocked = "Blocked"

    public var id: String { rawValue }

    public func includes(_ record: BoostDecisionRecord) -> Bool {
        switch self {
        case .all: return true
        case .differs: return record.smbDiffers
        case .dosed: return record.boostDosed
        case .smbGiven: return record.boostDosed && record.error == nil
        case .boostSMB: return record.dosed
        case .blocked: return record.mode == .dosing && record.blockedReason != nil
        }
    }
}

/// A history row in Boost's own history: no actor, no iAPS.
public struct BoostCleanRow: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case decision
        /// Stood down or log only: a quiet row, time and glucose only.
        case quiet
        /// Boost had no decision; the loop cycle failed.
        case failed
    }

    public var kind: Kind
    public var headline: String
    /// "tier … · meal state …"
    public var detail: String?
    /// Why Boost did not dose (`blockedReason`).
    public var blocked: String?
}

/// The detail of a cycle in Boost's own history: one decision block, then the record's fields by section.
public struct BoostCleanDetail: Equatable, Sendable {
    public struct Section: Equatable, Sendable {
        public var title: String
        /// `BoostDecisionRecord.fields` names, in order.
        public var fields: [String]
    }

    public var decisionTitle: String
    /// Boost's SMB and temp; nil when there is none to show.
    public var dose: BoostDecisionRecord.Dose?
    /// Under the dose, or in its place.
    public var note: String
    public var sections: [Section]
    public var showsReason: Bool
}

public extension BoostDecisionRecord {
    static let contextFieldNames = [
        "time", "mode", "glucose_mgdl", "delta_mgdl", "iob", "cob", "eventual_bg_mgdl", "target_mgdl", "isf_mgdl",
        "insulin_req"
    ]
    static let internalFieldNames = [
        "tier", "v1_smb", "v6_state", "v6_score", "v6_dose", "v6_drove", "gate", "night_mode", "limits", "ml_hypo_risk",
        "ml_meal_likely", "activity", "error"
    ]

    static let stoodDownText = "Stood down (Auto ISF)"
    static let logOnlyText = "Recorded in log only"
    static let notDeliveredNote = "Suggested by Boost and sent by the loop; delivery is not recorded here."

    var cleanRow: BoostCleanRow {
        switch mode {
        case .stoodDown: return BoostCleanRow(kind: .quiet, headline: Self.stoodDownText)
        case .logOnly: return BoostCleanRow(kind: .quiet, headline: Self.logOnlyText)
        case .dosing:
            if let error { return BoostCleanRow(kind: .failed, headline: "No decision", detail: error) }
            let detail = [tier.map { "tier \($0)" }, v6State.map { "meal state \($0)" }].compactMap { $0 }
            return BoostCleanRow(
                kind: .decision,
                headline: boost.map(Self.doseText) ?? "-",
                detail: detail.isEmpty ? nil : detail.joined(separator: " · "),
                blocked: blockedReason
            )
        }
    }

    var cleanDetail: BoostCleanDetail {
        let context = BoostCleanDetail.Section(title: "Context", fields: Self.contextFieldNames)
        let internals = BoostCleanDetail.Section(title: "Boost internals", fields: Self.internalFieldNames)
        let brief = BoostCleanDetail.Section(title: "Context", fields: ["time", "mode", "glucose_mgdl", "delta_mgdl"])
        switch mode {
        case .stoodDown:
            return BoostCleanDetail(
                decisionTitle: Self.stoodDownText,
                note: "An Auto ISF override was active, so Auto ISF ran this cycle instead of Boost.",
                sections: [brief], showsReason: false
            )
        case .logOnly:
            return BoostCleanDetail(
                decisionTitle: Self.logOnlyText,
                note: "Boost was in log only this cycle.",
                sections: [brief], showsReason: false
            )
        case .dosing:
            if let error {
                return BoostCleanDetail(
                    decisionTitle: "No decision",
                    note: "Boost had no decision (\(error)), so the loop cycle failed.",
                    sections: [context, internals], showsReason: false
                )
            }
            return BoostCleanDetail(
                decisionTitle: "Decision", dose: boost, note: Self.notDeliveredNote,
                sections: [context, internals], showsReason: true
            )
        }
    }
}

private extension BoostCleanRow {
    init(kind: Kind, headline: String, detail: String? = nil) {
        self.init(kind: kind, headline: headline, detail: detail, blocked: nil)
    }
}

private extension BoostCleanDetail {
    init(decisionTitle: String, note: String, sections: [Section], showsReason: Bool) {
        self.init(decisionTitle: decisionTitle, dose: nil, note: note, sections: sections, showsReason: showsReason)
    }
}
