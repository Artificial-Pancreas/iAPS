import Foundation

struct BareMinimum: JSON, Equatable {
    var id: String
    var created_at: Date
    var Build_Version: String
    var Branch: String
    /// App-behaviour memory telemetry only — never hardware-identifying fields.
    /// See MemoryStats for the tier split.
    var Memory: MemoryStats?
    /// Commit of each driver submodule the build was made from (Bundle.gitSubmodules). Omitted when unknown.
    var submodules: [String: String]?
    /// Submodules not at the commit the app pins; omitted when there are none.
    var submodules_modified: [String]?
}
