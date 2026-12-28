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

# Combine step of the testsuite reports (CS-3663).
#
# Reads the merged results of several runs (written by ts_report_merge.py),
# the test-case catalog and optionally a folder of manual evidence files, and
# writes one combined result that ts_report_render.py renders like a merged
# one. The runs are combined by the product source state: a run counts only
# when the commits of clusterscheduler and gcs-extensions it ran are the
# reference ones and were clean; any other run is rejected and listed with
# the reason. With --same-build a run with uncommitted changes counts too,
# but only when it ran the very binaries of the run the reference came from
# (build host and time per architecture), e.g. a fleet run of the line and a
# later rerun of a few tests on the same installation. Each invocation gets a precondition profile, derived from the
# build and the setup it recorded (PROFILE_RULES); an acceptance criterion
# counts only the results of units whose profile provides its preconditions,
# per unit the latest of them. A criterion without such a result stays open.
# The formats are described in testsuite/doc/reports/format.md.
#
# Standard library only, Python 3.9 or newer.
#
# Exit status: 0 no criterion failed (every criterion passed or is open),
# 1 a criterion failed (a selected result or a manual evidence file says
# failed), 2 invalid input.

import argparse
import datetime
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ts_report_render as render  # noqa: E402

COMBINED_FORMAT = "ts-report/combined/1"

# the repositories whose commits make the product source state; the other
# repositories of a provenance (testsuite, checktrees) are test sources
PRODUCT_REPOS = ("clusterscheduler", "gcs-extensions")

# the shortest commit prefix two commits are compared by
MIN_COMMIT = 7

# the precondition term of criteria the customer verifies by hand
MANUAL_TERM = "manual, verified by the customer"

# The precondition terms of the specification and how a profile provides
# them: (term, what provides it, test on the facts of an invocation). The
# facts are build_type, lto (lto.effective) and tom_stats
# (options.ENABLE_TOM_STATS) from provenance.build, spooling from the setup
# in effect (provenance.setup, or the setup record of the attempt) and
# declared from provenance.declared; a fact the provenance does not have is
# None and provides nothing. A module test runs without a cluster: its facts
# are the build facts of the testsuite invocation that ran it, with spooling
# and declared left out (module_test true), so a Debug build without
# statistics provides "Debug build, regular test run" whatever that
# invocation's spooling, and a module test never provides a spooling or
# exclusive-cluster term. "every build host" needs build evidence from every
# build host of the line, which no run records yet, and the manual term is
# provided by manual evidence files only, never by a run.
#
# "statistics build" is provided by the statistics build alone. The
# specification's term also asks for a comparison with a build with the
# default options; that comparison has to happen inside the check that runs
# on the statistics build, or come from another criterion decided on a
# default build, never from this profile.
PROFILE_RULES = (
    ("Debug build, regular test run",
     "a Debug build without the list statistics (ENABLE_TOM_STATS off) on a cluster with classic "
     "spooling; a module test needs only the build",
     lambda f: f["build_type"] == "Debug" and f["tom_stats"] is False and
     (f["spooling"] == "classic" or f["module_test"])),
    ("statistics build",
     "a build with the list statistics (ENABLE_TOM_STATS on); a comparison with a default build "
     "is the check's or another criterion's",
     lambda f: f["tom_stats"] is True),
    ("Berkeley DB or PostgreSQL spooling",
     "a cluster with the spooling method berkeleydb or postgres; never a module test",
     lambda f: f["spooling"] in ("berkeleydb", "postgres") and not f["module_test"]),
    ("exclusive cluster, Release build with LTO",
     "a Release build with link-time optimization in effect (lto.effective) on a cluster declared "
     "exclusive (TS_REPORT_EXCLUSIVE=1)",
     lambda f: f["build_type"] == "Release" and f["lto"] is True and
     "exclusive cluster" in f["declared"] and not f["module_test"]),
    ("every build host",
     "not provided by any run yet: needs build evidence from every build host of the line",
     lambda f: False),
    (MANUAL_TERM,
     "a manual evidence file (manual/<criterion>.md), never a run",
     lambda f: False),
)

# the fields a manual evidence file must give
MANUAL_FIELDS = ("criterion", "result", "verified_by", "date", "sources")


## @brief Error in the input that makes combining impossible
class InputError(Exception):
    pass


## @brief Format the current time like the record stream does
# @return ISO 8601 with milliseconds and the local offset
def now_iso():
    return datetime.datetime.now().astimezone().isoformat(timespec="milliseconds")


