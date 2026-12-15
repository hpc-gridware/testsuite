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

# Gives the configurations of a backup (saved with save_config.sh) the values of the cluster that
# loads it, for the attributes that belong to one cluster only (CS-2500).
#
# A backup taken on another cluster carries that cluster's execd_spool_dir and gid_range. Loaded
# as stored, the execds of the loading cluster spool into the other cluster's directory and
# overwrite its execd.pid. load_config.sh accepts -execd_spool_dir and -gid_range but does not
# apply them (CS-3547), so the backup is changed instead. Change a copy, never a reference that
# is tracked in git.
#
# usage: adapt_backup_to_cluster.sh [-n] <backup_dir> <change>...
#
#   -n                               print the changes that would be made, change nothing
#   set <conf> <attribute> <value>   set the attribute in configurations/<conf>, add it if missing
#   unset <conf> <attribute>         remove the attribute from configurations/<conf>
#
# A change for a configuration the backup does not hold is skipped. Every change that alters a
# file is printed as one line, so an empty output means the backup already fits the cluster.
# The exit status is 0, or 1 on a usage or write error.

dry_run=0
if [ "$1" = "-n" ]; then
   dry_run=1
   shift
fi
if [ $# -lt 1 ] || [ ! -d "$1/configurations" ]; then
   echo "usage: $0 [-n] <backup_dir> {set <conf> <attribute> <value> | unset <conf> <attribute>}..." >&2
   exit 1
fi
dir="$1/configurations"
shift

while [ $# -gt 0 ]; do
   op="$1"
   case "$op" in
      set)
         if [ $# -lt 4 ]; then
            echo "set needs <conf> <attribute> <value>" >&2
            exit 1
         fi
         conf="$2"; attr="$3"; value="$4"
         shift 4
         ;;
      unset)
         if [ $# -lt 3 ]; then
            echo "unset needs <conf> <attribute>" >&2
            exit 1
         fi
         conf="$2"; attr="$3"; value=""
         shift 3
         ;;
      *)
         echo "unknown change \"$op\"" >&2
         exit 1
         ;;
   esac

   file="$dir/$conf"
   if [ ! -f "$file" ]; then
      continue
   fi

   # plain POSIX awk, these scripts run on every test host
   old=`awk -v a="$attr" '$1 == a { print $2; exit }' "$file"`
   if [ "$op" = set ] && [ "$old" = "$value" ]; then
      continue
   fi
   if [ "$op" = unset ] && ! awk -v a="$attr" '$1 == a { found = 1 } END { exit !found }' "$file"; then
      continue
   fi

   if [ $dry_run -eq 0 ]; then
      awk -v op="$op" -v a="$attr" -v v="$value" '
         $1 == a {
            if (op == "set" && !done) {
               printf "%-28s %s\n", a, v
               done = 1
            }
            next
         }
         { print }
         END {
            if (op == "set" && !done) {
               printf "%-28s %s\n", a, v
            }
         }' "$file" > "$file.adapt.$$" && mv "$file.adapt.$$" "$file" || {
         echo "cannot write $file" >&2
         rm -f "$file.adapt.$$"
         exit 1
      }
   fi

   if [ "$op" = set ]; then
      echo "$conf: $attr ${old:-(unset)} -> $value"
   else
      echo "$conf: $attr $old removed"
   fi
done
exit 0
