"""One auditable UI partition for Xcode, the result reader and PNG export.

A complete run has both device sizes for every group at one commit. Local
runs use the entire suite unless the caller explicitly requests a group.
"""
from collections import Counter
from pathlib import Path
import os
import re
import subprocess
import sys


CLASSES = {
    'settings': ['SettingsSupportUITests'],
    'fixed': ['FinanceFixedUITests'],
    'settlement': ['FinanceCalendarUITests'],
    'mixed': ['FinanceConflictingUITests', 'TodayTransferUITests'],
    'future': ['FinanceFutureUITests', 'AboutUITests'],
    'production': ['FinanceProductionUITests', 'WorkspaceChoiceFieldUITests'],
    'journal': ['WorkspaceUITests'],
    'foundation': ['FoundationUITests'],
    'fields': ['WorkspaceClockFieldUITests', 'WorkspaceArchiveUITests', 'WorkspaceTextFieldUITests', 'RegionalSettingsUITests'],
    'rates': ['FinanceUITests', 'FinanceLanguageUITests', 'WorkspaceInventoryUITests'],
}
SCREENS = {
    'foundation': (
        'welcome editor today settings english cards'
        ' schedule earnings workspace modules dark darkRestored light'
        ' system discard exitInvalid exitRestored exitTrial active break finish finishRest finishAgain completed'
        ' summary builder review calendar multiple targetA actionA numberedLiteral numberedChoice numberedRest numberedResumed numberedEntryFirst numberedEntrySecond'
        ' restTarget readyB afterB selected returnedA history'
        ' correction custom split splitRemove splitRemaining apply applyControl reviewControl consent upcoming'
        ' backupWarningEN backupWarningRU weekStartEN weekStartRU'
        ' totals projection intervals payRules payInput template'
        ' field typeInput typeBase monthDetail cycleMonth'
    ).split(),
    'settlement': (
        'financePeriod financeHourly financeReceiptAmount financeKeepAllocation financeReceipt financeSalary'
        ' financeNewForecast financeReviewEffective financeEditEffective financeEffective'
        ' financeRestoredActual financeRestoredForecast financeRestored financeRestoredBalance financeHistory'
    ).split(),
    'rates': (
        'financeBasis financeSetup financeRounding financeAddDeduction financeOrderGuidance'
        ' financeDeductionGuidance financePeriodGuidance financeAddPremium financePremiumChoices financeNight'
        ' financeAddBreak financeBreakChoice financeBreakUnpaid financeUnpaid financeDiscard'
        ' payUnavailableEN payUnavailableRU wsItemTitle wsItemReady wsItemCode wsItemOptions wsItemIdentity wsItemResult'
    ).split(),
    'journal': (
        'wsTemplates wsTemplateName wsFieldEditorKeyboard wsFieldReady wsCountBefore wsCountChecked wsFields'
        ' wsStructure wsPreviewControl wsPreviewSheet wsTrial wsEmpty wsTyping wsBinding wsShiftHistory'
        ' wsRecordText wsRevision wsRequiredBefore wsRequiredChecked wsRunBefore wsRunChecked wsDone wsOld'
        ' wsIncompatible wsFilter wsExport wsRepeat'
    ).split(),
    'fields': (
        'formatsRU formatsEN '
        'wsArchive wsArchivedEntry wsDayBefore wsDayRequired wsFieldDate wsDateCleared wsFieldTime wsFieldInstant'
        ' wsFlagInitial wsFlagMenu wsFlagDefault wsClockOffset'
        ' wsTextTitle wsFieldText wsFieldDragBefore wsFieldDragMoved wsFieldDrag'
    ).split(),
    'future': (
        'financeFutureReplacement financeFutureWithdrawal'
        ' aboutRU aboutEN feedbackRU feedbackEN feedbackLongRU feedbackLongEN'
    ).split(),
    'settings': (
        'supportAboutRU supportAboutEN supportHistoryRU supportHistoryEN'
        ' supportReviewRU supportReviewEN displayRegional displayOrder'
        ' supportLongTopRU supportLongTopEN supportLongActionRU supportLongActionEN'
        ' supportLongEndRU supportLongEndEN'
    ).split(),
    'production': (
        'todayHourlyShift financeInputsBefore financeInputsActual financeInputsAfter financeInputsNet'
        ' financeInputsReset financeInputsConsent todayShiftScope todayIncomeShown todayIncomeHidden'
        ' todayIncomePrivateRestart todayIncomeRestored'
        ' wsOptionsReady wsChoiceInitial wsChoiceMenu wsChoiceDefault wsFieldChoice wsPhotoReview wsFieldPhoto'
    ).split(),
    'fixed': (
        'financeFixed financeFixedRestored financeRoundingRestored financeFixedRetained financePieceSelected'
        ' financePiece financeComparison financeHoursSelected financeDeductionPaused financeCombined financeDeduction'
        ' financeVersions'
    ).split(),
    'mixed': (
        'financeTimeSelected financeConflictConfirmed financeConflict financeConflictNames'
        ' financeConflictReason financeRuleBefore financeRulePaused financeRuleResumed financeResolved'
        ' wsToday wsWeightTyped wsInvalidWeight wsPrecision wsSigned wsConsentLocked wsConsentBefore'
        ' wsConsentChecked wsTransfer wsTransferred'
    ).split(),
}


