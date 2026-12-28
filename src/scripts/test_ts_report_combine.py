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

# Tests of ts_report_combine.py (CS-3663).
#
# Run from this directory: python3 -B -m unittest test_ts_report_combine
# (-B keeps __pycache__ out of the source tree)

import contextlib
import io
import json
import os
import tempfile
import unittest

import ts_report_combine as combine
import ts_report_render as render

CS = "1111111111aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
EXT = "2222222222bbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
DEBUG = "Debug build, regular test run"
STATS = "statistics build"


## @brief The provenance of an invocation with build, setup and hosts
# @param build_type the build type
# @param tom_stats ENABLE_TOM_STATS of the build
# @param lto lto.effective of the build
# @param spooling the spooling method
# @param cs the clusterscheduler commit of the build
# @param dirty the dirty state of the clusterscheduler build
# @param declared the declared preconditions, or None
# @param testsuite the testsuite commit
# @param variant the product variant: GCS (with gcs-extensions) or OCS (without)
# @param build_time the build time of the binaries, or None to record none
# @return the provenance
def provenance(build_type="Debug", tom_stats=False, lto=False, spooling="classic", cs=CS,
               dirty=False, declared=None, testsuite="3333333333", variant="GCS", build_time=None):
    prov = {"ts_host": "ts", "product": "GCS", "product_version": "9.2.0",
            "product_root": "/inst",
            "build": {"format": "gcs-build-info/1", "arch": "lx-amd64", "build_type": build_type,
                      "product_variant": variant,
                      "lto": {"option": True, "effective": lto},
                      "options": {"ENABLE_TOM_STATS": tom_stats},
                      "sources": [{"repo": "clusterscheduler", "commit": cs, "dirty": dirty},
                                  {"repo": "gcs-extensions", "commit": EXT, "dirty": False}]},
            "sources": [{"repo": "clusterscheduler", "commit": cs[:10], "dirty": dirty},
                        {"repo": "gcs-extensions", "commit": EXT[:10], "dirty": False},
                        {"repo": "testsuite", "commit": testsuite, "dirty": False}],
            "cluster": {"name": "p8064", "qmaster_host": "host-0031", "qmaster_port": 8064,
                        "execd_hosts": ["host-0031"], "submit_hosts": []},
            "setup": {"spooling_method": spooling},
            "hosts": [{"name": "host-0031", "roles": ["qmaster", "execd"], "cores": 16,
                       "memory_mb": 7414, "arch": "x86_64", "sge_arch": "lx-amd64",
                       "os": "Ubuntu 26.04 LTS", "collected": "2026-12-21T19:00:00.000+01:00"}]}
    if declared:
        prov["declared"] = declared
    if build_time:
        prov["build"].update({"build_host": "build-lx-amd64", "build_time": build_time})
    if variant == "OCS":
        for entries in (prov["build"]["sources"], prov["sources"]):
            entries[:] = [e for e in entries if e["repo"] != "gcs-extensions"]
    return prov


## @brief A merged unit naming test cases
# @param invocation_id the deciding invocation
# @param verdict the unit and function verdict
# @param cases the test IDs the function covers
# @param end the time of the unit_end event
# @param check the check path
# @return the unit
def unit(invocation_id, verdict, cases, end, check="/ts/checktree/functional/c1"):
    return {"check": check, "level": 0, "verdict": verdict, "retried": False, "attention": False,
            "deciding": {"invocation_id": invocation_id, "attempt": 0},
            "functions": [{"function": "f1", "verdict": verdict, "duration": 1.0,
                           "test_cases": [{"id": i, "relation": "covers"} for i in cases]}],
            "attempts": [{"invocation_id": invocation_id, "attempt": 0, "attempt_label": "interactive",
                          "verdict": verdict}],
            "events": [{"type": "unit_end", "t": end, "check": check, "level": 0, "verdict": verdict}]}


## @brief A merged run of one invocation
# @param run_id the run id
# @param prov the provenance of its invocation
# @param units the units
# @param start the start of the invocation
# @return the merged result
def run(run_id, prov, units, start="2026-12-21T10:00:00.000+01:00"):
    return {"format": "ts-report/merged/2", "run_id": run_id, "merged_at": "x", "inputs": [],
            "invocations": [{"invocation_id": "inv-" + run_id, "attempt": 0,
                             "attempt_label": "interactive", "producer": "testsuite",
                             "start": start, "provenance": prov}],
            "warnings": [], "units": units}


