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
"""Explicit-state model checker for the FIFO reader/writer lock (libs/uti/sge_lock_fifo.cc, CS-3630).

It explores every interleaving of a few threads that take and release the lock and checks mutual
exclusion, the absence of deadlocks, the safety of the queue positions, FIFO order between writers,
that no reader is stranded in the queue and that try_lock never blocks.

The model describes the algorithm, not the C code: whoever changes the algorithm in
sge_lock_fifo.cc has to change the variant 'final' here as well.

Variants:
  final   - the algorithm of sge_lock_fifo.cc: a release wakes the readers that follow each other from
            the head of the queue as one batch, their positions stay occupied (queued, batch_count)
            until the last member is awake, signals go out after the mutex is released, the decision
            whether to queue comes before the wait for a free position, try_lock never queues
  revised - like final, but the wait for a free position comes before the decision whether to queue
  flawed  - batch wake-up where the releasing thread moves the head at once and the woken thread clears
            only its own position, queue-full check reader_waiting + writer_waiting == size (no queued);
            expected to lose a wake-up and hang (positions reused while a batch member sleeps)
  chain   - the algorithm before CS-3630: chain wake-up, signal under the mutex, the woken thread
            dequeues the head; expected to show a blocking reader try_lock

Model: a thread step = acquire the mutex and run the critical section until it either releases the mutex
or enters a condition wait (which releases it atomically). Because no transition can observe the
middle of a critical section, the mutex is free in every explored state and needs no explicit
variable. "Woken but not yet holding the mutex" is a separate state (pc KF / KS).
Post-unlock signals are separate steps of the unlocking thread (pc G), one per position, which can be
interleaved with anything. A signal on a condition without waiters is lost; with several waiters any one
of them is woken (nondeterministic). Spurious wake-ups are nondeterministic steps, bounded per run.
"""
import sys
from collections import deque

# thread pcs
S, WF, KF, WS, KS, H, G, D = 'S', 'WF', 'KF', 'WS', 'KS', 'H', 'G', 'D'
GN = ('head', 'tail', 'queued', 'batch', 'ra', 'wa', 'rw', 'ww', 'sig', 'waiting')


class Retry(Exception):
    pass


class St:
    """Mutable working copy of a state for one transition."""
    __slots__ = ('g', 'slots', 'th', 'sp', 'order', 'events', 'notes', 'choices', 'ci')

    def __init__(self, fz, choices):
        g, slots, th, sp, order = fz
        self.g = dict(zip(GN, g))
        self.slots = [list(x) for x in slots]
        self.th = [list(x) for x in th]
        self.sp = sp
        self.order = list(order)
        self.events = []
        self.notes = []
        self.choices = choices   # list of (taken, n) for replay
        self.ci = 0

    def choose(self, n):
        """Nondeterministic choice among n options (replayed via the choices list)."""
        if self.ci < len(self.choices):
            c = self.choices[self.ci][0]
        else:
            self.choices.append((0, n))
            c = 0
        self.ci += 1
        return c

    def freeze(self):
        return (tuple(self.g[k] for k in GN), tuple(tuple(x) for x in self.slots),
                tuple(tuple(x) for x in self.th), self.sp, tuple(self.order))


