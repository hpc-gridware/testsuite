# Testsuite Reports: Data Formats

Status: accepted 2026-10-22 (CS-2936).

The reporting chain has three separate steps:

1. **Record**: every testsuite invocation writes what it ran and what came out.
2. **Merge**: one or more report directories of the same run are combined into
   one result, taking the verdict of the last attempt per unit.
3. **Render**: the merged result plus an optional test-case catalog become
   Markdown reports and a zip (section 4).
4. **Combine** (optional): the merged results of several runs of one product
   source state, the catalog and manual evidence files become one combined
   result for the acceptance criteria, which render reads like a merged one
   (section 5).

This document fixes the data formats that connect the steps: the
**record stream** (written by the Tcl framework and by C/C++ module tests),
the **merged result** (written by merge, read by render and combine), the
**catalog** (written by a project-specific parser, read by render and
combine), the **combined result** (written by combine, read by render) and
the **manual evidence files** (written by hand, read by combine). Examples
are in `examples/`.

All files are UTF-8 JSON. Every top-level object carries
`"format": "ts-report/<kind>/<major>"`; a reader rejects a kind or major version it
does not know. The record stream and the catalog are at version 1, the merged
result at version 2, which added the verdict `not_implemented`; render reads
merged results of version 1 and 2. The record stream stayed at 1: a merge that
does not know `not_implemented` takes such a unit as `passed`, which is what
the testsuite itself says about it. The combined result is at version 1. Times are ISO 8601 with milliseconds and an offset
(`2026-10-22T14:03:11.204+02:00`); durations are seconds as numbers.

## 1. Record stream

### 1.1 Location and naming

```
<results_dir>/reports/<run_id>/<invocation_id>.jsonl
```

- `run_id` comes from `TS_REPORT_RUN_ID`. With only `TS_REPORT=1` set, the
  invocation uses its own start time (`YYYYMMDD-HHMMSS`) as run id.
- `invocation_id` is `<host>-<pid>-<epoch_ms>` and identifies one testsuite
  process. A fleet run starts many of them per runner (one per ctest unit),
  each writing its own file, so no file has two writers.
- Recording is off unless `TS_REPORT_RUN_ID` or `TS_REPORT=1` is set. A run
  without either writes nothing new.
- At start, a recording testsuite prints its run id and report directory, so a
  hand run shows where its data goes.

Hand runs:

- With only `TS_REPORT=1`, every invocation is a run of its own, in its own
  directory.
- To combine several hand invocations into one run, set the same
  `TS_REPORT_RUN_ID` for all of them (e.g. `pilot-1`).
- An interactive menu session is one invocation, so one run id and one file.
  Repeating a unit there gives several attempts with `attempt` 0; merge takes
  the one that ended last.
- The line wrapper (`<line>[-<feature>] check|test …`) has a switch
  `--report[=<run_id>]` that sets these variables, so they need not be passed
  through `ssh`. It is part of the fleet tooling, not of the testsuite; so is
  the fleet run, which names the run and its phases as attempts 1 to 3.

### 1.2 Why a line stream

The file is JSON Lines: one JSON object per line, appended and flushed as
events happen. A killed or interrupted invocation therefore leaves every
event up to the kill, and merge can tell an interrupted unit (start without
end) from one that never started. A single JSON document per function would
be lost entirely on a kill and would need a rewrite per event.

A trailing line that is not valid JSON (cut off by the kill) is ignored by
merge and reported as a warning.

### 1.3 Line types

Every line has `"type"` and `"t"` (time). Lines of one file appear in this
order: `invocation`, then any number of `selection` lines, then per check
`phase` (`setup`), per level `unit_start` … `unit_end`, `phase` (`cleanup`),
`cleanup_check`; finally `invocation_end`. A `selection` line may also appear
between checks.

A check may run other checks while one of its units is open: a reinstall
(`installer_reinstall_fresh_cluster`) runs the INSTALL checks through
`run_test`. Their lines, from `selection` to `cleanup_check`, then stand
between the outer `unit_start` and `unit_end`; the recorder keeps the outer
unit's state across them, and merge treats a check that starts inside an open
unit as nested and resumes the outer unit after it.

Setup, cleanup and the cleanup check belong to the **check**, not to a level:
the framework runs the check's `setup`, then every selected level, then the
check's `cleanup` and `check_if_test_cleaned_up`. Those lines therefore carry
`check` and the `levels` they cover and stand outside the units.

| type | when | content |
|---|---|---|
| `invocation` | first line | provenance, attempt (the manifest head) |
| `setup` | optional, before the units of a check that reconfigured the cluster | the effective cluster setup |
| `selection` | after `invocation`, or when a check is entered | units the invocation intends to run |
| `phase` | setup, setup_level, cleanup_level, cleanup | phase name, result |
| `unit_start` | before the level setup | check, level, metadata |
| `function_start` | before a check function | function name, index |
| `command` | per spawned command | host, user, command, status, times |
| `poll` | per finished poll context | condition, timeout, outcome, count |
| `step` | per finished step context | description, outcome, count |
| `error` | per raised error | level, origin, message |
| `function_end` | after a check function | verdict, duration |
| `unit_end` | after the level cleanup | level verdict |
| `cleanup_check` | after the check's cleanup | result, messages, levels |
| `invocation_end` | last line | exit status |

#### `invocation` (the manifest)

```json
{"format": "ts-report/record/1", "type": "invocation", "t": "...",
 "run_id": "20261022-140000",
 "invocation_id": "ts-48211-1792663391204",
 "attempt": 1, "attempt_label": "phase1",
 "producer": "testsuite",
 "provenance": {
   "ts_host": "ts", "ts_user": "ebablick",
   "product": "GCS", "product_version": "9.1.7",
   "product_root": "/usr/local/testsuite/8070/inst",
   "build": {"file": "/usr/local/testsuite/8070/inst/util/build-info/lx-amd64.json",
             "format": "gcs-build-info/1", "arch": "lx-amd64", "product_variant": "GCS",
             "build_type": "Debug", "lto": {"option": true, "effective": false},
             "options": {"ENABLE_TOM_STATS": false, "WITH_OPENSSL": true, "...": true},
             "compiler": {"id": "GNU", "version": "15.2.0"},
             "build_host": "build-lx-amd64", "build_time": "2026-12-21T18:02:11Z",
             "sources": [{"repo": "clusterscheduler", "commit": "<full sha>", "dirty": false},
                         {"repo": "gcs-extensions", "commit": "<full sha>", "dirty": false}]},
   "sources": [
     {"repo": "clusterscheduler", "commit": "1a2b3c4d", "dirty": false},
     {"repo": "testsuite", "commit": "5e6f7a8b", "dirty": true}],
   "cluster": {"name": "p8070", "qmaster_host": "host-0012",
               "execd_hosts": ["host-0013", "host-0014"],
               "submit_hosts": ["host-0012"]},
   "setup": {"spooling_method": "postgres",
             "spool_database": {"entry": "db-00", "host": "db-00", "port": 5432,
                                "name": "spool_8070"},
             "shadow_hosts": ["host-0013"], "admin_hosts": ["ts"],
             "submit_hosts": ["host-0015"],
             "product_variant": "GCS", "openssl": true,
             "spool_dirs": {
               "qmaster": {"host": "host-0012", "path": "/var/spool/ts/8070/qmaster",
                           "fs": "local", "fs_type": "xfs"},
               "execd": [{"host": "host-0013", "path": "/var/spool/ts/8070/execd/host-0013",
                          "fs": "local", "fs_type": "xfs"}]}},
   "hosts": [
     {"name": "host-0012", "roles": ["qmaster"], "cores": 8, "memory_mb": 15731,
      "arch": "x86_64", "sge_arch": "lx-amd64", "os": "Rocky Linux 8.10 (Green Obsidian)",
      "collected": "2026-12-21T19:00:02.113+01:00"},
     {"name": "ts", "roles": ["admin"], "error": "no answer (exit status -1)",
      "collected": "2026-12-21T19:00:03.020+01:00"}],
   "declared": ["exclusive cluster"],
   "results_dir": "/home/ebablick/Clion/91x-features/ts-reports/results",
   "config": {"master_host": "host-0012", "commd_port": "8070", "...": "..."}}}
```

