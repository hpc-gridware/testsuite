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

# Simulated hosts in backups saved with save_config.sh (CS-3607).
#
# The reference backups checked in below resources/backups were taken on clusters of one lab.
# Their host names resolve only there, so loading them in another lab failed or depended on
# that lab resolving the names of the first one. The references therefore carry simulated
# hosts sim-eh-NNNNN instead of their real hosts, which exist in the host database of every
# lab, and the loading cluster maps them to its own domain (installer_adapt_backup_to_cluster).
#
# usage:
#   backup_sim_hosts.sh convert <map_file> <backup_dir>...
#      Replace every real host of the backups by a simulated host. The number of a host comes
#      from <map_file>, a host the map does not know gets the next free number and is appended
#      to it, so a host gets the same number in every backup, also in one converted later. The
#      form of the name is kept: host-0004.lab.bablick.de becomes sim-eh-00001.lab.bablick.de,
#      a name without domain becomes sim-eh-00001. Run it on every new reference backup before
#      it is checked in. Hosts that are simulated already are left alone. The values of the
#      testsuite installation the backup was taken from that name a person or a private path
#      are normalised as well, see normalize: administrator_mail and mailer of the global and
#      the local configurations get the values all references carry.
#
#   backup_sim_hosts.sh hosts <backup_dir>
#      Print the hosts of the backup, one per line: the qmaster (cell/act_qmaster) first,
#      then the others in the order they are found.
#
#   backup_sim_hosts.sh rename [-n] <backup_dir> <old> <new> [<old> <new>]...
#      Rename hosts: every occurrence of <old> as a whole name in a file of the backup, and a
#      file named <old>, becomes <new>.
#
#   backup_sim_hosts.sh simulate [-n] <backup_dir> <real_host>...
#      Let the simulated execution hosts of the backup report load once it is loaded: the
#      global configuration gets SIMULATE_EXECDS=true in qmaster_params, the complex
#      load_report_host is added, and every execution host sim-eh-* without one gets a
#      load_report_host=<real_host> in complex_values, the real hosts taken in turn. Only
#      copies of a reference are changed this way, see installer_adapt_backup_to_cluster.
#
#   -n   print the changes that would be made, change nothing
#
# rename and simulate print one line per change, so an empty output means the backup fits
# already. The exit status is 0, or 1 on a usage or write error. Plain POSIX sh and awk, the
# script runs on every test host.

## @brief print the usage and exit with status 1
#
# @return does not return
usage() {
   sed -n '/^# usage:/,/^# -n/p' "$0" | sed 's/^# \{0,1\}//' >&2
   exit 1
}

## @brief replace a file by its new content, keep the original on error
#
# @param $1 the file
# @param $2 the new content, a temporary file that is moved over $1
# @return 0 on success, exits with 1 if the file cannot be written
replace_file() {
   if ! mv "$2" "$1"; then
      echo "cannot write $1" >&2
      rm -f "$2"
      exit 1
   fi
}