## @brief The facts of an invocation the profile is derived from
# @param provenance the provenance of the invocation (for a module test, of
#        the testsuite invocation that ran it)
# @param setup the setup in effect, or None for provenance.setup
# @param module_test True for a module test: only the build facts count
# @return dict build_type, lto, tom_stats, spooling, declared, module_test
def profile_facts(provenance, setup=None, module_test=False):
    build = provenance.get("build") or {}
    if setup is None:
        setup = provenance.get("setup") or {}
    if module_test:
        setup = {}
    lto = build.get("lto") or {}
    options = build.get("options") or {}
    return {"build_type": build.get("build_type"),
            "lto": lto.get("effective") if isinstance(lto.get("effective"), bool) else None,
            "tom_stats": options.get("ENABLE_TOM_STATS")
            if isinstance(options.get("ENABLE_TOM_STATS"), bool) else None,
            "spooling": setup.get("spooling_method"),
            "declared": [] if module_test else list(provenance.get("declared") or []),
            "module_test": module_test}


## @brief The precondition profile of an invocation: the terms its build and setup provide
# @param provenance the provenance of the invocation
# @param setup the setup in effect, or None for provenance.setup
# @param module_test True for a module test (see PROFILE_RULES)
# @return the terms, in the order of PROFILE_RULES
def profile(provenance, setup=None, module_test=False):
    facts = profile_facts(provenance, setup, module_test)
    return [term for term, _, test in PROFILE_RULES if test(facts)]


## @brief Tell whether two commits name the same commit
#
# A provenance records abbreviated commits, the build information full ones;
# they match when the shorter is a prefix of the longer.
# @param a a commit
# @param b another commit
# @return True if they match
def same_commit(a, b):
    if not a or not b:
        return False
    short, long_ = sorted((str(a), str(b)), key=len)
    return len(short) >= MIN_COMMIT and long_.startswith(short)


## @brief The product sources of an invocation
#
# With build information, only the commits the binaries were built from
# (provenance.build.sources): a repository the build did not use (no
# gcs-extensions in an OCS build) stays missing, and a build without sources
# (built without git) has none. Only without any build information the
# checkouts at test time (provenance.sources) are taken. Each entry keeps
# dirty, absent when unknown.
# @param provenance the provenance of the invocation
# @return dict repo -> source entry (repo, commit, dirty)
def product_sources(provenance):
    build = provenance.get("build")
    entries = (build.get("sources") or []) if build else provenance.get("sources") or []
    return {s["repo"]: dict(s) for s in entries if s.get("repo") in PRODUCT_REPOS}


## @brief The product variant of an invocation's build
# @param provenance the provenance of the invocation
# @return GCS, OCS, or None without build information
def product_variant(provenance):
    return (provenance.get("build") or {}).get("product_variant")


## @brief The identity of the binaries an invocation ran
#
# Architecture, build host and build time of its build information. Two
# builds of one product source state with uncommitted changes can differ;
# the same binaries cannot.
# @param provenance the provenance of the invocation
# @return (arch, build host, build time), or None without a build time
def build_identity(provenance):
    build = provenance.get("build") or {}
    if not build.get("build_time"):
        return None
    return (build.get("arch"), build.get("build_host"), build.get("build_time"))


## @brief The test sources of an invocation: every recorded repository but the product ones
# @param provenance the provenance of the invocation
# @return the source entries
def test_sources(provenance):
    return [dict(s) for s in provenance.get("sources") or [] if s.get("repo") not in PRODUCT_REPOS]


## @brief The testsuite invocation that ran a module test
#
# A module test writes a stream of its own whose provenance knows only its
# host and binary. It belongs to the testsuite invocation whose product root
# contains the binary and that started last before it.
# @param invocation the module test's invocation
# @param drivers the testsuite invocations of the run
# @return the testsuite invocation, or None
def driver_of(invocation, drivers):
    binary = str((invocation.get("provenance") or {}).get("binary") or "")
    start = render.parse_time(invocation.get("start"))
    epoch = datetime.datetime.fromtimestamp(0, datetime.timezone.utc)
    candidates = []
    for index, driver in enumerate(drivers):
        root = str((driver.get("provenance") or {}).get("product_root") or "")
        if not root or not binary.startswith(root.rstrip("/") + "/"):
            continue
        moment = render.parse_time(driver.get("start")) or epoch
        if start is None or moment <= start:
            candidates.append((moment, index, driver))
    return max(candidates, key=lambda c: c[:2])[2] if candidates else None