- `attempt` is an integer order (`TS_REPORT_ATTEMPT`, default `0`); merge takes
  the highest. `attempt_label` is free text (`TS_REPORT_ATTEMPT_LABEL`,
  default `interactive`), e.g. the gcs-testrun phase.
- `producer` is `testsuite` or `module_test` (section 1.5).
- `dirty` says whether the working tree had uncommitted changes.

The fields `build`, `setup`, `hosts` and `config` (CS-3390) and `declared`
(CS-3663) are optional; a reader must not rely on them, and streams written
before them lack them.

- `build` is the build information of the qmaster host's architecture, the
  file `$SGE_ROOT/util/build-info/<arch>.json` that the build writes and
  installs (CS-3664, format `gcs-build-info/1`, described in
  `clusterscheduler/cmake/BuildInfo.cmake`), embedded as it is, plus `file`,
  its path. Absent when the installation has no such file (built before the
  file existed); it is never guessed. A file that is not one complete JSON
  object is left out too, and `build_note` says why. `lto.effective` says whether link time
  optimization was really applied, `options` holds every `WITH_*` and
  `ENABLE_*` option of the build, `sources` the commits the binaries were
  built from (absent when the build had no git), which may differ from the
  provenance's own `sources`, the checkouts at test time.
- `setup` is the cluster setup the units run with, from the testsuite
  configuration: `spooling_method`; for `postgres` the `spool_database` (the
  `ts_db_config` entry, its host and port and the per-cluster database name,
  never user or password); `shadow_hosts`, `admin_hosts` (admin-only hosts)
  and `submit_hosts` (submit-only hosts); `product_variant` (`GCS` with
  extensions, else `OCS`; from `build` when there is one) and `openssl`
  (`WITH_OPENSSL` of `build`, absent without it); `spool_dirs`, the qmaster
  spool directory and the execd spool directory of every execution host, each
  with its `host`, `path`, `fs` and `fs_type`, the type reported on that
  host for the nearest existing directory of the path (`stat -f -c %T` on Linux, else
  the product's `fstype`). `fs` is `local` for a known local file system
  (ext2/3/4, xfs, btrfs, zfs, tmpfs, ufs, ...), `nfs` for NFS and autofs,
  `network` for another network or cluster file system (CIFS/SMB, Lustre,
  GPFS, CephFS, BeeGFS, FUSE) and `unknown` for anything else, including no
  answer and numeric file system magics. A check that changes the setup records the new one in a `setup`
  line.
- `hosts` lists every distinct host of the cluster configuration once, in the
  order qmaster, shadow, execd, submit, admin, with its `roles` (`qmaster`,
  `shadow`, `execd`, `submit`, `admin`), `cores` (`nproc`), `memory_mb`
  (`MemTotal`), `arch` (`uname -m`), `sge_arch` (the product's architecture
  string), `os` (`PRETTY_NAME` of `/etc/os-release`) and `collected`, the
  time the facts were taken. One remote command per host; a host that does
  not answer has `error` instead of the facts. The facts are taken once per
  run and cluster and kept in the run directory (`.hosts-<cluster>.tcl`), so
  the later invocations of a run (a fleet runner starts many) carry the same
  facts and `collected` time. Facts with an `error` or without `sge_arch` are
  not kept, so the next invocation asks again; a malformed cache file counts
  as absent and is written again.
- `config` is the complete testsuite configuration (`ts_config`, the value
  entries only), with every entry left out whose name or value looks like a
  secret (password, `pw`, token, private key material, wallet, credentials,
  user and password in a URL).
  **Internal only**: a renderer shows it in the internal tree at most, never
  in a report for the customer.
- `declared` lists the preconditions of the run that the provenance cannot
  derive and whoever starts the run declares. The only one today is
  `exclusive cluster` (nothing else ran on the cluster, as a measurement
  needs), written when `TS_REPORT_EXCLUSIVE=1` is set. Absent otherwise.

#### `setup`

```json
{"type": "setup", "t": "...", "spooling_method": "berkeleydb",
 "shadow_hosts": [], "admin_hosts": ["ts"], "submit_hosts": [],
 "product_variant": "GCS", "openssl": true,
 "spool_dirs": {"qmaster": {"...": "..."}, "execd": [{"...": "..."}]}}
```

Optional. A check that reconfigures the cluster before its units (switches the
spooling method, reinstalls with other hosts) writes one with `tsrec_setup`
after the change: the fields of `provenance.setup`, read from the
configuration at that moment, plus any fields the check passes. The spool
directories with their file system types and the host facts are those of the
invocation start; a check that moves the spool directories passes
`spool_dirs` itself. It applies to
every unit that starts after it in the same stream, up to the next `setup`
line; units before the first one run with `provenance.setup`. It stands
outside units and is no event of a unit; `tsrec_setup` runs nothing on the
hosts.

#### `selection`

```json
{"type": "selection", "t": "...", "source": "command_line",
 "units": [{"check": "functional/sharetree", "level": 0},
           {"check": "functional/qconf", "level": 2}]}
```

What the invocation intends to run. Merge checks completeness against the
union of all `selection` lines of the run. `source` is

- `command_line`: the `check <path> <level>` pairs of the invocation, written
  right after `invocation` (this is how `gcs-run-unit` starts bundles), so a
  unit of a bundle killed midway shows up as `not_run`;
- `run_test`: written when the framework enters a check, with the levels it
  will run. This covers menu and category runs.

Known limit: when a menu or category run is killed, the checks it had not
reached yet appear nowhere, because their selection is only written on entry.

#### `unit_start`

A unit is one check at one level, the smallest thing a testsuite invocation
selects.

```json
{"type": "unit_start", "t": "...",
 "check": "functional/sharetree", "check_path": "/home/.../checktree/functional/sharetree",
 "level": 0, "description": "share tree basics",
 "categories": ["SYSTEM", "VERIFIED"],
 "functions": ["sharetree_basic", "sharetree_modify"],
 "test_cases": {"sharetree_modify": [{"id": "STR-03", "relation": "covers"},
                                     {"id": "STR-04", "relation": "prepares"}]}}
```

- `test_cases` comes from `check_test_cases(<function>)` in the check and is
  absent when the check declares none. `relation` is `covers` (the function
  verifies the case) or `prepares` (it verifies a precondition only).

**Stubs.** A test case of a specification whose test is not written yet gets
a check function that names the case in `check_test_cases`, calls
`ts_not_implemented <reason>` and returns. Its `function_end` says
`not_implemented` and carries the `reason`; a level whose functions all did
so ends `not_implemented`. To the testsuite the function passed: it raises no
error, so a fleet run does not repeat it and the ledger records it as passed.
The report shows it in both audiences, with a count in the result line, so a
stub cannot stay unseen. A stub carries the categories of the real test (e.g.
`RBAC VERIFIED`), so a run of that category selects it.

#### `phase`

```json
{"type": "phase", "t": "...", "check": "functional/sharetree", "levels": [0],
 "phase": "setup", "result": "ok", "return": 1}
```

`phase` is `setup` or `cleanup` (check-wide, with `levels`) or `setup_level` or
`cleanup_level` (inside a unit, with `level`). `result` is `ok`, `skip` (setup
returned 99) or `error`. A check-wide `setup` error makes every listed unit
`failed`.

A `setup_level` line also carries `functions`, the check functions as they
stand after the level setup. A check may choose its functions per level there,
while `unit_start` records the list the check declared before; merge takes the
`setup_level` list where there is one.
Streams from before this field keep the `unit_start` list.

#### `function_start` / `function_end`

```json
{"type": "function_start", "t": "...", "function": "sharetree_modify", "index": 2}
{"type": "function_end", "t": "...", "function": "sharetree_modify",
 "verdict": "failed", "duration": 12.418}
```

Function verdicts:

| verdict | meaning |
|---|---|
| `passed` | no error raised |
| `failed` | at least one `SEVERE` or `WARNING` error |
| `unsupported` | only `CONFIG` errors: the environment cannot run it |
| `not_implemented` | no error, and the function called `ts_not_implemented`; `reason` says what is missing |
| `tcl_error` | the function raised a Tcl error |
| `not_run` | an earlier function stopped the unit (merge also sets it for units missing entirely) |
| `interrupted` | set by merge only: the function started but has no `function_end` |

#### `command`

```json
{"type": "command", "t": "...", "function": "sharetree_modify",
 "host": "host-0012", "user": "ebablick", "root": false,
 "command": "qconf", "args": "-mstnode /soca=200", "cwd": "/tmp",
 "start": "...", "end": "...", "exit": 0, "timed_out": false,
 "background": false, "interactive": false, "framework": false,
 "poll": 3, "diagnostic": false,
 "output": {"bytes": 312, "excerpt": "...", "truncated": false}}
```

- `function` is the check function, or the phase name while a phase runs.
  Errors raised by the post-check cleanup checks carry `cleanup_check`.
- `poll` is the id of the innermost enclosing poll context, `step` that of the
  innermost step context; each is absent outside one.
- `framework` marks commands the testsuite framework runs, not the check
  itself: around a check, the cleanup baseline before the setup (`function`
  is `main`) and the post-check cleanup checks (`cleanup_check`); inside a
  check function, the error mail of the logging, the result marker, and the
  lookups of message texts (`translate`, running `infotext`) and of host
  names (`resolve_host`, running `gethostbyname`).
- `interactive` marks a session a check drives itself through
  `open_remote_spawn_process`; it has no `exit` (null) and no `output`.
- `user` is the user the command really ran as, after the testsuite mapped
  special user names (e.g. `ts_def_con`).
- `diagnostic` marks commands a helper runs only to explain a failure (for
  example `qstat -f` after a `wait_for_jobstart` timeout); the helper wraps
  them in `tsrec_diagnostic`.
- `exit` is null when the status is unknown (interactive sessions).
- `output.excerpt` holds at most 4 KiB (first 2 KiB and last 2 KiB);
  `truncated` says whether bytes were dropped.
- `command` lines appear when the command finishes; `start` keeps the order
  of overlapping background commands readable.

#### `poll`

```json
{"type": "poll", "t": "...", "id": 3, "parent": null,
 "function": "sharetree_modify", "helper": "wait_for_jobstart",
 "framework": false, "condition": "job 1234 running", "timeout": 60,
 "start": "...",
 "end": "...", "outcome": "met", "commands": 7}
```

A poll context covers one call of a `wait_for_*` helper: the helper opens it
with `tsrec_poll_begin` once it knows its effective timeout, and it closes
when the helper returns, on any path. `timeout` is that effective value in
seconds, after `ts_scale_timeout`. `parent` links a nested context.
`commands` counts the commands recorded directly inside the context.
`framework` has the same meaning as for `command`.

`outcome` is

- `ruled_out` if the helper stopped before its deadline because it found
  that the condition cannot become true (`wait_for_jobstart` with
  `verify_after`, when `qalter -w p` finds no suitable queue for the job);
- `timeout` if a timeout error was raised inside the context, or if the
  deadline was reached without an error (a helper called with its error
  check switched off, e.g. to show that a job does not start);
- `error` if any other error was raised inside the context;
- `met` otherwise.

The helpers count whole seconds, so the deadline counts as reached up to one
second early. A helper that gives up early without raising an error (an
invalid job id with the error check off) reads as `met`.

#### `step`

```json
{"type": "step", "t": "...", "id": 4, "parent": null,
 "function": "qsub_sync_failover", "helper": "shutdown_qmaster",
 "framework": false, "description": "stop qmaster on host-0012",
 "start": "...", "end": "...", "outcome": "ok", "commands": 9}
```

A step context covers one call of a helper that carries out one action of
a check with commands of its own: `startup_qmaster`, `shutdown_qmaster`,
`startup_execd` and `shutdown_execd` open one with `tsrec_step_begin` (pid
files, process lists, the stop or start command). It closes when the helper
returns. Steps and poll contexts share one id space and one stack: `parent`
is the enclosing context of either kind, so a wait inside a step and a step
inside a wait both nest. `commands` counts the commands recorded directly
inside. `outcome` is `error` if any error was raised inside the step, `ok`
otherwise.

#### `error`

```json
{"type": "error", "t": "...", "function": "sharetree_modify",
 "level": "SEVERE", "origin": "assertion",
 "message": "share of /soca is 100, expected 200"}
```

`origin` drives the classification of earlier failures in merge:

| origin | raised by | class |
|---|---|---|
| `poll_timeout` | a timeout inside a poll context: the message mentions a timeout or the deadline was reached | load |
| `command_timeout` | a spawned command that did not finish in time | load |
| `connection` | host unreachable, ssh or connection failure, or the cluster is not ready for a level (qmaster not alive, scheduler not connected, a queue without load value) | infrastructure |
| `assertion` | any other error raised by the check | assertion |
| `tcl_error` | a Tcl error in the check | assertion |
| `cleanup` | a post-check cleanup check | assertion |
| `drift` | a module test whose `CHECK`s no longer match its scenario descriptors | assertion |

When the framework cannot tell, it writes `assertion`. An error raised inside
a poll or step context carries the context's id in `poll` or `step`.

#### `unit_end`

```json
{"type": "unit_end", "t": "...", "check": "functional/sharetree", "level": 0,
 "verdict": "failed", "duration": 41.07}
```

The level verdict the framework knows when the level ends, in order of
precedence:

| verdict | rule |
|---|---|
| `skipped` | the level setup returned 99 |
| `failed` | a function `failed` or `tcl_error`, or a setup phase `error` |
| `unsupported` | every function `unsupported` |
| `not_implemented` | otherwise `passed`, and every function `not_implemented` |
| `passed` | otherwise |

#### `cleanup_check`

```json
{"type": "cleanup_check", "t": "...", "check": "functional/sharetree",
 "levels": [0, 1], "result": "error",
 "messages": ["job 1235 still in the cluster"]}
```

The checks the framework runs after the check's cleanup
(`check_if_test_cleaned_up`), once for all levels the check ran in this
invocation.

#### Unit verdict after merge

Merge combines `unit_end` with the check-wide lines:

| verdict | rule |
|---|---|
| `skipped` | `unit_end` says `skipped`, or the check `setup` returned 99 |
| `failed` | `unit_end` says `failed`, or the check `setup` or `cleanup` phase reported `error` |
| `cleanup_failed` | `unit_end` says `passed`, but the check's `cleanup_check` reported `error` |
| `unsupported` | `unit_end` says `unsupported` |
| `not_implemented` | `unit_end` says `not_implemented` and the cleanup checks found nothing |
| `passed` | otherwise |
| `interrupted` | `unit_start` without `unit_end`, or the check `setup` passed and the level never started |
| `not_run` | selected, but no `unit_start` |

A check-wide `setup` that reported `error` or `skip` runs no level, so its
units have no `unit_start`; merge makes one attempt per listed level, with the
verdict `failed` or `skipped`.

#### `invocation_end`

```json
{"type": "invocation_end", "t": "..."}
```

Written by the exit handler. `exit` (the exit status) is optional: the
testsuite's handler does not know it, a module test writes it. A file without
`invocation_end` belongs to an invocation that was killed.

### 1.4 Environment

| variable | default | meaning |
|---|---|---|
| `TS_REPORT` | unset | `1` turns recording on with an own run id |
| `TS_REPORT_RUN_ID` | unset | run id, also the directory name; turns recording on |
| `TS_REPORT_ATTEMPT` | `0` | attempt order, higher wins |
| `TS_REPORT_ATTEMPT_LABEL` | `interactive` | free-text label of the attempt |
| `TS_REPORT_EXCLUSIVE` | unset | `1` declares the precondition `exclusive cluster` (`provenance.declared`) |

### 1.5 Module tests

A C/C++ module test built on the shared frame (`test/common/ocs_module_test.h`
in `clusterscheduler`) writes the same stream with `"producer": "module_test"`.
Its options are removed before the test sees its arguments:

| option | meaning |
|---|---|
| `--report=<file>` | append the stream to `<file>` |
| `--report=-` | write the stream to stdout, each line prefixed with `##tsrec ` |
| `--report-run=<id>` | run id (default `TS_REPORT_RUN_ID`, else the start time) |
| `--report-attempt=<n>` | attempt (default `TS_REPORT_ATTEMPT`, else `0`) |
| `--report-label=<l>` | attempt label (default `TS_REPORT_ATTEMPT_LABEL`, else `interactive`) |
| `--describe` | print the scenarios as a catalog fragment, run nothing |

When the testsuite records, the driving check (`module_test_generic`) gives
the binaries listed in `module_tests_with_report` the options
`--report=- --report-run=… --report-attempt=… --report-label=…`
(`tsrec_module_test_args`) and takes the prefixed lines out of the output
again (`tsrec_module_test_output`), writing them as a stream of their own
into the run directory, named after the binary's invocation id. The binary
runs on an execution host and possibly as root, so stdout is the one channel
that needs neither a shared file system nor write access to the results
directory.

- the unit is the binary (`check` = binary name, `level` = 0), with the
  category `MODULE`; it has no phases and no cleanup check;
- each scenario is a function, with `test_cases` from its descriptor; a
  scenario the environment cannot run (e.g. one needing root) ends
  `unsupported`;
- each `CHECK` becomes an `assertion` with its number and label, and an
  `error` with origin `assertion` when it fails:

```json
{"type": "assertion", "t": "...", "function": "RSV-04", "id": 5,
 "label": "delete of @admin_hosts refused", "result": "ok"}
```

- drift guard: a `CHECK` outside any scenario, a `CHECK` id its scenario does
  not declare, and a declared id that never ran (in a scenario that is not
  `unsupported`) each raise an `error` with origin `drift`, so the
  descriptor cannot quietly diverge from the code;
- `invocation_end` carries the exit status;
- `--describe` prints a catalog (section 3) with one test case per scenario
  (`source` `module_test`, `section` the binary name) and two extra fields,
  `test_cases` (the catalog cases the scenario relates to) and `checks` (its
  `CHECK` ids).

## 2. Merged result

Written by merge (`src/scripts/ts_report_merge.py`) as `merged.json`, one per
run:

```
ts_report_merge.py <run_dir>... [-o merged.json]
ts_report_merge.py <reports_dir> --run-id <run_id> [-o merged.json]
```

The arguments are run directories (`<results_dir>/reports/<run_id>`, one per
runner), single `.jsonl` files, or a reports directory together with
`--run-id`. Streams of another run id or of an unknown format version are an
error. Exit status: 0 when every unit `passed`, was `skipped`,
`unsupported` or `not_implemented`; 1 when a unit is `failed`, `cleanup_failed`, `interrupted` or
`not_run`; 2 for invalid input.

```json
{"format": "ts-report/merged/2", "run_id": "20261022-140000",
 "merged_at": "...", "inputs": ["/.../r1/results/reports/20261022-140000", "..."],
 "invocations": [{"invocation_id": "...", "attempt": 1,
                  "attempt_label": "phase1", "provenance": {"...": "..."}}],
 "warnings": ["r3: ts-48211-...jsonl: last line cut off"],
 "units": [
   {"check": "functional/sharetree", "level": 0,
    "verdict": "passed", "retried": true, "attention": true,
    "deciding": {"invocation_id": "...", "attempt": 3},
    "functions": [{"function": "sharetree_modify", "verdict": "passed",
                   "test_cases": [{"id": "STR-03", "relation": "covers"}]}],
    "attempts": [
      {"invocation_id": "...", "attempt": 1, "attempt_label": "phase1",
       "verdict": "failed", "class": "assertion",
       "errors": [{"function": "sharetree_modify", "origin": "assertion",
                   "message": "..."}]},
      {"invocation_id": "...", "attempt": 3, "attempt_label": "phase3",
       "verdict": "passed"}]}]}
```

- A unit is keyed by its check path, as recorded, and its level.
- `invocations[].provenance` is the provenance of the invocation line,
  unchanged, with its optional fields (`build`, `setup`, `hosts`, `config`).
- An attempt that started after a `setup` line carries that line, without
  `type`, as `setup`; without one the setup of its invocation's provenance
  applies.
- A function entry carries the `reason` of its `function_end` when it is
  `not_implemented`.
- The unit verdict is the verdict of the attempt with the highest `attempt`;
  among equal attempts, the latest `unit_end` (an attempt without one counts
  with its `unit_start`). Equal attempts are the normal case of hand runs: a
  unit repeated in the menu, or several invocations without
  `TS_REPORT_ATTEMPT`.
- `retried` is true when an earlier attempt did not pass, i.e. was `failed`,
  `cleanup_failed` or `interrupted`. An earlier `skipped`, `unsupported` or
  `not_implemented` does not count.
- `class` of a failed attempt is the worst class of its errors, with
  `assertion` > `infrastructure` > `load`. A failed attempt without any error
  line (killed, or a setup that failed silently) is `assertion`.
- `attention` is true when the unit passed only on retry and an earlier
  attempt has class `assertion`. The internal report lists these first.
- `errors` of an attempt include the check-wide ones (setup, cleanup, cleanup
  checks), because they decide the verdict of every level of the check.
- Only the deciding attempt keeps its lines in full, as `events` of the unit:
  the check-wide lines before the first level (cleanup baseline, `setup`), the
  lines of the unit itself, and the check-wide lines after the last level
  (`cleanup`, cleanup checks), in stream order. A check that ran several levels
  therefore has the same setup and cleanup lines in each of its units. For
  the other attempts, merge keeps the errors only.
- `name`, `description` and `categories` come from the last `unit_start` of
  the unit; `functions` lists the functions scheduled at that level (the
  `setup_level` list, else the declared ones) with the verdict and `duration`
  of the deciding attempt.
- A unit that was selected but never started has `verdict` `not_run`,
  `deciding` null and no attempts.

## 3. Catalog

Written by a project-specific parser, read by render. For GCS this is
`spec_catalog.py` in `gcs-extensions/doc/markdown/specification`, which reads
the acceptance test cases (`19_Test_Cases.md`) and the schedule
(`21_Schedule.md`) of a specification:

```
spec_catalog.py <spec_dir> [-o catalog.json]
```

Without `-o` it only checks the specification. It is strict and fails (exit
status 1, no catalog) on a test case off the format, a duplicate ID, an
overview row that disagrees with its case, an unknown milestone, a malformed
ID list, or a criterion that maps an unknown ID.

```json
{"format": "ts-report/catalog/1",
 "source": {"title": "Functional Specification - PIM and RBAC", "version": "0.39",
            "generated_at": "...",
            "files": [{"path": "19_Test_Cases.md", "sha256": "..."}]},
 "milestones": [{"id": "M1", "title": "Roles and enforcement", "date": "T0 + 3 months"}],
 "test_cases": [
   {"id": "STR-03", "title": "Change shares on own node",
    "section": "ShareTree Tests", "plan_section": "15.7",
    "phase": "Phase 1", "milestone": "M3", "milestone_text": "M3",
    "see": "UC-4.40", "verifies": "...", "steps": ["...", "..."],
    "pass": "...", "notes": [], "owner": "product", "source": "customer",
    "criteria": ["M3-AC-04"]}],
 "criteria": [
   {"id": "M3-AC-04", "milestone": "M3",
    "criterion": "Administer ShareTree by subtree",
    "focus": "-sstpath, -mstnode, add and delete",
    "mapping": "test_ids",
    "test_ids": ["STR-01", "...", "STR-09", "ADM-09", "ADM-10", "ADM-11"]},
   {"id": "M1-AC-03", "milestone": "M1",
    "criterion": "Evaluate the permission-rule characteristics at the server",
    "mapping": "test_ids", "mapped_by": "Product automated tests", "test_ids": []},
   {"id": "M3-AC-08", "milestone": "M3",
    "criterion": "Validate the target scope with the automated test suite",
    "mapping": "run"},
   {"id": "M3-AC-10", "milestone": "M3",
    "criterion": "Enable the customer to reproduce tenant-isolation verification",
    "mapping": "manual"}],
 "unmapped": ["AUD-13", "..."]}
```

- `milestone` is the milestone at which the case is fully delivered, the
  last one its specification text names (`M1 (rejection), M2 (uniform
  response)` is `M2`); `milestone_text` keeps the text. It is null for site
  cases and later phases.
- `owner` is `product`, `site` (a control the site operates) or `later` (a
  later phase than the one specified). Site and later cases appear in the
  report as not covered by the testsuite.
- `source` is `customer` (from the customer test plan), `added` (added to the
  acceptance cases by us, marked *Not part of the customer test plan*),
  `additional` (section *Additional Test Scenarios*: our own scenarios, not
  acceptance criteria) or `module_test` (a scenario of a module test, from its
  `--describe`, section 1.5).
- `criteria` lists the criteria that map the case; `unmapped` lists the cases
  no criterion maps. They verify delivered behaviour but do not decide
  acceptance.
- `mapping` says how a criterion gets its verdict: `test_ids` (all mapped
  cases passed), `run` (the overall result of the run), or `manual` (no
  verdict, listed as verified by the customer).
- A criterion whose specification text names a description instead of IDs
  keeps it in `mapped_by` and gets its `test_ids` from the own mapping table
  (`| AC ID | Mapped test IDs |`) in *Additional Test Scenarios*. Until that
  table maps it, `test_ids` is empty, the parser warns, and render cannot
  decide the criterion.
- Ranges in the specification (`STR-01 to STR-09`) are expanded by the
  parser; `test_ids` always lists single IDs.
- `preconditions` (optional) names what a test run must provide to decide the
  criterion, one term of the top-level `preconditions` list, which defines
  each `term` with its `meaning`. The specification gives them in a fifth
  column *Preconditions* of its criteria tables and in tables
  `| Precondition | Meaning |`; a specification with four columns has none,
  and render then shows no preconditions.
- A criterion whose test cases need different preconditions is split into
  parts that keep its ID and add a running number (`M0-AC-09-1`,
  `M0-AC-09-2`, ...); `parent` names the split criterion, which is met when
  all of its parts are and has no entry of its own. Render derives `parent`
  from the ID where it is missing.

## 4. Render

Written by `src/scripts/ts_report_render.py`, from a merged result, or a
combined result (section 5), and an optional catalog:

```
ts_report_render.py merged.json|combined.json [--catalog catalog.json] --audience internal|external -o <dir> [--zip]
```

Render tells the two inputs apart by their `format`. A merged result written
before CS-3390 (without `build`, `setup`, `hosts`, `config`) renders as
before; whatever its provenance lacks is left out of the pages.

The output directory must not exist or must be empty, so that pages of an
earlier render (an internal one in particular) cannot end up in a new report.
`--zip` also writes `<dir>.zip` with the directory as its top level. Exit
status: 0 rendered, 2 invalid input or output directory not empty. Render
does not gate on the verdicts; merge does.

Pages:

| page | content |
|---|---|
| `index.md` | run verdict, milestones with their criteria, the units grouped by verdict (failed, cleanup_failed, interrupted, not_run, then for the internal audience the units that passed only on retry, then not_implemented with what is missing, then skipped, unsupported, passed; a group of more than 10 units split by the first directory of the check path; failing groups with the first error, internally also the attempts), outside cases, provenance: what all testsuite invocations share, then one row per *invocation group* (the invocations of one run with the same cluster state and sources) with its cluster, build, spooling and sources |
| `guide.md` | how to read the report: unit, function, case and criterion verdicts, `covers` and `prepares`, the trace notation; every page links to it |
| `units/<check>-L<level>.md` | one unit: verdict, *ran on* (the cluster state of the deciding attempt and all its hosts with their roles, linked; a module test names its host), the setup of a check that recorded its own, errors, functions with their test cases, the checks of a module test, trace |
| `cases/<id>.md` | one catalog case: verdict, the criteria that map it and their preconditions, the specification text, the functions that execute it with their cluster and their trace |
| `milestones/<id>.md` | the criteria of a milestone in a table, in the order of their IDs with numbers compared as numbers, with their preconditions where the catalog has them, a split criterion ahead of its parts with the verdict combined from theirs (failed if a part failed, passed if all passed, else open), then the cases grouped by criterion, each criterion with its *evidence* (the runs and clusters of the units its verdict rests on), then the unmapped cases of the milestone, then apart from them the additional test scenarios of the milestone (source `additional`) that no criterion maps, which enter no verdict; an additional scenario mapped by a criterion of a milestone of our own, such as the preparation M0, is listed with that criterion like any case |

| `environment/clusters/<cluster>[-<hash>].md` | one cluster state: qmaster and port, product, product root and variant, build (type, LTO in effect, statistics, compiler, build host and time, build sources), spooling, shadow, admin-only and submit-only hosts, declared preconditions, in a combined result the precondition profile, the runs, invocations and units of the state; its hosts with roles, cores, memory, architecture and OS; the spool directories with their file systems; all build options |
| `environment/hosts/<host>[-<hash>].md` | one host state: cores, memory, architecture, product architecture, OS, or the error, with the collection times, and the clusters it served with its roles there |
| `environment/config/<cluster>[-<hash>].md` | **internal only**: the testsuite configuration (`provenance.config`) of the cluster state |

Without a catalog only `index.md` (with a table of the recorded test IDs),
the unit pages and the environment pages are written. `<check>` is the check
path below its `checktree` directory, with `/` replaced by `.`.

**Environment.** The environment pages are copied from the provenance of the
invocations (section 1.3), never linked to anything outside the report, so a
report keeps describing the environment its tests ran in. A cluster state is
the cluster configuration, product, product root, build, setup, declared
preconditions and the facts of its hosts; the setup of an attempt that
carries its own (a `setup` record) makes a state of its own. A host state is
its facts (cores, memory, architectures, OS, or the error), not its roles and
not the collection time. A name with one state is the page name; a name with
several states gets one page per state, named with the first 8 hex digits of
the SHA-256 of the state. Real host names appear in both audiences. A cluster
written before CS-3390 has a page with the hosts of its configuration only.

**Hardware minimums.** The catalog does not carry minimum hardware of a test
case yet (the specification names it in its text, e.g. "at least three
execution hosts"). `Report.hardware_lines()` is the hook: once a catalog case
carries minimums (e.g. a field `hardware`), it compares them with the host
facts of the unit's cluster state and the unit page shows whether they were
met. Until then it shows nothing.

**Audience.** `--audience` has no default.

| | external | internal |
|---|---|---|
| verdicts | final verdict per unit and case | the same, plus every attempt with its class and errors |
| passed only on retry after an assertion-like failure | not shown | listed in `index.md` after the failing groups |
| framework and diagnostic commands | hidden | shown, tagged `[framework]` / `[diagnostic]` |
| poll contexts | one line, with the distinct commands and their count | one line, then every command inside it |
| command path | base name | full path |
| output excerpts | for failed or timed-out commands | for every command |
| check path, invocations, warnings | not shown | shown |
| testsuite configuration (`environment/config/`) | not written | written, linked from the cluster page |

The external report states that each verdict is the result of the final
execution of the test in the run; it does not claim a first-attempt pass.

**Trace.** The deciding attempt's events, in stream order, split into the
check setup, the level setup, one section per check function, the level
cleanup, the check cleanup and the cleanup checks; what runs between two
functions belongs to the one before. Each command is one line,
`<time> <user>@<host>$ <command> <args>` (`#` for root, `&` for a background
command). A poll context, nested ones included, becomes one line
(`<helper>: <condition>: met after 6 s (timeout 60 s)`), and so does a step
(`<helper>: <description>: ok after 4 s (9 commands)`); externally a poll
lists its distinct commands below the line, a step none unless it failed,
then its last command. Consecutive
identical commands outside a context collapse to
`(repeated Nx over T)`. Errors appear as `!! <level> (<origin>): <message>`.

**Test-case verdict.** From every function that names the case with
`covers`, the worst of:

| verdict | rule |
|---|---|
| `failed` | the function failed, raised a Tcl error or was interrupted, or the unit failed as a whole: a cleanup check found something, it was interrupted, or an error or a failed phase lies outside the check functions |
| `not_run` | the function did not run |
| `not_implemented` | the function is a stub |
| `unsupported`, `skipped` | the function or its unit |
| `passed` | otherwise |

A case named only with `prepares` is *preconditions verified only*; a case no
function names is *not covered by this run*; a `site` or `later` case is
listed as not covered by the testsuite. A function that passed in a unit that
failed only through another function keeps its cases passed.

**Criterion verdict.**

| verdict | rule |
|---|---|
| `passed` | `test_ids`: every mapped case passed; `run`: no unit of the run is `failed`, `cleanup_failed`, `interrupted`, `not_run` or `not_implemented` |
| `failed` | a mapped case failed or did not run; `run`: a unit is `failed`, `cleanup_failed`, `interrupted` or `not_run` |
| `open` | a mapped case was not decided by this run or is `not_implemented` (the reason names it), or the criterion has no test IDs yet; `run`: no unit failed, but one is `not_implemented` |
| `manual` | `manual`: verified by the customer, no verdict |

**Consistency.** A test ID recorded by a check but missing in the catalog,
and a `site` or `later` case named by a check, are reported as warnings
(on stderr and in the internal report).

## 5. Combined result

Written by combine (`src/scripts/ts_report_combine.py`, CS-3663) from the
merged results of several runs, the catalog and an optional folder of manual
evidence files:

```
ts_report_combine.py merged.json... --catalog catalog.json [--manual <dir>]
                     [--source clusterscheduler=<commit> [--source gcs-extensions=<commit>]]
                     [--full <run_id>]... [--same-build] [--name <name>] [-o combined.json]
```

Exit status: 0 no criterion failed (each criterion passed or is open, open
ones included), 1 a criterion failed (a selected unit result or a manual
evidence file says failed), 2 invalid input (a file that is not a merged
result or catalog, a missing manual folder, a malformed `--source`, a
`--full` naming a run not given). A
rejected run does not change the exit status; it is listed in the result
and on stderr.

### 5.1 Rules

- **Product source state.** A run's product sources are the commits of
  `clusterscheduler` and `gcs-extensions` its binaries were built from
  (`provenance.build.sources`) when the invocation has build information:
  then only those, so a repository the build did not use (no
  `gcs-extensions` in an OCS build) stays missing and a build without
  `sources` has none, so its run is rejected ("no product sources
  recorded"), never compared by its checkouts. Only an invocation without any
  `build` takes the checkouts at test time (`provenance.sources`). Commits are compared by
  prefix (at least 7 characters), since the provenance records abbreviated
  ones. The state also includes the product variant (`build.product_variant`,
  GCS or OCS). All testsuite invocations of a run must share one state. The
  **reference** state is the one given with `--source`, else that of the
  first run given whose state is clean and complete, with its variant. A
  `--source` without `gcs-extensions` while the runs are GCS builds rejects
  them; combine then prints a hint.
- **Rejected runs.** A run is rejected, listed with the reason and never
  counted, when its invocations ran different states, when it recorded no
  `clusterscheduler` commit, when a product repository had uncommitted
  changes or its clean state is unknown, when its product variant is not the
  reference one, when its commits are not the reference ones, or when its
  run id was given before. The test repositories
  (`testsuite`, checktrees) may differ between combined runs and are shown.
- **Same binaries (`--same-build`).** A run of the line is often built from
  commits plus uncommitted changes, and a few tests are rerun later on the
  same installation. With `--same-build` uncommitted changes and an unknown
  clean state no longer reject a run. Instead the binaries are compared: the
  run the reference was taken from (the first one whose state is complete,
  or with `--source` the first one of those commits) is the *anchor*, and
  when the anchor or another run had uncommitted changes, that run counts
  only when it ran the anchor's very build, i.e. it shares an architecture
  with it and on every shared one all its testsuite invocations ran the one
  build (`build.build_host` and `build.build_time`) the anchor ran. Without a
  build time a run with uncommitted changes is rejected. Runs of clean
  commits are combined as without the option.
- **Profile.** Every invocation of a combined run gets the precondition
  terms its build and setup provide, from the table below
  (`PROFILE_RULES` in the code). A module test invocation takes the build
  of the testsuite invocation that ran it (the last one before it whose
  `product_root` contains the binary), but not its setup or declarations: a
  module test runs without a cluster. So a Debug build without statistics
  gives it `Debug build, regular test run` whatever that invocation's
  spooling, and it never provides a spooling or an exclusive-cluster term.
  A unit's profile is that of its
  deciding attempt, with the attempt's own `setup` record winning over the
  invocation's setup; a unit that never started takes the run's profile when
  all its invocations share one.

  | precondition (spec term) | provided by |
  |---|---|
  | `Debug build, regular test run` | `build.build_type` Debug, `build.options.ENABLE_TOM_STATS` false, spooling `classic` |
  | `statistics build` | `build.options.ENABLE_TOM_STATS` true (see below) |
  | `Berkeley DB or PostgreSQL spooling` | spooling method `berkeleydb` or `postgres` |
  | `exclusive cluster, Release build with LTO` | `build.build_type` Release, `build.lto.effective` true, and `exclusive cluster` in `provenance.declared` |
  | `every build host` | no run yet: needs build evidence from every build host of the line |
  | `manual, verified by the customer` | a manual evidence file, never a run |

  A fact the provenance lacks (no `build`, streams before CS-3390) provides
  nothing; nothing is guessed. The specification's `statistics build` also
  names a comparison with a build with the default options; the profile
  covers the statistics build only, the comparison has to happen inside the
  check that runs on it, or come from another criterion decided on a default
  build.
- **Selection.** A criterion (or criterion part) counts only units whose
  profile contains its `preconditions` term; a criterion without one is
  open, since no run can be matched to it. Per test case, of the matching units that name it, the latest
  result per check and level counts: the unit whose deciding attempt ended
  last (the time of its last event, else the start of its invocation), so an
  older pass cannot hide a newer failure. Earlier attempts of a unit inside
  one run are superseded by merge's rule already.
- **Verdict.** The case and criterion verdicts follow section 4 on the
  selected units. A criterion whose cases have no matching unit is `open`,
  never `passed`, and the reason names the missing precondition. A criterion
  mapped to the run is decided only by **complete runs of the line**, the
  runs given with `--full` (e.g. the fleet run), whose profile matches. They
  give the completeness: the units (check and level) such a run executed.
  The result of each of those units is its latest result among all runs of
  the profile, so a later partial run that failed a unit is not hidden behind
  the complete run; units only partial runs executed do not enter. Without a
  matching complete run the criterion is `open`.
  A criterion verified by hand (`mapping` `manual` or the manual term) takes
  the `result` of its accepted manual evidence file with the latest `date`,
  and of files with the same date a `failed` one; without one it is `open`.

### 5.2 Format

```json
{"format": "ts-report/combined/1", "run_id": "<name, default: the accepted run ids joined by +>",
 "combined_at": "...",
 "reference": {"sources": [{"repo": "clusterscheduler", "commit": "<full sha>"},
                           {"repo": "gcs-extensions", "commit": "<full sha>"}],
               "product_variant": "GCS", "from": "run 92x-20261222-010000",
               "modified": true,
               "builds": [{"arch": "lx-amd64", "build_host": "build-lx-amd64",
                           "build_time": "2026-12-27T10:55:05Z"}]},
 "catalog": {"title": "...", "version": "0.44", "...": "..."},
 "profile_terms": [{"term": "statistics build", "rule": "a build with the list statistics ..."}],
 "runs": [{"run_id": "92x-20261222-010000", "input": "/.../merged.json",
           "accepted": true, "reason": "", "full": true, "product_variant": "GCS",
           "product_sources": [{"repo": "clusterscheduler", "commit": "...", "dirty": false}],
           "builds": [{"arch": "lx-amd64", "build_host": "...", "build_time": "..."}],
           "test_sources": [{"repo": "testsuite", "commit": "...", "dirty": false}],
           "profiles": [{"terms": ["Debug build, regular test run"], "invocations": 491},
                        {"terms": null, "invocations": 2}],
           "units": 1122, "counts": {"passed": 1079, "...": 0}},
          {"run_id": "wp6-prov-2", "accepted": false,
           "reason": "clusterscheduler had uncommitted changes", "...": "..."}],
 "manual": [{"file": "M3-AC-10.md", "criterion": "M3-AC-10", "result": "passed",
             "verified_by": "...", "date": "2027-03-01", "test_cases": [],
             "sources": {"clusterscheduler": "...", "gcs-extensions": "..."},
             "summary": "...", "accepted": true, "reason": ""}],
 "templates": ["M3-AC-10"],
 "invocations": [{"invocation_id": "...", "run_id": "...", "profile": ["..."], "...": "as merged"}],
 "warnings": ["92x-20261222-010000: ...", "run wp6-prov-2 rejected: ..."],
 "units": [{"check": "...", "level": 0, "run_id": "...", "profile": ["..."], "...": "as merged"}],
 "criteria": {
   "M0-AC-09-2": {"precondition": "statistics build", "verdict": "passed",
                  "cases": {"MSR-02": {"verdict": "passed",
                                       "units": [["92x-stats-1", "/.../checktree/...", 0]]}}},
   "M3-AC-08": {"precondition": "Debug build, regular test run", "verdict": "passed",
                "units": [["...", "...", 0]]},
   "M0-AC-09-4": {"precondition": "every build host", "verdict": "open",
                  "reason": "no run can provide \"every build host\" yet: MSR-07",
                  "cases": {"MSR-07": {"verdict": "not_covered", "units": []}}},
   "M3-AC-10": {"precondition": "manual, verified by the customer", "verdict": "passed",
                "manual": ["M3-AC-10.md"], "evidence": "M3-AC-10.md"}}}
```

- `reference.modified` and `reference.builds` are only present with
  `--same-build` when the anchor had uncommitted changes: the binaries every
  combined run ran. A run's `builds` lists the builds its testsuite
  invocations ran.
- `runs` lists every input, combined or rejected, in the order given;
  `invocations` and `units` are those of the combined runs only, each tagged
  with its `run_id` and `profile` (null when unknown), otherwise as in the
  merged result. The same unit appears once per run that executed it.
- `criteria` has one entry per catalog criterion (split parts included, the
  split criterion itself has none): `precondition`, `verdict` (`passed`,
  `failed`, `open`), `reason` for an open one, `cases` (per mapped test ID
  its verdict, a key of the case verdicts of section 4, and the selected
  units as `[run_id, check, level]`), `units` for a criterion mapped to the
  run, and for a manual one the evidence files (`manual`) and the one that
  counts (`evidence`).
- `templates` lists the criteria verified by hand, for which render writes a
  template.
- A `manual` entry always has `file`, `accepted` and `reason`; only an
  accepted one has the checked fields (`criterion`, `result`,
  `verified_by`, `date`, `test_cases`, `sources`, `summary`); a rejected one
  keeps `criterion` only when it was a single text.

Rendered, a combined result gives the pages of section 4, with these
differences: the start page is a *combined test report* that names the
reference state and lists every run with its status (combined, combined and
full, or rejected with the reason), its product and test sources (those of
all its invocations), its profiles and units, the manual evidence files and
the templates; the result is given per precondition profile (the latest
result of each unit among the runs of that profile), never mixed; the units
are grouped by verdict over the results that are the latest for one of
their profile terms, and the others are listed as superseded; with more than
one combined run a unit page is named `units/<check>-L<level>--<run_id>.md`
(the run id made safe for a file name, plus a short hash of it where two run
ids would give the same name), shows its run and profile, says per term of
its profile whether it is the latest result or superseded by which run, and
lists the criteria it is evidence for; the
criterion verdicts are those of `criteria`; the evidence of a criterion
names the run, profile and clusters of its units; a case page marks which of
its executions are evidence; and the pages `manual/<file>` (a copy of each
evidence file with its status) and `manual/templates/<criterion>.md` are
written.

### 5.3 Manual evidence files

A criterion the customer verifies by hand (today M3-AC-10) gets its verdict
from a Markdown file in the folder given with `--manual`, named
`<criterion>.md` by convention. The folder is kept next to the report data,
on the level of `cases/`, `milestones/` and `units/` of a published report as
`manual/`; its templates are in `manual/templates/`, written by render for
every criterion verified by hand, with the reference sources filled in, so
the partner only fills in the fields:

```
---
criterion: M3-AC-10
test_cases: [ISO-01, ISO-02]
result: passed
verified_by: Name, Organisation
date: 2027-03-01
sources:
  clusterscheduler: <commit>
  gcs-extensions: <commit>
---

Summary of the verification: what was verified, on which cluster and with
which build, and what came out.
```

- The front matter is the block between two lines `---` at the start: `key:
  value` lines; a value is a plain or quoted scalar, a flow list (`[a, b]`)
  or a flow map (`{a: b}`); a key without a value is followed by indented
  `- item` or `key: value` lines. The text after it is the summary.
- `criterion`, `result`, `verified_by`, `date` and `sources` are required.
  `criterion`, `result`, `verified_by` and `date` are single values;
  `result` is `passed` or `failed`; `date` is a valid day written
  `YYYY-MM-DD`; `sources` maps repositories to commits. `test_cases` is
  optional: a list of test IDs, or a single ID, which counts as a list of
  that one.
- A file is rejected, listed with the reason and not counted, when a field
  is missing or of another type, the criterion is not in the catalog or not
  verified by hand,
  `result` has another value, or `sources` do not name the reference state
  (each reference repository, compared by prefix).
- The files of the folder itself are read, not those of `templates/`.

## 6. Examples

`examples/` holds one run (`20261022-140000`) of one unit in two attempts:

- `r2-48211-1792663391204.jsonl`: attempt 1 (`phase1`), `sharetree_modify` fails with an assertion;
- `r1-50332-1792670102117.jsonl`: attempt 3 (`phase3`), the same unit passes;
- `merged.json`: the unit passes, `retried` and `attention` are set (`ts_report_merge.py examples`, with `merged_at` and `inputs` set to fixed values);
- `catalog.json`: excerpt of the pim-rbac 0.39 catalog with one product case, one site case and four criteria (`test_ids`, a description not yet mapped, `run`, `manual`).

`ts_report_render.py examples/merged.json --catalog examples/catalog.json --audience external -o <dir>`
renders them: STR-03 passes, M3-AC-04 is open (its other cases did not run),
M3-AC-08 passes with the run.

## 7. Decisions

Accepted with the format on 2026-10-22:

1. One JSON Lines stream per testsuite invocation, not one file per function (section 1.2).
2. Output excerpt of at most 4 KiB per command.
3. `unsupported` for functions with only `CONFIG` errors.
4. `failed` takes precedence over `cleanup_failed`.

Added on 2026-10-27:

5. `not_implemented` for stubs of test cases not written yet, shown in the
   external report too, so the partner sees the progress against the
   specification; to the testsuite, ctest and the ledger a stub passed.

Added on 2026-12-21 (CS-3390, CS-3663):

6. The environment (hosts, cluster, build, setup) is copied into the report,
   one page per distinct state, never linked to anything that may change.
7. Runs are combined by the product source state (`clusterscheduler`,
   `gcs-extensions`, clean); the test repositories may differ.
8. The precondition profile is derived from the build information and the
   setup; only `exclusive cluster` is declared (`TS_REPORT_EXCLUSIVE`).
9. Per unit the latest matching result counts; a criterion without matching
   evidence stays open; a run of another or a dirty state is rejected and
   listed, never counted silently.
10. A criterion mapped to the whole run is decided only by complete runs of
    the line (`--full`); module tests take the build of their testsuite
    invocation, not its setup.
