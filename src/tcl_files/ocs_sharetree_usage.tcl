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

# ===========================================================================
# Historical share tree usage, written into the spool (CS-1329)
#
# A share tree test needs users and projects that already have a usage
# history, and many of them: running jobs until 10 000 users have a realistic
# distribution of usage would take days. Instead the usage is written into the
# spool files of the users and projects while the qmaster is down; the
# qmaster loads it when it starts.
#
# What the qmaster does with it, measured on 9.1 and 9.2:
#   - it keeps only the usage names of the usage_weight_list of the scheduler
#     configuration (and cpu, mem, io, finished_jobs); others are dropped when
#     it loads the spool, so only weighted names are written here;
#   - a usage_time_stamp of 0 means "no decay for the time before the load";
#     any other value makes the first decay catch up from that time on;
#   - the first decay happens with the first share tree tick (9.2) or the first
#     scheduling run (9.1), not at the start.
#
# The objects themselves are created through qconf where that is fast, with
# one bulk request per type since 9.2. Before 9.2 one request per object costs
# about 34 ms, so there they are written into the spool as well, as copies of a
# reference object the qmaster wrote itself - the field order of the spool
# format is the qmaster's, not ours.
#
# Only the classic spooling can be written this way; with any other method a
# test using these procedures reports a configuration error.
# ===========================================================================

# objects per bulk request when creating and deleting them
global sharetree_usage_batch
set sharetree_usage_batch 5000

## @brief The usage names the qmaster keeps, those of the usage_weight_list with a weight above 0
#
# @return the names, e.g. {cpu} or {wallclock}; empty if none has a weight
proc sharetree_usage_weighted_names {} {
   get_schedd_config sconf
   set names {}
   foreach entry [split $sconf(usage_weight_list) ","] {
      if {[regexp {^\s*([^=\s]+)\s*=\s*([0-9.eE+-]+)\s*$} $entry match name weight] && $weight > 0} {
         lappend names $name
      }
   }
   return $names
}

## @brief A Zipf distributed list of usage values with a fixed seed
#
# Value k of n (k = 1 .. n) is total * k^-exponent / sum, so a few objects
# carry most of the usage, as on a real cluster. The values are then shuffled
# with a linear congruential generator started at seed, so that the
# biggest value does not always land on the first name, and the same seed
# always gives the same list.
#
# @param n        the number of values
# @param total    their sum
# @param exponent the Zipf exponent, 0 for equal values, 1 for the classic Zipf
# @param seed     the seed of the shuffle
#
# @return the list of n values
proc sharetree_usage_zipf {n total exponent seed} {
   set weights {}
   set sum 0.0
   for {set k 1} {$k <= $n} {incr k} {
      set w [expr {pow($k, -double($exponent))}]
      lappend weights $w
      set sum [expr {$sum + $w}]
   }
   set values {}
   foreach w $weights {
      lappend values [expr {$total * $w / $sum}]
   }
   # Fisher-Yates with an own generator, the interpreter's stays untouched
   set x [expr {$seed % 2147483648}]
   for {set i [expr {$n - 1}]} {$i > 0} {incr i -1} {
      set x [expr {(1103515245 * $x + 12345) % 2147483648}]
      set j [expr {($x >> 16) % ($i + 1)}]
      set tmp [lindex $values $i]
      lset values $i [lindex $values $j]
      lset values $j $tmp
   }
   return $values
}

## @brief Write files on a host from one bundle file, in one process
#
# Ten thousand objects are ten thousand files; one remote call per file would
# take longer than the test. The bundle holds all of them, each one introduced
# by a line "@@FILE <path>".
#
# @param host   the host to write on
# @param user   the user to write as
# @param bundle the local bundle file, on a file system the host sees
#
# @return 1 on success, 0 on failure (the reason is logged)
proc sharetree_usage_unbundle {host user bundle} {
   set body {
      awk '/^@@FILE / { if (f != "") close(f); f = $2; next } { print > f }' "$1"
   }
   set output [perf_remote_script $host $user "unbundle" $body $bundle 600 exit_state]
   if {$exit_state != 0} {
      ts_log_severe "cannot write the files of $bundle on $host:\n$output"
      return 0
   }
   return 1
}

