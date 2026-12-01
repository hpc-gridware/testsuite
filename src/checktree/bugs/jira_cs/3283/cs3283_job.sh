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

# CS-3283: job script of the check.
#
# Usage: cs3283_job.sh <log> <file>
#
# Appends "job start <pid>" to <log> and runs until <file> exists, at most 600 seconds.

log="$1"
file="$2"

echo "job start $$" >> "$log"
i=0
while [ ! -f "$file" ] && [ $i -lt 600 ]; do
   sleep 1
   i=`expr $i + 1`
done
rm -f "$file"
exit 0
