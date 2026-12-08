#!/usr/bin/python3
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

# Server JSV of jsv_issues_job_state (CS-3415), built on JSV.py; see jsv_job_state.sh.

import os
import sys

sys.path.append("%s/util/resources/jsv" % os.getenv("SGE_ROOT"))
from JSV import JSV

jsv = JSV()


def on_start() -> None:
    jsv.send("SEND ENV")


def on_verify() -> None:
    if jsv.get_param("N") == "first":
        jsv.add_env("JSV_ADDED", "1")
        jsv.set_param("CMDARG5", "x")
        jsv.correct("first")
        return
    leaked = ""
    for e in ("JSV_LEAK_IN", "JSV_ADDED"):
        if jsv.is_env(e):
            leaked += " env:" + e
    for p in ("CMDARG1", "CMDARG5", "bamount"):
        if jsv.is_param(p):
            leaked += " param:" + p
    if leaked:
        jsv.reject("leaked" + leaked)
    else:
        jsv.accept("clean")


jsv.on_start = on_start
jsv.on_verify = on_verify
jsv.main()
