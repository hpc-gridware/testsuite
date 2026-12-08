#!/bin/sh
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

# Server JSV of jsv_issues_job_state (CS-3415), built on jsv_include.sh. The job
# "first" gets an environment variable and a parameter that is not in the fixed
# parameter list of the library; every other job is rejected with the names of
# the values of an earlier job the JSV still sees, and accepted if there are none.

jsv_on_start()
{
   jsv_send_env
}

jsv_on_verify()
{
   if [ "`jsv_get_param N`" = "first" ]; then
      jsv_add_env JSV_ADDED 1
      jsv_set_param CMDARG5 x
      jsv_correct "first"
      return
   fi
   leaked=""
   for e in JSV_LEAK_IN JSV_ADDED; do
      if [ "`jsv_is_env $e`" = "true" ]; then
         leaked="$leaked env:$e"
      fi
   done
   for p in CMDARG1 CMDARG5 bamount; do
      if [ "`jsv_is_param $p`" = "true" ]; then
         leaked="$leaked param:$p"
      fi
   done
   if [ -n "$leaked" ]; then
      jsv_reject "leaked$leaked"
   else
      jsv_accept "clean"
   fi
}

. ${SGE_ROOT}/util/resources/jsv/jsv_include.sh

jsv_main