class Model:
    def __init__(self, variant, size, scripts, spurious, flawed_reader_uses_signaled=True):
        self.mq_first = (variant == 'final')       # must_queue decided before the ring-full wait
        self.v = 'revised' if variant == 'final' else variant
        self.size = size
        self.scripts = scripts            # per thread: list of (op, kind) op in 'L','T'; kind 'R','W'
        self.spurious = spurious
        self.frs = flawed_reader_uses_signaled

    def init(self):
        g = tuple(0 for _ in GN)
        slots = tuple((False, False) for _ in range(self.size))
        # thread: (pc, opi, idx, sigs)
        th = tuple((S if self.scripts[t] else D, 0, -1, ()) for t in range(len(self.scripts)))
        return (g, slots, th, self.spurious, ())

    # ---------------- helpers -----------------
    def kind(self, s, t):
        pc, opi, idx, sigs = s.th[t]
        return self.scripts[t][opi][1] == 'R'

    def isop_try(self, s, t):
        return self.scripts[t][s.th[t][1]][0] == 'T'

    def next_op(self, s, t):
        opi = s.th[t][1] + 1
        s.th[t] = [S if opi < len(self.scripts[t]) else D, opi, -1, ()]

    def wake_one_slot(self, s, idx, late):
        """pthread_cond_signal on slot[idx].cond."""
        ws = [t for t, x in enumerate(s.th) if x[0] == WS and x[2] == idx]
        if not ws:
            s.notes.append('lost signal slot%d' % idx)
            return
        c = s.choose(len(ws))
        t = ws[c]
        s.th[t][0] = KS
        if len(ws) > 1:
            s.notes.append('slot%d cond had %d waiters' % (idx, len(ws)))
        if late and not s.slots[idx][1]:
            s.notes.append('late signal slot%d -> spurious wake of T%d' % (idx, t))

    def wake_one_full(self, s):
        ws = [t for t, x in enumerate(s.th) if x[0] == WF]
        if not ws:
            return
        t = ws[s.choose(len(ws))]
        s.th[t][0] = KF

    def broadcast_full(self, s):
        for x in s.th:
            if x[0] == WF:
                x[0] = KF

    def is_full(self, s):
        g = s.g
        if self.v == 'revised':
            return g['queued'] == self.size
        return g['rw'] + g['ww'] == self.size

    def must_queue(self, s, r):
        g = s.g
        if r:
            if self.v == 'revised' or (self.v == 'flawed' and not self.frs):
                return g['wa'] + g['ww'] > 0
            return g['wa'] + g['ww'] + g['sig'] > 0
        return g['wa'] + g['ra'] + g['sig'] > 0

    def admit(self, s, t, r):
        # FIFO check: t's ticket vs. earlier pending tickets
        if t in s.order:
            p = s.order.index(t)
            earlier = s.order[:p]
            if not r and earlier:
                s.events.append(('P4 FIFO', 'writer T%d admitted before earlier T%s' % (t, earlier)))
            elif r and any(not self.kind(s, e) for e in earlier):
                s.events.append(('P4 FIFO', 'reader T%d admitted before earlier writer among T%s'
                                 % (t, earlier)))
            s.order.remove(t)
        if r:
            s.g['ra'] += 1
        else:
            s.g['wa'] += 1
        s.th[t] = [H, s.th[t][1], -1, ()]

    # ---------------- lock path -----------------
    def full_loop(self, s, t, r, trying):
        if self.mq_first and not self.must_queue(s, r):
            # final variant: a thread that needs no slot is admitted even when the ring is full
            s.order.append(t)
            self.admit(s, t, r)
            return
        if self.is_full(s):
            if trying:
                s.events.append(('P6 try_lock blocks', 'T%d waits for a free ring slot' % t))
            s.g['waiting'] += 1
            s.th[t][0] = WF
            return
        s.order.append(t)             # ticket
        if self.must_queue(s, r):
            if trying:
                s.events.append(('P6 try_lock blocks', 'T%d enqueues and waits in the ring' % t))
            g = s.g
            idx = g['tail']
            for u, x in enumerate(s.th):
                if u != t and x[0] in (WS, KS) and x[2] == idx:
                    s.events.append(('P3 slot safety', 'T%d writes slot%d still owned by waiting T%d'
                                     % (t, idx, u)))
            g['tail'] = (idx + 1) % self.size
            if self.v == 'revised':
                g['queued'] += 1
            s.slots[idx] = [r, False]
            g['rw' if r else 'ww'] += 1
            s.th[t][0] = WS
            s.th[t][2] = idx
            return
        self.admit(s, t, r)

    def step_start(self, s, t):
        r = self.kind(s, t)
        if self.isop_try(s, t):
            self.try_lock(s, t, r)
        else:
            self.full_loop(s, t, r, False)

    def step_woken_full(self, s, t):
        s.g['waiting'] -= 1
        self.full_loop(s, t, self.kind(s, t), self.isop_try(s, t))

    def step_woken_slot(self, s, t):
        r = self.kind(s, t)
        idx = s.th[t][2]
        g = s.g
        if not s.slots[idx][1]:
            s.th[t][0] = WS            # spurious / stale wake-up: wait again
            return
        g['rw' if r else 'ww'] -= 1
        if self.v == 'revised':
            s.slots[idx] = [False, False]
            g['sig'] -= 1
            if g['sig'] == 0:
                g['head'] = (g['head'] + g['batch']) % self.size
                g['queued'] -= g['batch']
                g['batch'] = 0
                if g['waiting'] > 0:
                    self.broadcast_full(s)
        elif self.v == 'flawed':
            s.slots[idx] = [False, False]
            g['sig'] -= 1
            if g['waiting'] > 0:
                self.broadcast_full(s)
        else:  # chain
            g['sig'] -= 1
            index = g['head']
            g['head'] = (g['head'] + 1) % self.size
            h = g['head']
            if s.slots[index][0] and g['rw'] > 0 and s.slots[h][0]:
                s.slots[h][1] = True
                g['sig'] += 1
                self.wake_one_slot(s, h, False)
            if g['waiting'] > 0:
                self.wake_one_full(s)
            s.slots[index] = [False, False]
        self.admit(s, t, r)

    # ---------------- try_lock -----------------
    def try_lock(self, s, t, r):
        g = s.g
        full = self.is_full(s)
        if r:
            blocked = g['wa'] + g['ww'] > 0
        else:
            blocked = g['wa'] + g['ra'] + g['sig'] > 0
        if self.mq_first:
            full = False               # final variant: try_lock never takes a slot
        if full or blocked:
            self.next_op(s, t)
            return
        if self.v == 'chain':
            # chain calls sge_fifo_lock_internal(do_mutex_lock=false) here
            self.full_loop(s, t, r, True)
        else:
            s.order.append(t)
            self.admit(s, t, r)

    # ---------------- unlock -----------------
    def step_unlock(self, s, t):
        r = self.kind(s, t)
        g = s.g
        g['ra' if r else 'wa'] -= 1
        sigs = ()
        if self.v == 'revised':
            if g['ra'] + g['wa'] + g['sig'] == 0 and g['queued'] > 0:
                h = g['head']
                if not s.slots[h][0]:
                    count = 1
                else:
                    count = 0
                    i = h
                    while count < g['queued'] and s.slots[i][0]:
                        count += 1
                        i = (i + 1) % self.size
                for k in range(count):
                    s.slots[(h + k) % self.size][1] = True
                g['sig'] = count
                g['batch'] = count
                sigs = tuple((h + k) % self.size for k in range(count))
        elif self.v == 'flawed':
            nw = g['rw'] + g['ww']
            if g['ra'] + g['wa'] + g['sig'] == 0 and nw > 0:
                h = g['head']
                if not s.slots[h][0]:
                    count = 1
                else:
                    count = 0
                    i = h
                    while count < nw and s.slots[i][0]:
                        count += 1
                        i = (i + 1) % self.size
                for k in range(count):
                    s.slots[(h + k) % self.size][1] = True
                g['sig'] = count
                g['head'] = (h + count) % self.size
                sigs = tuple((h + k) % self.size for k in range(count))
        else:
            if g['ra'] + g['wa'] + g['sig'] == 0 and g['rw'] + g['ww'] > 0:
                h = g['head']
                s.slots[h][1] = True
                g['sig'] += 1
                self.wake_one_slot(s, h, False)
        if sigs:
            s.th[t] = [G, s.th[t][1], -1, sigs]
        else:
            self.next_op(s, t)

    def step_signal(self, s, t):
        sigs = s.th[t][3]
        self.wake_one_slot(s, sigs[0], True)
        if len(sigs) > 1:
            s.th[t][3] = sigs[1:]
        else:
            self.next_op(s, t)

    # ---------------- transition relation -----------------
    def run_det(self, fz, fn, label):
        """Run fn on fz for every combination of nondeterministic choices."""
        out = []
        stack = [[]]
        while stack:
            ch = stack.pop()
            s = St(fz, list(ch))
            fn(s)
            # branch on new choice points
            for i in range(len(ch), len(s.choices)):
                taken, n = s.choices[i]
                for alt in range(taken + 1, n):
                    stack.append(s.choices[:i] + [(alt, n)])
            lab = label
            if len(s.choices) and any(n > 1 for _, n in s.choices):
                lab += ' choice' + str([c for c, _ in s.choices])
            out.append((s.freeze(), lab, s.events, s.notes))
        return out

    def succ(self, fz):
        """Return (list of successors, number of non-spurious successors)."""
        res = []
        th = fz[2]
        for t, x in enumerate(th):
            pc = x[0]
            kind = None
            if pc in (S, KF, KS, H, G):
                kind = self.scripts[t][x[1]][1]
            if pc == S:
                op = self.scripts[t][x[1]][0]
                res += self.run_det(fz, lambda s, t=t: self.step_start(s, t),
                                    'T%d %s(%s)' % (t, 'lock' if op == 'L' else 'try_lock', kind))
            elif pc == KF:
                res += self.run_det(fz, lambda s, t=t: self.step_woken_full(s, t),
                                    'T%d woken on full-cond, reacquires mutex' % t)
            elif pc == KS:
                res += self.run_det(fz, lambda s, t=t: self.step_woken_slot(s, t),
                                    'T%d woken on slot%d cond, reacquires mutex' % (t, x[2]))
            elif pc == H:
                res += self.run_det(fz, lambda s, t=t: self.step_unlock(s, t), 'T%d unlock(%s)' % (t, kind))
            elif pc == G:
                res += self.run_det(fz, lambda s, t=t: self.step_signal(s, t),
                                    'T%d post-unlock signal slot%d' % (t, x[3][0]))
        nonsp = len(res)
        if fz[3] > 0:
            for t, x in enumerate(th):
                if x[0] in (WF, WS):
                    def f(s, t=t):
                        s.th[t][0] = KF if s.th[t][0] == WF else KS
                        s.sp -= 1
                    res += self.run_det(fz, f, 'T%d SPURIOUS wake-up (%s)' % (
                        t, 'full-cond' if x[0] == WF else 'slot%d' % x[2]))
        return res, nonsp

    # ---------------- state invariants -----------------
    def check(self, fz):
        g = dict(zip(GN, fz[0]))
        slots, th = fz[1], fz[2]
        v = []
        if g['wa'] > 1 or (g['wa'] == 1 and g['ra'] > 0):
            v.append(('P1 mutual exclusion', 'wa=%d ra=%d' % (g['wa'], g['ra'])))
        if g['sig'] < 0 or g['ra'] < 0 or g['wa'] < 0 or g['waiting'] < 0:
            v.append(('counter', 'negative counter %s' % g))
        nr = sum(1 for t, x in enumerate(th) if x[0] in (WS, KS) and self.scripts[t][x[1]][1] == 'R')
        nw = sum(1 for t, x in enumerate(th) if x[0] in (WS, KS) and self.scripts[t][x[1]][1] == 'W')
        if nr != g['rw'] or nw != g['ww']:
            v.append(('counter', 'rw/ww=%d/%d vs threads in ring %d/%d' % (g['rw'], g['ww'], nr, nw)))
        nwf = sum(1 for x in th if x[0] in (WF, KF))
        if nwf != g['waiting']:
            v.append(('counter', 'waiting=%d vs %d' % (g['waiting'], nwf)))
        ha = sum(1 for t, x in enumerate(th) if x[0] in (H, ) and self.scripts[t][x[1]][1] == 'R')
        hw = sum(1 for t, x in enumerate(th) if x[0] in (H, ) and self.scripts[t][x[1]][1] == 'W')
        if ha != g['ra'] or hw != g['wa']:
            v.append(('counter', 'ra/wa=%d/%d vs holders %d/%d' % (g['ra'], g['wa'], ha, hw)))
        idxs = [x[2] for x in th if x[0] in (WS, KS)]
        if len(set(idxs)) != len(idxs):
            v.append(('P3 slot safety', 'two threads in the wait loop of the same slot %s' % idxs))
        nsig = sum(1 for x in th if x[0] in (WS, KS) and slots[x[2]][1])
        if self.v == 'revised':
            q, sz = g['queued'], self.size
            if not (0 <= q <= sz) or (g['head'] + q) % sz != g['tail']:
                v.append(('counter', 'queued=%d head=%d tail=%d' % (q, g['head'], g['tail'])))
            occ = set((g['head'] + k) % sz for k in range(q))
            if not set(idxs) <= occ:
                v.append(('counter', 'waiting thread outside [head,tail): %s vs %s' % (idxs, sorted(occ))))
            if nsig != g['sig'] or g['sig'] > g['batch']:
                v.append(('counter', 'sig=%d batch=%d signaled waiters=%d' % (g['sig'], g['batch'], nsig)))
            if g['batch'] > q:
                v.append(('counter', 'batch %d > queued %d' % (g['batch'], q)))
            if len(idxs) != q - (g['batch'] - g['sig']):
                v.append(('counter', 'queued=%d but %d threads in ring, batch=%d sig=%d'
                          % (q, len(idxs), g['batch'], g['sig'])))
        else:
            if not (0 <= g['rw'] + g['ww'] <= self.size):
                v.append(('counter', 'rw+ww=%d' % (g['rw'] + g['ww'])))
            if nsig != g['sig'] and self.v == 'flawed':
                v.append(('counter', 'sig=%d signaled waiters=%d' % (g['sig'], nsig)))
        # P5 stranding: reader in the ring, not signaled, no writer active/waiting, nobody signaled
        if g['wa'] == 0 and g['ww'] == 0 and g['sig'] == 0:
            for t, x in enumerate(th):
                if x[0] in (WS, KS) and self.scripts[t][x[1]][1] == 'R' and not slots[x[2]][1]:
                    v.append(('P5 stranding', 'reader T%d unsignaled in slot%d, no writer, sig=0' % (t, x[2])))
                    break
        # P5 stronger form: drop the sig==0 condition (only signaled readers may wait without a writer)
        if g['wa'] == 0 and g['ww'] == 0:
            for t, x in enumerate(th):
                if x[0] in (WS, KS) and self.scripts[t][x[1]][1] == 'R' and not slots[x[2]][1]:
                    v.append(('P5s stranding (no sig==0 cond)',
                              'reader T%d unsignaled in slot%d, no writer active/waiting, sig=%d'
                              % (t, x[2], g['sig'])))
                    break
        # P5 literal form: any reader still in the wait loop while no writer is active or waiting
        if g['wa'] == 0 and g['ww'] == 0:
            for t, x in enumerate(th):
                if x[0] in (WS, KS) and self.scripts[t][x[1]][1] == 'R':
                    v.append(('P5lit (informational)', 'reader T%d in ring (signaled=%s), no writer'
                              % (t, slots[x[2]][1])))
                    break
        return v

    def fmt(self, fz):
        g = dict(zip(GN, fz[0]))
        gs = ' '.join('%s=%d' % (k, g[k]) for k in GN if not (self.v != 'revised' and k in ('queued', 'batch')))
        sl = ''.join(('r' if a else 'w' if b is not None else '.') + ('*' if b else ' ') for a, b in fz[1])
        sl = ' '.join(('%s%s' % ('R' if a else '-', '!' if b else '')) for a, b in fz[1])
        ths = ' '.join('T%d:%s%s%s' % (t, x[0], ('@%d' % x[2]) if x[2] >= 0 else '',
                                      ('sig%s' % list(x[3])) if x[3] else '') for t, x in enumerate(fz[2]))
        return '%s | slots[%s] | %s | spur=%d' % (gs, sl, ths, fz[3])


