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

# CS-3596: the master task of a tightly integrated job starts a pe task which sge_execd has to
# refuse because it cannot spool the job. The check says when through files in <marker_dir>:
# the job waits for "go1" before the task and writes "done1" after it, then waits for "go2"
# before it ends, so that the check can take back the blocked spool file first.
#
# exit status: 0 as expected, 2 the task was not refused, 5 timeout waiting for the check
#
# usage: cs3596_job.sh <qrsh_binary> <marker_dir>

qrsh=$1
dir=$2
host=`head -1 $PE_HOSTFILE | cut -d " " -f 1`

wait_for() {
   count=0
   while [ ! -f "$dir/$1" ]; do
      count=`expr $count + 1`
      [ $count -gt 300 ] && exit 5
      sleep 1
   done
}

wait_for go1
$qrsh -inherit $host /bin/true
status=$?
echo "pe task exited with $status"
touch "$dir/done1"

wait_for go2
[ $status -eq 0 ] && exit 2
exit 0