## @brief print the hosts a backup names
#
# Host names stand in the host lists (admin_hosts, submit_hosts, cell/act_qmaster,
# cell/shadow_masters, the hostlist of host groups and cluster queues), in the host specific
# values of cluster queues ([host=value]), in the host filters of resource quota sets and in the
# names of the files below execution/ and configurations/. Host groups (@name), global,
# template, "*" and NONE are no hosts.
#
# @param $1 the backup directory
# @return 0, the hosts are printed one per line, the qmaster first
list_hosts() {
   dir="$1"
   {
      for f in "$dir/cell/act_qmaster" "$dir/cell/shadow_masters" "$dir/admin_hosts" "$dir/submit_hosts"; do
         if [ -f "$f" ]; then
            cat "$f"
         fi
      done
      for sub in execution configurations; do
         if [ -d "$dir/$sub" ]; then
            ls "$dir/$sub"
         fi
      done
      for f in "$dir"/resource_quotas/*; do
         if [ -f "$f" ]; then
            # a limit rule filters hosts with "hosts {name,...}" or "hosts name", "!" negates
            awk '{
               for (i = 1; i < NF; i++) {
                  if ($i == "hosts") {
                     n = split($(i + 1), w, /[{}!,]+/)
                     for (j = 1; j <= n; j++) {
                        print w[j]
                     }
                  }
               }
            }' "$f"
         fi
      done
      for f in "$dir"/hostgroups/* "$dir"/cqueues/*; do
         if [ -f "$f" ]; then
            awk '
               # continuation lines of a long host list end in a backslash
               $1 == "hostlist" { inlist = 1; $1 = "" }
               inlist {
                  line = $0
                  sub(/\\[ \t]*$/, "", line)
                  n = split(line, w, /[ \t,]+/)
                  for (i = 1; i <= n; i++) {
                     print w[i]
                  }
                  inlist = ($0 ~ /\\[ \t]*$/)
                  next
               }
               {
                  line = $0
                  while (match(line, /\[[A-Za-z0-9._-]+=/)) {
                     print substr(line, RSTART + 1, RLENGTH - 2)
                     line = substr(line, RSTART + RLENGTH)
                  }
               }' "$f"
         fi
      done
   } | awk '
      { name = $1 }
      name == "" || name ~ /^@/ || name == "global" || name == "template" || name == "*" { next }
      toupper(name) == "NONE" { next }
      !(name in seen) { seen[name] = 1; print name }'
}

## @brief rename hosts in a backup
#
# A name is replaced only where it stands as a whole name, i.e. not as a part of a longer
# name: the characters of a host name are letters, digits, ".", "-" and "_". Files named after
# a host are renamed as well; an existing file of the new name is an error.
#
# @param $1 1 for a dry run, 0 to make the changes
# @param $2 the backup directory
# @param $3... pairs of old and new name
# @return 0 on success, exits with 1 on an error
rename_hosts() {
   dry_run="$1"
   dir="$2"
   shift 2
   pairs="$*"

   for file in `find "$dir" -type f | sort`; do
      count=`awk -v pairs="$pairs" -v outfile="$file.rename.$$" '
         BEGIN {
            n = split(pairs, p, " ")
            for (i = 1; i < n; i += 2) {
               map[p[i]] = p[i + 1]
            }
         }
         {
            line = $0
            out = ""
            while (match(line, /[A-Za-z0-9._-]+/)) {
               word = substr(line, RSTART, RLENGTH)
               if (word in map) {
                  word = map[word]
                  count++
               }
               out = out substr(line, 1, RSTART - 1) word
               line = substr(line, RSTART + RLENGTH)
            }
            print out line > outfile
         }
         END { print count + 0 }' "$file"` || exit 1
      if [ "$count" -gt 0 ]; then
         echo "${file#$dir/}: $count host names renamed"
         if [ "$dry_run" -eq 0 ]; then
            replace_file "$file" "$file.rename.$$"
         fi
      fi
      rm -f "$file.rename.$$"
   done

   set -- $pairs
   while [ $# -ge 2 ]; do
      old="$1"
      new="$2"
      shift 2
      for file in `find "$dir" -type f -name "$old"`; do
         target="`dirname "$file"`/$new"
         if [ -e "$target" ]; then
            echo "cannot rename ${file#$dir/}: ${target#$dir/} exists" >&2
            exit 1
         fi
         echo "${file#$dir/} renamed to ${target#$dir/}"
         if [ "$dry_run" -eq 0 ]; then
            if ! mv "$file" "$target"; then
               echo "cannot rename $file" >&2
               exit 1
            fi
         fi
      done
   done
}

# the values normalize gives every reference backup
ref_admin_mail="ebablick@hpc-gridware.com"
ref_mailer="/bin/mail"

## @brief give a backup the mail settings all reference backups carry
#
# A testsuite installation sets administrator_mail to the address of the person running it
# and mailer to a script below its results directory. A backup taken from it would carry both
# into the repository, so administrator_mail (if set) and mailer (if set) of every
# configuration get the values of the existing references.
#
# @param $1 the backup directory
# @return 0 on success, exits with 1 on a write error
normalize() {
   for file in "$1"/configurations/*; do
      if [ ! -f "$file" ]; then
         continue
      fi
      if ! awk -v mail="$ref_admin_mail" -v mailer="$ref_mailer" '
            ($1 == "administrator_mail" && tolower($2) != "none" && $2 != mail) ||
            ($1 == "mailer" && $2 != mailer) { found = 1 }
            END { exit !found }' "$file"; then
         continue
      fi
      echo "${file#$1/}: administrator_mail and mailer normalised"
      awk -v mail="$ref_admin_mail" -v mailer="$ref_mailer" '
         $1 == "administrator_mail" && tolower($2) != "none" { printf "%-28s %s\n", $1, mail; next }
         $1 == "mailer" { printf "%-28s %s\n", $1, mailer; next }
         { print }' "$file" > "$file.normalize.$$"
      replace_file "$file" "$file.normalize.$$"
   done
}

## @brief replace the real hosts of backups by simulated hosts
#
# The map file has one line per host, "<number> <name>", comments start with "#". The
# simulated name of a host is sim-eh-<number>, followed by the domain of the real name if it
# has one.
#
# @param $1 the map file, created if it does not exist
# @param $2... the backup directories
# @return 0 on success, exits with 1 on an error
convert() {
   map="$1"
   shift
   if [ ! -f "$map" ]; then
      : > "$map" || exit 1
   fi
   for dir in "$@"; do
      if [ ! -d "$dir/execution" ] || [ ! -f "$dir/cell/act_qmaster" ]; then
         echo "$dir is not a backup of save_config.sh" >&2
         exit 1
      fi
      pairs=""
      for host in `list_hosts "$dir"`; do
         case "$host" in
            sim-eh-*) continue ;;
         esac
         num=`awk -v h="$host" '$1 !~ /^#/ && $2 == h { print $1; exit }' "$map"`
         if [ -z "$num" ]; then
            num=`awk '$1 ~ /^[0-9]+$/ && $1 + 0 > max { max = $1 + 0 } END { printf "%05d", max + 1 }' "$map"`
            echo "$num $host" >> "$map" || exit 1
            echo "$host: new simulated host number $num"
         fi
         case "$host" in
            *.*) sim="sim-eh-$num.${host#*.}" ;;
            *)   sim="sim-eh-$num" ;;
         esac
         pairs="$pairs $host $sim"
      done
      if [ -n "$pairs" ]; then
         rename_hosts 0 "$dir" $pairs
      fi
      normalize "$dir"
   done
}

## @brief let the simulated execution hosts of a backup report load once it is loaded
#
# @param $1 1 for a dry run, 0 to make the changes
# @param $2 the backup directory
# @param $3... the real execution hosts that report load for the simulated ones
# @return 0 on success, exits with 1 on an error
simulate() {
   dry_run="$1"
   dir="$2"
   shift 2
   if [ $# -lt 1 ]; then
      usage
   fi

   sim_hosts=""
   for file in "$dir"/execution/sim-eh-*; do
      if [ -f "$file" ]; then
         sim_hosts="$sim_hosts `basename "$file"`"
      fi
   done
   if [ -z "$sim_hosts" ]; then
      return 0
   fi

   # qmaster_params of the global configuration
   global="$dir/configurations/global"
   if [ -f "$global" ]; then
      old=`awk '$1 == "qmaster_params" { print $2; exit }' "$global"`
      new=`echo "$old" | awk '{
         n = split($0, p, ",")
         out = ""
         for (i = 1; i <= n; i++) {
            if (tolower(p[i]) == "none" || p[i] == "" || p[i] ~ /^SIMULATE_EXECDS(=|$)/) {
               continue
            }
            out = out (out == "" ? "" : ",") p[i]
         }
         print out (out == "" ? "" : ",") "SIMULATE_EXECDS=true"
      }'`
      if [ "$old" != "$new" ]; then
         echo "configurations/global: qmaster_params ${old:-(unset)} -> $new"
         if [ "$dry_run" -eq 0 ]; then
            awk -v v="$new" '
               $1 == "qmaster_params" { printf "%-28s %s\n", $1, v; done = 1; next }
               { print }
               END { if (!done) printf "%-28s %s\n", "qmaster_params", v }' \
               "$global" > "$global.simulate.$$"
            replace_file "$global" "$global.simulate.$$"
         fi
      fi
   fi

   # the complex load_report_host, as simhost_add creates it
   centry="$dir/centry"
   if [ -f "$centry" ] && ! awk '$1 == "load_report_host" { found = 1 } END { exit !found }' "$centry"; then
      echo "centry: load_report_host added"
      if [ "$dry_run" -eq 0 ]; then
         # in front of the comment qconf -sc ends with
         line=`printf "%-19s %-10s %-11s %-5s %-11s %-10s %-8s %s" load_report_host lrh STRING == YES NO NONE 0`
         awk -v l="$line" '
            !done && NR > 2 && /^#/ { print l; done = 1 }
            { print }
            END { if (!done) print l }' "$centry" > "$centry.simulate.$$"
         replace_file "$centry" "$centry.simulate.$$"
      fi
   fi

   # every simulated execution host reports through a real one
   real_hosts="$*"
   num_real=$#
   i=0
   for host in $sim_hosts; do
      file="$dir/execution/$host"
      if awk '$1 == "complex_values" && $2 ~ /(^|,)load_report_host=/ { found = 1 } END { exit !found }' "$file"; then
         continue
      fi
      i=`expr $i % $num_real + 1`
      real=`echo "$real_hosts" | awk -v i=$i '{ print $i }'`
      echo "execution/$host: load_report_host=$real"
      if [ "$dry_run" -eq 0 ]; then
         awk -v v="load_report_host=$real" '
            $1 == "complex_values" {
               if (toupper($2) == "NONE" || $2 == "") {
                  printf "%-21s %s\n", $1, v
               } else {
                  printf "%-21s %s,%s\n", $1, $2, v
               }
               done = 1
               next
            }
            { print }
            END { if (!done) printf "%-21s %s\n", "complex_values", v }' "$file" > "$file.simulate.$$"
         replace_file "$file" "$file.simulate.$$"
      fi
   done
}

if [ $# -lt 1 ]; then
   usage
fi
op="$1"
shift
dry_run=0
if [ "$1" = "-n" ]; then
   dry_run=1
   shift
fi

case "$op" in
   convert)
      if [ $# -lt 2 ] || [ $dry_run -eq 1 ]; then
         usage
      fi
      convert "$@"
      ;;
   hosts)
      if [ $# -ne 1 ] || [ ! -d "$1" ]; then
         usage
      fi
      list_hosts "$1"
      ;;
   rename)
      if [ $# -lt 3 ] || [ ! -d "$1" ] || [ `expr \( $# - 1 \) % 2` -ne 0 ]; then
         usage
      fi
      rename_hosts $dry_run "$@"
      ;;
   simulate)
      if [ $# -lt 2 ] || [ ! -d "$1" ]; then
         usage
      fi
      simulate $dry_run "$@"
      ;;
   *)
      usage
      ;;
esac
exit 0
