import Foundation
import Testing
@testable import Worktact

struct JournalExportFileTests {
    @Test func exportHoldsOnlyItsOwnTemporaryCopyDuringTheSystemPicker() async throws {
        let query = JournalQuery(profile: UUID())
        let page = JournalQuery.Page(records: [], next: nil)
        let source = JournalCSVSource(query, [page, page])
        var file: JournalExportFile? = try await JournalExportFile.make(query: query, generation: 7, gateway: source)
        let url = try #require(file?.url)
        let csv = try String(contentsOf: url, encoding: .utf8)
        #expect(url.lastPathComponent == "Worktact-Journal.csv")
        #expect(csv.hasPrefix("\"record_id\",\"profile_id\""))
        #expect(!csv.contains(query.profile.uuidString))
        #expect(await source.reads == 2)
        file = nil
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }

    @Test func failedSecondReadDoesNotReturnAFile() async {
        let query = JournalQuery(profile: UUID())
        let source = JournalCSVSource(query, [.init(records: [], next: nil)])
        await #expect(throws: StoreFailure.damaged) {
            _ = try await JournalExportFile.make(query: query, generation: 7, gateway: source)
        }
    }
}
