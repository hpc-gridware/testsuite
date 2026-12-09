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
# Only for 9.2 and later, where "qconf -Auser" and "-Aprj" take a directory.
# Before 9.2 sharetree_usage_write_spool() creates the objects in the spool.
#
# @param users    the user names
# @param projects the project names
#
# @return 1 on success, 0 on failure
proc sharetree_usage_bulk_create {users projects} {
   global CHECK_USER

   set host [config_get_best_suited_admin_host]
   foreach {opt names defaults} [list "-Auser" $users set_user_defaults "-Aprj" $projects set_project_defaults] {
      if {[llength $names] == 0} {
         continue
      }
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

## @brief Write usage of users and projects into the spool and restart the qmaster
#
# The spec array holds:
#   users            list of user names
#   projects         list of project names
#   user,<name>      the usage value of a user
#   project,<name>   the usage value of a project
#   upp,<user>       list of {project value} pairs, the usage of the user
#                    under each project (UPP), for users in project subtrees
# Every weighted usage name gets the value, as usage and as long term usage.
# Objects that do not exist yet are created: by bulk request since 9.2, in the
# spool before. The qmaster is stopped while the spool is written.
#
# @param spec_var name of the spec array in the caller
# @param stamp    usage_time_stamp: "0" for no decay of the time before the
#                 load, "now" for the current time, or microseconds since the epoch
#
# @return 1 on success, 0 on failure; a spooling method other than classic is
#         a configuration error
proc sharetree_usage_write_spool {spec_var {stamp "0"}} {
   upvar $spec_var spec
   global CHECK_USER
   get_current_cluster_config_array ts_config

   if {$ts_config(spooling_method) != "classic"} {
      ts_log_config "usage can only be written into a classic spool, the spooling method is $ts_config(spooling_method)"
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
   }

   # the objects: bulk since 9.2, else copies of a reference object in the spool
   set refs {}
   if {[ge_has_feature "bulk-object-requests" 1]} {
      if {![sharetree_usage_bulk_create $spec(users) $spec(projects)]} {
         return 0
      }
   } else {
      if {[llength $spec(users)] > 0} {
         add_user "tsusage_ref_user"
         lappend refs user "tsusage_ref_user"
      }
      if {[llength $spec(projects)] > 0} {
         add_project "tsusage_ref_prj"
         lappend refs project "tsusage_ref_prj"
      }
   }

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
   # term usage and, for users, the projects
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
            else if (kind == "U" && l ~ /^project /) { has_project = 1; if (upp != "") l = "project " substr(upp, 9) }
            else if (kind == "U" && l ~ /^default_project / && !has_project && upp != "") out = out "project " substr(upp, 9) "\n"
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

   shutdown_qmaster $ts_config(master_host) $spool
   set output [perf_remote_script $ts_config(master_host) $CHECK_USER "write_usage" $body \
                  "$data_file $stamp '$uref' '$pref'" 600 exit_state]
   startup_qmaster 1

   foreach {kind name} $refs {
      if {$kind == "user"} {
         del_user $name
      } else {
         del_project $name
      }
   }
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
# @param usage_var name of an array in the caller that receives the usage per
#                  node path, e.g. usage(/sim-usr-0001) or usage(/prj1/user1)
#
# @return the number of nodes read, -1 on failure
proc sharetree_usage_read {usage_var} {
   upvar $usage_var usage
   global CHECK_USER
   get_current_cluster_config_array ts_config

   unset -nocomplain usage
   set host $ts_config(master_host)
   set file [get_tmp_file_name "" "sharetree_usage" "mon"]
   set mon "$ts_config(product_root)/utilbin/[resolve_arch $host]/sge_share_mon"
   set body {
      . "$1"; "$2" -c 1 -n -d '|' > "$3"
   }
   set output [perf_remote_script $host $CHECK_USER "share_mon" $body \
                  "$ts_config(product_root)/$ts_config(cell)/common/settings.sh $mon $file" 300 exit_state]
   if {$exit_state != 0} {
      ts_log_severe "sge_share_mon failed on $host:\n$output"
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
#
# @return the number of nodes that deviate, or -1 if the usage could not be read
proc sharetree_usage_verify {expected_var {tolerance 0.05}} {
   upvar $expected_var expected

   if {[sharetree_usage_read shown] < 0} {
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

## @brief Remove the usage and the objects made for a share tree test
#
# @param users    the user names to delete
# @param projects the project names to delete
#
# @return nothing
proc sharetree_usage_cleanup {users projects} {
   global CHECK_USER
   start_sge_bin "qconf" "-clearusage" "" $CHECK_USER
   if {[llength $users] > 0} {
      cluster_delete_object_list "-duser" $users "user" "" "" 0
   }
   if {[llength $projects] > 0} {
      cluster_delete_object_list "-dprj" $projects "project" "" "" 0
   }
}
