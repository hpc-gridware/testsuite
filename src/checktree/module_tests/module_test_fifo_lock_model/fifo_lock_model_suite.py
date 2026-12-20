#!/usr/bin/env python3
#___INFO__MARK_BEGIN_NEW__
###########################################################################
#
#  Copyright 2026 HPC-Gridware GmbH
#
#  Licensed under the Apache License, Version 2.0 (the "License");
#  you may not use this file except in compliance with the License.
#  You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
#  Unless required by applicable law or agreed to in writing, software
#  distributed under the License is distributed on an "AS IS" BASIS,
#  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
#  See the License for the specific language governing permissions and
#  limitations under the License.
#
###########################################################################
#___INFO__MARK_END_NEW__

"""Runs fifo_lock_model.py over a fixed set of configurations and compares each result with its expectation.

- 'final' (the algorithm of sge_lock_fifo.cc) must pass every check: no violation except the
  informational one, no deadlock, every run ends with all threads done, no cycle in the state graph.
- 'flawed' must hang and reuse a queue position: this proves that the checker finds that class of bug.
- 'chain' (the algorithm before CS-3630) must pass lock/unlock, and must show the blocking reader
  try_lock where try locks are involved: this proves that the model of the old code is faithful.

Prints one line per configuration, "ok" or "FAILED", and the traces of unexpected violations.
Exit status 0 if every configuration met its expectation, 1 otherwise.
"""
import os
import sys
from concurrent.futures import ProcessPoolExecutor

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fifo_lock_model as mc   # noqa: E402

# violations that are expected in every variant: a signaled reader that is not awake yet is in the queue
INFORMATIONAL = {'P5lit (informational)'}

# (variant, queue size, threads, spurious wake-up bound, expectation)
#   clean       - no violation besides INFORMATIONAL, no deadlock, all runs complete, no cycle
#   chain_clean - like clean, but the short stranding of the chain wake-up (stronger form) is allowed
#   hang        - a deadlock and a slot safety violation are found
#   try_blocks  - only a blocking try_lock (and the stranding it causes) is found, no deadlock
# A configuration that hits the state limit is never as expected: its exploration is incomplete.
CONFIGS = [
    ('final', 2, 'W:LL,R:LL,R:LL', 2, 'clean'),
    ('final', 2, 'W:LT,R:LL,R:TL,W:L', 1, 'clean'),
    ('final', 2, 'R:LL,R:LL,W:LL,W:L', 1, 'clean'),
    ('final', 3, 'W:LL,R:LL,R:LL,W:L', 2, 'clean'),
    ('final', 3, 'W:LL,R:LT,R:TL,W:LT', 1, 'clean'),
    ('final', 3, 'W:L,R:L,R:L,W:L,W:L', 1, 'clean'),
    ('final', 3, 'R:L,R:L,W:L,R:L,W:L,R:L', 0, 'clean'),
    ('final', 4, 'W:L,R:L,R:L,R:L,W:L,W:L', 1, 'clean'),
    ('flawed', 3, 'W:L,R:L,R:L,W:L,W:L', 0, 'hang'),
    ('flawed', 4, 'W:L,R:L,R:L,R:L,W:L,W:L', 0, 'hang'),
    ('chain', 3, 'W:LL,R:LL,R:LL,W:L', 2, 'chain_clean'),
    ('chain', 3, 'W:LL,R:LT,R:TL,W:LT', 1, 'try_blocks'),
]


def run(cfg):
    """Explores one configuration.

    @param cfg one entry of CONFIGS
    @return (cfg, ok, summary, details) with details the traces of unexpected violations
    """
    variant, size, threads, spurious, expect = cfg
    m = mc.Model(variant, size, mc.parse_threads(threads), spurious)
    r = mc.explore(m, max_states=3_000_000)
    kinds = set(r['viol'])
    unexpected = kinds - INFORMATIONAL
    cycle = mc.has_cycle(m, r['parent']) if expect == 'clean' else False
    if expect == 'clean':
        ok = not unexpected and r['deadlocks'] == 0 and r['terminal_bad'] == 0 and not cycle
    elif expect == 'hang':
        ok = 'P2 deadlock' in kinds and 'P3 slot safety' in kinds
        unexpected = set()
    elif expect == 'chain_clean':
        # the chain wake-up strands a reader behind a signaled one for a moment (stronger form only)
        unexpected -= {'P5s stranding (no sig==0 cond)'}
        ok = not unexpected and r['deadlocks'] == 0 and r['terminal_bad'] == 0
    else:   # try_blocks
        ok = 'P6 try_lock blocks' in kinds and r['deadlocks'] == 0 and \
             not (unexpected - {'P6 try_lock blocks', 'P5s stranding (no sig==0 cond)'})
        unexpected = set()
    if r['truncated']:
        ok = False
    summary = ('%s %s size=%d threads=%s spurious<=%d expect=%s: states=%d deadlocks=%d violations=%s%s'
               % ('ok    ' if ok else 'FAILED', variant, size, threads, spurious, expect, r['states'],
                  r['deadlocks'], ','.join(sorted(kinds)) or '-', ' CYCLE' if cycle else '') + (' STATE LIMIT' if r['truncated'] else ''))
    details = ''
    if not ok:
        for k in sorted(unexpected):
            fz, _, d = r['viol'][k]
            details += '  VIOLATION %s: %s\n%s\n' % (k, d, mc.trace(m, r['parent'], fz))
    return cfg, ok, summary, details


def main():
    """Runs all configurations in parallel and prints the results in the order of CONFIGS.

    @return the exit status, 0 if every configuration met its expectation
    """
    workers = min(len(CONFIGS), os.cpu_count() or 1)
    failed = 0
    with ProcessPoolExecutor(max_workers=workers) as ex:
        for _, ok, summary, details in ex.map(run, CONFIGS):
            print(summary, flush=True)
            if not ok:
                failed += 1
                print(details, end='', flush=True)
    print('RESULT: %d of %d configurations as expected' % (len(CONFIGS) - failed, len(CONFIGS)))
    return 0 if failed == 0 else 1


if __name__ == '__main__':
    sys.exit(main())