def explore(m, max_states=20_000_000, stop_first=False, quiet=False):
    init = m.init()
    parent = {init: None}
    q = deque([init])
    viol = {}       # kind -> (state, label, detail) first (shortest) found
    deadlocks = []
    terminal_bad = 0
    notes = {}
    n = 0
    while q:
        fz = q.popleft()
        n += 1
        for k, d in m.check(fz):
            if k not in viol:
                viol[k] = (fz, None, d)
        succs, nonsp = m.succ(fz)
        if nonsp == 0 and any(x[0] != D for x in fz[2]):
            deadlocks.append(fz)
            if 'P2 deadlock' not in viol:
                viol['P2 deadlock'] = (fz, None, 'no thread can proceed without a spurious wake-up')
        if not succs and any(x[0] != D for x in fz[2]):
            terminal_bad += 1
        for nfz, lab, ev, nt in succs:
            for x in nt:
                key = x.split(' T')[0].split(' slot')[0] if 'late' in x else x.split(' slot')[0].split(' cond')[0]
                key = 'late signal -> spurious wake' if 'late' in x else ('cond with >1 waiter' if 'waiters' in x else 'lost signal')
                notes[key] = notes.get(key, 0) + 1
            if nfz not in parent:
                parent[nfz] = (fz, lab)
                q.append(nfz)
            for k, d in ev:
                if k not in viol:
                    viol[k] = (nfz, None, d)
        if stop_first and viol:
            break
        if len(parent) > max_states:
            print('STATE LIMIT'); break
    return dict(states=len(parent), viol=viol, deadlocks=len(deadlocks), terminal_bad=terminal_bad,
                notes=notes, parent=parent, truncated=len(parent) > max_states)


