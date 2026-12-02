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

# Client JSV of jsv_issues_line_above_128k (CS-3294, CS-3297), Bourne shell version:
# requests the job environment, rejects the job unless JSV_IN_LONG arrived with
# its full length of 200000 characters, and adds JSV_OUT_LONG of 200000 characters.

size=200000

jsv_on_start()
{
   jsv_send_env
}

jsv_on_verify()
{
   length=`jsv_get_env JSV_IN_LONG | tr -d '\n' | wc -c | tr -d ' '`
   if [ "$length" != "$size" ]; then
      jsv_reject "JSV_IN_LONG has $length characters instead of $size"
      return
   fi
   # dd and tr instead of head -c, which the Bourne shell hosts do not have
   long=`dd if=/dev/zero bs=1000 count=200 2>/dev/null | tr '\000' 'z'`
   jsv_add_env JSV_OUT_LONG "$long"
   jsv_correct "added JSV_OUT_LONG"
}

. ${SGE_ROOT}/util/resources/jsv/jsv_include.sh

jsv_main
