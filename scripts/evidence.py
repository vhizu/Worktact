"""Export only explicit synthetic simulator screenshots. Drop ancillary PNG chunks."""
import json
import re
import runpy
import struct
import sys
import zlib
from pathlib import Path

name = sys.argv[1]
if name not in ('Tests', 'Compact'):
    raise ValueError('Unknown suite')
base = Path('out') / (name + '-attachments')
out = Path('out/evidence')
out.mkdir(exist_ok=True)
screens = ('welcome', 'editor', 'today', 'settings', 'english', 'cards', 'schedule', 'earnings', 'weekStartEN', 'weekStartRU',
           'workspace', 'modules', 'dark', 'darkRestored', 'light', 'system', 'discard',
           'exitInvalid', 'exitRestored', 'exitTrial', 'active', 'break', 'finish', 'finishRest', 'finishAgain', 'completed', 'summary', 'builder', 'review', 'calendar',
           'multiple', 'targetA', 'actionA', 'numberedLiteral', 'numberedChoice', 'numberedRest', 'numberedResumed', 'numberedEntryFirst', 'numberedEntrySecond', 'restTarget', 'readyB', 'afterB', 'selected', 'returnedA', 'history', 'correction',
           'custom', 'split', 'splitRemove', 'splitRemaining', 'apply', 'applyControl', 'reviewControl', 'consent', 'upcoming', 'totals', 'projection', 'intervals',
           'payRules', 'payInput', 'template', 'field', 'typeInput', 'typeBase', 'monthDetail', 'cycleMonth',
           'wsPreviewControl', 'wsPreviewSheet', 'wsWeightTyped',
           'todayHourlyShift', 'todayShiftScope', 'todayIncomeShown', 'todayIncomeHidden', 'todayIncomePrivateRestart', 'todayIncomeRestored',
           'backupWarningEN', 'backupWarningRU',
           'aboutRU', 'aboutEN', 'feedbackRU', 'feedbackEN', 'feedbackLongRU', 'feedbackLongEN',
           'supportAboutRU', 'supportAboutEN', 'supportHistoryRU', 'supportHistoryEN',
           'supportReviewRU', 'supportReviewEN', 'displayRegional', 'displayOrder',
           'supportLongTopRU', 'supportLongTopEN', 'supportLongActionRU', 'supportLongActionEN',
           'supportLongEndRU', 'supportLongEndEN',
           'formatsRU', 'formatsEN',
           'payUnavailableEN', 'payUnavailableRU', 'financeOrderGuidance', 'financePeriodGuidance',
           'financeNight', 'financeUnpaid', 'financeDiscard', 'financeFixed', 'financePiece', 'financeComparison', 'financeCombined',
           'financeDeduction', 'financeVersions', 'financeConflict', 'financeResolved', 'financePeriod',
           'financeConflictNames', 'financeConflictReason', 'financeDeductionPaused',
           'financeConflictConfirmed', 'financeRuleBefore', 'financeRulePaused', 'financeRuleResumed',
           'financeHourly', 'financeReceipt', 'financeKeepAllocation', 'financeSalary', 'financeEffective', 'financeRestored', 'financeRestoredBalance', 'financeHistory',
           'financeRestoredActual', 'financeRestoredForecast', 'financeReviewEffective', 'financeEditEffective',
           'financeFutureReplacement', 'financeFutureWithdrawal', 'financeNewForecast',
           'financeBasis', 'financeSetup', 'financeRounding', 'financeBreakChoice',
           'financeAddBreak', 'financeFixedRetained', 'financePieceSelected', 'financeTimeSelected', 'financeHoursSelected',
           'financeReceiptAmount', 'financeInputsActual', 'financeInputsNet',
           'financeDeductionGuidance', 'financeFixedRestored', 'financeRoundingRestored', 'financeAddPremium', 'financePremiumChoices',
           'financeAddDeduction', 'financeBreakUnpaid', 'wsRequiredBefore', 'wsRequiredChecked',
           'wsRunBefore', 'wsRunChecked',
           'financeInputsBefore', 'financeInputsAfter', 'financeInputsReset', 'financeInputsConsent',
           'wsTemplates', 'wsTemplateName', 'wsFields',
           'wsStructure', 'wsTrial', 'wsEmpty', 'wsTyping', 'wsBinding', 'wsShiftHistory', 'wsRecordText', 'wsRevision', 'wsDone', 'wsOld',
           'wsFilter', 'wsExport', 'wsRepeat', 'wsArchive', 'wsArchivedEntry', 'wsIncompatible',
           'wsConsentLocked', 'wsConsentBefore', 'wsConsentChecked', 'wsCountBefore', 'wsCountChecked',
           'wsToday', 'wsSigned', 'wsTransfer', 'wsTransferred',
           'wsFieldEditorKeyboard', 'wsFieldReady', 'wsInvalidWeight', 'wsPrecision',
           'wsItemTitle', 'wsItemReady', 'wsItemCode', 'wsItemOptions', 'wsItemIdentity', 'wsItemResult',
           'wsFlagInitial', 'wsChoiceInitial', 'wsFlagMenu', 'wsFlagDefault', 'wsChoiceMenu', 'wsChoiceDefault', 'wsClockOffset',
           'wsTextTitle', 'wsOptionsReady', 'wsFieldText', 'wsPhotoReview', 'wsFieldPhoto', 'wsFieldDragBefore', 'wsFieldDragMoved', 'wsDayBefore', 'wsDayRequired', 'wsFieldDate', 'wsDateCleared', 'wsFieldTime', 'wsFieldInstant', 'wsFieldChoice', 'wsFieldDrag')
