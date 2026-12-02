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

# Server JSV of jsv_issues_server_jsv_credentials (CS-3309) and
# jsv_issues_server_jsv_signals (CS-3317): when it starts, it writes its uid,
# its groups and its blocked signals (Linux) to /tmp/<name of this script>.identity
# on the master host, then accepts every job. The check runs a copy with a new name
# each time, so that every call gets a new JSV process and a file of its own.

PATH=/bin:/usr/bin

out=/tmp/`basename $0`.identity
{
   echo "uid=`id -u`"
   echo "groups=`id -G`"
   if [ -r /proc/$$/status ]; then
      grep '^SigBlk' /proc/$$/status
   fi
} > $out.$$ 2>/dev/null
mv -f $out.$$ $out

jsv_on_start()
{
   return
}

jsv_on_verify()
{
   jsv_accept "Job is accepted"
}

. ${SGE_ROOT}/util/resources/jsv/jsv_include.sh

jsv_main