## @brief One merged run as the combine step sees it
class Run:
    ## @brief Read the product source state and the profiles of a merged run
    # @param merged the merged result
    # @param path the file it was read from
    # @return nothing
    def __init__(self, merged, path):
        self.merged = merged
        self.path = path
        self.run_id = merged.get("run_id")
        self.accepted = False
        self.reason = ""
        # a complete run of the line (--full), the only kind that decides a run-mapped criterion
        self.full = False
        invocations = merged.get("invocations", [])
        self.drivers = [i for i in invocations if i.get("producer") != "module_test"]
        # the profile of every invocation, a module test's from the build of its
        # testsuite invocation
        self.profiles = {}
        for invocation in invocations:
            provenance = invocation.get("provenance") or {}
            module_test = invocation.get("producer") == "module_test"
            if module_test:
                driver = driver_of(invocation, self.drivers)
                provenance = (driver or {}).get("provenance")
            self.profiles[invocation.get("invocation_id")] = \
                profile(provenance, None, module_test) if provenance is not None else None
        self.sources, self.problem = self.source_state()
        # the binaries the testsuite invocations ran: arch -> {(build host, build time)}
        self.builds = {}
        for invocation in self.drivers:
            identity = build_identity(invocation.get("provenance") or {})
            if identity is not None:
                self.builds.setdefault(identity[0], set()).add(identity[1:])
        variants = {product_variant(i.get("provenance") or {}) for i in self.drivers}
        self.variant = next(iter(variants)) if len(variants) == 1 else None
        if len(variants) > 1 and not self.problem:
            self.problem = "its invocations ran different product variants"
        # the test sources of all invocations, each distinct one once
        self.tests = []
        for invocation in self.drivers:
            for source in test_sources(invocation.get("provenance") or {}):
                if source not in self.tests:
                    self.tests.append(source)

    ## @brief The product source state all testsuite invocations of the run share
    # @return (dict repo -> source entry, problem text or "")
    def source_state(self):
        states = []
        for invocation in self.drivers:
            sources = product_sources(invocation.get("provenance") or {})
            if sources and all(not self.same_state(sources, s) for s in states):
                states.append(sources)
        if not states:
            return {}, "no product sources recorded"
        if len(states) > 1:
            return states[-1], "its invocations ran different product source states"
        return states[0], ""

    ## @brief Tell whether two product source states are the same
    # @param a dict repo -> source entry
    # @param b dict repo -> source entry
    # @return True for the same repositories at the same commits and dirty states
    @staticmethod
    def same_state(a, b):
        return set(a) == set(b) and all(same_commit(a[r].get("commit"), b[r].get("commit")) and
                                        a[r].get("dirty") == b[r].get("dirty") for r in a)

    ## @brief Why the run's own state cannot be combined, independent of the reference
    # @param same_build True when uncommitted changes are allowed because the binaries are
    #                   compared instead (--same-build)
    # @return the reason, or "" for a clean and complete state
    def unclean(self, same_build=False):
        if self.problem:
            return self.problem
        if "clusterscheduler" not in self.sources:
            return "no commit of clusterscheduler recorded"
        for repo in PRODUCT_REPOS:
            source = self.sources.get(repo)
            if source is None or same_build:
                continue
            if source.get("dirty"):
                return "%s had uncommitted changes" % repo
            if "dirty" not in source:
                return "the clean state of %s is unknown" % repo
        return ""

    ## @brief Tell whether the run's binaries may differ from its commits
    # @return True when a product repository had uncommitted changes or its clean state is unknown
    def modified(self):
        return any(s.get("dirty") or "dirty" not in s for s in self.sources.values())

    ## @brief Tell whether the run ran the very binaries of another run
    # @param other the other run
    # @return True when they share an architecture and each shared one ran one and the same build
    def same_build_as(self, other):
        shared = set(self.builds) & set(other.builds)
        return bool(shared) and all(len(self.builds[a]) == 1 and self.builds[a] == other.builds[a]
                                    for a in shared)

    ## @brief The builds of the run as text
    # @return e.g. "lx-amd64 built 2026-12-27T10:55:05Z on build-lx-amd64"
    def builds_text(self):
        return ", ".join("%s built %s on %s" % (arch, time, host) for arch in sorted(self.builds)
                         for host, time in sorted(self.builds[arch])) or "no build time recorded"

    ## @brief The builds of the run as entries of the combined result
    # @return list of dicts with arch, build_host and build_time
    def build_entries(self):
        return [{"arch": arch, "build_host": host, "build_time": time} for arch in sorted(self.builds)
                for host, time in sorted(self.builds[arch])]

    ## @brief Decide whether the run is combined with the reference state
    #
    # With same_build a run with uncommitted changes is not rejected for them;
    # instead, when it or the anchor run had uncommitted changes, it counts
    # only when it ran the anchor's very binaries.
    # @param reference dict repo -> commit, or None when there is none
    # @param variant the product variant of the reference (GCS, OCS), or None when unknown
    # @param same_build True to compare the binaries instead of rejecting uncommitted changes
    # @param anchor the run whose binaries are the reference ones, or None
    # @return nothing; sets accepted and reason
    def decide(self, reference, variant=None, same_build=False, anchor=None):
        reason = self.unclean(same_build)
        if not reason and reference is None:
            reason = "no reference product source state"
        if not reason and variant is not None and self.variant != variant:
            reason = "product variant %s instead of %s" % (self.variant or "unknown", variant)
        if not reason:
            differs = []
            for repo in sorted(set(reference) | set(self.sources)):
                mine = (self.sources.get(repo) or {}).get("commit")
                theirs = reference.get(repo)
                if not same_commit(mine, theirs):
                    differs.append("%s %s instead of %s" % (repo, (mine or "none")[:10],
                                                            (theirs or "none")[:10]))
            if differs:
                reason = "other product source state: " + ", ".join(differs)
        if not reason and same_build and anchor is not None and anchor is not self and \
                (self.modified() or anchor.modified()) and not self.same_build_as(anchor):
            reason = "other build of a state with uncommitted changes: %s instead of %s" % (
                self.builds_text(), anchor.builds_text())
        self.accepted = not reason
        self.reason = reason

    ## @brief The profile of a unit: that of its deciding attempt
    #
    # The deciding attempt's own setup record wins over its invocation's
    # setup. A unit that never started takes the run's profile when all
    # invocations of the run share one, else it has none.
    # @param unit the merged unit
    # @return the terms, or None when unknown
    def unit_profile(self, unit):
        deciding = unit.get("deciding") or {}
        invocation_id = deciding.get("invocation_id")
        if invocation_id is None:
            distinct = {tuple(p) for p in self.profiles.values() if p is not None}
            return list(distinct.pop()) if len(distinct) == 1 else None
        setup = (render.deciding_attempt(unit) or {}).get("setup")
        if setup is not None:
            invocation = next((i for i in self.merged.get("invocations", [])
                               if i.get("invocation_id") == invocation_id), {})
            if invocation.get("producer") != "module_test":
                return profile(invocation.get("provenance") or {}, setup)
        return self.profiles.get(invocation_id)

    ## @brief Tell whether the run is a GCS build (with gcs-extensions)
    # @return True for a GCS build
    def is_gcs(self):
        return self.variant == "GCS" or "gcs-extensions" in self.sources

    ## @brief The entry of the run in the combined result
    # @return the dict
    def entry(self):
        counts = {}
        for unit in self.merged.get("units", []):
            counts[unit.get("verdict")] = counts.get(unit.get("verdict"), 0) + 1
        profiles = {}
        for invocation_id, terms in self.profiles.items():
            key = None if terms is None else tuple(terms)
            profiles[key] = profiles.get(key, 0) + 1
        return {"run_id": self.run_id, "input": self.path, "accepted": self.accepted,
                "reason": self.reason, "full": self.full, "product_variant": self.variant,
                "product_sources": [self.sources[r] for r in PRODUCT_REPOS if r in self.sources],
                "builds": self.build_entries(),
                "test_sources": self.tests,
                "profiles": [{"terms": list(k) if k is not None else None, "invocations": n}
                             for k, n in profiles.items()],
                "units": len(self.merged.get("units", [])), "counts": counts}


