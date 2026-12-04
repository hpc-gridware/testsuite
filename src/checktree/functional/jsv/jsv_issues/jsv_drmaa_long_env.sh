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

# Server JSV of jsv_issues_drmaa_long_env (GS-107), Bourne shell version: requests
# the job environment and rejects the job unless JSV_LONG_ENV arrived with its full
# length of 30000 characters. Up to 9.1.8 jsv_include.sh cut the ENV line of this
# variable at 8 KiB and answered ERROR.

size=30000

jsv_on_start()
{
   jsv_send_env
}

jsv_on_verify()
{
   length=`jsv_get_env JSV_LONG_ENV | tr -d '\n' | wc -c | tr -d ' '`
   if [ "$length" != "$size" ]; then
      jsv_reject "JSV_LONG_ENV has $length characters instead of $size"
      return
   fi
   jsv_accept "JSV_LONG_ENV arrived complete"
}

. ${SGE_ROOT}/util/resources/jsv/jsv_include.sh

jsv_main
