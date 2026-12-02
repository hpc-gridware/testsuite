#!/usr/bin/tclsh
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

# Client JSV of jsv_issues_sub_bracket (CS-3305), Tcl version: see jsv_sub_bracket.sh.

set sge_root $env(SGE_ROOT)
set sge_arch [exec $sge_root/util/arch]
source "$sge_root/util/resources/jsv/jsv_include.tcl"

proc jsv_on_start {} {
}

proc jsv_on_verify {} {
   if {[jsv_sub_is_param "l_hard" "h_vmem"] == 1} {
      jsv_reject "h_vmem visible"
   } else {
      jsv_reject "h_vmem hidden"
   }
}

jsv_main
