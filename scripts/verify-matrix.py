"""Verify a complete group of successful Actions runs against the local commit.

Read-only. No raw logs or API payloads are emitted. The individual jobs
validate the xcresult trees and exported attachments. This tool checks
that evidence comes from all required jobs on this exact revision.
"""
from collections import Counter
import json
from pathlib import Path
import re
import runpy
import subprocess
import sys

plan = runpy.run_path('scripts/ui-plan.py')
groups = list(plan['CLASSES'])
sizes = ['Tests', 'Compact']


def require(condition, description):
    if not condition:
        raise ValueError(description)


def request(endpoint, raw=False):
    data = subprocess.check_output(['gh', 'api', 'repos/vhizu/Worktact/actions/' + endpoint],
                                   stderr=subprocess.DEVNULL)
    return data.decode('utf-8', errors='replace') if raw else json.loads(data)


def validate(sha, runs, fetch=request):
    require(len(runs) == len(groups) and len(set(runs)) == len(groups), 'Supply one distinct run per group')
    require(all(re.fullmatch(r'[1-9]\d*', run) for run in runs), 'Expected run IDs')
    units = sum(len(re.findall(r'^\s*@Test\b', f.read_text(encoding='utf-8'), re.M))
                for f in Path('Tests').rglob('*.swift'))
    require(units > 0, 'Missing ordinary tests')
    complete = set()
    all_methods = {size: [] for size in sizes}
    all_screens = {size: [] for size in sizes}
    for run in runs:
        route = 'runs/' + run
        details = fetch(route)
        require(details['id'] == int(run) and details['head_sha'] == sha
                and details['head_branch'] == 'main' and details['event'] in ('push', 'workflow_dispatch')
                and details['path'] == '.github/workflows/ios.yml' and details['conclusion'] == 'success',
                'Wrong run, revision or outcome')
        group = groups[details['run_number'] % len(groups)]
        require(group not in complete, 'Duplicate group')
        methods = plan['methods'](group)
        screens = plan['SCREENS'][group]
        jobs = fetch(route + '/jobs')['jobs']
        expected = ['device'] + ['simulator (' + size + ')' for size in sizes]
        require(Counter(job['name'] for job in jobs) == Counter(expected)
                and all(job['conclusion'] == 'success' and job['head_sha'] == sha
                        and job['run_id'] == int(run) for job in jobs), 'Missing or unsuccessful job')
        artifacts = fetch(route + '/artifacts')['artifacts']
        required = ['Worktact-unsigned'] + ['Synthetic-UI-' + size for size in sizes]
        require(Counter(item['name'] for item in artifacts) == Counter(required)
                and all(not item['expired'] and item['size_in_bytes'] > 0 for item in artifacts),
                'Missing, empty or expired evidence')
        for size in sizes:
            job = next(entry for entry in jobs if entry['name'] == 'simulator (' + size + ')')
            log = fetch('jobs/' + str(int(job['id'])) + '/logs', raw=True)
            lines = [re.sub(r'^\S+Z ', '', line).strip() for line in log.splitlines()]
            total = len(methods) + (units if size == 'Tests' else 0)
            expected_lines = [
                'UI group ' + group,
                'Verified unique test methods: ' + str(total),
                'Verified unique UI methods: ' + str(len(methods)),
                f'{size} synthetic screens: {len(screens)} of {len(screens)}'
            ]
            require(all(lines.count(line) == 1 for line in expected_lines), 'Missing verification output')
            observed = [m[1] for line in lines if (m := re.fullmatch(r'UI (test\w+) passed', line))]
            require(Counter(observed) == Counter(methods), 'UI method mismatch')
            all_methods[size].extend(observed)
            all_screens[size].extend(screens)
        complete.add(group)
    require(complete == set(groups), 'Missing group')
    for size in sizes:
        observed, screens = all_methods[size], all_screens[size]
        require(Counter(observed) == Counter(plan['methods']('all')), 'Incomplete UI coverage')
        require(len(screens) == len(set(screens)) == len(plan['partition'](plan['SCREENS'], 'all')),
                'Incomplete screenshot coverage')
    return units, len(all_methods['Tests']), len(all_screens['Tests'])


if __name__ == '__main__':
    try:
        sha = subprocess.check_output(['git', 'rev-parse', 'HEAD']).decode().strip()
        require(not subprocess.check_output(['git', 'status', '--porcelain']), 'Working tree changed')
        counts = validate(sha, sys.argv[1:])
    except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError):
        sys.exit('Matrix not verified. Check revision, successful jobs and complete evidence.')
    print('Verified matrix', sha, 'ordinary on Pro, UI and screenshots per size:', *counts)