## @brief Parse a scalar or a flow list/map of a front matter value
# @param text the value text
# @return a string, a list or a dict
def front_value(text):
    text = text.strip()
    if text.startswith("[") and text.endswith("]"):
        return [front_value(v) for v in text[1:-1].split(",") if v.strip()]
    if text.startswith("{") and text.endswith("}"):
        result = {}
        for item in text[1:-1].split(","):
            if item.strip():
                key, sep, value = item.partition(":")
                if not sep:
                    raise ValueError("malformed map entry %r" % item.strip())
                result[key.strip()] = front_value(value)
        return result
    if len(text) >= 2 and text[0] == text[-1] and text[0] in "\"'":
        return text[1:-1]
    return text


## @brief Split a manual evidence file into its front matter and its summary
#
# The front matter is the block between two lines "---" at the start of the
# file, with "key: value" lines, values as plain or quoted scalars, flow lists
# ([a, b]) or flow maps ({a: b}), and keys without a value followed by
# indented "- item" or "key: value" lines.
# @param text the file content
# @return (dict of the fields, the summary text)
def parse_manual(text):
    lines = text.replace("\r\n", "\n").split("\n")
    if not lines or lines[0].strip() != "---":
        raise ValueError("no front matter (the file must start with a line ---)")
    end = next((i for i in range(1, len(lines)) if lines[i].strip() == "---"), None)
    if end is None:
        raise ValueError("front matter not closed by a line ---")
    fields = {}
    current = None
    for number, line in enumerate(lines[1:end], 2):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if line[0] in " \t":
            item = line.strip()
            if current is None:
                raise ValueError("line %d: indented line without a key" % number)
            if item.startswith("- "):
                if fields[current] is None:
                    fields[current] = []
                if not isinstance(fields[current], list):
                    raise ValueError("line %d: list item in a map" % number)
                fields[current].append(front_value(item[2:]))
            else:
                key, sep, value = item.partition(":")
                if not sep:
                    raise ValueError("line %d: expected key: value" % number)
                if fields[current] is None:
                    fields[current] = {}
                if not isinstance(fields[current], dict):
                    raise ValueError("line %d: map entry in a list" % number)
                fields[current][key.strip()] = front_value(value)
            continue
        key, sep, value = line.partition(":")
        if not sep:
            raise ValueError("line %d: expected key: value" % number)
        key = key.strip()
        if value.strip():
            fields[key] = front_value(value)
            current = None
        else:
            fields[key] = None
            current = key
    return fields, "\n".join(lines[end + 1:]).strip()


