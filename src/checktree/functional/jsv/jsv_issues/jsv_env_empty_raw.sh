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

# Client and server JSV of jsv_issues_env_empty_value (CS-3421): speaks the
# JSV protocol without a library and sends the empty values in both forms a
# raw JSV may use, without a value ("ENV ADD JSV_EMPTY") and with a trailing
# blank ("ENV MOD JSV_MODIFIED "). See jsv_env_empty.sh for the variables.

while read -r line; do
   case "$line" in
      START)
         echo "STARTED"
         ;;
      BEGIN)
         echo "ENV ADD JSV_EMPTY"
         echo "ENV MOD JSV_MODIFIED "
         echo "ENV DEL JSV_DELETED"
         echo "ENV ADD JSV_NONEMPTY value"
         echo "RESULT STATE CORRECT set the empty values"
         ;;
      QUIT)
         exit 0
         ;;
   esac
done
