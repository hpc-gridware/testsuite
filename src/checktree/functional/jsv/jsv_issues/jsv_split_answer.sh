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

# Client JSV of jsv_issues_split_answer (CS-3308): speaks the JSV protocol
# without a library and writes its RESULT line in two parts with a pause
# between them, as a script does that writes a long line in several writes.

while read -r line; do
   case "$line" in
      START)
         echo "STARTED"
         ;;
      BEGIN)
         printf 'RESULT STATE ACC'
         sleep 2
         printf 'EPT written in two parts\n'
         ;;
      QUIT)
         exit 0
         ;;
   esac
done