## @brief Tell whether the catalog has a criterion verified by hand
# @param criterion the catalog criterion
# @return True for mapping manual or the manual precondition
def is_manual(criterion):
    return criterion.get("mapping") == "manual" or criterion.get("preconditions") == MANUAL_TERM


## @brief Read the manual evidence files of a folder and check each against the catalog
#
# Every file gets an entry with file, accepted and reason. Only an accepted
# file keeps its fields (criterion, result, verified_by, date, test_cases,
# sources, summary), all of the checked types; a rejected one keeps its
# criterion only when that is a text, so a malformed file cannot break a
# reader of the combined result.
# @param folder the folder (its *.md files, not those of manual/templates)
# @param criteria dict criterion ID -> catalog criterion
# @param reference dict repo -> commit, or None
# @return the entries for the combined result, in file name order
def read_manual(folder, criteria, reference):
    entries = []
    if not folder:
        return entries
    if not os.path.isdir(folder):
        raise InputError("%s: manual evidence folder does not exist" % folder)
    for name in sorted(os.listdir(folder)):
        path = os.path.join(folder, name)
        if not name.endswith(".md") or not os.path.isfile(path):
            continue
        entry = {"file": name, "accepted": False, "reason": ""}
        entries.append(entry)
        try:
            with open(path, encoding="utf-8") as fd:
                fields, summary = parse_manual(fd.read())
        except (ValueError, OSError, UnicodeDecodeError) as error:
            entry["reason"] = "unreadable: %s" % error
            continue
        if isinstance(fields.get("criterion"), str):
            entry["criterion"] = fields["criterion"]
        checked, reason = manual_fields(fields)
        if not reason:
            reason = manual_problem(checked, criteria, reference)
        entry["reason"] = reason
        entry["accepted"] = not reason
        if entry["accepted"]:
            entry.update(checked)
            entry["summary"] = summary
    return entries


## @brief Check the types of the fields of a manual evidence file
#
# criterion, result, verified_by and date must be texts, date a valid day
# written YYYY-MM-DD, sources a map of texts. test_cases is optional: a list
# of texts, or a single text, which counts as a list of that one ID.
# @param fields the front matter fields as read
# @return (the checked fields, the reason they are unusable or "")
def manual_fields(fields):
    missing = [f for f in MANUAL_FIELDS if not fields.get(f)]
    if missing:
        return {}, "missing %s" % ", ".join(missing)
    for name in ("criterion", "result", "verified_by", "date"):
        if not isinstance(fields[name], str):
            return {}, "%s must be a single value" % name
    if not re.match(r"^\d{4}-\d{2}-\d{2}$", fields["date"]):
        return {}, "date must be written YYYY-MM-DD, not %s" % fields["date"]
    try:
        datetime.date.fromisoformat(fields["date"])
    except ValueError:
        return {}, "date %s is no valid day" % fields["date"]
    sources = fields["sources"]
    if not isinstance(sources, dict) or not all(isinstance(v, str) for v in sources.values()):
        return {}, "sources must map repositories to commits"
    cases = fields.get("test_cases") or []
    if isinstance(cases, str):
        cases = [cases]
    if not isinstance(cases, list) or not all(isinstance(c, str) for c in cases):
        return {}, "test_cases must be a list of test IDs"
    return {"criterion": fields["criterion"], "result": fields["result"],
            "verified_by": fields["verified_by"], "date": fields["date"],
            "test_cases": cases, "sources": dict(sources)}, ""