## @brief Create many users and projects with default attributes, by bulk request
#
# At most sharetree_usage_batch objects go into one request: a 9.2 Debug qmaster
# needs about 4 ms per user with the spool on NFS, and 20 000 in one request
# took longer than qconf waits for the answer (CS-3502).
#
# Only for 9.2 and later, where "qconf -Auser" and "-Aprj" take a directory.
# Before 9.2 sharetree_usage_write_spool() creates the objects in the spool.
#
# @param users    the user names
# @param projects the project names
#
# @return 1 on success, 0 on failure
proc sharetree_usage_bulk_create {users projects} {
   global CHECK_USER sharetree_usage_batch

   set host [config_get_best_suited_admin_host]
   set batches {}
   foreach {opt list defaults} [list "-Auser" $users set_user_defaults "-Aprj" $projects set_project_defaults] {
      for {set first 0} {$first < [llength $list]} {incr first $sharetree_usage_batch} {
         lappend batches $opt [lrange $list $first [expr {$first + $sharetree_usage_batch - 1}]] $defaults
      }
   }
   foreach {opt names defaults} $batches {
      set dir [cluster_bulk_open is_local]
      unset -nocomplain attrs data
      $defaults attrs
      set attrs(name) "@NAME@"
      dump_array_to_file_data attrs data
      set template ""
      for {set i 1} {$i <= $data(0)} {incr i} {
         append template "$data($i)\n"
      }
      set bundle [get_tmp_file_name "" "sharetree_usage_objects" "bundle"]
      set fh [open $bundle "w"]
      foreach name $names {
         puts $fh "@@FILE $dir/$name"
         puts -nonewline $fh [string map [list "@NAME@" $name] $template]
      }
      close $fh
      if {![sharetree_usage_unbundle $host $CHECK_USER $bundle]} {
         return 0
      }
      if {![cluster_bulk_commit $dir $opt [llength $names]]} {
         return 0
      }
      cluster_bulk_delete $host $dir $is_local
   }
   return 1
}

## @brief Why the usage cannot be written into the spool of this cluster
#
# sharetree_usage_write_spool() edits the files of the classic spooling. A
# check that uses it asks this in its setup function and, with a reason,
# leaves the setup with ts_log_config and 99.
#
# @return the reason, empty if the spool can be written
proc sharetree_usage_unsupported {} {
   get_current_cluster_config_array ts_config
   if {$ts_config(spooling_method) != "classic"} {
      return "usage can only be written into a classic spool, the spooling method is $ts_config(spooling_method)"
   }
   return ""
}

## @brief Note the seconds of a phase of sharetree_usage_write_spool()
#
# @param name      the phase
# @param start_var name of the caller's variable with the start of the phase in
#                  milliseconds; it is set to now for the next phase
#
# @return nothing
proc sharetree_usage_phase {name start_var} {
   global sharetree_usage_phases
   upvar $start_var start
   set now [clock milliseconds]
   set sharetree_usage_phases($name) [format "%.2f" [expr {($now - $start) / 1000.0}]]
   set start $now
}

