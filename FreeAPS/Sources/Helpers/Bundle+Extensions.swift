import Foundation

extension Bundle {
    var releaseVersionNumber: String? {
        infoDictionary?["CFBundleShortVersionString"] as? String
    }

    var buildVersionNumber: String? {
        infoDictionary?["CFBundleVersion"] as? String
    }

    /// "<branch-or-tag> <short sha>" as written into branch.txt by the build phase
    /// (e.g. "dev 81a532e"). The commit is the identity of the code that is running —
    /// build numbers are per-builder counters and version alone spans many commits.
    /// Nil when branch.txt is missing or malformed.
    var gitBranch: String? {
        branchFileValue("BRANCH")
    }

    /// The commit of each git submodule (the device drivers, LoopKit, …) the build was made from,
    /// as the build phase wrote it into branch.txt ("SUBMODULES = OmnipodKit:24825754,DanaKit:0163377d,…"),
    /// e.g. ["OmnipodKit": "24825754", …]. The app version alone does not say which driver code is
    /// running: a fork can be current on the app and months behind on a driver. Nil when the line is
    /// missing (builds before this was captured, builds made without git).
    var gitSubmodules: [String: String]? {
        guard let raw = branchFileValue("SUBMODULES") else { return nil }
        var commits = [String: String]()
        for entry in raw.split(separator: ",") {
            let parts = entry.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            let commit = parts[1].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !commit.isEmpty else { continue }
            commits[name] = commit
        }
        return commits.isEmpty ? nil : commits
    }

    /// The submodules that were checked out at a different commit than the one the app's commit
    /// pins (from "SUBMODULES_MODIFIED" in branch.txt). Nil when there are none.
    var gitSubmodulesModified: [String]? {
        guard let raw = branchFileValue("SUBMODULES_MODIFIED") else { return nil }
        let names = raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return names.isEmpty ? nil : names
    }

    /// When the running build was produced, from the BUILD_DATE the build phase writes into
    /// branch.txt. Older builds have no such key; for those the Info.plist modification time is
    /// used when it is plausible. TestFlight / App Store installs stamp bundle files with a
    /// sentinel mtime (1697-10-17, −2^33 s), which is what used to show up as Build_Date in the
    /// statistics and would push the TestFlight expiry countdown into the past. Nil when neither
    /// source is usable, so callers can say "unknown" instead of guessing.
    var buildDate: Date? { self === Bundle.main ? Self.mainBuildDate : Self.buildDate(of: self) }

    /// Constant for the life of the process; read once rather than re-parsing branch.txt per access.
    private static let mainBuildDate: Date? = buildDate(of: .main)

    private static func buildDate(of bundle: Bundle) -> Date? {
        if let raw = bundle.branchFileValue("BUILD_DATE"),
           let date = ISO8601DateFormatter().date(from: raw)
        {
            return date
        }
        if let infoPath = bundle.path(forResource: "Info", ofType: "plist"),
           let infoAttr = try? FileManager.default.attributesOfItem(atPath: infoPath),
           let infoDate = infoAttr[.modificationDate] as? Date,
           infoDate.timeIntervalSince1970 > 946_684_800 // 2000-01-01: rejects the sentinel
        {
            return infoDate
        }
        return nil
    }

    /// "KEY = value" lookup in branch.txt (written by the "get branch name and commit ID" build
    /// phase). Nil when the file or key is missing, or the value is empty.
    private func branchFileValue(_ key: String) -> String? {
        guard let url = url(forResource: "branch", withExtension: "txt"),
              let content = try? String(contentsOf: url)
        else { return nil }
        for line in content.components(separatedBy: .newlines) {
            guard let eq = line.firstIndex(of: "="),
                  line[..<eq].trimmingCharacters(in: .whitespaces) == key
            else { continue }
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }
        return nil
    }

    // MARK: - Embedded provisioning profile

    /// The embedded provisioning profile as ASCII text. It is a CMS-wrapped plist, so the XML is
    /// read with regexes rather than a plist decoder. Nil on the Simulator (no profile). The main
    /// bundle's profile and what is derived from it are read once: BuildExpirationManager asks
    /// for the expiry several times per check, and re-reading the file each time flooded the
    /// Simulator log with the warning below.
    private static let mainProvisioningProfile: NSString? = provisioningProfile(of: .main)
    private static let mainProfileExpirationDate: Date? = profileExpirationDate(in: mainProvisioningProfile)
    private static let mainProfileProvisionsSpecificDevices: Bool =
        profileProvisionsSpecificDevices(in: mainProvisioningProfile)

    private static func provisioningProfile(of bundle: Bundle) -> NSString? {
        guard
            let profilePath = bundle.path(forResource: "embedded", ofType: "mobileprovision"),
            let profileData = try? Data(contentsOf: URL(fileURLWithPath: profilePath)),
            // `NSString` makes the regex / range / substring work below straightforward.
            let profile = NSString(data: profileData, encoding: String.Encoding.ascii.rawValue)
        else {
            print(
                "WARNING: Could not find or read `embedded.mobileprovision`. If running on Simulator, there are no provisioning profiles."
            )
            return nil
        }
        return profile
    }

    /// When the embedded provisioning profile stops being valid. Nil without a profile.
    var profileExpirationDate: Date? {
        self === Bundle.main
            ? Self.mainProfileExpirationDate
            : Self.profileExpirationDate(in: Self.provisioningProfile(of: self))
    }

    private static func profileExpirationDate(in profile: NSString?) -> Date? {
        guard let profile,
              // `[\W]*?` absorbs whatever whitespace sits between the key and its value.
              let regex = try? NSRegularExpression(pattern: "<key>ExpirationDate</key>[\\W]*?<date>(.*?)</date>", options: [])
        else { return nil }

        let matches = regex.matches(in: profile as String, options: [], range: NSRange(location: 0, length: profile.length))
        // Range 0 is the whole match; range 1 the captured ISO-8601 date.
        guard let range = matches.first?.range(at: 1) else {
            print("Warning: Could not find the profile's ExpirationDate.")
            return nil
        }
        return ISO8601DateFormatter().date(from: profile.substring(with: range))
    }

    /// The profile's expiry as "yyyy-MM-dd" (what the Settings header has always shown).
    var profileExpiration: String? {
        guard let date = profileExpirationDate else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    /// True when the embedded profile is tied to particular devices (development / ad-hoc,
    /// `ProvisionedDevices`) or to a whole organisation (in-house, `ProvisionsAllDevices`). Such a
    /// build — installed by Xcode or sideloaded — runs exactly as long as its profile. App Store and
    /// TestFlight profiles list no devices; their lifetime is TestFlight's 90 days instead.
    var profileProvisionsSpecificDevices: Bool {
        self === Bundle.main
            ? Self.mainProfileProvisionsSpecificDevices
            : Self.profileProvisionsSpecificDevices(in: Self.provisioningProfile(of: self))
    }

    private static func profileProvisionsSpecificDevices(in profile: NSString?) -> Bool {
        guard let profile else { return false }
        if profile.range(of: "<key>ProvisionedDevices</key>").location != NSNotFound {
            return true
        }
        guard let regex = try? NSRegularExpression(pattern: "<key>ProvisionsAllDevices</key>[\\W]*?<true/>", options: [])
        else { return false }
        return regex.firstMatch(in: profile as String, options: [], range: NSRange(location: 0, length: profile.length)) != nil
    }
}