## @brief What makes a manual evidence file with well-typed fields unusable
# @param checked the checked fields (manual_fields)
# @param criteria dict criterion ID -> catalog criterion
# @param reference dict repo -> commit, or None
# @return the reason, or "" for a usable file
def manual_problem(checked, criteria, reference):
    criterion = criteria.get(checked["criterion"])
    if criterion is None:
        return "criterion %s is not in the catalog" % checked["criterion"]
    if not is_manual(criterion):
        return "criterion %s is not verified manually" % checked["criterion"]
    if checked["result"] not in ("passed", "failed"):
        return "result must be passed or failed, not %s" % checked["result"]
    if reference is None:
        return "no reference product source state to compare with"
    differs = []
    for repo in sorted(reference):
        if not same_commit(checked["sources"].get(repo), reference[repo]):
            differs.append("%s %s instead of %s" % (repo, (checked["sources"].get(repo) or "none")[:10],
                                                    reference[repo][:10]))
    if differs:
        return "other product source state: " + ", ".join(differs)
    return ""


## @brief A reference to a unit in the combined result
# @param unit the tagged unit
# @return [run id, check, level]
def unit_ref(unit):
    return [unit.get("run_id"), unit.get("check"), unit.get("level")]


## @brief Decides the criteria from the tagged units of the accepted runs
class Selection:
    ## @brief Index the units
    # @param units the units of the accepted runs, tagged with run_id and profile
    # @param invocations dict invocation id -> invocation entry
    # @param catalog the catalog
    # @param manual the manual evidence entries
    # @param full the run ids of the complete runs of the line (--full)
    # @return nothing
    def __init__(self, units, invocations, catalog, manual, full=()):
        self.full = set(full)
        self.units = units
        self.invocations = invocations
        self.cases = {c["id"]: c for c in catalog.get("test_cases", [])}
        self.manual = manual
        self.known = {term for term, _, _ in PROFILE_RULES}

    ## @brief The units a criterion may count: those whose profile provides its precondition
    # @param term the precondition term
    # @return the units
    def pool(self, term):
        return [u for u in self.units if term in (u.get("profile") or [])]

    ## @brief The evidence of one test case among the units of a pool
    # @param case_id the test ID
    # @param pool the units the criterion may count
    # @return (case verdict, the selected units that name the case)
    def case(self, case_id, pool):
        naming = [u for u in pool if any(c.get("id") == case_id for f in u.get("functions", [])
                                         for c in f.get("test_cases") or [])]
        selected = render.latest_units(naming, self.invocations)
        executions = [render.Execution(u, f, c.get("relation", "covers"))
                      for u in selected for f in u.get("functions", [])
                      for c in f.get("test_cases") or [] if c.get("id") == case_id]
        return render.case_verdict_from(executions, self.cases.get(case_id, {}).get("owner")), selected

    ## @brief Decide one criterion (or criterion part)
    # @param criterion the catalog criterion
    # @return the entry of the combined result's criteria
    def decide(self, criterion):
        term = criterion.get("preconditions") or None
        entry = {"precondition": term}
        if is_manual(criterion):
            return self.decide_manual(criterion, entry)
        if term is None:
            entry.update({"verdict": "open", "reason": "the criterion names no preconditions, so no "
                          "run can be matched to it"})
            return entry
        if term not in self.known:
            entry.update({"verdict": "open", "reason": "the precondition \"%s\" is unknown to the "
                          "combine step" % term})
            return entry
        pool = self.pool(term)
        lacking = "no run of the combination provides \"%s\"" % term
        if term == "every build host":
            lacking = "no run can provide \"%s\" yet" % term
        if criterion.get("mapping") == "run":
            # the complete runs of the line (--full) say which units make up the
            # whole test suite; the result of each of those units is its latest
            # one among all runs of the profile, so a later partial run that
            # failed a unit is not hidden behind the complete run
            covered = {(u.get("check"), u.get("level")) for u in pool if u.get("run_id") in self.full}
            selected = render.latest_units([u for u in pool if (u.get("check"), u.get("level")) in covered],
                                           self.invocations)
            entry["units"] = [unit_ref(u) for u in selected]
            if not selected:
                entry.update({"verdict": "open", "reason": lacking if not pool else
                              "no complete run of the line (--full) provides \"%s\"" % term})
            else:
                verdict = render.run_verdict_from(selected)
                entry["verdict"] = verdict
                if verdict == "open":
                    entry["reason"] = "tests not implemented yet"
            return entry
        ids = criterion.get("test_ids") or []
        if not ids:
            entry.update({"verdict": "open", "reason": "no test IDs mapped yet (%s)" %
                          criterion.get("mapped_by", "description")})
            return entry
        cases = {}
        for case_id in ids:
            verdict, selected = self.case(case_id, pool)
            cases[case_id] = {"verdict": verdict, "units": [unit_ref(u) for u in selected]}
        entry["cases"] = cases
        verdicts = [c["verdict"] for c in cases.values()]
        entry["verdict"] = render.criterion_verdict_from(verdicts)
        if entry["verdict"] == "open":
            stubs = [i for i in ids if cases[i]["verdict"] == "not_implemented"]
            undecided = [i for i in ids if i not in stubs and
                         cases[i]["verdict"] not in ("passed", "failed", "not_run")]
            reasons = []
            if stubs:
                reasons.append("not implemented: %s" % ", ".join(stubs))
            if undecided:
                reasons.append("%s: %s" % ("not decided by a run with \"%s\"" % term if pool
                                           else lacking, ", ".join(undecided)))
            entry["reason"] = "; ".join(reasons)
        return entry

    ## @brief Decide a criterion verified by hand from its manual evidence files
    #
    # The accepted file with the latest date counts, and of files of the same
    # date a failed one; without one the criterion is open.
    # @param criterion the catalog criterion
    # @param entry the entry started by decide
    # @return the entry
    def decide_manual(self, criterion, entry):
        files = [m for m in self.manual if m.get("criterion") == criterion["id"]]
        entry["manual"] = [m["file"] for m in files]
        usable = sorted((m for m in files if m.get("accepted")),
                        key=lambda m: (datetime.date.fromisoformat(m["date"]), m["result"] == "failed",
                                       m["file"]))
        if not usable:
            entry.update({"verdict": "open", "reason": "no manual evidence yet; fill in the template "
                          "manual/templates/%s.md" % criterion["id"]})
            return entry
        chosen = usable[-1]
        entry.update({"verdict": chosen["result"], "evidence": chosen["file"]})
        return entry


