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

# Server JSV of jsv_issues_job_state (CS-3415), built on jsv_include.tcl; see jsv_job_state.sh.

source "$env(SGE_ROOT)/util/resources/jsv/jsv_include.tcl"

## @brief Ask for the job environment
#
# @return none
proc jsv_on_start {} {
   jsv_send_env
}

## @brief Change the job "first", report values of an earlier job in every other one
#
# @return none
proc jsv_on_verify {} {
   if {[jsv_get_param N] eq "first"} {
      jsv_add_env JSV_ADDED 1
      jsv_set_param CMDARG5 x
      jsv_correct "first"
      return
   }
   set leaked ""
   foreach e {JSV_LEAK_IN JSV_ADDED} {
      if {[jsv_is_env $e]} {
         append leaked " env:$e"
      }
   }
   foreach p {CMDARG1 CMDARG5 bamount} {
      if {[jsv_is_param $p]} {
         append leaked " param:$p"
      }
   }
   if {$leaked ne ""} {
      jsv_reject "leaked$leaked"
   } else {
      jsv_accept "clean"
   }
}

jsv_main
