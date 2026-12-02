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

# Client JSV of jsv_issues_line_above_128k (CS-3294), Python version: see jsv_line_128k.sh.

import sys
from os import getenv

sys.path.append("%s/util/resources/jsv" % getenv("SGE_ROOT"))
from JSV import JSV

SIZE = 200000
jsv = JSV()


def on_start() -> None:
    jsv.send("SEND ENV")


def on_verify() -> None:
    length = len(jsv.get_env("JSV_IN_LONG"))
    if length != SIZE:
        jsv.reject("JSV_IN_LONG has %d characters instead of %d" % (length, SIZE))
        return
    jsv.add_env("JSV_OUT_LONG", "z" * SIZE)
    jsv.correct("added JSV_OUT_LONG")


jsv.on_start = on_start
jsv.on_verify = on_verify
jsv.main()