def checked(group):
    if group != 'all' and group not in CLASSES:
        raise ValueError('Unknown UI group')
    return group


def partition(mapping, group):
    checked(group)
    return [value for name, items in mapping.items() if group in ('all', name) for value in items]


def methods(group):
    classes = partition(CLASSES, 'all')
    selected = partition(CLASSES, group)
    declarations = []
    names = []
    found = []
    for path in Path('UITests').glob('**/*.swift'):
        text = path.read_text(encoding='utf-8')
        # Keep class discovery independent of the method count in test-summary.
        for match in re.finditer(r'(?m)^final class (\w+): XCTestCase \{\s*\n([\s\S]*?)^\}', text):
            owner, body = match.groups()
            cases = re.findall(r'(?m)^\s*func (test\w+)\s*\(', body)
            if not cases:
                raise ValueError('Empty UI class')
            declarations.append(owner)
            found.extend(cases)
            if owner in selected:
                names.extend(cases)
    if (Counter(declarations) != Counter(classes) or len(classes) != len(set(classes))
            or len(found) != len(set(found)) or not names):
        raise ValueError('UI classes must form a disjoint cover')
    return names


def expected_screens(screens, group):
    if (Counter(partition(SCREENS, 'all')) != Counter(screens)
            or len(set(screens)) != len(screens)):
        raise ValueError('UI screenshots must form a disjoint cover')
    return partition(SCREENS, group)


def selection():
    if os.getenv('GITHUB_ACTIONS') == 'true':
        # Opt in on the candidate commit only. The fixed workflow has two
        # device-size jobs and no dispatch inputs. Ten consecutive run
        # numbers on the same SHA cover all groups, including the push.
        title = subprocess.check_output(['git', 'log', '-1', '--format=%s']).decode().strip()
        if title.endswith(' [matrix]'):
            number = int(os.environ['GITHUB_RUN_NUMBER'])
            if number <= 0:
                raise ValueError('Missing run number')
            return list(CLASSES)[number % len(CLASSES)]
    elif 'WORKTACT_GROUP' in os.environ:
        return checked(os.environ['WORKTACT_GROUP'])
    return 'all'


if __name__ == '__main__':
    group = selection()
    methods(group)
    if sys.argv[1:] == ['group']:
        print(group)
    elif sys.argv[1:] == ['filters']:
        if group != 'all':
            for name in partition(CLASSES, group):
                print('-only-testing:WorktactUITests/' + name)
    else:
        raise SystemExit('Invalid UI plan command')