## @brief Combine merged runs into the combined result
# @param paths the merged results, one per run
# @param catalog_path the catalog
# @param manual_dir the folder of manual evidence files, or None
# @param reference dict repo -> commit given on the command line, or None
# @param name the name of the combination, or None
# @param full the run ids of the complete runs of the line, which alone decide run-mapped criteria
# @param same_build True to combine runs with uncommitted changes when they ran the binaries of
#                   the anchor run (--same-build)
# @return the combined result as a dict
def combine(paths, catalog_path, manual_dir=None, reference=None, name=None, full=(), same_build=False):
    try:
        catalog = render.load(catalog_path, "catalog")
        runs = [Run(render.load(path, "merged"), path) for path in paths]
    except render.InputError as error:
        raise InputError(str(error))
    origin = "command line"
    variant = None
    warnings = []
    # with --same-build the run whose binaries the others must have run, when the state had
    # uncommitted changes
    anchor = None
    if reference is None:
        first = next((r for r in runs if not r.unclean(same_build)), None)
        if first is not None:
            reference = {repo: s.get("commit") for repo, s in first.sources.items()}
            variant = first.variant
            origin = "run %s" % first.run_id
            anchor = first
    else:
        if "gcs-extensions" not in reference and any(r.is_gcs() for r in runs):
            warnings.append("hint: the runs are GCS builds, but --source names no gcs-extensions commit; "
                            "give --source gcs-extensions=<commit> too, or they are rejected")
        if same_build:
            anchor = next((r for r in runs if not r.unclean(True) and set(r.sources) == set(reference) and
                           all(same_commit(r.sources[repo].get("commit"), commit)
                               for repo, commit in reference.items())), None)
    unknown = set(full) - {r.run_id for r in runs}
    if unknown:
        raise InputError("--full names runs not given: %s" % ", ".join(sorted(unknown)))
    seen = set()
    for run in runs:
        run.full = run.run_id in full
        if run.run_id in seen:
            run.accepted, run.reason = False, "run id given twice"
            continue
        seen.add(run.run_id)
        run.decide(reference, variant, same_build, anchor)
    accepted = [r for r in runs if r.accepted]
    invocations = []
    units = []
    for run in accepted:
        for invocation in run.merged.get("invocations", []):
            invocations.append(dict(invocation, run_id=run.run_id,
                                    profile=run.profiles.get(invocation.get("invocation_id"))))
        for unit in run.merged.get("units", []):
            units.append(dict(unit, run_id=run.run_id, profile=run.unit_profile(unit)))
        warnings += ["%s: %s" % (run.run_id, w) for w in run.merged.get("warnings", [])]
    for run in runs:
        if not run.accepted:
            warnings.append("run %s rejected: %s" % (run.run_id, run.reason))
    by_id = {i.get("invocation_id"): i for i in invocations}
    criteria = {c["id"]: c for c in catalog.get("criteria", [])}
    manual = read_manual(manual_dir, criteria, reference)
    for entry in manual:
        if not entry["accepted"]:
            warnings.append("manual evidence %s rejected: %s" % (entry["file"], entry["reason"]))
    selection = Selection(units, by_id, catalog, manual, [r.run_id for r in accepted if r.full])
    decided = {cid: selection.decide(c) for cid, c in criteria.items()}
    reference_entry = {"sources": [{"repo": r, "commit": reference[r]} for r in PRODUCT_REPOS
                                   if reference and r in reference],
                       "product_variant": variant,
                       "from": origin if reference else "none"}
    if same_build and anchor is not None and anchor.modified():
        # the state had uncommitted changes: the binaries of the anchor are the reference
        reference_entry["modified"] = True
        reference_entry["builds"] = anchor.build_entries()
    return {"format": COMBINED_FORMAT,
            "run_id": name or "+".join(str(r.run_id) for r in accepted) or "combined",
            "combined_at": now_iso(),
            "reference": reference_entry,
            "catalog": catalog.get("source") or {},
            "profile_terms": [{"term": term, "rule": rule} for term, rule, _ in PROFILE_RULES],
            "runs": [r.entry() for r in runs],
            "manual": manual,
            "templates": sorted((cid for cid, c in criteria.items() if is_manual(c)),
                                key=render.criterion_key),
            "invocations": invocations, "warnings": warnings, "units": units,
            "criteria": decided}


