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

# Client JSV of the jsv_issues checks for the shell JSV library. It requests
# the job environment, and the job variable JSV_TEST selects what it does:
#
#   set_value (CS-3298)  appends "_x" to the job variable JSV_VALUE with
#                        jsv_mod_env; the value must be stored and sent back
#                        unchanged, never run as shell code
#   get_value (CS-3306)  copies the job variable JSV_VALUE to JSV_COPY; the
#                        getter must return the value unchanged: no wildcard
#                        expansion, no word splitting, no backslash sequences
#   env_roundtrip (CS-3315) copies JSV_VALUE to JSV_COPY and adds JSV_NL with
#                        a line break; both must reach the job unchanged
#   send_env (CS-3301)   only requests the environment and accepts the job
#   del_param (CS-3307)  deletes the account (-A) with jsv_del_param; only the
#                        parameter may be deleted, not the variables named in
#                        its value

jsv_on_start()
{
   jsv_send_env
}

jsv_on_verify()
{
   case "`jsv_get_env JSV_TEST`" in
      set_value)
         value=`jsv_get_env JSV_VALUE`
         jsv_mod_env JSV_VALUE "${value}_x"
         jsv_correct "modified JSV_VALUE"
         ;;
      get_value)
         jsv_add_env JSV_COPY "`jsv_get_env JSV_VALUE`"
         jsv_correct "added JSV_COPY"
         ;;
      env_roundtrip)
         jsv_add_env JSV_COPY "`jsv_get_env JSV_VALUE`"
         jsv_add_env JSV_NL "x
y"
         jsv_correct "added JSV_COPY and JSV_NL"
         ;;
      del_param)
         jsv_del_param A
         jsv_correct "deleted the account"
         ;;
      *)
         jsv_accept "nothing to do"
         ;;
   esac
}

. ${SGE_ROOT}/util/resources/jsv/jsv_include.sh

jsv_main
