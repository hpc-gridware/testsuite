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

# Render step of the testsuite reports (CS-2936).
#
# Turns a merged result (written by ts_report_merge.py), optionally joined
# with a test-case catalog, into Markdown: an index of the run, one page per
# unit (check and level) with its command trace, and with a catalog one page
# per test case and one per milestone, led by the acceptance criteria. The
# formats and the rules are described in testsuite/doc/reports/format.md.
#
# The environment of the run is copied into the report (CS-3390): one page per
# cluster state and per host state, linked from every unit page. A combined
# result (written by ts_report_combine.py, CS-3663) is rendered the same way;
# then the acceptance criteria take their verdicts from the evidence the
# combine step selected, and the start page names the runs it combined and
# the ones it rejected.
#
# The audience decides what the report shows: "internal" keeps every attempt,
# the framework and diagnostic commands and every iteration of a polling
# loop; "external" shows the final verdict and the trace of the deciding
# execution only.
#
# Standard library only, Python 3.9 or newer.
#
# Exit status: 0 rendered, 2 invalid input or output directory not empty.

import argparse
import datetime
import hashlib
import json
import os
import re
import sys
import zipfile

AUDIENCES = ("internal", "external")

# the format versions read; merged/2 added the verdict not_implemented
# combined/1 is the combined result of several runs (CS-3663)
FORMAT_VERSIONS = {"merged": (1, 2), "catalog": (1,), "combined": (1,)}

# unit verdicts that count as "did not pass", as in ts_report_merge.py
FAILING = ("failed", "cleanup_failed", "interrupted", "not_run")

# the order the index lists the unit verdicts in, the critical ones first
VERDICT_ORDER = ("failed", "cleanup_failed", "interrupted", "not_run",
                 "not_implemented", "skipped", "unsupported", "passed")

# the heading of a verdict group in the index
VERDICT_HEADING = {
    "failed": "Failed",
    "cleanup_failed": "Cleanup failed",
    "interrupted": "Interrupted",
    "not_run": "Not run",
    "not_implemented": "Not implemented",
    "skipped": "Skipped",
    "unsupported": "Unsupported",
    "passed": "Passed",
}

# a verdict group with more units than this is split by area
GROUP_SPLIT = 10

# test-case verdicts from the executions that cover a case, worst last
CASE_RANK = {"passed": 0, "skipped": 1, "unsupported": 2, "not_implemented": 3,
             "not_run": 4, "failed": 5}

# what a case verdict says in the report
CASE_TEXT = {
    "passed": "passed",
    "failed": "failed",
    "not_run": "not run",
    "skipped": "skipped",
    "unsupported": "unsupported environment",
    "not_implemented": "not implemented yet",
    "prepared_only": "preconditions verified only",
    "not_covered": "not covered by this run",
    "site": "site control, not covered by the testsuite",
    "later": "later phase, not covered by the testsuite",
}

CRITERION_TEXT = {
    "passed": "passed",
    "failed": "failed",
    "open": "open",
    "manual": "manual, verified by the customer",
}

# the case verdicts, also those without an execution, from the best to the
# worst, to combine the verdicts a case gets from several criteria
CASE_WORST = ("passed", "site", "later", "skipped", "unsupported", "prepared_only",
              "not_covered", "not_implemented", "not_run", "failed")

# the fields of a host entry that describe its use in a cluster, not the host
HOST_USE_FIELDS = ("name", "roles", "collected")

# a part of a criterion split by the preconditions of its test cases, e.g.
# M0-AC-09-2 is part 2 of M0-AC-09
CRITERION_PART = re.compile(r"^(M\d+-AC-\d+)-(\d+)$")

# poll outcomes as the trace states them
OUTCOME_TEXT = {"met": "met", "timeout": "timed out", "error": "ended with an error",
                "ruled_out": "ruled out"}

# the options a module test gets to write its records (format.md, section 1.5)
REPORT_OPTIONS = re.compile(r"(^|\s)--report(-run|-attempt|-label)?=\S+")


## @brief Sort key of an acceptance criterion ID, numbers compared as numbers
#
# A part follows the criterion it was split from and precedes the next one:
# M3-AC-04, M3-AC-04-1, M3-AC-04-2, ..., M3-AC-05, and M1-AC-10 follows M1-AC-09.
# @param criterion_id the ID, e.g. M0-AC-09-2
# @return the key
def criterion_key(criterion_id):
    return [(0, int(part), "") if part.isdigit() else (1, 0, part)
            for part in re.findall(r"\d+|[^\d\W_]+", criterion_id)]


## @brief The criterion a split part belongs to
# @param criterion the catalog criterion
# @return the ID of the split criterion, or None if the criterion is no part
def criterion_parent(criterion):
    if criterion.get("parent"):
        return criterion["parent"]
    part = CRITERION_PART.match(criterion.get("id", ""))
    return part.group(1) if part else None


## @brief Error in the input or the output directory that makes rendering impossible
class InputError(Exception):
    pass


## @brief Read a JSON document and check its format field
# @param path the file to read
# @param kind the expected kind, e.g. merged or catalog
# @return the parsed document
def load(path, kind):
    try:
        with open(path, encoding="utf-8") as fd:
            data = json.load(fd)
    except ValueError as error:
        raise InputError("%s: not valid JSON: %s" % (path, error))
    expected = ["ts-report/%s/%d" % (kind, v) for v in FORMAT_VERSIONS[kind]]
    if not isinstance(data, dict) or data.get("format") not in expected:
        raise InputError("%s: format is %r, expected %s" %
                         (path, data.get("format") if isinstance(data, dict) else None,
                          " or ".join(expected)))
    return data


## @brief Read the result to render: a merged result or a combined one
# @param path the file to read
# @return the parsed document
def load_result(path):
    try:
        with open(path, encoding="utf-8") as fd:
            data = json.load(fd)
    except ValueError as error:
        raise InputError("%s: not valid JSON: %s" % (path, error))
    expected = ["ts-report/%s/%d" % (kind, v) for kind in ("merged", "combined")
                for v in FORMAT_VERSIONS[kind]]
    if not isinstance(data, dict) or data.get("format") not in expected:
        raise InputError("%s: format is %r, expected %s" %
                         (path, data.get("format") if isinstance(data, dict) else None,
                          " or ".join(expected)))
    return data


## @brief A short, stable hash of a JSON value, to tell versions of a page apart
# @param value the value
# @return the first 8 hex digits of the SHA-256 of its canonical JSON text
def short_hash(value):
    text = json.dumps(value, sort_keys=True, ensure_ascii=False)
    return hashlib.sha256(text.encode("utf-8")).hexdigest()[:8]


## @brief A text made safe for a file name
# @param text e.g. a host or cluster name
# @return the text with every character but letters, digits, dot, dash and
#         underscore replaced by an underscore
def page_name(text):
    return re.sub(r"[^A-Za-z0-9._-]", "_", str(text)) or "_"


## @brief The facts of a host entry, without the fields of its use in a cluster
# @param host a host entry of provenance.hosts
# @return the facts (cores, memory, architecture, OS, or the error)
def host_facts(host):
    return {k: v for k, v in host.items() if k not in HOST_USE_FIELDS}


## @brief The attempt of a unit that decided its verdict
# @param unit the merged unit
# @return the attempt entry, or None for a unit that never started
def deciding_attempt(unit):
    deciding = unit.get("deciding") or {}
    found = None
    for attempt in unit.get("attempts") or []:
        if attempt.get("invocation_id") == deciding.get("invocation_id") and \
                attempt.get("attempt") == deciding.get("attempt"):
            found = attempt
    return found


## @brief The time the deciding attempt of a unit ended, to order the results of several runs
#
# The time of the last event of the deciding attempt, else the start of its
# invocation.
# @param unit the merged unit
# @param invocations dict invocation id -> invocation entry
# @return an aware datetime, or None for a unit without either (one never started)
def unit_time(unit, invocations):
    for event in reversed(unit.get("events") or []):
        moment = parse_time(event.get("t"))
        if moment is not None:
            return moment
    deciding = unit.get("deciding") or {}
    return parse_time((invocations.get(deciding.get("invocation_id")) or {}).get("start"))


## @brief A commit for a table: shortened, marked when the tree was not clean
# @param source a source entry with repo, commit and dirty
# @return e.g. "`14832e88e8`" or "`14832e88e8` (uncommitted changes)"
def commit_text(source):
    text = "`%s`" % cell(str(source.get("commit") or "?")[:10])
    if source.get("dirty"):
        text += " (uncommitted changes)"
    elif "dirty" not in source:
        text += " (clean state unknown)"
    return text


## @brief The sources of a provenance in one cell
# @param sources a list of source entries
# @return e.g. "clusterscheduler `14832e88e8`, testsuite `50b4872247` (uncommitted changes)"
def sources_text(sources):
    return ", ".join("%s %s" % (cell(s.get("repo")), commit_text(s)) for s in sources or [])


## @brief The build of an invocation in one line
# @param build provenance.build, or None
# @param note provenance.build_note, or None
# @return e.g. "Debug, LTO off, statistics off (lx-amd64, GNU 15.2.0)"
def build_text(build, note=None):
    if not build:
        return "not recorded" + (" (%s)" % note if note else "")
    lto = build.get("lto") or {}
    options = build.get("options") or {}
    parts = [str(build.get("build_type", build.get("type", "?")))]
    if "effective" in lto:
        parts.append("LTO %s" % ("on" if lto.get("effective") else "off"))
    if "ENABLE_TOM_STATS" in options:
        parts.append("statistics %s" % ("on" if options.get("ENABLE_TOM_STATS") else "off"))
    compiler = build.get("compiler") or {}
    compiler = " ".join(str(compiler[k]) for k in ("id", "version") if compiler.get(k))
    extra = [str(v) for v in (build.get("arch"), compiler) if v]
    return ", ".join(parts) + (" (%s)" % ", ".join(extra) if extra else "")


## @brief The spooling of a setup in one line
# @param setup provenance.setup or the setup of an attempt, or None
# @return e.g. "postgres (db-00, database spool_8070)", or "" without a setup
def spooling_text(setup):
    if not setup or not setup.get("spooling_method"):
        return ""
    text = str(setup["spooling_method"])
    database = setup.get("spool_database") or {}
    if database:
        text += " (%s, database %s)" % (database.get("host", "?"), database.get("name", "?"))
    return text


## @brief The clusters and hosts of a result, copied from the provenance of its invocations
#
# A cluster gets one version per distinct state (its configuration, product,
# build, setup, declared preconditions and the facts of its hosts), a host one
# version per distinct set of facts. A name with one version is its page
# name; with several, every version's page name adds a short hash of its
# state, so that a page always describes one state only.
class Environment:
    ## @brief Collect the clusters and hosts of the invocations
    # @param invocations the invocations of the result, each optionally with its run_id
    # @param units the units, whose deciding attempt may carry a setup of its own
    # @param default_run the run id of invocations and units without one
    # @return nothing
    def __init__(self, invocations, units, default_run):
        self.default_run = default_run
        self.invocations = {}
        # host name -> facts hash -> version
        self.hosts = {}
        # cluster name -> state hash -> version
        self.clusters = {}
        # (invocation id, setup hash) -> (cluster name, state hash)
        self.state_of = {}
        for invocation in invocations:
            self.invocations[invocation.get("invocation_id")] = invocation
            if (invocation.get("provenance") or {}).get("cluster"):
                self.add(invocation, None, True)
        for unit in units:
            invocation = self.invocations.get((unit.get("deciding") or {}).get("invocation_id"))
            if invocation is None or not (invocation.get("provenance") or {}).get("cluster"):
                continue
            version = self.add(invocation, (deciding_attempt(unit) or {}).get("setup"), False)
            version["units"] += 1
            version["runs"].add(unit.get("run_id", invocation.get("run_id", default_run)))

    ## @brief Enter the cluster state of an invocation, with the setup in effect
    # @param invocation the invocation entry
    # @param setup the setup of an attempt that overrides the invocation's, or None
    # @param count True to count the invocation for the version
    # @return the cluster version
    def add(self, invocation, setup, count):
        prov = invocation.get("provenance") or {}
        if setup is None:
            setup = prov.get("setup")
        hosts = []
        for host in prov.get("hosts") or []:
            facts = host_facts(host)
            key = short_hash(facts)
            entry = self.hosts.setdefault(host.get("name", "?"), {}).setdefault(
                key, {"facts": facts, "collected": set(), "clusters": set()})
            if host.get("collected"):
                entry["collected"].add(host["collected"])
            hosts.append({"name": host.get("name", "?"), "roles": host.get("roles") or [],
                          "facts": key})
        cluster = prov.get("cluster") or {}
        state = {"cluster": cluster, "product": prov.get("product"),
                 "product_version": prov.get("product_version"),
                 "product_root": prov.get("product_root"), "build": prov.get("build"),
                 "build_note": prov.get("build_note"), "setup": setup,
                 "declared": prov.get("declared"), "hosts": hosts}
        key = short_hash(state)
        name = cluster.get("name") or "unnamed"
        version = self.clusters.setdefault(name, {}).setdefault(
            key, {"state": state, "invocations": [], "runs": set(), "units": 0, "configs": {},
                  "profiles": set()})
        if count:
            version["invocations"].append(invocation.get("invocation_id"))
            version["runs"].add(invocation.get("run_id", self.default_run))
            if prov.get("config"):
                version["configs"].setdefault(short_hash(prov["config"]), prov["config"])
        if invocation.get("profile") is not None:
            version["profiles"].add(tuple(invocation["profile"]))
        for host in hosts:
            self.hosts[host["name"]][host["facts"]]["clusters"].add((name, key))
        self.state_of[(invocation.get("invocation_id"), short_hash(setup))] = (name, key)
        return version

    ## @brief The page name of a cluster version
    # @param name the cluster name
    # @param key the state hash
    # @return the file name below environment/clusters/, without .md
    def cluster_page(self, name, key):
        if len(self.clusters.get(name, {})) > 1:
            return "%s-%s" % (page_name(name), key)
        return page_name(name)

    ## @brief The page name of a host version
    # @param name the host name
    # @param key the facts hash
    # @return the file name below environment/hosts/, without .md
    def host_page(self, name, key):
        if len(self.hosts.get(name, {})) > 1:
            return "%s-%s" % (page_name(name), key)
        return page_name(name)

    ## @brief The cluster version an invocation ran with
    # @param invocation_id the invocation id
    # @param setup the setup of the attempt, or None for the invocation's own
    # @return (cluster name, state hash), or None for an invocation without a cluster
    def cluster_of(self, invocation_id, setup=None):
        invocation = self.invocations.get(invocation_id)
        if invocation is None:
            return None
        if setup is None:
            setup = (invocation.get("provenance") or {}).get("setup")
        return self.state_of.get((invocation_id, short_hash(setup)))

    ## @brief The cluster version the deciding attempt of a unit ran with
    # @param unit the merged unit
    # @return (cluster name, state hash), or None
    def unit_cluster(self, unit):
        deciding = unit.get("deciding") or {}
        return self.cluster_of(deciding.get("invocation_id"),
                               (deciding_attempt(unit) or {}).get("setup"))