## @brief Write usage of users and projects into the spool and restart the qmaster
#
# The spec array holds:
#   users            list of user names
#   projects         list of project names
#   user,<name>      the usage value of a user
#   project,<name>   the usage value of a project
#   upp,<user>       list of {project value} pairs, the usage of the user
#                    under each project (UPP), for users in project subtrees
#   create_users     optional: the users that do not exist yet, by default all
#   create_projects  optional: the projects that do not exist yet, by default all
# Every weighted usage name gets the value, as usage and as long term usage; a
# user without upp entry loses the usage under projects it had before.
# Objects that do not exist yet are created: by bulk request since 9.2, in the
# spool before. The qmaster is stopped while the spool is written.
#
# @param spec_var name of the spec array in the caller
# @param stamp    usage_time_stamp: "0" for no decay of the time before the
#                 load, "now" for the current time, or microseconds since the epoch
#
# The seconds of each phase are left in the global array sharetree_usage_phases:
# objects (bulk request, or the reference objects before 9.2), data (the data
# file), stop (qmaster shutdown), spool (the edit of the spool files), start
# (qmaster startup), ready (until the qmaster answers a first request) and
# references (deleting the reference objects).
#
# @return 1 on success, 0 on failure, also for a spooling method other than
#         classic: callers check sharetree_usage_unsupported() in their setup
proc sharetree_usage_write_spool {spec_var {stamp "0"}} {
   upvar $spec_var spec
   global CHECK_USER sharetree_usage_phases
   get_current_cluster_config_array ts_config

   unset -nocomplain sharetree_usage_phases
   set phase_start [clock milliseconds]

   set reason [sharetree_usage_unsupported]
   if {$reason != ""} {
      ts_log_severe $reason
      return 0
   }
   set names [sharetree_usage_weighted_names]
   if {[llength $names] == 0} {
      ts_log_severe "the usage_weight_list has no name with a weight, the qmaster would drop every usage"
      return 0
   }
   if {$stamp == "now"} {
      set stamp [clock microseconds]
   }
   foreach key {users projects} {
      if {![info exists spec($key)]} {
         set spec($key) {}
      }
      if {![info exists spec(create_$key)]} {
         set spec(create_$key) $spec($key)
      }
   }

   # the objects: bulk since 9.2, else copies of a reference object in the spool
   set refs {}
   set phase_start [clock milliseconds]
   if {[ge_has_feature "bulk-object-requests" 1]} {
      if {![sharetree_usage_bulk_create $spec(create_users) $spec(create_projects)]} {
         return 0
      }
   } else {
      if {[llength $spec(create_users)] > 0} {
         add_user "tsusage_ref_user"
         lappend refs user "tsusage_ref_user"
      }
      if {[llength $spec(create_projects)] > 0} {
         add_project "tsusage_ref_prj"
         lappend refs project "tsusage_ref_prj"
      }
   }

   sharetree_usage_phase objects phase_start
   set spool [get_qmaster_spool_dir]
   set data_file [get_tmp_file_name "" "sharetree_usage" "data"]
   set fh [open $data_file "w"]
   foreach {kind list dir} [list U $spec(users) users P $spec(projects) projects] {
      foreach name $list {
         set key [expr {$kind == "U" ? "user,$name" : "project,$name"}]
         set value 0.0
         if {[info exists spec($key)]} {
            set value $spec($key)
         }
         set usage {}
         foreach n $names {
            lappend usage "$n=[format %.6f $value]"
         }
         # the usage of a user under a project, in the format the qmaster spools it:
         # "project <name> <usage> <long term usage>;" per project, the lists comma separated
         set upp ""
         if {$kind == "U" && [info exists spec(upp,$name)]} {
            foreach pair $spec(upp,$name) {
               set pusage {}
               foreach n $names {
                  lappend pusage "$n=[format %.6f [lindex $pair 1]]"
               }
               append upp "project [lindex $pair 0] [join $pusage ,] [join $pusage ,];"
            }
         }
         puts $fh "$kind|$spool/$dir/$name|$name|[join $usage " "]|$upp"
      }
   }
   close $fh

   # one awk process for all files: read the existing file, or the reference
   # object's if there is none yet, and replace name, usage, time stamp, long
   # term usage and, for users, the projects; a user that keeps its object but
   # is no longer below a project loses the project line
   set body {
      data=$1; stamp=$2; uref=$3; pref=$4
      awk -F'|' -v stamp="$stamp" -v uref="$uref" -v pref="$pref" '
      {
         kind = $1; file = $2; name = $3; usage = $4; upp = $5
         src = file
         if ((getline probe < file) < 0) { src = (kind == "U") ? uref : pref }
         close(file)
         if (src == "") { print "no spool file and no reference for " file; failed = 1; next }
         n = 0
         while ((getline line < src) > 0) { lines[++n] = line }
         close(src)
         out = ""; has_project = 0
         for (i = 1; i <= n; i++) {
            l = lines[i]
            if (l ~ /^name /) l = "name " name
            else if (l ~ /^usage /) l = "usage " usage
            else if (l ~ /^usage_time_stamp /) l = "usage_time_stamp " stamp
            else if (l ~ /^long_term_usage /) l = "long_term_usage " usage
            else if (kind == "U" && l ~ /^project /) {
               has_project = 1
               if (upp == "") continue
               l = "project " substr(upp, 9)
            }
            else if (kind == "U" && l ~ /^default_project / && !has_project && upp != "")
               out = out "project " substr(upp, 9) "\n"
            out = out l "\n"
         }
         printf "%s", out > file
         close(file)
         written++
      }
      END { print "RESULT written " written + 0; exit failed }' "$data"
   }
   set uref ""
   set pref ""
   foreach {kind name} $refs {
      if {$kind == "user"} {
         set uref "$spool/users/$name"
      } else {
         set pref "$spool/projects/$name"
      }
   }

   sharetree_usage_phase data phase_start
   shutdown_qmaster $ts_config(master_host) $spool
   sharetree_usage_phase stop phase_start
   set output [perf_remote_script $ts_config(master_host) $CHECK_USER "write_usage" $body \
                  "$data_file $stamp '$uref' '$pref'" 600 exit_state]
   sharetree_usage_phase spool phase_start
   startup_qmaster 1
   sharetree_usage_phase start phase_start

   # with ten thousands of objects the freshly started qmaster can take longer
   # than the default minute to answer
   set timeout [expr {60 + ([llength $spec(users)] + [llength $spec(projects)]) / 50}]
   start_sge_bin "qconf" "-ss" "" $CHECK_USER prg_exit_state $timeout
   sharetree_usage_phase ready phase_start
   foreach {kind name} $refs {
      set option [expr {$kind == "user" ? "-duser" : "-dprj"}]
      set out [start_sge_bin "qconf" "$option $name" "" $CHECK_USER prg_exit_state $timeout]
      if {$prg_exit_state != 0} {
         ts_log_severe "the reference object $name could not be deleted:\n$out"
      }
   }
   sharetree_usage_phase references phase_start
   ts_log_fine "write_spool phases: [array get sharetree_usage_phases]"
   set expected [expr {[llength $spec(users)] + [llength $spec(projects)]}]
   if {$exit_state != 0 || ![regexp "RESULT written $expected\\M" $output]} {
      ts_log_severe "the usage of $expected objects could not be written into the spool:\n$output"
      return 0
   }
   ts_log_fine "usage of [llength $spec(users)] users and [llength $spec(projects)] projects written ($names)"
   return 1
}

