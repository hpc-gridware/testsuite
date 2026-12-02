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

# Array task of the CS-3296 check: one task runs, the others exit with 100, which puts them into
# error state.
#
# usage: cs3296_job.sh <task id> <its runtime>
#        a task id of 0 lets all tasks exit with 100

if [ "$SGE_TASK_ID" = "$1" ]; then
   sleep "$2"
   exit 0
fi
exit 100
