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

# Server JSV of jsv_issues_stale_answer (CS-3415): renames every job to
# from_<name> and writes "<pid> <name>" for every job it verifies to the file
# $0.jobs, so the test can tell which process verified which job.
# For the job named "trigger" it first sends "PARAM b maybe", which qmaster
# rejects; the PARAM and RESULT lines written after it must be read by qmaster
# as part of the rejected answer and never reach the next job.
# For the job named "badstate" the RESULT line has a state qmaster does not
# know; it rejects the job and keeps the process.
# For the job named "extra" it writes two more lines after its RESULT line,
# which must not reach the next job either.

name=""
while read -r line; do
   case "$line" in
      START)
         echo "STARTED"
         ;;
      "PARAM N "*)
         name="${line#PARAM N }"
         ;;
      BEGIN)
         echo "$$ $name" >> "$0.jobs"
         if [ "$name" = "trigger" ]; then
            echo "PARAM b maybe"
         fi
         echo "PARAM N from_$name"
         if [ "$name" = "badstate" ]; then
            echo "RESULT STATE MAYBE"
         else
            echo "RESULT STATE CORRECT"
         fi
         if [ "$name" = "extra" ]; then
            echo "PARAM N from_extra_late"
            echo "RESULT STATE CORRECT"
         fi
         name=""
         ;;
      QUIT)
         exit 0
         ;;
   esac
done