## @brief The usage of the share tree nodes as the qmaster shows it
#
# sge_share_mon prints one line per node; for a tree with ten thousand nodes
# that is too much for the expect buffer, so it is written to a file in the
# results directory and read from there.
#
# The seconds sge_share_mon took are left in the global sharetree_usage_read_s.
#
# @param usage_var name of an array in the caller that receives the usage per
#                  node path, e.g. usage(/sim-usr-0001) or usage(/prj1/user1)
# @param timeout   seconds sge_share_mon may take; a run that fails earlier than
#                  half of it is tried again, up to three times
# @param raise_error 1 to report a failure with ts_log_severe, 0 to only log it
#
# @return the number of nodes read, -1 on failure
proc sharetree_usage_read {usage_var {timeout 300} {raise_error 1}} {
   global sharetree_usage_read_s
   upvar $usage_var usage
   global CHECK_USER
   get_current_cluster_config_array ts_config

   unset -nocomplain usage
   set host $ts_config(master_host)
   set file [get_tmp_file_name "" "sharetree_usage" "mon"]
   set mon "$ts_config(product_root)/utilbin/[resolve_arch $host]/sge_share_mon"
   # the time limit is enforced in the script, so that a slow sge_share_mon
   # ends as an exit code (124) and not as a timeout of the remote call
   set body {
      . "$1"; timeout "$4" "$2" -c 1 -n -d '|' > "$3"
   }
   # a qmaster that has just loaded ten thousands of objects may not answer the
   # first time
   for {set try 1} {$try <= 3} {incr try} {
      set start [clock milliseconds]
      set output [perf_remote_script $host $CHECK_USER "share_mon" $body \
                     "$ts_config(product_root)/$ts_config(cell)/common/settings.sh $mon $file $timeout" \
                     [expr {$timeout + 60}] exit_state]
      set sharetree_usage_read_s [expr {([clock milliseconds] - $start) / 1000.0}]
      if {$exit_state == 0 || $sharetree_usage_read_s > $timeout / 2} {
         break
      }
      ts_log_fine "sge_share_mon failed (try $try), retrying:\n$output"
      after 20000
   }
   if {$exit_state != 0} {
      if {$raise_error} {
         ts_log_severe "sge_share_mon failed on $host:\n$output"
      } else {
         ts_log_fine "sge_share_mon failed on $host:\n$output"
      }
      return -1
   }
   wait_for_remote_file [gethostname] $CHECK_USER $file
   set fh [open $file "r"]
   set count 0
   while {[gets $fh line] >= 0} {
      if {[regexp {(?:^|\|)node_name=([^|]*)\|} $line match node] &&
          [regexp {\|usage=([0-9.eE+-]+)\|} $line match value]} {
         set usage($node) $value
         incr count
      }
   }
   close $fh
   return $count
}

