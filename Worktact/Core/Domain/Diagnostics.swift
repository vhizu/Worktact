import Foundation

struct AppRelease: Sendable {
    let version: String?
    let build: String?

    static var current: Self {
        Self(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
             build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
    }

    init(version: String?, build: String?) {
        self.version = Self.number(version)
        self.build = Self.number(build)
    }

    private static func number(_ string: String?) -> String? {
        guard let value = string, (1...12).contains(value.utf8.count) else { return nil }
        let parts = value.utf8.split(separator: 46, omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts.allSatisfy({ part in
            !part.isEmpty && part.allSatisfy { (48...57).contains($0) }
        }) else { return nil }
        return value
    }
}

/// A fixed allowlist. Never accept arbitrary log messages, paths or user content.
struct Diagnostics: Sendable {
    let version: String
    let build: String
    let backupIssue: Bool

    init(version: String?, build: String?, backupIssue: Bool) {
        self.init(release: AppRelease(version: version, build: build), backupIssue: backupIssue)
    }

    init(release: AppRelease, backupIssue: Bool) {
        version = release.version ?? "unknown"
        build = release.build ?? "unknown"
        self.backupIssue = backupIssue
    }

    // Count installed database migrations, independently of the backup file format.
    // MigrationTests checks this value against the live migration ledger.
    private static let databaseSchemaVersion = 8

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