## @brief Parse the --source options
# @param values the REPO=COMMIT texts
# @return dict repo -> commit, or None without any
def parse_sources(values):
    if not values:
        return None
    reference = {}
    for value in values:
        repo, sep, commit = value.partition("=")
        if not sep or repo not in PRODUCT_REPOS or len(commit) < MIN_COMMIT:
            raise InputError("--source %s: expected REPO=COMMIT with REPO one of %s and a commit "
                             "of at least %d characters" % (value, ", ".join(PRODUCT_REPOS), MIN_COMMIT))
        reference[repo] = commit
    if "clusterscheduler" not in reference:
        raise InputError("--source: the commit of clusterscheduler is required")
    return reference


## @brief Command line entry point
# @param argv the arguments without the program name
# @return the exit status
def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Combine the merged testsuite reports of several runs of one product source "
                    "state into one result for the acceptance criteria (CS-3663).")
    parser.add_argument("merged", nargs="+", help="the merged results, one per run "
                                                  "(written by ts_report_merge.py)")
    parser.add_argument("--catalog", required=True, help="the test-case catalog")
    parser.add_argument("--manual", help="the folder of manual evidence files (manual/<criterion>.md)")
    parser.add_argument("--source", action="append", metavar="REPO=COMMIT",
                        help="the reference product source state, e.g. clusterscheduler=14832e88e8; "
                             "repeat for gcs-extensions. Default: the state of the first clean run")
    parser.add_argument("--full", action="append", default=[], metavar="RUN_ID",
                        help="a run that is a complete run of the line (e.g. the fleet run); only "
                             "such runs decide the criteria mapped to the whole run. Repeatable")
    parser.add_argument("--same-build", action="store_true",
                        help="do not reject a run whose product sources had uncommitted changes; "
                             "count it only when it ran the binaries (build host and time per "
                             "architecture) of the run the reference was taken from")
    parser.add_argument("--name", help="the name of the combination (default: the run ids joined by +)")
    parser.add_argument("-o", "--output", default="combined.json",
                        help="the combined result to write, - for stdout (default: combined.json)")
    args = parser.parse_args(argv)
    try:
        combined = combine(args.merged, args.catalog, args.manual, parse_sources(args.source), args.name,
                           args.full, args.same_build)
    except (InputError, OSError) as error:
        print("ts_report_combine: %s" % error, file=sys.stderr)
        return 2
    if args.output == "-":
        json.dump(combined, sys.stdout, indent=2, ensure_ascii=False)
        sys.stdout.write("\n")
    else:
        with open(args.output, "w", encoding="utf-8") as fd:
            json.dump(combined, fd, indent=2, ensure_ascii=False)
            fd.write("\n")
    for warning in combined["warnings"]:
        print("warning: %s" % warning, file=sys.stderr)
    verdicts = {}
    for entry in combined["criteria"].values():
        verdicts[entry["verdict"]] = verdicts.get(entry["verdict"], 0) + 1
    accepted = [r for r in combined["runs"] if r["accepted"]]
    print("combined %s: %d of %d run(s), %d unit(s); criteria: %s" %
          (combined["run_id"], len(accepted), len(combined["runs"]), len(combined["units"]),
           ", ".join("%d %s" % (verdicts[v], v) for v in sorted(verdicts)) or "none"),
          file=sys.stderr)
    if args.output != "-":
        print("written to %s" % args.output, file=sys.stderr)
    return 1 if "failed" in verdicts else 0


if __name__ == "__main__":
    sys.exit(main())