if len(sys.argv) > 2:
    plan = runpy.run_path(str(Path(__file__).with_name('ui-plan.py')))
    screens = plan['expected_screens'](screens, sys.argv[2])
exported = set()
if len(set(screens)) != len(screens):
    raise ValueError('Duplicate evidence name')
for test in json.loads((base / 'manifest.json').read_text()):
    for item in test['attachments']:
        # XCTest may append an ordinal or a file extension. Match the whole
        # screen ID so wsArchivedEntry can never satisfy wsArchive.
        match = re.match(r'^synthetic-([a-zA-Z][a-zA-Z0-9]*)(?:$|[ _.-])',
                         item.get('suggestedHumanReadableName', ''))
        if match and match[1] not in screens and len(sys.argv) > 2:
            raise ValueError('Evidence outside the assigned group')
        if match and match[1] in screens:
            screen = match[1]
            if screen in exported:
                raise ValueError('Duplicate evidence attachment')
            path = base / item['exportedFileName']
            if path.parent != base or path.suffix.lower() != '.png' or path.is_symlink():
                raise ValueError('Unexpected evidence format')
            data = path.read_bytes()
            if data[:8] != bytes.fromhex('89504e470d0a1a0a'):
                raise ValueError('Not PNG')
            clean = bytearray(data[:8])
            index = 8
            present = set()
            while index < len(data):
                if index + 12 > len(data) or b'IEND' in present:
                    raise ValueError('Invalid PNG framing')
                size = struct.unpack_from('>I', data, index)[0] + 12
                if index + size > len(data):
                    raise ValueError('Truncated PNG')
                if zlib.crc32(data[index+4:index+size-4]) != struct.unpack_from('>I', data, index+size-4)[0]:
                    raise ValueError('Corrupt PNG')
                kind = data[index+4:index+8]
                if kind == b'IHDR' and (index != 8 or size != 25):
                    raise ValueError('Invalid PNG header')
                if kind == b'IEND' and size != 12:
                    raise ValueError('Invalid PNG terminator')
                present.add(kind)
                if kind in (b'IHDR', b'PLTE', b'IDAT', b'IEND', b'tRNS', b'sRGB'):
                    clean.extend(data[index:index+size])
                index += size
            if not {b'IHDR', b'IDAT', b'IEND'} <= present:
                raise ValueError('Incomplete PNG')
            (out / (name + '-' + screen + '.png')).write_bytes(clean)
            exported.add(screen)
print(name, 'synthetic screens:', len(exported), 'of', len(screens))
if exported != set(screens):
    sys.exit('Missing screens: ' + ', '.join(sorted(set(screens) - exported)))