## @brief A catalog with criteria of several preconditions
# @return the catalog
def catalog():
    ## @brief A product case of milestone M1
    # @param case_id the test ID
    # @param criteria the criteria that map it
    # @return the case
    def case(case_id, criteria):
        return {"id": case_id, "title": "title of " + case_id, "section": "Tests",
                "phase": "Phase 1", "milestone": "M1", "milestone_text": "M1", "verifies": "it",
                "steps": ["do it"], "pass": "done", "notes": [], "owner": "product",
                "source": "customer", "criteria": criteria}
    return {"format": "ts-report/catalog/1", "source": {"title": "Spec", "version": "1.0"},
            "milestones": [{"id": "M1", "title": "First", "date": "T0"}],
            "preconditions": [{"term": t, "meaning": t} for t, _, _ in combine.PROFILE_RULES],
            "test_cases": [case("A-01", ["M1-AC-01"]), case("A-02", ["M1-AC-02"]),
                           case("A-03", ["M1-AC-03"])],
            "criteria": [{"id": "M1-AC-01", "milestone": "M1", "criterion": "debug",
                          "mapping": "test_ids", "test_ids": ["A-01"], "preconditions": DEBUG},
                         {"id": "M1-AC-02", "milestone": "M1", "criterion": "stats",
                          "mapping": "test_ids", "test_ids": ["A-02"], "preconditions": STATS},
                         {"id": "M1-AC-03", "milestone": "M1", "criterion": "every host",
                          "mapping": "test_ids", "test_ids": ["A-03"],
                          "preconditions": "every build host"},
                         {"id": "M1-AC-04", "milestone": "M1", "criterion": "by hand",
                          "mapping": "manual", "preconditions": combine.MANUAL_TERM},
                         {"id": "M1-AC-05", "milestone": "M1", "criterion": "the run",
                          "mapping": "run", "preconditions": DEBUG}],
            "unmapped": []}


## @brief A manual evidence file
# @param result the result field
# @param cs the clusterscheduler commit in sources
# @param criterion the criterion field
# @return the file text
def manual_file(result="passed", cs=CS, criterion="M1-AC-04"):
    return ("---\ncriterion: %s\ntest_cases: [A-01]\nresult: %s\nverified_by: Jane Doe, Customer\n"
            "date: 2026-12-20\nsources:\n  clusterscheduler: %s\n  gcs-extensions: '%s'\n---\n\n"
            "Verified on the customer's cluster.\n" % (criterion, result, cs, EXT[:10]))