## @brief Parse an ISO 8601 time stamp
# @param text the time stamp
# @return an aware datetime, or None for a missing or invalid stamp
def parse_time(text):
    try:
        return datetime.datetime.fromisoformat(text)
    except (TypeError, ValueError):
        return None


## @brief Seconds between two time stamps
# @param start the earlier time stamp
# @param end the later time stamp
# @return the difference in seconds, or None if a stamp is missing
def seconds(start, end):
    a, b = parse_time(start), parse_time(end)
    if a is None or b is None:
        return None
    return (b - a).total_seconds()


## @brief Format a duration for the report
# @param value seconds, or None
# @return e.g. "6 s", "0.4 s", "2 min 5 s", or "" for None
def duration_text(value):
    if value is None:
        return ""
    if value < 10:
        return "%.1f s" % value
    value = int(round(value))
    if value < 120:
        return "%d s" % value
    return "%d min %d s" % (value // 60, value % 60)


## @brief The wall-clock part of a time stamp
# @param text the time stamp
# @return HH:MM:SS, or eight blanks
def clock(text):
    if isinstance(text, str) and len(text) >= 19:
        return text[11:19]
    return " " * 8


## @brief The check path as the report shows it: the part below the checktree
# @param check the check path as recorded
# @return the path below the last checktree directory
def check_name(check):
    marker = "/checktree/"
    index = check.rfind(marker)
    return check[index + len(marker):] if index >= 0 else check


## @brief A function or scenario name for a page, or what stands for none
# @param name the name, "" or None for an event outside the functions
# @return the Markdown text
def function_label(name):
    return "`%s`" % cell(name) if name else "outside the functions"


## @brief The page name of a unit
# @param unit the merged unit
# @return the file name below units/
def unit_file(unit):
    return "%s-L%s.md" % (check_name(unit["check"]).strip("/").replace("/", "."), unit["level"])


## @brief Escape text for a Markdown table cell
# @param text the cell text
# @return the text on one line with the pipes escaped
def cell(text):
    if text is None:
        return ""
    return " ".join(str(text).split("\n")).replace("|", "\\|")


## @brief Shorten a message to one line for a list or a table
#
# Keeps the first line, and the second one too when the first only
# introduces it (ends with a colon, or is a bare label like "TCL Error").
# @param message the message, possibly over several lines
# @param limit the maximum length
# @return the message on one line, cut at the limit
def summary(message, limit=240):
    lines = [l.strip() for l in (message or "").split("\n") if l.strip()]
    text = lines[0] if lines else ""
    if len(lines) > 1 and (text.endswith(":") or len(text) < 20):
        text += " " + lines[1]
    return text if len(text) <= limit else text[:limit - 3] + "..."


## @brief Render a Markdown table
# @param header the column titles
# @param rows the rows, each a list of cell texts (already escaped)
# @return the table lines
def table(header, rows):
    lines = ["| " + " | ".join(header) + " |", "|" + "|".join(":---" for _ in header) + "|"]
    for row in rows:
        lines.append("| " + " | ".join(row) + " |")
    return lines


## @brief Wrap lines into a fenced code block that their content cannot close
# @param lines the content lines
# @return the block lines
def fence(lines):
    width = 3
    for line in lines:
        run = 0
        for char in line:
            run = run + 1 if char == "`" else 0
            width = max(width, run + 1)
    mark = "`" * width
    return [mark + "text"] + lines + [mark]


## @brief One command, or a run of identical commands, in a trace
class CommandItem:
    ## @brief Start the item with its first command
    # @param event the command line
    def __init__(self, event):
        self.events = [event]

    ## @brief Tell whether a command repeats this one exactly
    #
    # Background commands and interactive sessions never collapse: each is a
    # process of its own, overlapping with others.
    # @param event a command line
    # @return True if host, user, command, arguments and result are the same
    def repeats(self, event):
        first = self.events[0]
        if first.get("background") or first.get("interactive"):
            return False
        fields = ("host", "user", "root", "command", "args", "exit", "timed_out",
                  "framework", "diagnostic", "background", "interactive")
        return all(first.get(f) == event.get(f) for f in fields)


## @brief One poll or step context in a trace, with everything recorded inside it
class ContextItem:
    ## @brief Create the item of a root context
    # @param context_id the id of the root context
    # @param contexts the poll and step lines by id
    def __init__(self, context_id, contexts):
        self.context_id = context_id
        self.line = contexts.get(context_id)
        self.members = []


## @brief One raised error in a trace
class ErrorItem:
    ## @brief Wrap the error line
    # @param event the error line
    def __init__(self, event):
        self.event = event


## @brief The command trace of one unit, split into sections
#
# Sections follow the structure of a check: the check setup, the level
# setup, one section per check function, the level cleanup and the check
# cleanup with the cleanup checks.
class Trace:
    ## @brief Build the trace from the events of the deciding attempt
    # @param events the unit's events, in stream order
    def __init__(self, events):
        self.contexts = {e.get("id"): e for e in events if e.get("type") in ("poll", "step")}
        self.sections = []
        self.results = {}
        self.build(events)

    ## @brief The outermost context enclosing a context
    #
    # Poll and step contexts share one id space and one chain of parents.
    # @param context_id a context id
    # @return the id of its root context
    def root(self, context_id):
        seen = set()
        while context_id in self.contexts and self.contexts[context_id].get("parent") is not None \
                and context_id not in seen:
            seen.add(context_id)
            context_id = self.contexts[context_id]["parent"]
        return context_id

    ## @brief Assign every event to its section and collapse it into items
    # @param events the unit's events
    def build(self, events):
        items = []
        contexts = {}
        section = "Check setup"
        previous = None

        ## @brief Give the items held back after a function their section
        #
        # What runs after a function ends is held as "between" until it is
        # known whether another function follows (then it belongs to the one
        # before) or the level cleanup.
        # @param items the (section, item) pairs so far
        # @param key the section the held items belong to
        # @return the pairs with the held items settled
        def settle(items, key):
            return [(key if k == "between" else k, item) for k, item in items]

        for event in events:
            kind = event.get("type")
            if kind == "unit_start":
                section = "Level setup"
            elif kind == "function_start":
                if previous is not None:
                    items = settle(items, ("function", previous))
                previous = event.get("function", "")
                section = ("function", previous)
            elif kind == "function_end":
                self.results[("function", event.get("function", ""))] = event.get("verdict")
                section = "between"
            elif kind == "phase":
                phase = event.get("phase")
                if phase == "cleanup_level":
                    items = settle(items, "Level cleanup")
                    section = "Level cleanup"
                name = {"setup": "Check setup", "setup_level": "Level setup",
                        "cleanup_level": "Level cleanup", "cleanup": "Check cleanup"}.get(phase)
                if name:
                    self.results[name] = event.get("result")
            elif kind == "unit_end":
                items = settle(items, "Level cleanup")
                section = "Check cleanup"
            elif kind == "cleanup_check":
                self.results["Cleanup checks"] = event.get("result")

            if kind in ("command", "error", "poll", "step"):
                # the cleanup checks run after the check cleanup, as a section of their own
                key = "Cleanup checks" if event.get("function") == "cleanup_check" else section
                if kind in ("poll", "step"):
                    context_id = event.get("id")
                else:
                    context_id = event.get("poll") if event.get("poll") is not None \
                        else event.get("step")
                if context_id is not None:
                    root = self.root(context_id)
                    if root not in contexts:
                        contexts[root] = ContextItem(root, self.contexts)
                        items.append((key, contexts[root]))
                    if kind not in ("poll", "step") or context_id != root:
                        contexts[root].members.append(event)
                elif kind == "command":
                    last = items[-1] if items else None
                    if last and last[0] == key and isinstance(last[1], CommandItem) \
                            and last[1].repeats(event):
                        last[1].events.append(event)
                    else:
                        items.append((key, CommandItem(event)))
                elif kind == "error":
                    items.append((key, ErrorItem(event)))
        items = settle(items, "Level cleanup")
        for key, item in items:
            if not self.sections or self.sections[-1][0] != key:
                self.sections.append((key, []))
            self.sections[-1][1].append(item)
        # a command is recorded when it ends; show the items in the order they started
        for _, section_items in self.sections:
            section_items[:] = sorted(section_items, key=self.start_key(section_items))

    ## @brief A sort key that orders trace items by their start time
    #
    # An item without a usable time stamp keeps the time of the item before it,
    # so it stays where the stream put it.
    # @param items the items of one section, in stream order
    # @return a function mapping an item to its key
    @staticmethod
    def start_key(items):
        keys = {}
        last = None
        for index, item in enumerate(items):
            if isinstance(item, CommandItem):
                stamp = item.events[0].get("start") or item.events[0].get("t")
            elif isinstance(item, ContextItem):
                first = item.members[0] if item.members else {}
                stamp = (item.line or {}).get("start") or first.get("start") or first.get("t")
            else:
                stamp = item.event.get("t")
            moment = parse_time(stamp)
            if moment is not None:
                last = moment
            keys[id(item)] = (last.timestamp() if last else 0.0, index)
        return lambda item: keys[id(item)]

    ## @brief The title of a section
    # @param key the section key
    # @return the heading text
    @staticmethod
    def title(key):
        return "Function `%s`" % key[1] if isinstance(key, tuple) else key

    ## @brief The items of one check function
    # @param function the function name
    # @return the items, empty if the function recorded nothing
    def function_items(self, function):
        items = []
        for key, section_items in self.sections:
            if key == ("function", function):
                items.extend(section_items)
        return items


## @brief Renders the trace items for one audience
class TraceText:
    ## @brief Remember the audience
    # @param internal True for the internal report
    def __init__(self, internal):
        self.internal = internal

    ## @brief Tell whether a command is shown
    # @param event a command line
    # @return False for framework and diagnostic commands in the external report
    def visible(self, event):
        return self.internal or not (event.get("framework") or event.get("diagnostic"))

    ## @brief The prompt line of a command
    # @param event a command line
    # @param full True to keep the full path of the command
    # @return e.g. ebablick@host-0012$ qconf -sstree
    def prompt(self, event, full):
        command = event.get("command", "")
        if not full:
            command = os.path.basename(command)
        args = (event.get("args") or "").strip()
        if not full:
            # the options that make a module test record are plumbing of the report itself
            args = REPORT_OPTIONS.sub("", args).strip()
        text = "%s@%s%s %s%s" % (event.get("user", "?"), event.get("host", "?"),
                                 "#" if event.get("root") else "$", command,
                                 " " + args if args else "")
        if event.get("background"):
            text += " &"
        if self.internal:
            tags = [t for t in ("framework", "diagnostic") if event.get(t)]
            if tags:
                text = "[%s] %s" % (", ".join(tags), text)
        return text

    ## @brief The result lines of a command: exit status and output excerpt
    # @param event a command line
    # @param indent the indentation of the lines
    # @return the lines, empty for a plain success in the external report
    def result(self, event, indent):
        lines = []
        status = event.get("exit")
        if event.get("interactive"):
            lines.append(indent + "(interactive session)")
        elif event.get("timed_out"):
            lines.append(indent + "timed out")
        elif status not in (0, None):
            lines.append(indent + "exit status %s" % status)
        output = event.get("output") or {}
        excerpt = output.get("excerpt") or ""
        failed = event.get("timed_out") or status not in (0, None)
        if excerpt and (self.internal or failed):
            for line in excerpt.rstrip("\n").split("\n"):
                lines.append(indent + "| " + line)
            if output.get("truncated"):
                lines.append(indent + "| ... (%s bytes in all, middle left out)" % output.get("bytes"))
        return lines

    ## @brief The lines of an error
    # @param event an error line
    # @param indent the indentation of continuation lines
    # @return the lines
    def error(self, event, indent):
        message = (event.get("message") or "").rstrip("\n").split("\n")
        lines = ["%s !! %s (%s): %s" % (clock(event.get("t")), event.get("level", "?"),
                                        event.get("origin", "?"), message[0])]
        lines.extend(indent + "   " + line for line in message[1:])
        return lines

    ## @brief The head line of a context
    # @param line the poll or step line
    # @return e.g. "wait_for_jobstart: job 12 running: met after 6 s (timeout 60 s)"
    #         or "shutdown_qmaster: stop qmaster on host-0012: ok after 4 s (12 commands)"
    def context_head(self, line):
        took = duration_text(seconds(line.get("start"), line.get("end")))
        if line.get("type") == "step":
            return "%s: %s: %s after %s (%s command%s)" % (
                line.get("helper", "step"), line.get("description", ""), line.get("outcome"), took,
                line.get("commands", 0), "" if line.get("commands") == 1 else "s")
        head = "%s: %s: %s after %s" % (line.get("helper", "wait"), line.get("condition", ""),
                                        OUTCOME_TEXT.get(line.get("outcome"), line.get("outcome")),
                                        took)
        if line.get("timeout") is not None:
            head += " (timeout %s s)" % line["timeout"]
        return head

    ## @brief The lines of a poll or step context
    #
    # Externally a poll shows its distinct commands with their count, a step
    # only its head line: the commands of a step are the helper's mechanics.
    # Internally every command, nested context and error is listed.
    # @param item the context item
    # @return the lines, empty if the context is hidden
    def context(self, item):
        poll = item.line or {}
        commands = [e for e in item.members if e.get("type") == "command" and self.visible(e)]
        if not self.internal and poll.get("framework"):
            return []
        if not self.internal and not commands and poll.get("framework") is None \
                and any(e.get("framework") for e in item.members):
            return []
        indent = " " * 9
        if poll:
            head = "%s %s%s" % (clock(poll.get("start")),
                                "[framework] " if self.internal and poll.get("framework") else "",
                                self.context_head(poll))
        else:
            first = item.members[0] if item.members else {}
            head = "%s context %s: did not finish" % (clock(first.get("t")), item.context_id)
        lines = [head]
        if self.internal:
            for event in item.members:
                kind = event.get("type")
                if kind == "command":
                    lines.append("%s   %s" % (clock(event.get("start") or event.get("t")),
                                              self.prompt(event, True)))
                    lines.extend(self.result(event, indent + "     "))
                elif kind in ("poll", "step"):
                    lines.append("%s   %s" % (clock(event.get("end")), self.context_head(event)))
                elif kind == "error":
                    lines.extend(self.error(event, indent))
            return lines
        if poll.get("type") == "step":
            # a step shows no commands, unless it failed: then its last one,
            # which is where it went wrong
            if commands and poll.get("outcome") != "ok":
                lines.append(indent + "  " + self.prompt(commands[-1], False))
                lines.extend(self.result(commands[-1], indent + "    "))
        else:
            seen = []
            counts = {}
            for event in commands:
                text = self.prompt(event, False)
                if text not in counts:
                    seen.append(text)
                    counts[text] = 0
                counts[text] += 1
            for text in seen:
                lines.append(indent + "  " + text +
                             ("  (%dx)" % counts[text] if counts[text] > 1 else ""))
            if poll.get("outcome") != "met" and commands:
                lines.extend(self.result(commands[-1], indent + "    "))
        for event in item.members:
            if event.get("type") == "error":
                lines.extend(self.error(event, indent))
        return lines

    ## @brief The lines of a list of trace items
    # @param items the items
    # @return the lines, without the fence
    def lines(self, items):
        lines = []
        indent = " " * 9
        for item in items:
            if isinstance(item, CommandItem):
                first = item.events[0]
                if not self.visible(first):
                    continue
                text = "%s %s" % (clock(first.get("start") or first.get("t")),
                                  self.prompt(first, self.internal))
                if len(item.events) > 1:
                    took = seconds(first.get("start"), item.events[-1].get("end"))
                    text += "  (repeated %dx over %s)" % (len(item.events), duration_text(took))
                lines.append(text)
                lines.extend(self.result(item.events[-1], indent + "  "))
            elif isinstance(item, ContextItem):
                lines.extend(self.context(item))
            elif isinstance(item, ErrorItem):
                lines.extend(self.error(item.event, indent))
        return lines


## @brief Tell whether a unit failed as a whole, not only through its functions
#
# A unit fails as a whole when a cleanup check found something, when it was
# interrupted, or when an error or a failed phase lies outside the check
# functions (check or level setup and cleanup). Then no function of it can be
# taken as passed.
# @param unit the merged unit
# @return True for a failure of the whole unit
def unit_wide_failure(unit):
    verdict = unit.get("verdict")
    if verdict in ("cleanup_failed", "interrupted"):
        return True
    if verdict != "failed":
        return False
    names = {f.get("function") for f in unit.get("functions", [])}
    for event in unit.get("events") or []:
        if event.get("type") == "error" and event.get("function") not in names:
            return True
        if event.get("type") == "phase" and event.get("result") == "error":
            return True
    # failed, but no function says why: count it against the whole unit
    return not any(f.get("verdict") in ("failed", "tcl_error", "interrupted")
                   for f in unit.get("functions", []))


## @brief The verdict a case gets from one function of one unit
# @param unit the merged unit
# @param function the function entry of the unit
# @return a key of CASE_RANK
def execution_verdict(unit, function):
    unit_verdict = unit.get("verdict")
    verdict = function.get("verdict")
    if unit_verdict in ("skipped", "unsupported"):
        return unit_verdict
    if verdict in ("failed", "tcl_error", "interrupted"):
        return "failed"
    if verdict == "not_run" or (unit_verdict == "not_run" and verdict is None):
        return "not_run"
    if unit_wide_failure(unit):
        return "failed"
    if verdict in ("unsupported", "not_implemented"):
        return verdict
    return "passed" if verdict == "passed" else "not_run"


## @brief One execution of a test case: a function of a unit that names the case
class Execution:
    ## @brief Record the execution
    # @param unit the merged unit
    # @param function the function entry
    # @param relation covers or prepares
    def __init__(self, unit, function, relation):
        self.unit = unit
        self.function = function
        self.relation = relation
        self.verdict = execution_verdict(unit, function)


## @brief The verdict of a test case from the executions that name it
# @param executions the Execution objects of the case
# @param owner the owner of the case in the catalog (product, site, later), or None
# @return a key of CASE_TEXT
def case_verdict_from(executions, owner):
    covering = [e for e in executions if e.relation == "covers"]
    if covering:
        return max((e.verdict for e in covering), key=lambda v: CASE_RANK[v])
    if owner in ("site", "later"):
        return owner
    return "prepared_only" if executions else "not_covered"


## @brief The verdict of a criterion mapped to test IDs, from the verdicts of its cases
# @param verdicts the case verdicts, keys of CASE_TEXT
# @return passed, failed or open
def criterion_verdict_from(verdicts):
    if not verdicts:
        return "open"
    if any(v in ("failed", "not_run") for v in verdicts):
        return "failed"
    if all(v == "passed" for v in verdicts):
        return "passed"
    return "open"


## @brief The overall result of some units, for criteria mapped to the run
#
# Units without failures that still include stubs are open: what passed is
# not all the specification asks for.
# @param units the merged units
# @return passed, failed or open
def run_verdict_from(units):
    if not units or any(u.get("verdict") in FAILING for u in units):
        return "failed"
    if any(u.get("verdict") == "not_implemented" for u in units):
        return "open"
    return "passed"


## @brief The latest result of every unit among the units of several runs
#
# Per check and level the unit whose deciding attempt ended last; a unit that
# never started counts only when no run has a result of that unit. Among
# equal times the unit listed later wins.
# @param units the merged units, possibly of several runs
# @param invocations dict invocation id -> invocation entry
# @return the selected units, in the order of the input
def latest_units(units, invocations):
    best = {}
    epoch = datetime.datetime.fromtimestamp(0, datetime.timezone.utc)
    for index, unit in enumerate(units):
        moment = unit_time(unit, invocations) if unit.get("verdict") != "not_run" else None
        rank = (moment is not None, moment or epoch, index)
        key = (unit.get("check"), unit.get("level"))
        if key not in best or rank > best[key][0]:
            best[key] = (rank, unit)
    chosen = {id(entry[1]) for entry in best.values()}
    return [unit for unit in units if id(unit) in chosen]


## @brief Builds the report pages of one run
class Report:
    ## @brief Index the merged result and the catalog
    # @param merged the merged result
    # @param catalog the catalog, or None
    # @param internal True for the internal report
    def __init__(self, merged, catalog, internal):
        self.merged = merged
        self.catalog = catalog
        self.internal = internal
        self.text = TraceText(internal)
        self.warnings = []
        self.traces = {}
        self.executions = {}
        units = merged.get("units", [])
        # a combined result of several runs (ts_report_combine.py, CS-3663)
        self.combined = str(merged.get("format", "")).startswith("ts-report/combined/")
        self.environment = Environment(merged.get("invocations", []), units, merged.get("run_id"))
        self.runs = merged.get("runs", []) if self.combined else []
        self.multi_run = len([r for r in self.runs if r.get("accepted")]) > 1
        # Combined: the latest result of every unit per precondition term, since
        # criteria select per term; a unit is current when it is the latest
        # for one of its terms (units without a profile among themselves).
        # Otherwise every unit is current.
        self.latest_by_term = {}
        self.latest = {id(u) for u in units}
        if self.multi_run:
            invocations = self.environment.invocations
            for u in units:
                for term in u.get("profile") or []:
                    self.latest_by_term.setdefault(term, [])
            for term in self.latest_by_term:
                self.latest_by_term[term] = latest_units(
                    [u for u in units if term in (u.get("profile") or [])], invocations)
            self.latest = {id(u) for chosen in self.latest_by_term.values() for u in chosen}
            self.latest |= {id(u) for u in latest_units([u for u in units if not u.get("profile")],
                                                        invocations)}
        # the page names of the runs, unique even where two run ids give the same name
        self.run_pages = {}
        run_ids = sorted({str(u.get("run_id")) for u in units if u.get("run_id") is not None})
        for run_id in run_ids:
            name = page_name(run_id)
            if sum(1 for r in run_ids if page_name(r) == name) > 1:
                name = "%s-%s" % (name, short_hash(run_id))
            self.run_pages[run_id] = name
        self.evidence = merged.get("criteria", {}) if self.combined else {}
        self.unit_by_ref = {(u.get("run_id"), u.get("check"), u.get("level")): u for u in units}
        # (run, check, level) -> the criteria the unit is selected evidence for
        self.evidence_for = {}
        for criterion_id, entry in self.evidence.items():
            refs = [tuple(r) for r in entry.get("units") or []]
            for case in (entry.get("cases") or {}).values():
                refs += [tuple(r) for r in case.get("units") or []]
            for ref in refs:
                found = self.evidence_for.setdefault(ref, [])
                if criterion_id not in found:
                    found.append(criterion_id)
        # case ID -> the verdicts the combine step gave the case under its criteria
        self.case_evidence = {}
        # case ID -> the units (run, check, level) selected as its evidence
        self.case_refs = {}
        for entry in self.evidence.values():
            for case_id, case in (entry.get("cases") or {}).items():
                self.case_evidence.setdefault(case_id, []).append(case.get("verdict"))
                self.case_refs.setdefault(case_id, set()).update(tuple(r) for r in case.get("units") or [])
        for unit in units:
            for function in unit.get("functions", []):
                for case in function.get("test_cases") or []:
                    self.executions.setdefault(case.get("id"), []).append(
                        Execution(unit, function, case.get("relation", "covers")))
        self.cases = {}
        self.criteria = {}
        if catalog:
            self.cases = {c["id"]: c for c in catalog.get("test_cases", [])}
            self.criteria = {c["id"]: c for c in catalog.get("criteria", [])}
            for case_id, executions in sorted(self.executions.items()):
                where = ", ".join(sorted({"%s %s" % (check_name(e.unit["check"]),
                                                     e.function.get("function"))
                                          for e in executions}))
                if case_id not in self.cases:
                    self.warnings.append("test case %s named by %s is not in the catalog" %
                                         (case_id, where))
                elif self.cases[case_id].get("owner") in ("site", "later"):
                    self.warnings.append("test case %s is a %s case but covered by %s" %
                                         (case_id, self.cases[case_id]["owner"], where))

    ## @brief The page name of a unit
    #
    # In a combined result of several runs a unit can appear once per run, so
    # its page name adds the run id.
    # @param unit the merged unit
    # @return the file name below units/
    def unit_file(self, unit):
        name = unit_file(unit)
        if self.multi_run and unit.get("run_id"):
            name = "%s--%s.md" % (name[:-3], self.run_pages.get(str(unit["run_id"]),
                                                               page_name(unit["run_id"])))
        return name

    ## @brief The trace of a unit, built once
    # @param unit the merged unit
    # @return the Trace
    def trace(self, unit):
        key = (unit.get("run_id"), unit["check"], unit["level"])
        if key not in self.traces:
            self.traces[key] = Trace(unit.get("events") or [])
        return self.traces[key]

    ## @brief The verdict of a test case
    # @param case_id the test ID
    # @return a key of CASE_TEXT
    def case_verdict(self, case_id):
        owner = self.cases.get(case_id, {}).get("owner")
        if case_id in self.case_evidence:
            # combined: the verdicts from the evidence of its criteria, the worst
            return max(self.case_evidence[case_id],
                       key=lambda v: CASE_WORST.index(v) if v in CASE_WORST else len(CASE_WORST))
        executions = [e for e in self.executions.get(case_id, []) if id(e.unit) in self.latest]
        return case_verdict_from(executions, owner)

    ## @brief The overall result of the run, for criteria mapped to the run
    #
    # A run without failures that still has stubs is open: what passed is not
    # all the specification asks for.
    # In a combined result of several runs the latest result of each unit
    # counts.
    # @return passed, failed or open
    def run_verdict(self):
        return run_verdict_from([u for u in self.merged.get("units", []) if id(u) in self.latest])

    ## @brief The verdict of an acceptance criterion
    #
    # In a combined result the verdict is the one the combine step decided
    # from the evidence that matches the criterion's preconditions; a
    # criterion it has no entry for is open.
    # @param criterion the catalog criterion
    # @return a key of CRITERION_TEXT
    def criterion_verdict(self, criterion):
        if self.combined:
            verdict = (self.evidence.get(criterion.get("id")) or {}).get("verdict")
            return verdict if verdict in CRITERION_TEXT else "open"
        mapping = criterion.get("mapping")
        if mapping == "manual":
            return "manual"
        if mapping == "run":
            return self.run_verdict()
        return criterion_verdict_from([self.case_verdict(i) for i in criterion.get("test_ids") or []])

    ## @brief The verdict of a criterion split into parts, from the verdicts of its parts
    #
    # The criterion is met when all of its parts are: a failed part fails it,
    # it passes when every part passed, it is manual when every part is, and
    # it is open otherwise.
    # @param parts the catalog criteria of the parts
    # @return a key of CRITERION_TEXT
    def combined_verdict(self, parts):
        verdicts = [self.criterion_verdict(c) for c in parts]
        if "failed" in verdicts:
            return "failed"
        for verdict in ("passed", "manual"):
            if verdicts and all(v == verdict for v in verdicts):
                return verdict
        return "open"

    ## @brief The criteria of a milestone in the order of their IDs
    # @param mid the milestone ID
    # @return the catalog criteria
    def milestone_criteria(self, mid):
        return sorted((c for c in self.catalog.get("criteria", []) if c.get("milestone") == mid),
                      key=lambda c: criterion_key(c["id"]))

    ## @brief The parts of the split criteria among a list of criteria
    # @param criteria the catalog criteria
    # @return dict of split criterion ID -> its parts, in order
    def split_criteria(self, criteria):
        parts = {}
        for criterion in criteria:
            parent = criterion_parent(criterion)
            if parent:
                parts.setdefault(parent, []).append(criterion)
        return parts

    ## @brief The reason a criterion is open
    # @param criterion the catalog criterion
    # @return the explanation, or ""
    def open_reason(self, criterion):
        if self.combined:
            return (self.evidence.get(criterion.get("id")) or {}).get("reason", "") or \
                ("" if criterion.get("id") in self.evidence else "not in the combined result")
        if criterion.get("mapping") == "run":
            return "the run has tests not implemented yet" if self.run_verdict() == "open" else ""
        if criterion.get("mapping") != "test_ids":
            return ""
        ids = criterion.get("test_ids") or []
        if not ids:
            return "no test IDs mapped yet (%s)" % criterion.get("mapped_by", "description")
        stubs = [i for i in ids if self.case_verdict(i) == "not_implemented"]
        missing = [i for i in ids if i not in stubs and
                   self.case_verdict(i) not in ("passed", "failed", "not_run")]
        reasons = []
        if stubs:
            reasons.append("not implemented: %s" % ", ".join(stubs))
        if missing:
            reasons.append("not decided by this run: %s" % ", ".join(missing))
        return "; ".join(reasons)

    ## @brief Link to a case page from a page in a subdirectory
    # @param case_id the test ID
    # @return a Markdown link, or the bare ID without a catalog entry
    def case_link(self, case_id):
        if case_id in self.cases:
            return "[%s](../cases/%s.md)" % (case_id, case_id)
        return case_id

    ## @brief The header lines every page starts with: title, link to the guide
    # @param title the page title
    # @param top True for a page in the top directory, False for one in a subdirectory
    # @param up the path from the page to the top directory, overriding top
    #        (e.g. "../../" for a page two levels down)
    # @return the lines
    def page_head(self, title, top=False, up=None):
        if up is None:
            up = "" if top else "../"
        lines = ["# %s" % title, "", "[How to read this report](%sguide.md)" % up, ""]
        if self.internal:
            lines += ["> **Internal report.** Contains every attempt and the framework commands; "
                      "not for distribution.", ""]
        return lines

    ## @brief Link to the page of a cluster version
    # @param ref (cluster name, state hash)
    # @param up the path from the linking page to the top directory, e.g. "../"
    # @return the Markdown link
    def cluster_link(self, ref, up="../"):
        name, key = ref
        label = cell(name)
        if len(self.environment.clusters.get(name, {})) > 1:
            label += " (state %s)" % key
        return "[%s](%senvironment/clusters/%s.md)" % (label, up,
                                                       self.environment.cluster_page(name, key))

    ## @brief The hosts of a cluster state with their roles, linked to their pages
    #
    # Without host facts (streams written before CS-3390) the hosts come from
    # the cluster configuration and have no page.
    # @param state the cluster state
    # @param up the path from the linking page to the top directory
    # @return a list of (Markdown text of the host, list of roles)
    def state_hosts(self, state, up="../"):
        if state.get("hosts"):
            return [("[%s](%senvironment/hosts/%s.md)" % (
                cell(h["name"]), up, self.environment.host_page(h["name"], h["facts"])), h["roles"])
                for h in state["hosts"]]
        cluster = state.get("cluster") or {}
        hosts = {}
        for role, names in (("qmaster", [cluster.get("qmaster_host")]),
                            ("execd", cluster.get("execd_hosts") or []),
                            ("submit", cluster.get("submit_hosts") or [])):
            for name in names:
                if name:
                    hosts.setdefault(name, []).append(role)
        return [(cell(name), roles) for name, roles in hosts.items()]

    ## @brief Where the deciding attempt of a unit ran: its cluster and hosts
    # @param unit the merged unit
    # @param up the path from the linking page to the top directory
    # @return the Markdown text, "" when the result does not say
    def ran_on(self, unit, up="../"):
        ref = self.environment.unit_cluster(unit)
        if ref is None:
            invocation = self.environment.invocations.get((unit.get("deciding") or {}).get("invocation_id")) \
                or {}
            host = (invocation.get("provenance") or {}).get("ts_host")
            if invocation.get("producer") == "module_test" and host:
                return "host %s (module test, no host facts recorded)" % cell(host)
            return ""
        state = self.environment.clusters[ref[0]][ref[1]]["state"]
        hosts = ", ".join("%s (%s)" % (text, ", ".join(roles)) for text, roles in self.state_hosts(state, up))
        return "cluster %s%s" % (self.cluster_link(ref, up), ": " + hosts if hosts else "")

    ## @brief Whether the hosts of a unit met the hardware minimums of its test cases
    #
    # Hook (CS-3390), not implemented: the catalog carries no hardware minimums
    # of a test case, the specification states them in its text only (e.g.
    # "a cluster with at least three execution hosts"). Once a catalog case
    # carries them, e.g. as a field "hardware" ({"qmaster": {"cores": 16},
    # "execd_hosts": 3}), this compares them with the host facts of the
    # cluster state the unit ran on (Environment.unit_cluster, the host
    # versions' facts) and returns one line per case with "met" or "not met".
    # @param unit the merged unit
    # @return the lines for the unit page, empty while no case states minimums
    def hardware_lines(self, unit):
        return []

    ## @brief The precondition profile of a unit or invocation as text
    # @param profile the list of terms, or None
    # @return the terms, or what stands for none
    @staticmethod
    def profile_text(profile):
        if profile is None:
            return ""
        return "; ".join(cell(t) for t in profile) or "none (provides no precondition)"

    ## @brief The page of one cluster state
    # @param name the cluster name
    # @param key the state hash
    # @param version the cluster version
    # @return the page text
    def cluster_page(self, name, key, version):
        state = version["state"]
        cluster = state.get("cluster") or {}
        build = state.get("build") or {}
        setup = state.get("setup") or {}
        lines = self.page_head("Cluster %s" % name, up="../../")
        versions = self.environment.clusters[name]
        if len(versions) > 1:
            others = ", ".join(self.cluster_link((name, k), "../../") for k in versions if k != key)
            lines += ["The cluster appears in %d states in this report; this page describes state "
                      "`%s`. Other states: %s." % (len(versions), key, others), ""]
        lines += ["Copied from the provenance the testsuite recorded; it does not change when the "
                  "cluster changes later.", ""]
        qmaster = cell(cluster.get("qmaster_host"))
        if cluster.get("qmaster_port"):
            qmaster += ", port %s" % cell(cluster["qmaster_port"])
        variant = setup.get("product_variant") or build.get("product_variant")
        if variant and "openssl" in setup:
            variant = "%s, OpenSSL %s" % (variant, "on" if setup["openssl"] else "off")
        rows = [["Qmaster", qmaster],
                ["Product", cell(("%s %s" % (state.get("product") or "",
                                             state.get("product_version") or "")).strip())],
                ["Product root", cell(state.get("product_root"))],
                ["Product variant", cell(variant)],
                ["Build", cell(build_text(build, state.get("build_note"))
                               if build or state.get("build_note") else "")],
                ["Build host", cell(" ".join(str(build[k]) for k in ("build_host", "build_time")
                                             if build.get(k)))],
                ["Build sources", sources_text(build.get("sources"))],
                ["Spooling", cell(spooling_text(setup))],
                ["Shadow hosts", cell(", ".join(setup.get("shadow_hosts") or []))],
                ["Admin-only hosts", cell(", ".join(setup.get("admin_hosts") or []))],
                ["Submit-only hosts", cell(", ".join(setup.get("submit_hosts") or
                                                     cluster.get("submit_hosts") or []))],
                ["Declared preconditions", cell(", ".join(state.get("declared") or []))]]
        if version["profiles"]:
            rows.append(["Precondition profile", "<br>".join(
                self.profile_text(list(p)) for p in sorted(version["profiles"]))])
        rows += [["Runs", cell(", ".join(sorted(str(r) for r in version["runs"])))],
                 ["Invocations", cell(len(version["invocations"]))],
                 ["Units decided here", cell(version["units"])]]
        lines += table(["", ""], [row for row in rows if row[1].strip()]) + [""]
        hosts = state.get("hosts") or []
        lines += ["## Hosts", ""]
        if hosts:
            rows = []
            for host in hosts:
                facts = self.environment.hosts[host["name"]][host["facts"]]["facts"]
                link = "[%s](../hosts/%s.md)" % (cell(host["name"]),
                                                 self.environment.host_page(host["name"], host["facts"]))
                if facts.get("error"):
                    rows.append([link, cell(", ".join(host["roles"])), "", "", "",
                                 "no facts: %s" % cell(facts["error"])])
                    continue
                arch = " / ".join(str(facts[k]) for k in ("arch", "sge_arch") if facts.get(k))
                rows.append([link, cell(", ".join(host["roles"])), cell(facts.get("cores")),
                             cell("%s MB" % facts["memory_mb"] if facts.get("memory_mb") else ""),
                             cell(arch), cell(facts.get("os"))])
            lines += table(["Host", "Roles", "Cores", "Memory", "Architecture", "Operating system"],
                           rows) + [""]
        else:
            lines += ["No host facts recorded; the hosts of the cluster configuration:", ""]
            lines += ["- %s (%s)" % (text, ", ".join(roles)) for text, roles in
                      self.state_hosts(state, "../../")] + [""]
        spool = setup.get("spool_dirs") or {}
        entries = ([("qmaster", spool["qmaster"])] if spool.get("qmaster") else []) + \
            [("execd", e) for e in spool.get("execd") or []]
        if entries:
            rows = [[role, cell(e.get("host")), "`%s`" % cell(e.get("path")),
                     cell("%s (%s)" % (e.get("fs", "unknown"), e.get("fs_type"))
                          if e.get("fs_type") else e.get("fs", "unknown"))] for role, e in entries]
            lines += ["## Spool directories", ""] + table(["Spool directory", "Host", "Path",
                                                           "File system"], rows) + [""]
        options = build.get("options") or {}
        if options:
            rows = [["`%s`" % cell(k), cell("ON" if v is True else "OFF" if v is False else v)]
                    for k, v in sorted(options.items())]
            lines += ["## Build options", ""] + table(["Option", "Value"], rows) + [""]
        if self.internal and version["configs"]:
            lines += ["## Testsuite configuration", "",
                      "[The testsuite configuration](../config/%s.md) (internal only)." %
                      self.environment.cluster_page(name, key), ""]
        return "\n".join(lines)

    ## @brief The internal page with the testsuite configuration of a cluster state
    # @param name the cluster name
    # @param key the state hash
    # @param version the cluster version
    # @return the page text
    def config_page(self, name, key, version):
        lines = self.page_head("Testsuite configuration of cluster %s" % name, up="../../")
        lines += ["Back to [the cluster](../clusters/%s.md). Entries that look like secrets were "
                  "left out when the testsuite recorded it." % self.environment.cluster_page(name, key), ""]
        configs = list(version["configs"].items())
        for index, (config_key, config) in enumerate(configs):
            if len(configs) > 1:
                lines += ["## Configuration %d of %d (`%s`)" % (index + 1, len(configs), config_key), ""]
            rows = [["`%s`" % cell(k), cell(json.dumps(v, ensure_ascii=False)
                                            if not isinstance(v, str) else v)]
                    for k, v in sorted(config.items())]
            lines += table(["Entry", "Value"], rows) + [""]
        return "\n".join(lines)

    ## @brief The page of one host state
    # @param name the host name
    # @param key the facts hash
    # @param version the host version
    # @return the page text
    def host_page(self, name, key, version):
        facts = version["facts"]
        lines = self.page_head("Host %s" % name, up="../../")
        versions = self.environment.hosts[name]
        if len(versions) > 1:
            others = ", ".join("[state %s](%s.md)" % (k, self.environment.host_page(name, k))
                               for k in versions if k != key)
            lines += ["The host appears in %d states in this report; this page describes state "
                      "`%s`. Other states: %s." % (len(versions), key, others), ""]
        lines += ["Facts the testsuite collected on the host, copied into the report.", ""]
        rows = [["Cores", cell(facts.get("cores"))],
                ["Memory", cell("%s MB" % facts["memory_mb"] if facts.get("memory_mb") else "")],
                ["Architecture", cell(facts.get("arch"))],
                ["Product architecture", cell(facts.get("sge_arch"))],
                ["Operating system", cell(facts.get("os"))],
                ["Error", cell(facts.get("error"))],
                ["Collected", cell(", ".join(sorted(version["collected"])))]]
        lines += table(["", ""], [row for row in rows if row[1].strip()]) + [""]
        rows = []
        for cluster_name, cluster_key in sorted(version["clusters"]):
            state = self.environment.clusters[cluster_name][cluster_key]["state"]
            roles = sorted({r for h in state.get("hosts") or [] if h["name"] == name
                            and h["facts"] == key for r in h["roles"]})
            rows.append([self.cluster_link((cluster_name, cluster_key), "../../"),
                         cell(", ".join(roles))])
        if rows:
            lines += ["## Clusters", ""] + table(["Cluster", "Roles"], rows) + [""]
        return "\n".join(lines)

    ## @brief The pages of the environment: clusters, hosts and, internally, the configurations
    # @return a dict of relative path -> page text
    def environment_pages(self):
        pages = {}
        for name, versions in self.environment.clusters.items():
            for key, version in versions.items():
                page = self.environment.cluster_page(name, key)
                pages["environment/clusters/%s.md" % page] = self.cluster_page(name, key, version)
                if self.internal and version["configs"]:
                    pages["environment/config/%s.md" % page] = self.config_page(name, key, version)
        for name, versions in self.environment.hosts.items():
            for key, version in versions.items():
                pages["environment/hosts/%s.md" % self.environment.host_page(name, key)] = \
                    self.host_page(name, key, version)
        return pages

    ## @brief The units an acceptance criterion's verdict rests on
    #
    # Combined: the units the combine step selected. Otherwise the units of
    # the functions that cover the mapped cases.
    # @param criterion the catalog criterion
    # @return the units, each once
    def evidence_units(self, criterion):
        units = []
        if self.combined:
            entry = self.evidence.get(criterion.get("id")) or {}
            refs = list(entry.get("units") or [])
            for case in (entry.get("cases") or {}).values():
                refs += case.get("units") or []
            for ref in refs:
                unit = self.unit_by_ref.get(tuple(ref))
                if unit is not None and all(unit is not u for u in units):
                    units.append(unit)
            return units
        for case_id in criterion.get("test_ids") or []:
            for execution in self.executions.get(case_id, []):
                if execution.relation == "covers" and all(execution.unit is not u for u in units):
                    units.append(execution.unit)
        return units

    ## @brief The runs and clusters of a list of units, as a table
    # @param units the units
    # @param up the path from the page to the top directory
    # @return the lines, empty without units
    def evidence_table(self, units, up="../"):
        groups = {}
        for unit in units:
            run = unit.get("run_id", self.merged.get("run_id"))
            group = groups.setdefault(run, {"clusters": [], "profiles": [], "units": 0})
            group["units"] += 1
            ref = self.environment.unit_cluster(unit)
            if ref is not None:
                ref = self.cluster_link(ref, up)
            else:
                # a module test has no cluster, only the host it ran on
                ref = self.ran_on(unit, up).split(" (")[0] or None
            if ref is not None and ref not in group["clusters"]:
                group["clusters"].append(ref)
            profile = self.profile_text(unit.get("profile"))
            if profile and profile not in group["profiles"]:
                group["profiles"].append(profile)
        if not groups:
            return []
        header = ["Run"] + (["Precondition profile"] if self.combined else []) + ["Ran on", "Units"]
        rows = []
        for run, group in groups.items():
            row = ["`%s`" % cell(run)]
            if self.combined:
                row.append("<br>".join(group["profiles"]))
            row += [", ".join(group["clusters"]) or "not recorded",
                    cell(group["units"])]
            rows.append(row)
        return table(header, rows) + [""]

    ## @brief The manual evidence files of a criterion in a combined result
    # @param criterion_id the criterion ID
    # @return the entries of the combined result's manual list
    def manual_entries(self, criterion_id):
        return [m for m in self.merged.get("manual", []) if m.get("criterion") == criterion_id]

    ## @brief The lines about the manual evidence of a criterion, on its milestone page
    # @param criterion the catalog criterion
    # @return the lines, empty outside a combined result
    def manual_lines(self, criterion):
        if not self.combined:
            return []
        entries = self.manual_entries(criterion["id"])
        lines = []
        for entry in entries:
            status = "counted" if entry.get("accepted") else "rejected: %s" % cell(entry.get("reason"))
            lines.append("- [%s](../manual/%s): %s, verified by %s on %s (%s)" % (
                cell(entry.get("file")), page_name(entry.get("file")), cell(entry.get("result")),
                cell(entry.get("verified_by")), cell(entry.get("date")), status))
        if criterion["id"] in self.merged.get("templates", []):
            lines.append("- template to fill in: [manual/templates/%s.md](../manual/templates/%s.md)" %
                         (cell(criterion["id"]), page_name(criterion["id"])))
        return ["Manual evidence:", ""] + lines + [""] if lines else []

    ## @brief The page of one manual evidence file, copied into the report
    # @param entry the entry of the combined result's manual list
    # @return the page text
    def manual_page(self, entry):
        # the combine step keeps only checked fields; whatever else a file
        # carries is shown as text and never used as a key
        criterion_id = entry.get("criterion") if isinstance(entry.get("criterion"), str) else None
        criterion = self.criteria.get(criterion_id, {}) if criterion_id else {}
        lines = self.page_head("Manual evidence %s" % cell(criterion_id or entry.get("file")))
        link = "[%s](../milestones/%s.md#%s)" % (cell(criterion_id), criterion.get("milestone"),
                                                 criterion_id.lower()) \
            if criterion else cell(criterion_id)
        cases = entry.get("test_cases") if isinstance(entry.get("test_cases"), list) else []
        sources = entry.get("sources") if isinstance(entry.get("sources"), dict) else {}
        rows = [["Criterion", link],
                ["Result", "**%s**" % cell(entry.get("result")) if entry.get("result") else ""],
                ["Verified by", cell(entry.get("verified_by"))],
                ["Date", cell(entry.get("date"))],
                ["Test cases", ", ".join(self.case_link(i) if isinstance(i, str) and i in self.cases
                                         else cell(i) for i in cases)],
                ["Product sources", ", ".join("%s `%s`" % (cell(r), cell(c)) for r, c in
                                              sorted(sources.items(), key=lambda item: str(item[0])))],
                ["Status", "counted" if entry.get("accepted") else
                 "rejected: %s" % cell(entry.get("reason"))],
                ["File", "`%s`" % cell(entry.get("file"))]]
        lines += table(["", ""], rows) + [""]
        summary_text = entry.get("summary") if isinstance(entry.get("summary"), str) else ""
        lines += ["## Summary", "", summary_text.strip() or "No summary given.", ""]
        return "\n".join(lines)

    ## @brief The section of the start page about the combined runs
    # @return the lines, empty outside a combined result
    def combined_lines(self):
        if not self.combined:
            return []
        reference = self.merged.get("reference") or {}
        accepted = [r for r in self.runs if r.get("accepted")]
        lines = ["## Combined runs", ""]
        state = ", ".join("%s `%s`" % (cell(s.get("repo")), cell(s.get("commit")))
                          for s in reference.get("sources") or [])
        builds = ", ".join("%s built %s on %s" % (cell(b.get("arch")), cell(b.get("build_time")),
                                                   cell(b.get("build_host")))
                           for b in reference.get("builds") or [])
        if state and reference.get("modified"):
            state += " with uncommitted changes, binaries %s" % (builds or "of unknown build")
        if state:
            lines += ["Combines %d of %d runs of one product source state: %s (taken from the %s)." % (
                len(accepted), len(self.runs), state, cell(reference.get("from", "?"))), ""]
        else:
            lines += ["No run was combined: none of the %d runs had a clean and complete product "
                      "source state to combine by." % len(self.runs), ""]
        clean = ("without uncommitted changes" if not reference.get("modified") else
                 "and, since they had uncommitted changes, only when it ran the very same binaries")
        lines += [("A run counts only when it is a build of the same product variant from the "
                   "commits of the product sources above, %s; the test repositories may differ. "
                   "A criterion counts only results of runs whose precondition profile matches its "
                   "preconditions, and per unit the latest result of those runs; a criterion mapped "
                   "to the whole run counts only complete runs of the line (marked *full*).") % clean, ""]
        rows = []
        for run in self.runs:
            profiles = "<br>".join(self.profile_text(p.get("terms")) + " (%s)" % p.get("invocations")
                                   for p in run.get("profiles") or [])
            rows.append(["`%s`" % cell(run.get("run_id")),
                         ("combined, full" if run.get("full") else "combined") if run.get("accepted")
                         else "**rejected**: %s" % cell(run.get("reason")),
                         sources_text(run.get("product_sources")), sources_text(run.get("test_sources")),
                         profiles, cell(run.get("units"))])
        lines += table(["Run", "Status", "Product sources", "Test sources",
                        "Precondition profile (invocations)", "Units"], rows) + [""]
        manual = self.merged.get("manual", [])
        if manual:
            rows = [["[%s](manual/%s)" % (cell(m.get("file")), page_name(m.get("file"))),
                     cell(m.get("criterion")), cell(m.get("result")), cell(m.get("verified_by")),
                     cell(m.get("date")),
                     "counted" if m.get("accepted") else "**rejected**: %s" % cell(m.get("reason"))]
                    for m in manual]
            lines += ["### Manual evidence", ""] + table(
                ["File", "Criterion", "Result", "Verified by", "Date", "Status"], rows) + [""]
        if self.merged.get("templates"):
            lines += ["Templates of the manual evidence files, to fill in: %s." % ", ".join(
                "[%s](manual/templates/%s.md)" % (cell(c), page_name(c)) for c in self.merged["templates"]), ""]
        return lines

    ## @brief Whether a unit's result of a combined result counts, per precondition term
    #
    # Criteria select the latest result of a unit among the runs whose profile
    # provides their precondition, so a result can be the latest for one term
    # and superseded for another. Also lists the criteria it is evidence for.
    # @param unit the merged unit
    # @return the lines, empty outside a combined result of several runs
    def standing_lines(self, unit):
        if not self.multi_run:
            return []
        lines = []
        key = (unit.get("check"), unit.get("level"))
        for term in unit.get("profile") or []:
            chosen = self.latest_by_term.get(term, [])
            if any(u is unit for u in chosen):
                lines.append("- latest result of this unit for \"%s\"" % cell(term))
                continue
            newer = next((u for u in chosen if (u.get("check"), u.get("level")) == key), None)
            lines.append("- superseded for \"%s\" by run `%s`" % (
                cell(term), cell((newer or {}).get("run_id", "?"))))
        if not unit.get("profile"):
            lines.append("- no precondition profile: this result counts for no criterion")
        evidence = self.evidence_for.get((unit.get("run_id"), unit.get("check"), unit.get("level")), [])
        if evidence:
            lines.append("- evidence for %s" % ", ".join(
                "[%s](../milestones/%s.md#%s)" % (cell(c), page_name(self.criteria.get(c, {}).get(
                    "milestone", c.split("-")[0])), c.lower()) for c in sorted(evidence, key=criterion_key)))
        return ["Standing in the combination:", ""] + lines + [""]

    ## @brief The result of a combined result per precondition profile, for the index
    #
    # Each term is shown on its own: the latest result of every unit among the
    # runs whose profile provides it, so results of different builds and
    # setups are never mixed in one verdict.
    # @return the lines
    def profile_results(self):
        units = self.merged.get("units", [])
        terms = []
        for unit in units:
            for term in unit.get("profile") or []:
                if term not in terms:
                    terms.append(term)
        if not terms and not units:
            return ["**Result:** no result combined", ""]
        rows = []
        for term in terms:
            chosen = self.latest_by_term.get(term) if self.multi_run else \
                [u for u in units if term in (u.get("profile") or [])]
            counts = {}
            for unit in chosen:
                counts[unit.get("verdict")] = counts.get(unit.get("verdict"), 0) + 1
            verdict = {"passed": "passed", "failed": "failed",
                       "open": "open, tests not implemented yet"}[run_verdict_from(chosen)]
            rows.append([cell(term), ", ".join("`%s`" % cell(r) for r in
                                               sorted({str(u.get("run_id")) for u in chosen})),
                         verdict, ", ".join("%d %s" % (counts[v], v) for v in self.verdict_order(counts))])
        none = [u for u in units if not u.get("profile")]
        if none:
            rows.append(["no profile (counts for no criterion)", ", ".join(
                "`%s`" % cell(r) for r in sorted({str(u.get("run_id")) for u in none})), "",
                "%d units" % len(none)])
        return ["**Result per precondition profile** (the latest result of each unit among the runs "
                "with that profile):", ""] + table(["Precondition", "Runs", "Result", "Units"], rows) + [""]

    ## @brief Statement about the verdicts, for the index
    # @return the lines
    def verdict_statement(self):
        if self.combined:
            return ["Each unit shows the verdict of its final execution in its run. Where several "
                    "combined runs executed a unit, the latest result decides per precondition "
                    "profile: results of different builds and setups are never weighed against "
                    "each other.", ""]
        if self.internal:
            return ["Each unit shows the verdict of its deciding attempt, the attempt with the "
                    "highest order, and lists every attempt of the run.", ""]
        return ["Each verdict is the result of the final execution of the test in run `%s`." %
                self.merged.get("run_id"), ""]

    ## @brief The provenance section of the index
    #
    # A table of what all testsuite invocations share, then one row per group
    # of invocations that ran with the same cluster state and sources, so a
    # run on many clusters (a fleet run) or a combination of runs shows each
    # build and setup.
    # @return the lines
    def provenance(self):
        invocations = self.merged.get("invocations", [])
        lines = ["## Provenance", ""]
        if not invocations:
            return lines + ["No invocation recorded.", ""]
        # a module test's invocation knows only its host and binary, so the
        # table describes the testsuite invocations when there are any
        own = [i for i in invocations if i.get("producer") != "module_test"] or invocations
        provs = [i.get("provenance") or {} for i in own]
        differs = "differs, see the invocation groups"

        ## @brief The value all provenances share
        # @param get function provenance -> text
        # @return the text, or what stands for different values
        def common(get):
            values = {get(p) for p in provs}
            return values.pop() if len(values) == 1 else differs

        rows = [["Product", cell(common(lambda p: ("%s %s" % (p.get("product", ""),
                                                              p.get("product_version", ""))).strip()))],
                # build_type: the build information of CS-3664; type: the older field
                ["Build", cell(common(lambda p: build_text(p.get("build"), p.get("build_note"))
                                      if p.get("build") or p.get("build_note") else ""))],
                ["Spooling", cell(common(lambda p: spooling_text(p.get("setup"))))],
                ["Product root", cell(common(lambda p: p.get("product_root") or ""))],
                ["Testsuite host", cell(common(lambda p: p.get("ts_host") or ""))],
                ["Qmaster host", cell(common(lambda p: (p.get("cluster") or {}).get("qmaster_host") or ""))],
                ["Execution hosts", cell(common(lambda p: ", ".join((p.get("cluster") or {}).get("execd_hosts")
                                                                    or [])))]]
        rows = [row for row in rows if row[1].strip()]
        if common(lambda p: json.dumps(p.get("sources"), sort_keys=True)) != differs:
            for source in provs[0].get("sources") or []:
                rows.append(["Source `%s`" % cell(source.get("repo")),
                             "`%s`%s" % (cell(source.get("commit")),
                                         " (uncommitted changes)" if source.get("dirty") else "")])
        else:
            rows.append(["Sources", differs])
        if self.catalog:
            src = self.catalog.get("source") or {}
            rows.append(["Specification", cell("%s, version %s" % (src.get("title", ""),
                                                                  src.get("version", "")))])
        lines += table(["", ""], rows) + [""]
        lines += self.invocation_groups(invocations)
        if self.internal:
            rows = []
            for i in invocations:
                ref = self.environment.cluster_of(i.get("invocation_id"))
                rows.append([cell(i.get("invocation_id")), cell(i.get("attempt")),
                             cell(i.get("attempt_label")), cell(i.get("start")),
                             cell((i.get("provenance") or {}).get("ts_host")),
                             self.cluster_link(ref, "") if ref else ""])
            lines += ["### Invocations", ""] + table(
                ["Invocation", "Attempt", "Label", "Start", "Host", "Cluster"], rows) + [""]
        return lines

    ## @brief The invocations grouped by run, cluster state and sources
    # @param invocations the invocations of the result
    # @return the lines
    def invocation_groups(self, invocations):
        groups = {}
        for invocation in invocations:
            prov = invocation.get("provenance") or {}
            module_test = invocation.get("producer") == "module_test"
            ref = self.environment.cluster_of(invocation.get("invocation_id"))
            key = (str(invocation.get("run_id", self.merged.get("run_id"))), module_test, ref,
                   json.dumps(prov.get("sources"), sort_keys=True))
            group = groups.setdefault(key, {"invocations": [], "labels": [], "hosts": []})
            group["invocations"].append(invocation)
            if invocation.get("attempt_label") not in group["labels"]:
                group["labels"].append(invocation.get("attempt_label"))
            if prov.get("ts_host") and prov["ts_host"] not in group["hosts"]:
                group["hosts"].append(prov["ts_host"])
        rows = []
        for (run, module_test, ref, _), group in groups.items():
            prov = group["invocations"][0].get("provenance") or {}
            if module_test:
                where = "module tests on %s" % cell(", ".join(group["hosts"]))
                build = spooling = sources = ""
            else:
                where = self.cluster_link(ref, "") if ref else "not recorded"
                build = cell(build_text(prov.get("build"), prov.get("build_note"))
                             if prov.get("build") or prov.get("build_note") else "")
                state = self.environment.clusters[ref[0]][ref[1]]["state"] if ref else {}
                spooling = cell(spooling_text(state.get("setup")))
                sources = sources_text(prov.get("sources"))
            row = ["`%s`" % cell(run)] if self.combined else []
            rows.append(row + [where, cell(len(group["invocations"])),
                               cell(", ".join(str(l) for l in group["labels"])),
                               build, spooling, sources])
        header = (["Run"] if self.combined else []) + ["Cluster", "Invocations", "Labels", "Build",
                                                       "Spooling", "Sources"]
        return ["### Invocation groups", "",
                "The invocations by the cluster state and sources they ran with; the cluster "
                "pages show the hosts, the build options and the setup.", ""] + \
            table(header, rows) + [""]

    ## @brief The verdicts present in a run, in index order
    # @param counts dict verdict -> number of units
    # @return the verdicts, the known ones in VERDICT_ORDER, unknown ones after
    def verdict_order(self, counts):
        known = [v for v in VERDICT_ORDER if v in counts]
        return known + sorted(v for v in counts if v not in VERDICT_ORDER)

    ## @brief The internal list of units that passed only on retry
    # @param units the merged units
    # @return the lines
    def attention(self, units):
        attention = [u for u in units if u.get("attention")]
        lines = ["### Attention: passed only on retry after an assertion-like failure", ""]
        if not attention:
            return lines + ["None.", ""]
        lines += ["Analyse each before a handover: explain it as a test problem or file "
                  "it as a product defect.", ""]
        for unit in attention:
            first = next((a for a in unit.get("attempts", [])
                          if a.get("class") == "assertion"), {})
            message = next((e.get("message") for e in first.get("errors", [])), "")
            lines.append("- [%s level %s](units/%s): attempt %s (%s): %s" % (
                check_name(unit["check"]), unit["level"], self.unit_file(unit),
                first.get("attempt"), first.get("attempt_label"), cell(summary(message))))
        return lines + [""]

    ## @brief What made a unit fail, for the index
    # @param unit the merged unit
    # @return the first error of the deciding attempt, or what stands for none
    def first_error(self, unit):
        attempts = unit.get("attempts") or []
        if attempts:
            message = next((e.get("message") for e in attempts[-1].get("errors", [])
                            if e.get("message")), "")
            if message:
                return cell(summary(message, 120))
        if unit.get("verdict") == "not_run":
            return "selected, never started"
        if unit.get("verdict") == "interrupted":
            return "started, did not finish"
        return ""

    ## @brief The area of a unit: the first directory of its check path
    # @param unit the merged unit
    # @return the area; the units of module test programs, named after the
    #         program, share one
    def area(self, unit):
        name = check_name(unit["check"])
        return name.split("/")[0] if "/" in name else "module test programs"

    ## @brief The table of some units of one verdict
    #
    # The test-case column is left out when no unit of the table names a test
    # case. Stubs get the reason their functions gave.
    # @param units the units, all of one verdict
    # @param failing True for a verdict in FAILING, which gets the error columns
    # @return the lines
    def unit_table(self, units, failing):
        header = ["Check", "Level"] + (["Run"] if self.multi_run else [])
        stubs = bool(units) and units[0].get("verdict") == "not_implemented"
        if failing:
            header += ["Attempts", "Error"] if self.internal else ["Error"]
        elif stubs:
            header.append("Missing")
        rows = []
        for unit in units:
            ids = sorted({c.get("id") for f in unit.get("functions", [])
                          for c in f.get("test_cases") or []})
            links = ", ".join(self.case_link(i).replace("../", "") for i in ids)
            row = ["[%s](units/%s)" % (cell(check_name(unit["check"])), self.unit_file(unit)),
                   cell(unit["level"])]
            if self.multi_run:
                row.append("`%s`" % cell(unit.get("run_id")))
            if failing:
                if self.internal:
                    row.append(", ".join("%s %s" % (a.get("attempt_label"), a.get("verdict"))
                                         for a in unit.get("attempts") or []) or "none")
                row.append(self.first_error(unit))
            elif stubs:
                reasons = sorted({f.get("reason") for f in unit.get("functions", [])
                                  if f.get("reason")})
                row.append(cell(summary("; ".join(reasons), 120)))
            row.append(links)
            rows.append(row)
        # a run without test IDs gets no column that is empty in every row
        if any(row[-1] for row in rows):
            header.append("Test cases")
        else:
            rows = [row[:-1] for row in rows]
        return table(header, rows) + [""]

    ## @brief The units of the run, grouped by verdict, the critical ones first
    #
    # A group with more than GROUP_SPLIT units is split by area. The internal
    # audience gets the units that passed only on retry after the failing
    # groups, before the groups that passed or did not apply.
    # @param units the merged units
    # @return the lines
    def unit_groups(self, units):
        lines = ["## Units", ""]
        groups = {}
        for unit in units:
            groups.setdefault(unit.get("verdict"), []).append(unit)
        if not groups:
            lines += ["None.", ""]
        order = self.verdict_order(groups)
        for verdict in order:
            if self.internal and verdict not in FAILING:
                if verdict == next(v for v in order if v not in FAILING):
                    lines += self.attention(units)
            group = groups[verdict]
            failing = verdict in FAILING
            lines += ["### %s (%d)" % (VERDICT_HEADING.get(verdict, verdict), len(group)), ""]
            if len(group) <= GROUP_SPLIT:
                lines += self.unit_table(group, failing)
                continue
            areas = {}
            for unit in group:
                areas.setdefault(self.area(unit), []).append(unit)
            for area in sorted(areas):
                lines += ["#### %s (%d)" % (area, len(areas[area])), ""]
                lines += self.unit_table(areas[area], failing)
        if self.internal and all(v in FAILING for v in order):
            lines += self.attention(units)
        return lines

    ## @brief The index page
    # @return the page text
    def index(self):
        # in a combined result of several runs, the latest result of each unit
        units = [u for u in self.merged.get("units", []) if id(u) in self.latest]
        lines = self.page_head("%s %s" % ("Combined test report" if self.combined else "Test report",
                                          self.merged.get("run_id")), True)
        lines += self.verdict_statement()
        lines += self.combined_lines()
        counts = {}
        for unit in units:
            counts[unit.get("verdict")] = counts.get(unit.get("verdict"), 0) + 1
        counted = ", ".join("%d %s" % (counts[v], v) for v in self.verdict_order(counts)) \
            or "no units"
        result = {"passed": "passed", "failed": "failed",
                  "open": "open, tests not implemented yet"}[self.run_verdict()]
        if not self.combined:
            lines += ["**Result:** %s (%s)" % (result, counted), ""]
        else:
            lines += self.profile_results()
        if self.catalog:
            lines += ["## Milestones", ""]
            rows = []
            for milestone in self.catalog.get("milestones", []):
                criteria = self.milestone_criteria(milestone["id"])
                verdicts = [self.criterion_verdict(c) for c in criteria]
                rows.append(["[%s](milestones/%s.md)" % (milestone["id"], milestone["id"]),
                             cell(milestone.get("title")), cell(milestone.get("date")),
                             ", ".join("%d %s" % (verdicts.count(v), CRITERION_TEXT[v])
                                       for v in CRITERION_TEXT if v in verdicts)])
            lines += table(["Milestone", "Title", "Date", "Acceptance criteria"], rows) + [""]
        lines += self.unit_groups(units)
        earlier = [u for u in self.merged.get("units", []) if id(u) not in self.latest]
        if earlier:
            lines += ["## Superseded results", "",
                      "Results of units that a later run of the same precondition profile "
                      "executed again; they decide no criterion.", ""]
            rows = [["[%s](units/%s)" % (cell(check_name(u["check"])), self.unit_file(u)),
                     cell(u["level"]), "`%s`" % cell(u.get("run_id")), cell(u.get("verdict"))]
                    for u in earlier]
            lines += table(["Check", "Level", "Run", "Verdict"], rows) + [""]
        if not self.catalog and self.executions:
            lines += ["## Test cases", ""]
            rows = []
            for case_id in sorted(self.executions):
                where = ", ".join("[%s](units/%s) `%s`" % (cell(check_name(e.unit["check"])),
                                                         self.unit_file(e.unit), e.function.get("function"))
                                  for e in self.executions[case_id])
                rows.append([cell(case_id), CASE_TEXT[self.case_verdict(case_id)], where])
            lines += table(["Test case", "Verdict", "Executed by"], rows) + [""]
        if self.catalog:
            outside = [c for c in self.catalog.get("test_cases", [])
                       if c.get("owner") in ("site", "later")]
            if outside:
                lines += ["## Test cases outside the testsuite", ""]
                rows = [[self.case_link(c["id"]).replace("../", ""), cell(c.get("title")),
                         CASE_TEXT[c["owner"]]] for c in outside]
                lines += table(["Test case", "Title", "Reason"], rows) + [""]
        lines += self.provenance()
        if self.internal:
            warnings = list(self.merged.get("warnings", [])) + self.warnings
            lines += ["## Warnings", ""] + (["- %s" % cell(w) for w in warnings] or ["None."]) + [""]
        return "\n".join(lines)

    ## @brief The page of one unit
    # @param unit the merged unit
    # @return the page text
    def unit_page(self, unit):
        name = check_name(unit["check"])
        lines = self.page_head("%s, level %s" % (name, unit["level"]))
        rows = [["Verdict", "**%s**" % unit.get("verdict")]]
        if unit.get("description"):
            rows.append(["Description", cell(unit["description"])])
        if unit.get("categories"):
            rows.append(["Categories", cell(", ".join(unit["categories"]))])
        if self.combined:
            rows.append(["Run", "`%s`" % cell(unit.get("run_id"))])
        where = self.ran_on(unit)
        if where:
            rows.append(["Ran on", where])
        own_setup = (deciding_attempt(unit) or {}).get("setup")
        if own_setup is not None:
            rows.append(["Setup", "set by the check: %s" % cell(spooling_text(own_setup) or "see the cluster")])
        if self.combined:
            rows.append(["Precondition profile", self.profile_text(unit.get("profile"))])
        if self.internal:
            rows.append(["Check path", "`%s`" % cell(unit["check"])])
            deciding = unit.get("deciding") or {}
            if deciding:
                rows.append(["Deciding attempt", cell("%s (%s)" % (deciding.get("attempt"),
                                                                    deciding.get("invocation_id")))])
        lines += table(["", ""], rows) + [""]
        lines += self.standing_lines(unit)
        lines += self.hardware_lines(unit)
        if unit.get("verdict") == "not_run":
            lines += ["The unit was selected but never started.", ""]
        functions = unit.get("functions", [])
        if functions:
            rows = []
            for function in functions:
                ids = ", ".join("%s (%s)" % (self.case_link(c.get("id")), c.get("relation", "covers"))
                                for c in function.get("test_cases") or [])
                verdict = cell(function.get("verdict"))
                if function.get("reason"):
                    verdict += ": %s" % cell(function.get("reason"))
                rows.append(["`%s`" % cell(function.get("function")), verdict,
                             duration_text(function.get("duration")), ids])
            lines += ["## Functions", ""] + table(["Function", "Verdict", "Duration", "Test cases"],
                                                  rows) + [""]
        checks = [e for e in unit.get("events") or [] if e.get("type") == "assertion"]
        if checks:
            rows = [[function_label(e.get("function")), "T%02d" % e.get("id", 0), cell(e.get("label")),
                     cell(e.get("result"))] for e in checks]
            lines += ["## Checks", ""] + table(["Scenario", "Check", "Asserts", "Result"], rows) + [""]
        if self.internal and unit.get("attempts"):
            lines += ["## Attempts", ""]
            rows = []
            for attempt in unit["attempts"]:
                errors = "<br>".join(cell("%s: %s" % (e.get("function"), summary(e.get("message"))))
                                     for e in attempt.get("errors", []))
                rows.append([cell(attempt.get("attempt")), cell(attempt.get("attempt_label")),
                             cell(attempt.get("verdict")), cell(attempt.get("class")), errors])
            lines += table(["Attempt", "Label", "Verdict", "Class", "Errors"], rows) + [""]
        trace = self.trace(unit)
        if unit.get("verdict") in FAILING:
            errors = [e for e in unit.get("events") or [] if e.get("type") == "error"
                      and e.get("level") != "CONFIG"]
            if errors:
                lines += ["## Errors", ""]
                lines += ["- %s: %s" % (function_label(e.get("function")), cell(summary(e.get("message"))))
                          for e in errors] + [""]
        if trace.sections:
            lines += ["## Trace", ""]
            shown = set()
            for key, items in trace.sections:
                text = self.text.lines(items)
                if not text:
                    continue
                shown.add(key)
                result = trace.results.get(key)
                lines += ["### %s%s" % (Trace.title(key), " (%s)" % result if result else ""), ""]
                lines += fence(text) + [""]
            if "Cleanup checks" in trace.results and "Cleanup checks" not in shown:
                lines += ["Cleanup checks: %s" % trace.results["Cleanup checks"], ""]
        return "\n".join(lines)

    ## @brief The page of one test case
    # @param case the catalog case
    # @return the page text
    def case_page(self, case):
        verdict = self.case_verdict(case["id"])
        lines = self.page_head("%s — %s" % (case["id"], case.get("title", "")))
        criteria = ", ".join("[%s](../milestones/%s.md#%s)" % (c, c.split("-")[0], c.lower())
                             for c in case.get("criteria") or []) or "none"
        additional = case.get("source") == "additional"
        # an additional scenario decides acceptance only through a criterion of
        # our own milestone, the preparation (M0)
        if additional and not case.get("criteria"):
            criteria = "none, an additional test scenario"
        rows = [["Verdict", "**%s**" % CASE_TEXT[verdict]],
                ["Section", cell("%s (%s)" % (case.get("section", ""), case.get("plan_section", "")))
                 if case.get("plan_section") else cell(case.get("section"))],
                ["Phase", cell(case.get("phase"))],
                ["Milestone", cell(case.get("milestone_text") or case.get("milestone"))],
                ["See", cell(case.get("see"))],
                ["Acceptance criteria", criteria]]
        preconditions = []
        for criterion_id in case.get("criteria") or []:
            text = self.criteria.get(criterion_id, {}).get("preconditions")
            if text and text not in preconditions:
                preconditions.append(text)
        if preconditions:
            rows.append(["Preconditions", cell("; ".join(preconditions))])
        lines += table(["", ""], rows) + [""]
        source = self.catalog.get("source") or {}
        origin = "From %s, version %s." % (source.get("title", "the specification"),
                                           source.get("version", "?"))
        if additional:
            origin = ("From the additional test scenarios of %s, version %s: verified by the "
                      "testsuite, not part of the agreed test plan and no acceptance "
                      "criterion of it." % (source.get("title", "the specification"),
                                            source.get("version", "?")))
            if case.get("criteria"):
                origin += " A criterion of a milestone outside the agreed plan maps it."
        lines += ["## Specification", "", origin, "",
                  "**Verifies:** %s" % case.get("verifies", ""), ""]
        lines += ["%d. %s" % (n, step) for n, step in enumerate(case.get("steps") or [], 1)] + [""]
        lines += ["**Pass:** %s" % case.get("pass", ""), ""]
        for note in case.get("notes") or []:
            lines += ["**Note:** %s" % note, ""]
        executions = self.executions.get(case["id"], [])
        lines += ["## Executed by", ""]
        if not executions:
            lines += ["No test of this run names this case.", ""]
            return "\n".join(lines)
        rows = []
        for e in executions:
            row = ["[%s](../units/%s)" % (cell(check_name(e.unit["check"])), self.unit_file(e.unit)),
                   cell(e.unit["level"])]
            if self.combined:
                row.append("`%s`" % cell(e.unit.get("run_id")))
            ref = self.environment.unit_cluster(e.unit)
            row += ["`%s`" % cell(e.function.get("function")), e.relation,
                    CASE_TEXT[e.verdict] + (": %s" % cell(e.function.get("reason"))
                                            if e.verdict == "not_implemented" and e.function.get("reason")
                                            else ""),
                    self.cluster_link(ref) if ref else ""]
            if self.combined:
                key = (e.unit.get("run_id"), e.unit.get("check"), e.unit.get("level"))
                row.append("yes" if key in self.case_refs.get(case["id"], set()) else "no")
            rows.append(row)
        header = ["Check", "Level"] + (["Run"] if self.combined else []) + \
            ["Function", "Relation", "Verdict", "Cluster"] + (["Evidence"] if self.combined else [])
        lines += table(header, rows) + [""]
        if self.combined:
            lines += ["*Evidence* says whether the execution decides the verdict: it ran in a run "
                      "whose precondition profile matches the criteria of the case, and it is the "
                      "latest such result of its unit.", ""]
        if any(e.relation == "prepares" for e in executions):
            lines += ["A function that *prepares* the case verifies a precondition only and does "
                      "not decide the verdict.", ""]
        for execution in executions:
            text = self.text.lines(self.trace(execution.unit).function_items(
                execution.function.get("function")))
            lines += ["### `%s` in %s, level %s%s" % (execution.function.get("function"),
                                                     check_name(execution.unit["check"]),
                                                     execution.unit["level"],
                                                     ", run `%s`" % execution.unit.get("run_id")
                                                     if self.combined else ""), ""]
            lines += (fence(text) if text else ["No commands recorded."]) + [""]
            if execution.unit.get("verdict") in FAILING and execution.function.get("verdict") == "passed":
                lines += ["The function passed, but the unit is %s; see its page for the setup "
                          "and cleanup." % execution.unit["verdict"], ""]
        return "\n".join(lines)

    ## @brief The rows of a case table
    #
    # In a combined result the cases of a criterion show the verdict and the
    # functions of the evidence selected for that criterion.
    # @param ids the test IDs
    # @param criterion the criterion the table belongs to, or None
    # @return the rows
    def case_rows(self, ids, criterion=None):
        rows = []
        entry = (self.evidence.get(criterion.get("id")) or {}).get("cases") or {} \
            if self.combined and criterion else None
        for case_id in ids:
            case = self.cases.get(case_id, {})
            executions = self.executions.get(case_id, [])
            verdict = self.case_verdict(case_id)
            if entry is not None:
                refs = {tuple(r) for r in (entry.get(case_id) or {}).get("units") or []}
                executions = [e for e in executions
                              if (e.unit.get("run_id"), e.unit.get("check"), e.unit.get("level")) in refs]
                verdict = (entry.get(case_id) or {}).get("verdict", "not_covered")
            checks = ", ".join(sorted({"`%s`%s" % (e.function.get("function"),
                                                   "" if e.relation == "covers" else " (prepares)")
                                       for e in executions}))
            rows.append([self.case_link(case_id), cell(case.get("title")),
                         CASE_TEXT.get(verdict, verdict), checks])
        return rows

    ## @brief The page of one milestone
    # @param milestone the catalog milestone
    # @return the page text
    def milestone_page(self, milestone):
        mid = milestone["id"]
        lines = self.page_head("Milestone %s — %s" % (mid, milestone.get("title", "")))
        if self.combined:
            lines += ["Combined result `%s`, due %s." % (self.merged.get("run_id"),
                                                         milestone.get("date", "?")), ""]
        else:
            lines += ["Run `%s`, due %s." % (self.merged.get("run_id"), milestone.get("date", "?")), ""]
        criteria = self.milestone_criteria(mid)
        split = self.split_criteria(criteria)
        # the preconditions get a column only where the specification names them
        with_preconditions = any(c.get("preconditions") for c in criteria)
        rows = []
        for criterion in criteria:
            parent = criterion_parent(criterion)
            if parent and split[parent][0] is criterion:
                # the split criterion itself, ahead of its first part
                row = ["[%s](#%s)" % (parent, parent.lower()),
                       "split by preconditions into %s" %
                       ", ".join("[%s](#%s)" % (c["id"], c["id"].lower()) for c in split[parent])]
                if with_preconditions:
                    row.append("")
                rows.append(row + ["", "**%s**" % CRITERION_TEXT[self.combined_verdict(split[parent])]])
            if criterion.get("mapping") == "test_ids":
                mapped = ", ".join(self.case_link(i) for i in criterion.get("test_ids") or []) \
                    or cell(criterion.get("mapped_by", ""))
            else:
                mapped = {"run": "the whole run", "manual": "manual"}.get(criterion.get("mapping"), "")
            row = ["[%s](#%s)" % (criterion["id"], criterion["id"].lower()), cell(criterion.get("criterion"))]
            if with_preconditions:
                row.append(cell(criterion.get("preconditions", "")))
            rows.append(row + [mapped, "**%s**" % CRITERION_TEXT[self.criterion_verdict(criterion)]])
        lines += ["## Acceptance criteria", ""]
        header = ["AC", "Criterion"] + (["Preconditions"] if with_preconditions else []) + \
            ["Test cases", "Verdict"]
        lines += table(header, rows) + [""]
        lines += ["An acceptance criterion passes when every mapped test case passed; a failed "
                  "or not run case fails it. It is open when a mapped case was not decided by "
                  "this run or its test is not implemented yet.", ""]
        if split:
            lines += ["A criterion whose test cases need different preconditions is split into "
                      "parts with a running number; it is met when all of its parts are.", ""]
        for criterion in criteria:
            parent = criterion_parent(criterion)
            if parent and split[parent][0] is criterion:
                lines += ["## %s" % parent, "",
                          "Split by the preconditions of its test cases into %s; met when all "
                          "parts are." % ", ".join("[%s](#%s)" % (c["id"], c["id"].lower())
                                                   for c in split[parent]), "",
                          "Verdict: **%s**" % CRITERION_TEXT[self.combined_verdict(split[parent])], ""]
            verdict = self.criterion_verdict(criterion)
            lines += ["## %s" % criterion["id"], "", "**%s**" % criterion.get("criterion", ""), ""]
            if parent:
                lines += ["Part of [%s](#%s)." % (parent, parent.lower()), ""]
            if criterion.get("focus"):
                lines += ["Focus: %s" % criterion["focus"], ""]
            if criterion.get("preconditions"):
                lines += ["Preconditions: %s" % criterion["preconditions"], ""]
            lines += ["Verdict: **%s**" % CRITERION_TEXT[verdict], ""]
            reason = self.open_reason(criterion) if verdict == "open" else ""
            if reason:
                lines += ["Open: %s." % reason, ""]
            if self.combined and criterion.get("mapping") == "run":
                lines += ["Decided by the overall result of the units a complete run of the line "
                          "(*full*) with a matching profile executed, each with its latest result "
                          "among all runs whose profile matches its preconditions.", ""]
            elif criterion.get("mapping") == "run":
                lines += ["Decided by the overall result of the run: %s." % self.run_verdict(), ""]
            elif self.combined and criterion.get("mapping") == "manual":
                lines += ["Verified by the customer; the verdict comes from the manual evidence "
                          "file.", ""]
            elif criterion.get("mapping") == "manual":
                lines += ["Verified by the customer; the testsuite gives no verdict.", ""]
            elif criterion.get("test_ids"):
                lines += table(["Test case", "Title", "Verdict", "Functions"],
                               self.case_rows(criterion["test_ids"], criterion)) + [""]
            evidence = self.evidence_table(self.evidence_units(criterion))
            if evidence:
                lines += ["Evidence:", ""] + evidence
            lines += self.manual_lines(criterion)
        unmapped = [i for i in self.catalog.get("unmapped", [])
                    if self.cases.get(i, {}).get("milestone") == mid]
        # our own scenarios are listed apart: they are no part of the agreed plan
        additional = [i for i in unmapped if self.cases[i].get("source") == "additional"]
        unmapped = [i for i in unmapped if i not in additional]
        if unmapped:
            lines += ["## Verified, not acceptance-relevant", "",
                      "Test cases of this milestone that no acceptance criterion maps.", ""]
            lines += table(["Test case", "Title", "Verdict", "Functions"],
                           self.case_rows(unmapped)) + [""]
        if additional:
            lines += ["## Additional test scenarios", "",
                      "Scenarios the testsuite verifies beyond the agreed test plan: the objects "
                      "and mechanisms the acceptance test cases rely on. They are no acceptance "
                      "criteria and do not enter the verdicts above.", ""]
            lines += table(["Test case", "Title", "Verdict", "Functions"],
                           self.case_rows(additional)) + [""]
        return "\n".join(lines)

    ## @brief The guide: how to read the pages, verdicts and traces
    # @return the page text
    def guide(self):
        lines = self.page_head("How to read this report", True)
        # no link from the guide to itself
        lines = lines[:2] + lines[4:]
        lines += ["This report was generated from the records the testsuite writes while it "
                  "runs. It shows what was executed, on which hosts and as which users, and "
                  "what came out.", ""]
        lines += ["## Pages", ""]
        rows = [["[index.md](index.md)", "The run: overall result, milestones, all executed "
                 "tests (units) grouped by verdict with the failing ones first, provenance of "
                 "the software tested."],
                ["`units/`", "One page per unit: one testsuite check at one run level. It lists "
                 "the check functions, their verdicts and the commands they ran."]]
        if self.catalog:
            rows += [["`cases/`", "One page per test case of the specification: the specified "
                      "steps and pass criterion, the verdict, and the commands of the check "
                      "functions that execute it."],
                     ["`milestones/`", "One page per milestone: its acceptance criteria with "
                      "their verdicts, then the test cases grouped by criterion."]]
        if self.environment.clusters:
            rows.append(["`environment/`", "One page per cluster and per host the tests ran on: "
                         "the hosts with their roles, cores, memory, architecture and operating "
                         "system, the build with its options, the spooling and the spool "
                         "directories. Copied from what the testsuite recorded when the tests ran; "
                         "a cluster or host that changed between runs has one page per state. "
                         "Every unit page names the cluster and hosts it ran on."])
        if self.combined:
            rows.append(["`manual/`", "The manual evidence files of criteria verified by the "
                         "customer, and templates to fill in (`manual/templates/`)."])
        lines += table(["Page", "Content"], rows) + [""]
        if self.combined:
            lines += ["## Combined report", "",
                      "This report combines several test runs of one product source state: the "
                      "commits of the product repositories are the same in every run combined, "
                      "and none had uncommitted changes. A run of another state is rejected and "
                      "listed with the reason on the start page; it never counts.", "",
                      "Each run has a *precondition profile*, derived from the build and the "
                      "setup it recorded. An acceptance criterion counts only results of runs "
                      "whose profile provides its preconditions; per unit the latest of those "
                      "results counts, so an older pass cannot hide a newer failure. A criterion "
                      "without such a result stays open. A criterion mapped to the whole run is "
                      "decided only by complete runs of the line with a matching profile. A "
                      "criterion verified by the customer takes its verdict from the manual "
                      "evidence file. A unit page says for which profile its result is the "
                      "latest and which criteria it is evidence for.", ""]
            terms = self.merged.get("profile_terms") or []
            if terms:
                lines += table(["Precondition", "Provided by"],
                               [[cell(t.get("term")), cell(t.get("rule"))] for t in terms]) + [""]
        lines += ["## Units and check functions", "",
                  "A *check* is one testsuite test. It runs at one or more *levels* (variants); "
                  "a check at one level is a *unit*. A unit runs a setup, then its *check "
                  "functions* one after another, then a cleanup, and finally the testsuite "
                  "verifies that the cluster was left as it was found (*cleanup checks*).", ""]
        rows = [["passed", "Every check function passed and the cleanup checks found nothing."],
                ["failed", "A check function, the setup or the cleanup reported an error."],
                ["cleanup_failed", "The functions passed, but the cleanup checks found something "
                 "left behind, e.g. a job still in the cluster."],
                ["not_implemented", "The unit is a placeholder for tests not written yet: "
                 "every check function names the test cases it will execute and what is still "
                 "missing. It shows the progress against the specification."],
                ["skipped", "The setup found that the unit does not apply to this cluster."],
                ["unsupported", "The environment cannot run the unit, e.g. a missing host type."],
                ["interrupted", "The unit started but did not finish."],
                ["not_run", "The unit was selected but never started."]]
        lines += ["Unit verdicts:", ""] + table(["Verdict", "Meaning"], rows) + [""]
        lines += ["Function verdicts are `passed`, `failed`, `unsupported`, `not_implemented` (a "
                  "placeholder, with what is missing), `tcl_error` (an error in the test code "
                  "itself), `not_run` (an earlier function stopped the unit) and `interrupted`.",
                  ""]
        lines += ["## Module tests", "",
                  "A *module test* is a test program of the product's source tree that tests "
                  "one component directly, without a cluster. The testsuite runs it from a "
                  "check (`module_test_generic`), and the program reports itself as a unit of "
                  "its own, named after the program. Its *scenarios* take the place of check "
                  "functions, and each scenario runs numbered *checks* (`T01`, `T02`, ...), "
                  "listed with their result on the unit page. A check that the program runs "
                  "but its scenario does not declare, or a declared check that never runs, is "
                  "reported as an error of origin `drift`: the description of the scenario no "
                  "longer matches the code.", ""]
        if self.catalog:
            lines += ["## Test cases", "",
                      "A check function names the test cases it executes, each with a "
                      "*relation*:", ""]
            rows = [["covers", "The function performs the test case and checks its pass "
                     "criterion. Its result decides the case."],
                    ["prepares", "The function verifies only a precondition of the test case "
                     "(for example that an object can be created that the case then uses). "
                     "It is listed for reference and does not decide the case."]]
            lines += table(["Relation", "Meaning"], rows) + [""]
            rows = [[CASE_TEXT["passed"], "Every function that covers the case passed, and its "
                     "unit did not fail as a whole."],
                    [CASE_TEXT["failed"], "A covering function failed, or its unit failed as a "
                     "whole (setup, cleanup or cleanup checks). A failure of another function in "
                     "the same unit does not fail the case."],
                    [CASE_TEXT["not_run"], "A covering function did not run."],
                    [CASE_TEXT["unsupported"] + ", " + CASE_TEXT["skipped"],
                     "The covering function or its unit could not run in this environment."],
                    [CASE_TEXT["not_implemented"], "The covering function is a placeholder: "
                     "the test of the case is not written yet."],
                    [CASE_TEXT["prepared_only"], "Only functions that prepare the case ran; "
                     "the case itself was not executed."],
                    [CASE_TEXT["not_covered"], "No test of this run executes the case."],
                    [CASE_TEXT["site"], "The case verifies a control the site operates, not "
                     "the product."],
                    [CASE_TEXT["later"], "The case belongs to a later phase than the one "
                     "delivered."]]
            lines += ["Test-case verdicts:", ""] + table(["Verdict", "Meaning"], rows) + [""]
            lines += ["## Acceptance criteria", ""]
            rows = [["passed", "Every test case mapped to the criterion passed."],
                    ["failed", "A mapped test case failed or did not run."],
                    ["open", "Not decided by this run: a mapped test case was not executed or "
                     "is not implemented yet, or the criterion has no test cases mapped yet."],
                    [CRITERION_TEXT["manual"], "The criterion is verified by the customer; the "
                     "testsuite gives no verdict."]]
            lines += table(["Verdict", "Meaning"], rows) + [""]
            lines += ["A criterion mapped to *the whole run* passes when no unit of the run "
                      "failed, did not finish or did not run, and stays open while a unit is "
                      "not implemented yet.", ""]
            vocabulary = self.catalog.get("preconditions") or []
            if vocabulary:
                lines += ["Each criterion names the preconditions a test run must provide to "
                          "decide it; a run without them leaves the criterion open. A criterion "
                          "whose test cases need different preconditions is split into parts "
                          "with a running number (`M1-AC-04-1`, `M1-AC-04-2`, ...); it is met "
                          "when all of its parts are.", ""]
                lines += table(["Preconditions", "Meaning"],
                               [[cell(v.get("term")), cell(v.get("meaning"))] for v in vocabulary]) + [""]
        lines += ["## Traces", "",
                  "Each unit page shows the commands in the order they started, split into the "
                  "setup, one section per check function, the cleanup and the cleanup checks. "
                  "The heading of a section shows its result.", ""]
        rows = [["`22:09:34 user@host$ qsub ...`", "A command, its start time, the user it ran "
                 "as and the host it ran on. `#` instead of `$` means it ran as root; a trailing "
                 "`&` that it ran in the background."],
                ["`exit status 1`", "The command's exit status, shown when it is not 0. A test "
                 "often expects a non-zero status, e.g. when it verifies that a request is "
                 "refused; the verdict says whether the result was the expected one."],
                ["`\\| text`", "An excerpt of the command's output (at most 4 KiB, beginning and "
                 "end)."],
                ["`(interactive session)`", "A session the test drives itself, e.g. `qrsh`; it "
                 "has no exit status of its own."],
                ["`wait_for_jobstart: job 12 running: met after 6 s (timeout 60 s)`",
                 "The test waited for a condition, repeating the commands listed below the line "
                 "until it held or the timeout passed."],
                ["`shutdown_qmaster: stop qmaster on host-0012: ok after 4 s (9 commands)`",
                 "The test carried out one action through a testsuite helper, e.g. stopping or "
                 "starting a daemon. The commands the helper needs for it (pid files, process "
                 "lists, the stop command) are summarised in this line."],
                ["`(repeated 3x over 2 s)`", "The same command ran several times in a row."],
                ["`!! SEVERE (assertion): ...`", "An error the test raised: its level, where it "
                 "came from (`assertion`, a timeout, a connection problem, a cleanup check) and "
                 "the message."]]
        lines += table(["Line", "Meaning"], rows) + [""]
        if self.internal:
            lines += ["## Internal report", "",
                      "The internal report additionally shows every attempt of a unit with the "
                      "class of its failure (`assertion`, `infrastructure`, `load`), lists the "
                      "units that passed only on retry after an assertion-like failure first, "
                      "and shows the commands the testsuite framework ran around the test "
                      "(`[framework]`) and to explain a failure (`[diagnostic]`), with every "
                      "iteration of a wait and the full command paths.", ""]
        else:
            lines += ["The commands the testsuite framework itself runs around a test (log "
                      "mails, result markers, lookups of message texts) are not shown. Each "
                      "verdict is the result of the final execution of the test in this run.", ""]
        return "\n".join(lines)

    ## @brief All pages of the report
    # @return a dict of relative path -> page text
    def pages(self):
        pages = {"index.md": self.index(), "guide.md": self.guide()}
        for unit in self.merged.get("units", []):
            pages["units/" + self.unit_file(unit)] = self.unit_page(unit)
        if self.catalog:
            for case in self.catalog.get("test_cases", []):
                pages["cases/%s.md" % case["id"]] = self.case_page(case)
            for milestone in self.catalog.get("milestones", []):
                pages["milestones/%s.md" % milestone["id"]] = self.milestone_page(milestone)
        pages.update(self.environment_pages())
        if self.combined:
            for entry in self.merged.get("manual", []):
                pages["manual/%s" % page_name(entry.get("file"))] = self.manual_page(entry)
            sources = (self.merged.get("reference") or {}).get("sources") or []
            for criterion_id in self.merged.get("templates", []):
                criterion = self.criteria.get(criterion_id, {"id": criterion_id})
                pages["manual/templates/%s.md" % page_name(criterion_id)] = \
                    manual_template(criterion, sources)
        return pages


## @brief The template of a manual evidence file for a criterion
#
# The format is read by ts_report_combine.py (format.md, section 5): front
# matter with the fields, then the summary of the verification.
# @param criterion the catalog criterion
# @param sources the reference product sources of the combined result, entries with repo and commit
# @return the file text
def manual_template(criterion, sources):
    lines = ["---", "criterion: %s" % criterion.get("id"),
             "test_cases: [%s]" % ", ".join(criterion.get("test_ids") or []),
             "result:", "verified_by:", "date:", "sources:"]
    lines += ["  %s: %s" % (s.get("repo"), s.get("commit")) for s in sources]
    lines += ["---", "",
              "Manual evidence for %s: %s" % (criterion.get("id"), criterion.get("criterion", "")), "",
              "Fill in the fields above and replace this text with a summary of the verification: "
              "what was verified, on which cluster and with which build, and what came out.", "",
              "- `result`: `passed` or `failed`",
              "- `verified_by`: who verified it (name and organisation)",
              "- `date`: the day of the verification (YYYY-MM-DD)",
              "- `test_cases`: the test IDs verified, e.g. `[ISO-01, ISO-02]`; may stay empty",
              "- `sources`: the product source state the verification used; it must be the one "
              "named here, the state of this report, or the evidence is rejected", "",
              "Save the file as `manual/%s.md` and hand it back; it becomes part of the next "
              "combined report." % criterion.get("id")]
    return "\n".join(lines) + "\n"


## @brief Write the pages into an empty output directory, optionally as a zip too
# @param pages relative path -> page text
# @param out_dir the output directory; must not exist or be empty
# @param make_zip True to write <out_dir>.zip as well
# @return the path of the zip, or None
def write_pages(pages, out_dir, make_zip):
    if os.path.exists(out_dir) and (not os.path.isdir(out_dir) or os.listdir(out_dir)):
        raise InputError("%s: output directory exists and is not empty" % out_dir)
    for path, text in pages.items():
        target = os.path.join(out_dir, path)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        with open(target, "w", encoding="utf-8") as fd:
            fd.write(text.rstrip("\n") + "\n")
    if not make_zip:
        return None
    archive = os.path.normpath(out_dir) + ".zip"
    top = os.path.basename(os.path.normpath(out_dir))
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as zf:
        for path in sorted(pages):
            zf.write(os.path.join(out_dir, path), os.path.join(top, path))
    return archive


## @brief Render a merged or a combined result
# @param merged_path the merged result (ts_report_merge.py) or the combined one (ts_report_combine.py)
# @param catalog_path the catalog, or None
# @param audience internal or external
# @return the Report
def render(merged_path, catalog_path, audience):
    if audience not in AUDIENCES:
        raise InputError("audience must be one of %s" % ", ".join(AUDIENCES))
    merged = load_result(merged_path)
    catalog = load(catalog_path, "catalog") if catalog_path else None
    return Report(merged, catalog, audience == "internal")


## @brief Command-line entry point
# @param argv the arguments, sys.argv[1:] if None
# @return the exit status
def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Render a merged testsuite report result as Markdown (CS-2936).")
    parser.add_argument("merged", help="the merged result written by ts_report_merge.py, or the "
                                       "combined result written by ts_report_combine.py")
    parser.add_argument("--catalog", help="the test-case catalog, e.g. written by spec_catalog.py")
    parser.add_argument("--audience", required=True, choices=AUDIENCES,
                        help="internal: every attempt and framework command; "
                             "external: final verdicts for the partner")
    parser.add_argument("-o", "--output", required=True,
                        help="the output directory; must not exist or be empty")
    parser.add_argument("--zip", action="store_true", help="also write <output>.zip")
    args = parser.parse_args(argv)
    try:
        report = render(args.merged, args.catalog, args.audience)
        pages = report.pages()
        archive = write_pages(pages, args.output, args.zip)
    except (InputError, OSError) as error:
        print("ts_report_render: %s" % error, file=sys.stderr)
        return 2
    for warning in report.warnings:
        print("warning: %s" % warning, file=sys.stderr)
    print("run %s: %d page(s) for the %s audience written to %s%s" %
          (report.merged.get("run_id"), len(pages), args.audience, args.output,
           ", zip %s" % archive if archive else ""), file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
