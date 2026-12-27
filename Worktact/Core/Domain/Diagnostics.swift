import Foundation

/// A fixed allowlist. Never accept arbitrary log messages, paths or user content.
struct Diagnostics: Sendable {
    let version: String
    let build: String
    let backupIssue: Bool

    init(version: String?, build: String?, backupIssue: Bool) {
        self.version = Self.validated(version)
        self.build = Self.validated(build)
        self.backupIssue = backupIssue
    }

    private static func validated(_ string: String?) -> String {
        guard let value = string, (1...12).contains(value.utf8.count),
              value.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 })
        else { return "unknown" }
        return value
    }

    // Count installed database migrations, independently of the backup file format.
    // MigrationTests checks this value against the live migration ledger.
    private static let databaseSchemaVersion = 3

    var report: String {
        """
        Worktact
        version=\(version)
        build=\(build)
        schema=\(Self.databaseSchemaVersion)
        backupWarning=\(backupIssue)
        """
    }
}
