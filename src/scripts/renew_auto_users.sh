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

# Moves the expired delete_time of the auto users in a backup (saved with save_config.sh) into
# the future (CS-3226).
#
# A backup stores the delete_time of an auto user as an absolute time. Once it has passed,
# load_config.sh loads users that the qmaster deletes again at its next cleanup pass.
#
# usage: renew_auto_users.sh [-n] <backup_dir> <now> <delete_time>
#
#   -n           list the users with an expired delete_time, change nothing
#   backup_dir   the backup, whose users/ directory is changed in place
#   now          the current time in microseconds since the epoch
#   delete_time  the delete_time in microseconds since the epoch the expired ones get
#
# Prints the name of each user whose delete_time is not 0 and not later than <now>.

dry_run=0
if [ "$1" = "-n" ]; then
   dry_run=1
   shift
fi
if [ $# -ne 3 ]; then
   echo "usage: $0 [-n] <backup_dir> <now> <delete_time>" >&2
   exit 1
fi
backup_dir=$1
now=$2
delete_time=$3

if [ ! -d "$backup_dir/users" ]; then
   exit 0
fi

for file in "$backup_dir"/users/*; do
   [ -f "$file" ] || continue
   # awk compares as doubles, exact for times in microseconds up to the year 2255
   expired=`awk -v now="$now" '$1 == "delete_time" && $2 + 0 > 0 && $2 + 0 <= now + 0 {print 1}' \
            "$file"`
   if [ "$expired" != "1" ]; then
      continue
   fi
   basename "$file"
   if [ $dry_run -eq 0 ]; then
      sed "s/^delete_time .*/delete_time $delete_time/" "$file" > "$file.renew" &&
         mv "$file.renew" "$file" || exit 1
   fi
done
exit 0