def trace(m, parent, fz):
    path = []
    while parent[fz] is not None:
        p, lab = parent[fz]
        path.append((lab, fz))
        fz = p
    lines = ['  init: ' + m.fmt(fz)]
    for lab, s in reversed(path):
        lines.append('  %-48s -> %s' % (lab, m.fmt(s)))
    return '\n'.join(lines)


def has_cycle(m, init_parent):
    """Iterative DFS over the explored graph to detect cycles (possible livelock)."""
    color = {}
    for root in [next(iter(init_parent))]:
        stack = [(root, iter([s for s, _, _, _ in m.succ(root)[0]]))]
        color[root] = 1
        while stack:
            node, it = stack[-1]
            nxt = next(it, None)
            if nxt is None:
                color[node] = 2
                stack.pop()
                continue
            c = color.get(nxt, 0)
            if c == 1:
                return True
            if c == 0:
                color[nxt] = 1
                stack.append((nxt, iter([s for s, _, _, _ in m.succ(nxt)[0]])))
    return False


def parse_threads(spec):
    """'W:LL,R:LL,R:LT' -> scripts."""
    out = []
    for part in spec.split(','):
        k, ops = part.split(':')
        out.append([(o, k) for o in ops])
    return out


def main():
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument('variant', choices=['final', 'revised', 'flawed', 'chain'])
    ap.add_argument('size', type=int)
    ap.add_argument('threads', help="e.g. W:LL,R:LL,R:LT  (L=lock/unlock cycle, T=try_lock attempt)")
    ap.add_argument('--spurious', type=int, default=1)
    ap.add_argument('--cycle', action='store_true', help='also check for cycles (livelock)')
    ap.add_argument('--flawed-reader-nosig', action='store_true')
    ap.add_argument('--max', type=int, default=20_000_000)
    a = ap.parse_args()
    m = Model(a.variant, a.size, parse_threads(a.threads), a.spurious, not a.flawed_reader_nosig)
    r = explore(m, a.max)
    print('variant=%s size=%d threads=%s spurious<=%d : states=%d deadlocks=%d terminal_not_done=%d'
          % (a.variant, a.size, a.threads, a.spurious, r['states'], r['deadlocks'], r['terminal_bad']))
    print('  notes:', r['notes'])
    if not r['viol']:
        print('  RESULT: all checks pass')
    for k, (fz, _, d) in sorted(r['viol'].items()):
        print('  VIOLATION %s: %s' % (k, d))
        print(trace(m, r['parent'], fz))
    if a.cycle:
        print('  cycle in state graph:', has_cycle(m, r['parent']))


if __name__ == '__main__':
    main()
