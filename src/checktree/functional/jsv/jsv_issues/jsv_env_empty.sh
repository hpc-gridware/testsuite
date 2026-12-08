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

# Client and server JSV of jsv_issues_env_empty_value (CS-3421), Bourne shell
# version: sets job environment variables to the empty value. The library
# sends such a value as "ENV ADD JSV_EMPTY " with a trailing blank.
#
#   JSV_EMPTY     added with the empty value
#   JSV_MODIFIED  set with -v to "old", modified to the empty value
#   JSV_DELETED   set with -v to "gone", deleted
#   JSV_NONEMPTY  added with the value "value"

jsv_on_start()
{
   jsv_send_env
}

jsv_on_verify()
{
   jsv_add_env JSV_EMPTY ""
   jsv_mod_env JSV_MODIFIED ""
   jsv_del_env JSV_DELETED
   jsv_add_env JSV_NONEMPTY "value"
   jsv_correct "set the empty values"
}

. ${SGE_ROOT}/util/resources/jsv/jsv_include.sh

jsv_main