## @brief Check that the share tree shows the usage written by sharetree_usage_write_spool()
#
# The usage of a node is the weighted sum of its usage names, so a user leaf
# with value v shows v times the sum of the weights. Decay between the start
# of the qmaster and the check makes the shown usage a little smaller; the
# tolerance covers that.
#
# @param expected_var name of an array in the caller: node path -> expected usage
# @param tolerance    allowed relative deviation, e.g. 0.05
# @param timeout      seconds sge_share_mon may take, see sharetree_usage_read()
# @param raise_error  1 to report a failure of sge_share_mon with ts_log_severe, 0 to only log it
#
# @return the number of nodes that deviate, or -1 if the usage could not be read
proc sharetree_usage_verify {expected_var {tolerance 0.05} {timeout 300} {raise_error 1}} {
   upvar $expected_var expected

   if {[sharetree_usage_read shown $timeout $raise_error] < 0} {
      return -1
   }
   set bad 0
   foreach node [array names expected] {
      if {![info exists shown($node)]} {
         ts_log_severe "the share tree has no node $node"
         incr bad
         continue
      }
      set want $expected($node)
      set got $shown($node)
      if {abs($got - $want) > $tolerance * max(abs($want), 1e-9)} {
         if {$bad < 10} {
            ts_log_severe "node $node shows usage $got, expected $want (tolerance [expr {$tolerance * 100}] %)"
         }
         incr bad
      }
   }
   ts_log_fine "share tree usage: [array size expected] nodes checked, $bad deviate"
   return $bad
}