## @brief Tests of the combine step
class CombineTest(unittest.TestCase):
    ## @brief Create a scratch directory and write the catalog
    # @return nothing
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.catalog = self.write("catalog.json", catalog())

    ## @brief Remove the scratch directory
    # @return nothing
    def tearDown(self):
        self.tmp.cleanup()

    ## @brief Write a file into the scratch directory
    # @param name the file name
    # @param data a JSON value, or a text
    # @return the path
    def write(self, name, data):
        path = os.path.join(self.tmp.name, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as fd:
            fd.write(data if isinstance(data, str) else json.dumps(data))
        return path

    ## @brief Combine merged runs
    # @param runs the merged results
    # @param manual the manual evidence files, name -> text
    # @param full the run ids given as complete runs of the line (--full); default: all
    # @param same_build True to combine runs with uncommitted changes of the same binaries
    # @return the combined result
    def combined(self, *runs, manual=None, full=None, same_build=False):
        paths = [self.write("%s.json" % r["run_id"], r) for r in runs]
        folder = None
        if manual is not None:
            # a folder of its own per call, so files of an earlier call do not count
            folder = tempfile.mkdtemp(prefix="manual-", dir=self.tmp.name)
            for name, text in manual.items():
                self.write(os.path.join(os.path.basename(folder), name), text)
        if full is None:
            full = [r["run_id"] for r in runs]
        return combine.combine(paths, self.catalog, folder, None, None, full, same_build)

    ## @brief The profile follows the build, the setup and the declared preconditions
    # @return nothing
    def test_profile_derivation(self):
        self.assertEqual(combine.profile(provenance()), [DEBUG])
        self.assertEqual(combine.profile(provenance(tom_stats=True)), [STATS])
        self.assertEqual(combine.profile(provenance(spooling="postgres")),
                         ["Berkeley DB or PostgreSQL spooling"])
        self.assertEqual(combine.profile(provenance(spooling="berkeleydb", tom_stats=True)),
                         [STATS, "Berkeley DB or PostgreSQL spooling"])
        self.assertEqual(combine.profile(provenance("Release", lto=True, declared=["exclusive cluster"])),
                         ["exclusive cluster, Release build with LTO"])
        # without the declaration, or without LTO in effect, the measurement term is missing
        self.assertEqual(combine.profile(provenance("Release", lto=True)), [])
        self.assertEqual(combine.profile(provenance("Release", declared=["exclusive cluster"])), [])
        # nothing is guessed without the build information
        old = provenance()
        del old["build"]
        self.assertEqual(combine.profile(old), [])
        # a setup record of the attempt wins over the invocation's setup
        self.assertEqual(combine.profile(provenance(), {"spooling_method": "berkeleydb"}),
                         ["Berkeley DB or PostgreSQL spooling"])

    ## @brief Runs of the same product source state are combined, the test sources may differ
    # @return nothing
    def test_same_source_combined(self):
        result = self.combined(run("r1", provenance(), []),
                               run("r2", provenance(tom_stats=True, testsuite="4444444444"), []))
        self.assertEqual([r["accepted"] for r in result["runs"]], [True, True])
        self.assertEqual(result["reference"]["sources"][0], {"repo": "clusterscheduler", "commit": CS})
        self.assertEqual(result["runs"][1]["test_sources"][0]["commit"], "4444444444")
        self.assertEqual(result["runs"][1]["profiles"], [{"terms": [STATS], "invocations": 1}])

    ## @brief Another or a dirty product source state is rejected with the reason, never counted
    # @return nothing
    def test_other_or_dirty_source_rejected(self):
        other = "9999999999cccccccccccccccccccccccccccccc"
        result = self.combined(run("r1", provenance(), [unit("inv-r1", "passed", ["A-01"],
                                                             "2026-12-21T10:01:00.000+01:00")]),
                               run("r2", provenance(cs=other), [unit("inv-r2", "failed", ["A-01"],
                                                                     "2026-12-21T11:01:00.000+01:00")]),
                               run("r3", provenance(dirty=True), []))
        runs = {r["run_id"]: r for r in result["runs"]}
        self.assertTrue(runs["r1"]["accepted"])
        self.assertFalse(runs["r2"]["accepted"])
        self.assertIn("other product source state: clusterscheduler 9999999999 instead of 1111111111",
                      runs["r2"]["reason"])
        self.assertEqual(runs["r3"]["reason"], "clusterscheduler had uncommitted changes")
        # the newer red of the rejected run does not count
        self.assertEqual(result["criteria"]["M1-AC-01"]["verdict"], "passed")
        self.assertEqual({u["run_id"] for u in result["units"]}, {"r1"})
        self.assertIn("run r2 rejected: other product source state: clusterscheduler 9999999999 "
                      "instead of 1111111111, gcs-extensions none instead of 2222222222"[:60],
                      "\n".join(result["warnings"]))
        # a dirty first run is no reference: the first clean one is
        result = self.combined(run("d1", provenance(dirty=True), []), run("c1", provenance(), []))
        self.assertEqual(result["reference"]["from"], "run c1")
        # without any clean run nothing is combined
        result = self.combined(run("d2", provenance(dirty=True), []))
        self.assertEqual(result["runs"][0]["reason"], "clusterscheduler had uncommitted changes")
        self.assertEqual(result["reference"], {"sources": [], "product_variant": None, "from": "none"})
        self.assertEqual(result["criteria"]["M1-AC-01"]["verdict"], "open")

    ## @brief With --same-build, runs with uncommitted changes count when they ran the same binaries
    # @return nothing
    def test_same_build(self):
        built = "2026-12-27T10:55:05Z"
        full = run("f1", provenance(dirty=True, build_time=built),
                   [unit("inv-f1", "failed", ["A-01"], "2026-12-27T12:00:00.000+01:00")])
        rerun = run("p1", provenance(dirty=True, build_time=built, testsuite="4444444444"),
                    [unit("inv-p1", "passed", ["A-01"], "2026-12-27T16:50:00.000+01:00")],
                    start="2026-12-27T16:49:00.000+01:00")
        rebuilt = run("p2", provenance(dirty=True, build_time="2026-12-27T18:00:00Z"),
                      [unit("inv-p2", "failed", ["A-01"], "2026-12-27T19:00:00.000+01:00")])
        clean = run("c1", provenance(build_time="2026-12-27T20:00:00Z"), [])
        result = self.combined(full, rerun, rebuilt, clean, same_build=True, full=["f1"])
        runs = {r["run_id"]: r for r in result["runs"]}
        self.assertTrue(runs["f1"]["accepted"])
        self.assertTrue(runs["p1"]["accepted"])
        # another build of the same commits with uncommitted changes may be other binaries
        self.assertEqual(runs["p2"]["reason"], "other build of a state with uncommitted changes: "
                         "lx-amd64 built 2026-12-27T18:00:00Z on build-lx-amd64 instead of lx-amd64 "
                         "built 2026-12-27T10:55:05Z on build-lx-amd64")
        # a clean build of the commits is not the binaries the anchor ran either
        self.assertFalse(runs["c1"]["accepted"])
        self.assertEqual(result["reference"]["from"], "run f1")
        self.assertTrue(result["reference"]["modified"])
        self.assertEqual(result["reference"]["builds"], [{"arch": "lx-amd64", "build_host": "build-lx-amd64",
                                                          "build_time": built}])
        self.assertEqual(runs["f1"]["builds"], result["reference"]["builds"])
        # the rerun's newer pass supersedes the failure of the full run, the rejected red does not count
        self.assertEqual(result["criteria"]["M1-AC-01"]["verdict"], "passed")
        self.assertEqual(result["criteria"]["M1-AC-01"]["cases"]["A-01"]["units"],
                         [["p1", "/ts/checktree/functional/c1", 0]])
        index = render.Report(result, catalog(), False).pages()["index.md"]
        self.assertIn("Combines 2 of 4 runs of one product source state: clusterscheduler `%s`, "
                      "gcs-extensions `%s` with uncommitted changes, binaries lx-amd64 built %s on "
                      "build-lx-amd64 (taken from the run f1)." % (CS, EXT, built), index)
        self.assertIn("and, since they had uncommitted changes, only when it ran the very same binaries", index)
        # without --same-build the same runs are all rejected for their uncommitted changes
        result = self.combined(full, rerun, same_build=False, full=["f1"])
        self.assertEqual([r["reason"] for r in result["runs"]],
                         ["clusterscheduler had uncommitted changes"] * 2)
        # clean runs of one state are combined with --same-build whatever their build times
        result = self.combined(run("c2", provenance(build_time="2026-12-27T08:00:00Z"), []),
                               run("c3", provenance(build_time="2026-12-27T09:00:00Z"), []),
                               same_build=True)
        self.assertEqual([r["accepted"] for r in result["runs"]], [True, True])
        self.assertNotIn("modified", result["reference"])
        # a dirty run without a build time cannot be shown to be the same binaries
        result = self.combined(run("d1", provenance(dirty=True, build_time=built), []),
                               run("d2", provenance(dirty=True), []), same_build=True)
        self.assertEqual(result["runs"][1]["reason"], "other build of a state with uncommitted changes: "
                         "no build time recorded instead of lx-amd64 built %s on build-lx-amd64" % built)

    ## @brief An explicit reference rejects every run of another state
    # @return nothing
    def test_reference_from_command_line(self):
        reference = combine.parse_sources(["clusterscheduler=%s" % CS[:10], "gcs-extensions=%s" % EXT])
        path = self.write("r1.json", run("r1", provenance(cs="8888888888dddd"), []))
        result = combine.combine([path], self.catalog, None, reference)
        self.assertFalse(result["runs"][0]["accepted"])
        self.assertEqual(result["reference"]["from"], "command line")
        with self.assertRaises(combine.InputError):
            combine.parse_sources(["testsuite=1234567"])

    ## @brief Matching green evidence passes a part; a run of another profile does not count for it
    # @return nothing
    def test_matching_green_passes(self):
        result = self.combined(
            run("debug", provenance(), [unit("inv-debug", "passed", ["A-01"], "2026-12-21T10:01:00.000+01:00")]),
            run("stats", provenance(tom_stats=True),
                [unit("inv-stats", "failed", ["A-01"], "2026-12-21T12:01:00.000+01:00"),
                 unit("inv-stats", "passed", ["A-02"], "2026-12-21T12:02:00.000+01:00",
                      check="/ts/checktree/functional/c2")]))
        criteria = result["criteria"]
        self.assertEqual(criteria["M1-AC-01"]["verdict"], "passed")
        self.assertEqual(criteria["M1-AC-01"]["cases"]["A-01"]["units"],
                         [["debug", "/ts/checktree/functional/c1", 0]])
        self.assertEqual(criteria["M1-AC-02"]["verdict"], "passed")
        self.assertEqual(criteria["M1-AC-05"]["verdict"], "passed")
        self.assertEqual(criteria["M1-AC-05"]["units"], [["debug", "/ts/checktree/functional/c1", 0]])

    ## @brief A criterion mapped to the run is decided only by complete runs (--full) of its profile
    # @return nothing
    def test_full_runs_decide_run_criteria(self):
        debug = run("debug", provenance(), [unit("inv-debug", "passed", ["A-01"],
                                                 "2026-12-21T10:01:00.000+01:00")])
        stats = run("stats", provenance(tom_stats=True), [unit("inv-stats", "failed", ["A-02"],
                                                               "2026-12-21T11:01:00.000+01:00")])
        result = self.combined(debug, stats, full=[])
        self.assertEqual(result["criteria"]["M1-AC-05"]["verdict"], "open")
        self.assertEqual(result["criteria"]["M1-AC-05"]["reason"],
                         'no complete run of the line (--full) provides "%s"' % DEBUG)
        # a full run of another profile does not decide it either
        result = self.combined(debug, stats, full=["stats"])
        self.assertEqual(result["criteria"]["M1-AC-05"]["verdict"], "open")
        result = self.combined(debug, stats, full=["debug"])
        self.assertEqual(result["criteria"]["M1-AC-05"]["verdict"], "passed")
        self.assertEqual([r["full"] for r in result["runs"]], [True, False])
        with self.assertRaises(combine.InputError):
            self.combined(debug, full=["nosuchrun"])

    ## @brief A later partial run that failed a unit of the complete run is not hidden behind it
    # @return nothing
    def test_full_run_does_not_hide_newer_red(self):
        full = run("full", provenance(), [
            unit("inv-full", "passed", ["A-01"], "2026-12-21T10:00:00.000+01:00"),
            unit("inv-full", "passed", [], "2026-12-21T10:05:00.000+01:00", check="/ts/checktree/functional/c2")])
        partial = run("partial", provenance(), [
            unit("inv-partial", "failed", ["A-01"], "2026-12-21T12:00:00.000+01:00"),
            unit("inv-partial", "failed", [], "2026-12-21T12:05:00.000+01:00",
                 check="/ts/checktree/functional/other")])
        result = self.combined(full, partial, full=["full"])
        entry = result["criteria"]["M1-AC-05"]
        self.assertEqual(entry["verdict"], "failed")
        # the complete run gives the units, the latest result of each decides; a unit only
        # the partial run executed does not enter
        self.assertEqual(sorted(entry["units"]), [["full", "/ts/checktree/functional/c2", 0],
                                                  ["partial", "/ts/checktree/functional/c1", 0]])
        # the same picture as the profile row and the unit pages of the report
        pages = render.Report(result, catalog(), False).pages()
        self.assertIn("| %s | `full`, `partial` | failed |" % DEBUG, pages["index.md"])
        self.assertIn('- superseded for "%s" by run `partial`' % DEBUG,
                      pages["units/functional.c1-L0--full.md"])
        # once a later complete run passes the unit again, the criterion passes
        again = run("again", provenance(), [
            unit("inv-again", "passed", ["A-01"], "2026-12-21T14:00:00.000+01:00")])
        result = self.combined(full, partial, again, full=["full"])
        self.assertEqual(result["criteria"]["M1-AC-05"]["verdict"], "passed")

    ## @brief An OCS build is rejected against a GCS reference, with the variant as the reason
    # @return nothing
    def test_ocs_build_rejected(self):
        result = self.combined(run("gcs", provenance(), []), run("ocs", provenance(variant="OCS"), []))
        runs = {r["run_id"]: r for r in result["runs"]}
        self.assertTrue(runs["gcs"]["accepted"])
        self.assertEqual(runs["ocs"]["reason"], "product variant OCS instead of GCS")
        self.assertEqual(runs["ocs"]["product_sources"], [{"repo": "clusterscheduler", "commit": CS,
                                                           "dirty": False}])
        # the build's sources alone count: a checkout of gcs-extensions does not make an OCS
        # build a GCS one
        ocs = provenance(variant="OCS")
        ocs["sources"].append({"repo": "gcs-extensions", "commit": EXT[:10], "dirty": False})
        self.assertNotIn("gcs-extensions", combine.product_sources(ocs))
        # without build information the checkouts count
        old = provenance()
        del old["build"]
        self.assertEqual(sorted(combine.product_sources(old)), ["clusterscheduler", "gcs-extensions"])
        # a reference of clusterscheduler alone: GCS runs are rejected, with a hint
        path = self.write("gcs.json", run("gcs", provenance(), []))
        result = combine.combine([path], self.catalog, None,
                                 combine.parse_sources(["clusterscheduler=%s" % CS]))
        self.assertFalse(result["runs"][0]["accepted"])
        self.assertIn("hint: the runs are GCS builds", "\n".join(result["warnings"]))

    ## @brief A criterion without preconditions stays open
    # @return nothing
    def test_criterion_without_preconditions_open(self):
        cat = catalog()
        del cat["criteria"][0]["preconditions"]
        self.catalog = self.write("catalog.json", cat)
        result = self.combined(run("debug", provenance(), [
            unit("inv-debug", "passed", ["A-01"], "2026-12-21T10:01:00.000+01:00")]))
        self.assertEqual(result["criteria"]["M1-AC-01"]["verdict"], "open")
        self.assertIn("names no preconditions", result["criteria"]["M1-AC-01"]["reason"])

    ## @brief Per unit the latest matching result counts: a newer red beats an older green
    # @return nothing
    def test_newer_red_wins(self):
        older = run("a", provenance(), [unit("inv-a", "passed", ["A-01"], "2026-12-21T10:00:00.000+01:00")])
        newer = run("b", provenance(), [unit("inv-b", "failed", ["A-01"], "2026-12-21T11:00:00.000+01:00")])
        self.assertEqual(self.combined(older, newer)["criteria"]["M1-AC-01"]["verdict"], "failed")
        # the order of the inputs does not matter, the time does
        self.assertEqual(self.combined(newer, older)["criteria"]["M1-AC-01"]["verdict"], "failed")
        newer["units"][0]["verdict"] = "passed"
        newer["units"][0]["functions"][0]["verdict"] = "passed"
        older["units"][0]["verdict"] = "failed"
        older["units"][0]["functions"][0]["verdict"] = "failed"
        self.assertEqual(self.combined(older, newer)["criteria"]["M1-AC-01"]["verdict"], "passed")

    ## @brief A part without matching evidence stays open, never passes
    # @return nothing
    def test_no_matching_evidence_open(self):
        result = self.combined(run("debug", provenance(), [
            unit("inv-debug", "passed", ["A-01", "A-02", "A-03"], "2026-12-21T10:00:00.000+01:00")]))
        criteria = result["criteria"]
        self.assertEqual(criteria["M1-AC-02"]["verdict"], "open")
        self.assertEqual(criteria["M1-AC-02"]["reason"],
                         'no run of the combination provides "statistics build": A-02')
        self.assertEqual(criteria["M1-AC-03"]["verdict"], "open")
        self.assertEqual(criteria["M1-AC-03"]["reason"], 'no run can provide "every build host" yet: A-03')

    ## @brief A module test takes the profile of the testsuite invocation that ran it
    # @return nothing
    def test_module_test_profile(self):
        merged = run("r1", provenance(tom_stats=True), [])
        merged["invocations"].append({"invocation_id": "mt-1", "attempt": 0, "producer": "module_test",
                                      "start": "2026-12-21T10:05:00.000+01:00",
                                      "provenance": {"ts_host": "host-0031",
                                                     "binary": "/inst/testbin/lx-amd64/test_x"}})
        merged["units"].append(unit("mt-1", "passed", ["A-02"], "2026-12-21T10:06:00.000+01:00",
                                    check="test_x"))
        result = self.combined(merged)
        self.assertEqual(result["criteria"]["M1-AC-02"]["verdict"], "passed")
        self.assertEqual([u["profile"] for u in result["units"]], [[STATS]])
        # only the build counts: a Debug build is a regular run whatever the spooling of the
        # testsuite invocation, and a module test never provides a spooling or cluster term
        merged = run("r2", provenance(spooling="postgres"), [])
        merged["invocations"].append({"invocation_id": "mt-2", "attempt": 0, "producer": "module_test",
                                      "start": "2026-12-21T10:05:00.000+01:00",
                                      "provenance": {"ts_host": "host-0031",
                                                     "binary": "/inst/testbin/lx-amd64/test_x"}})
        merged["units"].append(unit("mt-2", "passed", ["A-01"], "2026-12-21T10:06:00.000+01:00",
                                    check="test_x"))
        result = self.combined(merged)
        self.assertEqual(result["runs"][0]["profiles"],
                         [{"terms": ["Berkeley DB or PostgreSQL spooling"], "invocations": 1},
                          {"terms": [DEBUG], "invocations": 1}])
        self.assertEqual(result["criteria"]["M1-AC-01"]["verdict"], "passed")
        self.assertEqual(combine.profile(provenance("Release", lto=True, spooling="berkeleydb",
                                                    declared=["exclusive cluster"]), None, True), [])

    ## @brief Manual evidence decides a manual criterion: passed, failed or missing
    # @return nothing
    def test_manual_evidence(self):
        base = run("r1", provenance(), [])
        self.assertEqual(self.combined(base, manual={"M1-AC-04.md": manual_file()})
                         ["criteria"]["M1-AC-04"]["verdict"], "passed")
        result = self.combined(base, manual={"M1-AC-04.md": manual_file("failed")})
        self.assertEqual(result["criteria"]["M1-AC-04"]["verdict"], "failed")
        result = self.combined(base, manual={})
        self.assertEqual(result["criteria"]["M1-AC-04"]["verdict"], "open")
        self.assertIn("manual/templates/M1-AC-04.md", result["criteria"]["M1-AC-04"]["reason"])
        self.assertEqual(result["templates"], ["M1-AC-04"])
        # another product source state, a criterion not verified by hand, a bad result
        result = self.combined(base, manual={
            "a.md": manual_file(cs="7777777777"), "b.md": manual_file(criterion="M1-AC-01"),
            "c.md": manual_file("maybe"), "d.md": "no front matter\n"})
        reasons = {m["file"]: m["reason"] for m in result["manual"]}
        self.assertIn("other product source state", reasons["a.md"])
        self.assertEqual(reasons["b.md"], "criterion M1-AC-01 is not verified manually")
        self.assertIn("result must be passed or failed", reasons["c.md"])
        self.assertIn("no front matter", reasons["d.md"])
        self.assertEqual(result["criteria"]["M1-AC-04"]["verdict"], "open")

    ## @brief Malformed field types are rejected, never stored, and never break the renderer
    # @return nothing
    def test_manual_field_types(self):
        good = manual_file()
        files = {
            "list-criterion.md": good.replace("criterion: M1-AC-04", "criterion: [M1-AC-04]"),
            "map-result.md": good.replace("result: passed", "result: {a: b}"),
            "list-date.md": good.replace("date: 2026-12-20", "date: [2026-12-20]"),
            "list-verified.md": good.replace("verified_by: Jane Doe, Customer", "verified_by: [a, b]"),
            "scalar-sources.md": good.replace("sources:\n  clusterscheduler: %s\n  gcs-extensions: '%s'\n"
                                              % (CS, EXT[:10]), "sources: %s\n" % CS),
            "map-cases.md": good.replace("test_cases: [A-01]", "test_cases: {A-01: x}"),
            "short-date.md": good.replace("date: 2026-12-20", "date: 2026-12-9"),
            "bad-day.md": good.replace("date: 2026-12-20", "date: 2026-02-30"),
            "single-case.md": good.replace("test_cases: [A-01]", "test_cases: A-01")}
        result = self.combined(run("r1", provenance(), []), manual=files)
        entries = {m["file"]: m for m in result["manual"]}
        self.assertEqual(entries["list-criterion.md"]["reason"], "criterion must be a single value")
        self.assertNotIn("criterion", entries["list-criterion.md"])
        self.assertEqual(entries["map-result.md"]["reason"], "result must be a single value")
        self.assertEqual(entries["list-date.md"]["reason"], "date must be a single value")
        self.assertEqual(entries["list-verified.md"]["reason"], "verified_by must be a single value")
        self.assertEqual(entries["scalar-sources.md"]["reason"], "sources must map repositories to commits")
        self.assertEqual(entries["map-cases.md"]["reason"], "test_cases must be a list of test IDs")
        self.assertEqual(entries["short-date.md"]["reason"], "date must be written YYYY-MM-DD, not 2026-12-9")
        self.assertEqual(entries["bad-day.md"]["reason"], "date 2026-02-30 is no valid day")
        # a single test ID counts as a list of one
        self.assertTrue(entries["single-case.md"]["accepted"])
        self.assertEqual(entries["single-case.md"]["test_cases"], ["A-01"])
        # rejected entries keep no raw fields
        for name, entry in entries.items():
            if not entry["accepted"]:
                self.assertLessEqual(set(entry), {"file", "accepted", "reason", "criterion"}, name)
        pages = render.Report(result, catalog(), True).pages()
        for name in files:
            self.assertIn("manual/%s" % name, pages)
        self.assertIn("rejected: criterion must be a single value", pages["manual/list-criterion.md"])
        # even a hand-made entry with odd types renders
        odd = {"file": "x.md", "criterion": ["a"], "test_cases": "A-01", "sources": ["x"],
               "summary": 5, "accepted": False, "reason": "odd"}
        self.assertIn("No summary given.", render.Report(dict(result, manual=[odd]), catalog(),
                                                         False).manual_page(odd))

    ## @brief The latest date counts; on the same date a failed file wins
    # @return nothing
    def test_manual_date_order(self):
        older = manual_file().replace("date: 2026-12-20", "date: 2026-12-09")
        newer = manual_file("failed").replace("date: 2026-12-20", "date: 2026-12-10")
        result = self.combined(run("r1", provenance(), []), manual={"a.md": newer, "b.md": older})
        self.assertEqual(result["criteria"]["M1-AC-04"]["verdict"], "failed")
        self.assertEqual(result["criteria"]["M1-AC-04"]["evidence"], "a.md")
        # the newer one passed: it counts, though the file name sorts first
        older = manual_file("failed").replace("date: 2026-12-20", "date: 2026-12-09")
        newer = manual_file().replace("date: 2026-12-20", "date: 2026-12-10")
        result = self.combined(run("r1", provenance(), []), manual={"a.md": newer, "z.md": older})
        self.assertEqual(result["criteria"]["M1-AC-04"]["verdict"], "passed")
        # same date: failed wins whatever the file names
        result = self.combined(run("r1", provenance(), []), manual={
            "a.md": manual_file("failed"), "z.md": manual_file()})
        self.assertEqual(result["criteria"]["M1-AC-04"]["verdict"], "failed")

    ## @brief The front matter parser reads lists, maps and quoted values
    # @return nothing
    def test_parse_manual(self):
        fields, summary = combine.parse_manual(manual_file())
        self.assertEqual(fields["test_cases"], ["A-01"])
        self.assertEqual(fields["sources"], {"clusterscheduler": CS, "gcs-extensions": EXT[:10]})
        self.assertEqual(summary, "Verified on the customer's cluster.")
        fields, _ = combine.parse_manual("---\ntest_cases:\n  - A-01\n  - A-02\n"
                                         "sources: {clusterscheduler: abc1234}\n---\n")
        self.assertEqual(fields["test_cases"], ["A-01", "A-02"])
        self.assertEqual(fields["sources"], {"clusterscheduler": "abc1234"})
        with self.assertRaises(ValueError):
            combine.parse_manual("---\ncriterion: x\n")
        # the template the renderer writes is read back, with its sources filled in
        template = render.manual_template(catalog()["criteria"][3],
                                          [{"repo": "clusterscheduler", "commit": CS}])
        fields, _ = combine.parse_manual(template)
        self.assertEqual(fields["criterion"], "M1-AC-04")
        self.assertEqual(fields["sources"], {"clusterscheduler": CS})
        self.assertIsNone(fields["result"])

    ## @brief The renderer reads the combined result: runs, evidence, manual pages, run-tagged units
    # @return nothing
    def test_render_combined(self):
        other = "9999999999cccccccccccccccccccccccccccccc"
        result = self.combined(
            run("debug-old", provenance(), [unit("inv-debug-old", "failed", ["A-01"],
                                                 "2026-12-21T09:01:00.000+01:00")]),
            run("debug", provenance(), [unit("inv-debug", "passed", ["A-01"], "2026-12-21T10:01:00.000+01:00")]),
            run("stats", provenance(tom_stats=True),
                [unit("inv-stats", "passed", ["A-01", "A-02"], "2026-12-21T12:01:00.000+01:00")]),
            run("old", provenance(cs=other), []),
            manual={"M1-AC-04.md": manual_file()})
        report = render.Report(result, catalog(), False)
        pages = report.pages()
        index = pages["index.md"]
        self.assertIn("# Combined test report debug-old+debug+stats", index)
        self.assertIn("Combines 3 of 4 runs of one product source state: clusterscheduler `%s`" % CS, index)
        self.assertIn("| `old` | **rejected**: other product source state:", index)
        self.assertIn("| [M1-AC-04.md](manual/M1-AC-04.md) | M1-AC-04 | passed |", index)
        # every run executed c1: one unit page per run; per profile the latest decides
        self.assertIn("units/functional.c1-L0--debug.md", pages)
        self.assertIn("units/functional.c1-L0--stats.md", pages)
        self.assertIn("## Superseded results", index)
        self.assertIn("| [functional/c1](units/functional.c1-L0--debug-old.md) | 0 | `debug-old` | failed |",
                      index)
        self.assertIn('- superseded for "%s" by run `debug`' % DEBUG,
                      pages["units/functional.c1-L0--debug-old.md"])
        debug_page = pages["units/functional.c1-L0--debug.md"]
        self.assertIn('- latest result of this unit for "%s"' % DEBUG, debug_page)
        self.assertIn("- evidence for [M1-AC-01](../milestones/M1.md#m1-ac-01), "
                      "[M1-AC-05](../milestones/M1.md#m1-ac-05)", debug_page)
        # the result line keeps the profiles apart
        self.assertIn("| %s | `debug` | passed | 1 passed |" % DEBUG, index)
        self.assertIn("| %s | `stats` | passed | 1 passed |" % STATS, index)
        unit_page = pages["units/functional.c1-L0--stats.md"]
        self.assertIn("| Run | `stats` |", unit_page)
        self.assertIn("| Precondition profile | statistics build |", unit_page)
        self.assertIn("| Ran on | cluster [p8064 (state ", unit_page)
        milestone = pages["milestones/M1.md"]
        self.assertIn("| [M1-AC-01](#m1-ac-01) | debug | %s | [A-01](../cases/A-01.md) | **passed** |" % DEBUG,
                      milestone)
        self.assertIn("| [M1-AC-04](#m1-ac-04) | by hand | %s | manual | **passed** |" % combine.MANUAL_TERM,
                      milestone)
        self.assertIn("| `debug` | Debug build, regular test run | [p8064 (state ", milestone)
        self.assertIn("- [M1-AC-04.md](../manual/M1-AC-04.md): passed, verified by Jane Doe, Customer "
                      "on 2026-12-20 (counted)", milestone)
        self.assertIn("Open: no run can provide \"every build host\" yet: A-03.", milestone)
        self.assertIn("| Status | counted |", pages["manual/M1-AC-04.md"])
        self.assertIn("Verified on the customer's cluster.", pages["manual/M1-AC-04.md"])
        self.assertIn("  clusterscheduler: %s" % CS, pages["manual/templates/M1-AC-04.md"])
        case = pages["cases/A-01.md"]
        self.assertIn("| Check | Level | Run | Function | Relation | Verdict | Cluster | Evidence |", case)
        self.assertIn("| `debug` | `f1` | covers | passed | [p8064 (state ", case)
        self.assertEqual(case.count("| yes |"), 1, case)
        self.assertIn("| statistics build | a build with the list statistics", pages["guide.md"])
        # the debug run's result is the evidence of M1-AC-01 (profile), the stats run's the
        # latest of the unit overall
        self.assertEqual(report.case_verdict("A-01"), "passed")

    ## @brief Two run ids that give the same file name get unit pages of their own
    # @return nothing
    def test_run_page_names_unique(self):
        result = self.combined(
            run("a/b", provenance(), [unit("inv-a/b", "passed", ["A-01"], "2026-12-21T10:00:00.000+01:00")]),
            run("a_b", provenance(), [unit("inv-a_b", "passed", ["A-01"], "2026-12-21T11:00:00.000+01:00")]))
        pages = render.Report(result, catalog(), False).pages()
        units = sorted(p for p in pages if p.startswith("units/"))
        self.assertEqual(len(units), 2)
        self.assertEqual(units, sorted({"units/functional.c1-L0--a_b-%s.md" % render.short_hash(r)
                                        for r in ("a/b", "a_b")}))

    ## @brief The command line: written result, exit status 1 on a failed criterion, 2 on bad input
    # @return nothing
    def test_main(self):
        good = self.write("g.json", run("g", provenance(), [
            unit("inv-g", "passed", ["A-01"], "2026-12-21T10:00:00.000+01:00")]))
        bad = self.write("b.json", run("b", provenance(), [
            unit("inv-b", "failed", ["A-01"], "2026-12-21T10:00:00.000+01:00")]))
        out = os.path.join(self.tmp.name, "combined.json")
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(combine.main([good, "--catalog", self.catalog, "-o", out]), 0)
            with open(out, encoding="utf-8") as fd:
                self.assertEqual(json.load(fd)["format"], "ts-report/combined/1")
            self.assertEqual(combine.main([bad, "--catalog", self.catalog, "-o", out]), 1)
            self.assertEqual(combine.main([self.catalog, "--catalog", self.catalog, "-o", out]), 2)
            self.assertEqual(combine.main([good, "--catalog", self.catalog, "--manual",
                                           os.path.join(self.tmp.name, "missing"), "-o", out]), 2)
            # the renderer takes the combined result through its own entry point
            self.assertEqual(combine.main([good, "--catalog", self.catalog, "-o", out]), 0)
            self.assertEqual(render.main([out, "--catalog", self.catalog, "--audience", "external",
                                          "-o", os.path.join(self.tmp.name, "report")]), 0)
        self.assertTrue(os.path.isfile(os.path.join(self.tmp.name, "report", "environment",
                                                    "clusters", "p8064.md")))


if __name__ == "__main__":
    unittest.main()
