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

# JSV that modifies list attributes of a job, for checking the qstat -j -xml output of
# lists created by a JSV

jsv_on_start()
{
   return
}

jsv_on_verify()
{
   jsv_add_env XML_JSV_VAR 1
   jsv_set_param o /dev/null
   jsv_set_param ac "xml_jsv=1"
   jsv_correct "job modified by the JSV"
   return
}

. ${SGE_ROOT}/util/resources/jsv/jsv_include.sh

jsv_main