## @brief The number of users and projects that still have usage
#
# Asked after the objects of a test are gone: up to 9.1 qconf -clearusage
# spools every user and project again under the write lock, which takes
# minutes with ten thousands of them; since 9.2 (CS-3502) it clears the usage
# in memory and the share tree spool handler writes the objects later. Either
# way it is needed only if an object that stays has usage.
#
# qconf -suser and -sprj never show the usage, in no version: qconf builds the
# field list of users and projects without the spool only fields, and usage,
# long_term_usage and project are such fields (sge_build_UU_field_list() and
# sge_build_PR_field_list() with spool=false). Up to 9.1 the usage is therefore
# read from the classic spool files of the users and projects, which qmaster
# writes again on every change of an object, -clearusage included. Like the
# dry run, only usage and the per project usage count: -clearusage empties
# those two and keeps long_term_usage. With another spooling method the usage
# cannot be read and -1 is returned. Since 9.2
# "qconf -dry -clearusage" (CS-3612) reports the number of users and projects
# whose usage a -clearusage would clear, without clearing it. A 9.2 qconf
# without that dry mode gives -1.
#
# @param limit up to 9.1: with more spool files of users and projects than
#              this, they are not looked at one by one
#
# @return the number of objects with usage, -1 if there are more objects than
#         limit or they cannot be read
proc sharetree_usage_left {{limit 200}} {
   global CHECK_USER
   get_current_cluster_config_array ts_config

   if {[is_version_in_range "9.2.0"]} {
      return [sharetree_usage_left_dry_run]
   }

   if {$ts_config(spooling_method) != "classic"} {
      ts_log_fine "the usage of the remaining users and projects can only be read from a classic spool,\
                   the spooling method is $ts_config(spooling_method)"
      return -1
   }

   # a usage list counts when one of its values is not zero, e.g. cpu=12.000000;
   # long_term_usage does not count, -clearusage keeps it in every version
   set body {
      spool=$1; limit=$2
      files=$(ls -d "$spool"/users/* "$spool"/projects/* 2>/dev/null)
      if [ $(echo "$files" | wc -w) -gt "$limit" ]; then echo "RESULT many"; exit 0; fi
      objects=0; used=0
      for file in $files; do
         [ -f "$file" ] || continue
         objects=$((objects + 1))
         grep -Eq '^(usage|project) .*=[0-9]*\.?[0-9]*[1-9]' "$file" && used=$((used + 1))
      done
      echo "RESULT objects $objects used $used"
   }
   set output [perf_remote_script $ts_config(master_host) $CHECK_USER "usage_left" $body \
                  "[get_qmaster_spool_dir] $limit" 60 exit_state]
   if {$exit_state == 0 && [regexp {RESULT objects ([0-9]+) used ([0-9]+)} $output match objects used]} {
      ts_log_fine "$objects remaining users and projects in the spool, $used of them with usage"
      return $used
   }
   ts_log_fine "the usage of the remaining users and projects was not looked at:\n$output"
   return -1
}

## @brief The number of users and projects with usage, as "qconf -dry -clearusage" reports it
#
# Used since 9.2, where qconf -suser and -sprj no longer show the usage, see
# sharetree_usage_left(). The dry run reads qmaster's memory and clears nothing.
#
# @return the number of users and projects with usage, -1 if the qconf has no
#         dry mode of -clearusage or its report cannot be read
proc sharetree_usage_left_dry_run {} {
   global CHECK_USER

   set count_msg [translate_macro_if_possible MSG_QCONF_DRYRUNWOULDCLEARUSAGE_UU "*" "*"]
   if {[string match "MSG_QCONF_DRYRUNWOULDCLEARUSAGE_UU does not exist*" $count_msg]} {
      ts_log_fine "qconf has no dry mode of -clearusage, the usage of the remaining users and projects is unknown"
      return -1
   }
   set output [start_sge_bin "qconf" "-dry -clearusage" "" $CHECK_USER exit_state 300]
   if {$exit_state == 0} {
      foreach line [split $output "\n"] {
         set line [string trim $line]
         if {[string match $count_msg $line] && [regexp {([0-9]+)[^0-9]+([0-9]+)[^0-9]*$} $line match users projects]} {
            ts_log_fine "qconf -dry -clearusage: $users users and $projects projects with usage"
            return [expr {$users + $projects}]
         }
      }
   }
   ts_log_fine "qconf -dry -clearusage did not report the usage of the remaining users and projects\
                (exit $exit_state):\n$output"
   return -1
}

## @brief Remove the usage and the objects made for a share tree test
#
# The objects are deleted first, which takes their usage with them; qconf
# -clearusage follows only if a remaining user or project has usage
# (sharetree_usage_left()).
#
# @param users    the user names to delete
# @param projects the project names to delete
#
# The seconds of deleting the objects and of qconf -clearusage (0 when it was
# not needed) are left in the global array sharetree_usage_cleanup_times
# (delete, clearusage), with the number of deleted objects (objects) and
# whether -clearusage ran (clearusage_run, 0 or 1).
#
# @return nothing
proc sharetree_usage_cleanup {users projects} {
   global CHECK_USER sharetree_usage_cleanup_times sharetree_usage_batch
   unset -nocomplain sharetree_usage_cleanup_times
   set start [clock milliseconds]
   # in batches, for the same reason as sharetree_usage_bulk_create()
   foreach {opt list what} [list "-duser" $users "user" "-dprj" $projects "project"] {
      for {set first 0} {$first < [llength $list]} {incr first $sharetree_usage_batch} {
         set names [lrange $list $first [expr {$first + $sharetree_usage_batch - 1}]]
         if {![cluster_delete_object_list $opt $names $what "" "" 0]} {
            ts_log_severe "deleting [llength $names] ${what}s with qconf $opt failed"
         }
      }
   }
   set now [clock milliseconds]
   set sharetree_usage_cleanup_times(delete) [format "%.2f" [expr {($now - $start) / 1000.0}]]
   set sharetree_usage_cleanup_times(objects) [expr {[llength $users] + [llength $projects]}]
   set start $now

   set sharetree_usage_cleanup_times(clearusage_run) 0
   if {[sharetree_usage_left] != 0} {
      set sharetree_usage_cleanup_times(clearusage_run) 1
      # up to 9.1 -clearusage spools every user and project again under the write
      # lock: 10 000 of them took 38 s with the spool on NFS (measured for CS-3502);
      # since 9.2 it only clears the usage in memory and returns at once
      set output [start_sge_bin "qconf" "-clearusage" "" $CHECK_USER prg_exit_state 300]
      if {$prg_exit_state != 0} {
         ts_log_severe "qconf -clearusage failed:\n$output"
      }
   }
   set sharetree_usage_cleanup_times(clearusage) [format "%.2f" [expr {([clock milliseconds] - $start) / 1000.0}]]
}
