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

# Pe task of the tightly integrated job of the check ckpt_migration_pe_tasks.
#
# Writes its pid into the file "task.pid" and creates the file "task.started" in the work directory,
# then runs until it is killed. The check also runs it as a plain batch job.
#
# usage: pe_tasks_task.sh <work_dir>

dir="$1"

echo $$ > "$dir/task.pid"
touch "$dir/task.started"
while true; do
   sleep 1
done
