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

# Client JSV of jsv_issues_sub_bracket (CS-3305), Bourne shell version: tells in
# its reject message whether h_vmem of the hard resource list is visible after
# a value with an unmatched "]".

jsv_on_start()
{
   return
}

jsv_on_verify()
{
   if [ "`jsv_sub_is_param l_hard h_vmem`" = "true" ]; then
      jsv_reject "h_vmem visible"
   else
      jsv_reject "h_vmem hidden"
   fi
}

. ${SGE_ROOT}/util/resources/jsv/jsv_include.sh

jsv_main
