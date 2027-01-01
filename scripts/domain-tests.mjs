// Windows-only, complementary to Xcode. Set WORKTACT_SWIFT to a Swift 6.3.3 root.
import { execFileSync } from 'node:child_process'
import { mkdirSync, readdirSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'

if (process.platform !== 'win32' || !process.env.WORKTACT_SWIFT) {
  throw new Error('Windows with WORKTACT_SWIFT required')
}
const root = resolve(process.env.WORKTACT_SWIFT)
const developer = join(root, 'Platforms/6.3.3/Windows.platform/Developer')
const testing = join(developer, 'Library/Testing-6.3.3/usr')
const lib = join(testing, 'lib/swift/windows')
const bin = join(root, 'Toolchains/6.3.3+NoAsserts/usr/bin')
const work = resolve('out/DomainTests')
mkdirSync(work, { recursive: true })
const env = { ...process.env, SDKROOT: join(developer, 'SDKs/Windows.sdk'),
  PATH: [bin, root, join(testing,'bin64'), process.env.PATH].join(';'),
  SWIFT_MODULECACHE_PATH: join(work,'modules'), CLANG_MODULE_CACHE_PATH: join(work,'clangcache') }
const run = (exe, ...args) => execFileSync(exe, args, { stdio:'inherit', cwd:work, env })
const compiler = join(bin,'swiftc.exe')
const files = dir => readdirSync(dir, {recursive:true}).filter(x=>x.endsWith('.swift')).map(x=>resolve(dir,x))
run(compiler,'-frontend','-parse', ...['Worktact','Tests','UITests'].flatMap(files))
run(compiler,'-swift-version','6','-enable-testing','-module-name','Worktact','-emit-library','-emit-module',
    ...files('Worktact/Core/Domain'),'-o','Worktact.dll')
writeFileSync(join(work,'Launcher.swift'), `import Testing
@main struct Launcher {
    static func main() async {
        let _: Never = await Testing.__swiftPMEntryPoint()
    }
}`)
const suites = [
  'TimeTests', 'ProfileTests', 'ProfileArchiveTests', 'PatternTests', 'IntervalSetTests', 'RestTests', 'DurationInputTests',
  'PlanTests', 'AttendanceTests', 'ScheduleDraftTests', 'PlanSummaryTests', 'ShiftOverviewTests', 'ShiftDraftTests',
  'TrackingReminderTests', 'WorkSummaryTests', 'TrackingPolicyTests', 'ArchiveFrameTests', 'NextPlanTests',
  'PeriodReportTests', 'PayCalculatorTests', 'PayMoneyTests', 'PaySettlementTests', 'CSVRowsTests',
  'PayTimelineTests', 'PayPeriodCalendarTests', 'FormHistoryTests', 'FormNumberTests', 'FormSchemaTests',
  'FormClockInputTests', 'FormFieldDraftTests', 'FormInputDraftTests',
  'PayEditorTests', 'PayEditorRetryTests', 'PayProjectionTests', 'PayCalendarDraftTests', 'PayPostingDraftTests', 'PayAttributionTests', 'PayShiftSourceTests',
  'ReportTests', 'ChecklistTests', 'WorkspaceReminderTests', 'JournalTests', 'JournalCSVTests',
  'WorkspaceChecklistStateTests', 'WorkspaceJournalStateTests', 'WorkspaceModelTests', 'ArchivedWorkspaceReaderTests', 'WorkspaceEventTests',
  'WorkspaceTransferTests', 'SettingsPreviewTests', 'RegionalPreferencesTests',
  'WorkspacePresentationTests', 'WorkspaceJPEGEnvelopeTests', 'PayReminderTests', 'ModuleReminderTests', 'PayTrackingTests', 'PayCorrectionTests', 'PayFutureTests'
]
run(compiler,'-swift-version','6','-parse-as-library','-I',lib,'-L',join(lib,'x86_64'),'-I','.','-L','.',
    '-lWorktact','-lTesting','Launcher.swift', ...suites.map(s=>resolve('Tests',s+'.swift')), '-o','Checks.exe')
run(join(work,'Checks.exe'))
