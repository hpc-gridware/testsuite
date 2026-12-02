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

# Client JSV of jsv_issues_sub_bracket (CS-3305), Python version: see jsv_sub_bracket.sh.

import sys
from os import getenv

sys.path.append("%s/util/resources/jsv" % getenv("SGE_ROOT"))
from JSV import JSV

jsv = JSV()


def on_verify() -> None:
    if jsv.sub_is_param("l_hard", "h_vmem"):
        jsv.reject("h_vmem visible")
    else:
        jsv.reject("h_vmem hidden")


jsv.on_verify = on_verify
jsv.main()
