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

# Master task of the tightly integrated job of the check ckpt_migration_pe_tasks.
#
# Starts one pe task with qrsh -inherit on the first host of the job and waits for it. The pe task
# runs until it is killed.
#
# usage: pe_tasks_job.sh <qrsh_binary> <pe_task_script> <work_dir>

qrsh="$1"
task="$2"
dir="$3"

host=`head -1 "$PE_HOSTFILE" | cut -d" " -f1`
echo "master $$ starts a pe task on $host"
"$qrsh" -inherit -nostdin "$host" /bin/sh "$task" "$dir" < /dev/null &
wait
exit 0
