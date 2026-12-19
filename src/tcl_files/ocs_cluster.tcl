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

###
# @brief timeout for one qconf request that covers several objects
#
# The default timeout of start_sge_bin() is meant for a request with one object.
# A request with thousands of objects takes longer, so each object adds to it.
#
# @param count number of objects in the request
# @return timeout in seconds, 60 plus one second per 10 objects
##
proc cluster_bulk_timeout {count} {
   return [expr {60 + $count / 10}]
}

## @brief maximum number of objects the bulk helpers send in one request
#
# The qconf client waits for the answer of one request at most gdi_timeout
# seconds (qmaster_params, default 60). qmaster spends about 15 to 20 ms per
# added or deleted cluster queue on spooling alone (CS-3325), so 8000 queues in
# one request exceed the default timeout even with linear cost. Larger sets are
# therefore split into requests of at most this many objects, by the add helpers
# and by cluster_delete_object_list(). A Debug build on a loaded cluster needed
# more than 60 s for 1000 queues once 5000 existed, 500 keeps a wide margin.
#
# @return number of objects per request
proc cluster_bulk_chunk_size {} {
   return 500
}

## @brief delete a list of objects with as few qconf requests as possible
#
# Where the version takes a name list ("-dq a,b,c") a cleanup loop over N objects
# becomes one request per cluster_bulk_chunk_size() objects instead of N; where it
# does not, this falls back to one request per object.
#
# A failed request does not stop the deletion: every chunk (or every object in
# the fallback) is still sent, so as much as possible is removed, and the result
# is a failure if any of them failed - as a single request over the whole list
# behaved, where qconf processes every name.
#
# Only five options are affected - -dcal, -dckpt, -dhgrp, -dp and -dq - the
# others have always taken a list. Verified against the 9.1.4 parser
# (clients/qconf/ocs_qconf_parse.cc): those five call lSetString() on the single
# argument or hand it to cqueue_create()/hgroup_create(), while the rest use
# lString2List(), parse_name_list_to_cull() or a tokenizer.
#
# The result is taken from the exit status, not from the output, because the
# message based check of handle_sge_errors() cannot judge a list deletion: for
# "del" the success message is registered before the error message and the first
# match wins, so a batch where only some objects were removed still looks like a
# complete success. This is why the generic del_<obj> procedures delegate here
# for a list instead of the other way round.
#
# @param qconf_opt  delete option, e.g. "-dq"
# @param names      list of object names, may be empty
# @param what       object type, for the log and the failure message
# @param on_host    host to start qconf on, default: any
# @param as_user    user to start qconf as, default: CHECK_USER
# @param raise_error do add an error message to the error stack
# @return 1 on success, 0 on failure
proc cluster_delete_object_list {qconf_opt names what {on_host ""} {as_user ""} {raise_error 1}} {
   if {[llength $names] == 0} {
      return 1
   }

   if {[lsearch -exact {-dcal -dckpt -dhgrp -dp -dq} $qconf_opt] >= 0 &&
       ![ge_has_feature "delete-object-lists" 1]} {
      set ret 1
      foreach name $names {
         set output [start_sge_bin "qconf" "$qconf_opt $name" $on_host $as_user]
         if {$prg_exit_state != 0} {
            ts_log_severe "deleting $what $name with qconf $qconf_opt failed:\n$output" $raise_error
            set ret 0
         }
      }
      ts_log_fine "deleted [llength $names] $what with one qconf $qconf_opt request each\
                   (this version does not take a name list)"
      return $ret
   }

   # one request per chunk, see cluster_bulk_chunk_size(); a failed chunk does not stop the others
   set chunk [cluster_bulk_chunk_size]
   set requests 0
   set ret 1
   for {set first 0} {$first < [llength $names]} {incr first $chunk} {
      set part [lrange $names $first [expr {$first + $chunk - 1}]]
      set output [start_sge_bin "qconf" "$qconf_opt [join $part ,]" $on_host $as_user prg_exit_state \
                                [cluster_bulk_timeout [llength $part]]]
      if {$prg_exit_state != 0} {
         ts_log_severe "deleting [llength $part] $what with qconf $qconf_opt failed:\n$output" $raise_error
         set ret 0
      }
      incr requests
   }
   ts_log_fine "deleted [llength $names] $what with $requests qconf $qconf_opt request(s)"
   return $ret
}

###
# @brief delete a list of objects, returning the convention of handle_sge_errors()
#
# Same as cluster_delete_object_list(), but with the return value a del_<obj>
# procedure has to deliver to its callers, so that it can be returned directly.
#
# @return 0 on success, -1 on failure
##
proc cluster_delete_object_list_errno {qconf_opt names what on_host as_user raise_error} {
   if {[cluster_delete_object_list $qconf_opt $names $what $on_host $as_user $raise_error]} {
      return 0
   }
   return -1
}

###
# @brief open a directory to collect objects for one bulk request
#
# @param[out] local_var set to 1 if the directory is on the local host
# @return the directory path
##
###
# @brief fetch the global and all host configurations with one request
#
# The counterpart to the -A options this file already uses for writing: qconf
# -Sconf writes the global configuration and one file per host into a directory,
# in a single request. check_if_test_cleaned_up used to ask host by host, which
# on a six host setup is six remote calls after every test -- measured at about
# three seconds, of which the call overhead is the larger part.
#
# Only from 9.2.0: the -S options do not exist in 9.0 and 9.1, and the testsuite
# runs against those as well. The caller has to keep its per host path for them,
# which is why this returns 0 rather than raising an error.
#
# @param conf_var name of an array to fill, keyed "<host>,<attribute>". A host
#                 that answered at all also gets "<host>," set to 1, so a caller
#                 can tell "no local configuration" from "no attributes in it".
# @return 1 when the array was filled, 0 when the caller has to fall back
##
proc cluster_bulk_get_configs {conf_var} {
   get_current_cluster_config_array ts_config
   global CHECK_USER

   upvar $conf_var conf
   array unset conf

   if {![is_version_in_range "9.2.0"]} {
      return 0
   }

   set dir [cluster_bulk_open is_local]
   set host [config_get_best_suited_admin_host]
   set output [start_sge_bin "qconf" "-Sconf $dir" $host "" prg_exit_state 60 0]
   if {$prg_exit_state != 0} {
      ts_log_fine "qconf -Sconf failed, falling back to one call per host:\n$output"
      catch {cluster_bulk_delete $host $dir $is_local}
      return 0
   }

   # List first, read second. get_file_content raises an error of its own when a
   # file is missing, so asking for a host that has no local configuration would
   # turn "nothing to report" into a failure. A host without a file is exactly
   # what the caller needs to be able to see.
   # -1 is not optional: the remote call runs through a pty, so ls formats in
   # columns and the names would arrive tab separated on one line.
   set listing [start_remote_prog $host $CHECK_USER "ls" "-1 $dir" prg_exit_state 60 0]
   if {$prg_exit_state != 0} {
      ts_log_fine "cannot list $dir, falling back to one call per host"
      catch {cluster_bulk_delete $host $dir $is_local}
      return 0
   }

   foreach name [split [string trim $listing] "\n"] {
      set name [string trim $name]
      if {$name eq ""} {
         continue
      }
      unset -nocomplain lines
      get_file_content $host $CHECK_USER "$dir/$name" lines
      set conf($name,) 1
      if {![info exists lines(0)]} {
         continue
      }
      for {set i 1} {$i <= $lines(0)} {incr i} {
         set id [lindex $lines($i) 0]
         set value [lrange $lines($i) 1 end]
         if {$id ne "" && $value ne ""} {
            set conf($name,$id) $value
         }
      }
   }

   catch {cluster_bulk_delete $host $dir $is_local}
   return 1
}

###
# @brief the object kinds a cluster snapshot covers
#
# One entry per kind: {<qconf export option> <directory or file name> <singleton>}.
#
# "singleton" marks the two kinds that exist exactly once and therefore take a
# FILE name instead of a directory - qconf rejects a directory for them with
# "a directory argument is not allowed for this object".
#
# Admin hosts, submit hosts, managers and operators need no entry of their own:
# since the reserved-object migration they live in the "@admin_hosts" /
# "@submit_hosts" host groups and the "manager" / "operator" usersets, so -Shgrp
# and -Su already carry them.
#
# @return the list of kind descriptions
##
proc cluster_snapshot_kinds {} {
   return {
      {-Sconf  conf     0}
      {-Se     exechost 0}
      {-Sq     queue    0}
      {-Sp     pe       0}
      {-Sce    complex  0}
      {-Srqs   rqs      0}
      {-Sprj   project  0}
      {-Shgrp  hgroup   0}
      {-Sckpt  ckpt     0}
      {-Scal   calendar 0}
      {-Su     userset  0}
      {-Suser  user     0}
      {-Srole  role     0}
      {-Ssconf sconf    1}
      {-Sstree stree    1}
   }
}

###
# @brief take a snapshot of every configuration object in the cluster
#
# Exports all object kinds with "qconf -fmt json -S<obj>" and reads the result
# back into one array. This is the raw material for the cleanup verification of
# CS-984: the same snapshot taken before a test's setup and after its cleanup
# says what the test left behind, without anyone having to describe what a
# default looks like.
#
# Only the main cluster configuration (number 0) is looked at. check.exp makes
# sure that is the current one before a test starts.
#
# @param snap_var   name of an array to fill, keyed "<kind>,<object>,<attribute>".
#                   An object that exists also gets "<kind>,<object>," set to 1,
#                   so "object without attributes" stays distinguishable from
#                   "object absent".
# @param timing_var optional name of a variable that receives the duration in ms
# @return 1 when the array was filled, 0 when the caller has to treat the
#         baseline as lost. Never raises - a snapshot that cannot be taken is a
#         missing measurement, never a test failure.
##
proc cluster_snapshot_take {snap_var {timing_var ""}} {
   get_current_cluster_config_array ts_config
   global CHECK_USER CHECK_HAVE_JSON

   upvar $snap_var snap
   array unset snap
   if {$timing_var ne ""} {
      upvar $timing_var timing
      set timing 0
   }

   if {![info exists CHECK_HAVE_JSON] || !$CHECK_HAVE_JSON} {
      ts_log_fine "no json package - cannot take a cluster snapshot"
      return 0
   }
   if {![ge_has_feature "bulk-object-export"]} {
      ts_log_fine "product has no bulk object export - cannot take a cluster snapshot"
      return 0
   }

   set start [clock milliseconds]
   set host [config_get_best_suited_admin_host]
   set dir [cluster_bulk_open is_local]
   set ok 1
   set objects 0

   # One remote call for all fifteen exports, not one per kind. Measured on a six
   # host cluster: fifteen start_sge_bin calls cost 5.4 s, of which about 96 % is
   # the spawn round trip - the qconf work inside them is some 12 ms each. The
   # exports are therefore chained into a single script line, with a marker after
   # each one that carries its exit code, since the script's own exit code only
   # tells us about the last command.
   set arch [resolve_arch $host]
   set binary "$ts_config(product_root)/bin/$arch/qconf"
   set commands {}
   foreach kind [cluster_snapshot_kinds] {
      lassign $kind opt name is_singleton
      if {$is_singleton} {
         set target "$dir/$name.json"
      } else {
         # The trailing slash is not cosmetic. Directory mode is chosen when the
         # argument IS a directory or ENDS IN a slash; without it qconf would
         # take the still missing path for an object name and export a single
         # object into a file of that name.
         set target "$dir/$name/"
      }
      lappend commands "$binary -fmt json $opt $target"
      lappend commands "echo SNAPSHOT_RC $name \$?"
   }

   # The command list goes into the ARGUMENTS of /bin/sh, never into the command
   # itself: open_remote_spawn_process names its generated script after
   # [file tail $exec_command], so a compound command would put semicolons and
   # spaces into a file name and the file check that follows would time out.
   #
   # Single quotes, not double: the outer shell runs the generated script, and
   # inside double quotes it would expand every "$?" itself before the inner
   # shell ever sees it.
   #
   # raise_error off: a snapshot that cannot be taken is a missing measurement.
   # It must never turn into a warning against the test that happened to run.
   set output [start_remote_prog $host $CHECK_USER "/bin/sh" "-c '[join $commands "; "]'" \
                                 prg_exit_state 120 0 "" "" 1 1 0 0]

   array set rc {}
   foreach line [split $output "\n"] {
      if {[regexp {SNAPSHOT_RC ([a-z]+) ([0-9]+)} $line -> rc_name rc_value]} {
         set rc($rc_name) $rc_value
      }
   }

   foreach kind [cluster_snapshot_kinds] {
      lassign $kind opt name is_singleton

      if {![info exists rc($name)]} {
         ts_log_fine "no result for $opt in the snapshot output, snapshot incomplete:\n$output"
         set ok 0
         break
      }
      if {$rc($name) != 0} {
         # A cluster without a share tree answers -Sstree with exit code 1 and
         # writes nothing. That is "no such object", not a failure, and it must
         # not cost the whole snapshot - otherwise every cluster without a share
         # tree would lose its baseline after every test. A qmaster that is
         # really gone shows up in the thirteen directory kinds anyway.
         if {$is_singleton} {
            ts_log_finer "no $name object in this cluster"
            continue
         }
         ts_log_fine "qconf $opt failed (exit $rc($name)), snapshot incomplete:\n$output"
         set ok 0
         break
      }

      incr objects [cluster_snapshot_read $host $is_local $dir $name $is_singleton snap]
   }

   # "<dir>: N object(s) exported, M failed" - one summary line per kind. A
   # partial export has to count as a failure: a snapshot that quietly lost an
   # object would later read as "the test deleted it".
   if {$ok} {
      foreach line [split $output "\n"] {
         if {[regexp {([0-9]+) object\(s\) exported, ([0-9]+) failed} $line -> exported failed] &&
             $failed != 0} {
            ts_log_fine "export reported $failed failure(s), snapshot incomplete:\n$output"
            set ok 0
            break
         }
      }
   }

   catch {cluster_bulk_delete $host $dir $is_local}

   set elapsed [expr {[clock milliseconds] - $start}]
   if {$timing_var ne ""} {
      set timing $elapsed
   }
   if {!$ok} {
      array unset snap
      return 0
   }
   ts_log_fine "cluster snapshot: $objects object(s) in ${elapsed} ms"
   return 1
}

###
# @brief read the exported files of one object kind into the snapshot array
#
# Helper of cluster_snapshot_take, not meant to be called on its own.
#
# When the export ran on the local host the files are read with plain Tcl I/O -
# a snapshot has around a hundred files, and one remote call per file would cost
# more than the export itself. Only a remote admin host takes the slow path, and
# says so, so the cost stays visible.
#
# @return the number of objects read
##
proc cluster_snapshot_read {host is_local dir name is_singleton snap_var} {
   global CHECK_USER

   upvar $snap_var snap

   set files {}
   if {$is_singleton} {
      set files [list "$dir/$name.json"]
   } elseif {$is_local} {
      set files [glob -nocomplain -directory "$dir/$name" *]
   } else {
      # List first, read second: asking for a file that is not there would turn
      # "no objects of this kind" into an error.
      set listing [start_remote_prog $host $CHECK_USER "ls" "-1 $dir/$name" prg_exit_state 60 0]
      if {$prg_exit_state != 0} {
         return 0
      }
      foreach entry [split [string trim $listing] "\n"] {
         set entry [string trim $entry]
         if {$entry ne ""} {
            lappend files "$dir/$name/$entry"
         }
      }
   }

   set count 0
   foreach file $files {
      set text ""
      if {$is_local} {
         if {![file exists $file]} {
            continue
         }
         set fh [open $file r]
         set text [read $fh]
         close $fh
      } else {
         unset -nocomplain lines
         get_file_content $host $CHECK_USER $file lines
         if {![info exists lines(0)]} {
            continue
         }
         for {set i 1} {$i <= $lines(0)} {incr i} {
            append text $lines($i) "\n"
         }
      }

      if {[catch {set object [::json::json2dict $text]} err]} {
         ts_log_fine "cannot parse $file as json, snapshot incomplete: $err"
         continue
      }
      # The envelope members carry the schema URL and the object type, not
      # configuration - they would show up as a difference on every version bump.
      set object [dict remove $object "\$schema" "\$id"]

      set object_name [file rootname [file tail $file]]
      set snap($name,$object_name,) 1
      dict for {attribute value} $object {
         set snap($name,$object_name,$attribute) $value
      }
      incr count
   }
   return $count
}

###
# @brief remove a directory made by cluster_bulk_open
##
proc cluster_bulk_delete {host dir is_local} {
   if {$is_local} {
      delete_directory $dir
   } else {
      remote_delete_directory $host $dir
   }
}

proc cluster_bulk_open {local_var} {
   upvar $local_var is_local

   set host [config_get_best_suited_admin_host]
   set dir [get_tmp_directory_name $host "default" "tmp" 1]
   set is_local [expr {$host eq [gethostname]}]
   if {$is_local} {
      file mkdir $dir
   } else {
      remote_file_mkdir $host $dir
   }
   return $dir
}

###
# @brief send one bulk request for everything collected in the directory
#
# Checks the "N object(s) added/modified, M failed" summary. A partially created
# configuration has to be an error: a test running on it would report numbers
# that look plausible and are quietly wrong.
#
# @param dir       directory from cluster_bulk_open
# @param qconf_opt the add option, e.g. "-Aconf"
# @param expected  number of objects written into the directory
# @return 1 on success, 0 on failure
##
proc cluster_bulk_commit {dir qconf_opt expected} {
   if {$expected == 0} {
      return 1
   }

   set host [config_get_best_suited_admin_host]
   set result [start_sge_bin "qconf" "$qconf_opt $dir" $host "" prg_exit_state [cluster_bulk_timeout $expected]]

   set failed -1
   regexp {([0-9]+) failed} $result -> failed
   if {$failed != 0} {
      ts_log_severe "bulk creation of $expected object(s) via qconf $qconf_opt failed\
                     ($failed object(s)):\n$result"
      return 0
   }
   # neutral wording on purpose - the same helper sends -A<obj> (create) and
   # -Me (modify) requests
   ts_log_fine "$expected object(s) in one qconf $qconf_opt request"
   return 1
}

###
# @brief write one local configuration into a bulk directory
#
# Configurations do not go through the object writers of the cs_cluster_* helpers
# and cannot: a configuration object has no name attribute, its host comes from
# the FILE NAME. That is also why every file has to be written separately even
# though one request sends them all.
#
# The values are merged over the configuration the host has now and an empty
# value removes an attribute - the same rule set_config() applies, so that both
# paths produce the same object.
#
# Unlike set_config() a missing configuration is never an error here: the caller
# is creating them, and since CS-2311 "-Aconf" upserts, so it does not need to
# know whether the host had one before.
#
# @param dir          directory from cluster_bulk_open
# @param is_local     1 if the directory is on the local host
# @param host         host the configuration belongs to
# @param change_array name of the array holding the values to set
# @return nothing
##
proc cluster_bulk_write_config {dir is_local host change_array} {
   upvar $change_array chgar
   global CHECK_USER

   unset -nocomplain current_values
   get_config current_values $host 60 0
   foreach elem [array names chgar] {
      if {$chgar($elem) eq ""} {
         unset -nocomplain current_values($elem)
      } else {
         set current_values($elem) $chgar($elem)
      }
   }

   unset -nocomplain data
   dump_array_to_file_data current_values data
   if {$is_local} {
      save_file "$dir/$host" data
   } else {
      write_remote_file [config_get_best_suited_admin_host] $CHECK_USER "$dir/$host" data
   }
}

###
# @brief write one object into a bulk directory
#
# Two things have to be done explicitly here, both of which the per-object add_*
# procedures do internally:
#
#   the defaults, because qconf rejects an object missing a required attribute;
#
#   the NAME, because the attribute arrays the callers build do not carry it -
#   add_pe/add_queue/... take it as a separate argument. A bulk request has no
#   such argument, so without this every object in the directory carries the name
#   from the defaults ("template") and qconf rejects the lot with
#   "Keyword (TEMPLATE) not allowed as objectname".
#
# @param dir           directory from cluster_bulk_open
# @param is_local      as returned by cluster_bulk_open
# @param name          object name, also used as the file name
# @param name_attr     attribute holding the name: qname, pe_name, group_name,
#                      name, hostname - one per object type
# @param defaults_proc set_<obj>_defaults procedure to seed the attributes
# @param attr_array    name of the array holding the caller's attributes
# @return nothing
##
proc cluster_bulk_write_object {dir is_local name name_attr defaults_proc attr_array} {
   upvar $attr_array attrs
   global CHECK_USER

   unset -nocomplain full
   $defaults_proc full
   foreach elem [array names attrs] {
      set full($elem) $attrs($elem)
   }
   set full($name_attr) $name

   unset -nocomplain data
   dump_array_to_file_data full data

   if {$is_local} {
      save_file "$dir/$name" data
   } else {
      write_remote_file [config_get_best_suited_admin_host] $CHECK_USER "$dir/$name" data
   }
}

## @brief create several objects of one type that share their attributes
#
# For test setups that need N objects differing only in their name. Before 9.2
# there is no directory request, so the caller has to say how a single object is
# created - that call differs per object type and cannot be derived here.
#
# From 9.2 the objects go in requests of cluster_bulk_chunk_size() objects. The
# first failed request ends the creation: the later chunks are not sent, because a
# test cannot run on a partial setup anyway.
#
# @param qconf_opt     add option, e.g. "-Aq"
# @param names         object names
# @param name_attr     attribute holding the name, e.g. "qname"
# @param defaults_proc set_<obj>_defaults procedure
# @param attr_array    name of the array with the attributes shared by all of them
# @param add_proc      script for the per object fallback, the name is appended
# @return 1 on success, 0 on failure
proc cluster_bulk_add_objects {qconf_opt names name_attr defaults_proc attr_array add_proc} {
   upvar $attr_array attrs

   if {[llength $names] == 0} {
      return 1
   }

   if {![ge_has_feature "bulk-object-requests" 1]} {
      foreach name $names {
         uplevel 1 [concat $add_proc [list $name]]
      }
      return 1
   }

   # one request per chunk, see cluster_bulk_chunk_size()
   set chunk [cluster_bulk_chunk_size]
   for {set first 0} {$first < [llength $names]} {incr first $chunk} {
      set part [lrange $names $first [expr {$first + $chunk - 1}]]
      set dir [cluster_bulk_open is_local]
      foreach name $part {
         cluster_bulk_write_object $dir $is_local $name $name_attr $defaults_proc attrs
      }
      if {![cluster_bulk_commit $dir $qconf_opt [llength $part]]} {
         return 0
      }
   }
   return 1
}

## @brief create several objects of one type, each with its own attributes
#
# The counterpart of cluster_bulk_add_objects() for setups where the objects
# differ - a set of parallel environments varying in their allocation rule, for
# example. Requests of cluster_bulk_chunk_size() objects create them, a directory
# holds one file per object and those may differ freely. As in
# cluster_bulk_add_objects() the first failed request ends the creation.
#
# @param qconf_opt     add option, e.g. "-Ap"
# @param name_attr     attribute holding the name, e.g. "pe_name"
# @param defaults_proc set_<obj>_defaults procedure
# @param objects       list of {name {attribute value ...}} pairs
# @param add_proc      script for the per object fallback, name and attribute
#                      list are appended
# @return 1 on success, 0 on failure
proc cluster_bulk_add_objects_each {qconf_opt name_attr defaults_proc objects add_proc} {
   if {[llength $objects] == 0} {
      return 1
   }

   if {![ge_has_feature "bulk-object-requests" 1]} {
      foreach obj $objects {
         uplevel 1 [concat $add_proc [list [lindex $obj 0] [lindex $obj 1]]]
      }
      return 1
   }

   # one request per chunk, see cluster_bulk_chunk_size()
   set chunk [cluster_bulk_chunk_size]
   for {set first 0} {$first < [llength $objects]} {incr first $chunk} {
      set part [lrange $objects $first [expr {$first + $chunk - 1}]]
      set dir [cluster_bulk_open is_local]
      foreach obj $part {
         unset -nocomplain attrs
         array set attrs [lindex $obj 1]
         cluster_bulk_write_object $dir $is_local [lindex $obj 0] $name_attr $defaults_proc attrs
      }
      if {![cluster_bulk_commit $dir $qconf_opt [llength $part]]} {
         return 0
      }
   }
   return 1
}

###
# @brief write one execution host object into a bulk directory
#
# Follows set_exechost(): the values are merged over what the host has now, and
# load_values/processors are dropped because "qconf -Me" refuses to take them
# while get_exechost() reports them.
#
# @param dir          directory from cluster_bulk_open
# @param is_local     1 if the directory is on the local host
# @param host         execution host
# @param change_array name of the array holding the values to set
# @return 1 on success, 0 if the host could not be read
##
proc cluster_bulk_write_exechost {dir is_local host change_array} {
   upvar $change_array chgar
   global CHECK_USER

   unset -nocomplain old_values
   if {[get_exechost old_values $host] != 0} {
      ts_log_severe "cannot read execution host $host for a bulk modification"
      return 0
   }
   foreach elem [array names chgar] {
      set old_values($elem) "$chgar($elem)"
   }
   unset -nocomplain old_values(load_values) old_values(processors)

   unset -nocomplain data
   dump_array_to_file_data old_values data
   if {$is_local} {
      save_file "$dir/$host" data
   } else {
      write_remote_file [config_get_best_suited_admin_host] $CHECK_USER "$dir/$host" data
   }
   return 1
}

###
# @brief set the same values on several execution hosts with one request
#
# Typical use is a test setup raising the capacity of every exec host. Before 9.2
# it falls back to one set_exechost() per host.
#
# @param hosts        list of execution hosts
# @param change_array name of the array holding the values to set on each of them
# @return 1 on success, 0 on failure
##
proc cluster_bulk_mod_exechosts {hosts change_array} {
   upvar $change_array chgar

   if {[llength $hosts] == 0} {
      return 1
   }

   if {![ge_has_feature "bulk-object-requests" 1]} {
      set ret 1
      foreach host $hosts {
         if {[set_exechost chgar $host] != 0} {
            set ret 0
         }
      }
      return $ret
   }

   set dir [cluster_bulk_open is_local]
   set count 0
   foreach host $hosts {
      if {[cluster_bulk_write_exechost $dir $is_local $host chgar]} {
         incr count
      }
   }
   return [cluster_bulk_commit $dir "-Me" $count]
}

###
# @brief set one attribute per execution host with one request
#
# The counterpart of cluster_bulk_mod_exechosts() for restoring backed up values,
# where every host gets a different one.
#
# @param hosts       list of execution hosts
# @param attribute   name of the attribute to set, e.g. "complex_values"
# @param value_array name of an array mapping host name to the value for it
# @return 1 on success, 0 on failure
##
proc cluster_bulk_mod_exechosts_attr {hosts attribute value_array} {
   upvar $value_array values

   if {[llength $hosts] == 0} {
      return 1
   }

   if {![ge_has_feature "bulk-object-requests" 1]} {
      set ret 1
      foreach host $hosts {
         set chgar($attribute) "$values($host)"
         if {[set_exechost chgar $host] != 0} {
            set ret 0
         }
      }
      return $ret
   }

   set dir [cluster_bulk_open is_local]
   set count 0
   foreach host $hosts {
      set chgar($attribute) "$values($host)"
      if {[cluster_bulk_write_exechost $dir $is_local $host chgar]} {
         incr count
      }
   }
   return [cluster_bulk_commit $dir "-Me" $count]
}

### @brief deletes almost all cluster objects
#
# Deletes all cluster objects except for those ones that cannot be deleted
# because of OCS/GCS requirements (e.g. builtin complexes, global host, ...)
# Might fails if there are dependencies between objects.
# For example, if a queue is still referenced in a different queue (suspend on subordinate)...
#
# Might cause issues if this function is used in tests that do not restore the cluster because
# some objects might be required by the testsuite framework (e.g. configuration objects)
#
proc cluster_delete_all_objects {} {
   cluster_delete_all_queues
   cluster_delete_all_hostgroups
   cluster_delete_all_exechosts
   cluster_delete_all_calendars
   cluster_delete_all_ckpts
   cluster_delete_all_configs
   cluster_delete_all_pes
   cluster_delete_all_projects
   cluster_delete_all_rqss
   cluster_delete_all_users
   cluster_delete_all_usersets

   # builtin complexes and global host cannot be deleted
}

proc cluster_delete_all_queues {} {
   get_queue_list queue_list "" "" 0

   # exit if list is already empty
   if {[llength $queue_list] == 1 && [lindex $queue_list 0] == "no cqueue list defined"} {
      return
   }

   # delete all queues
   cluster_delete_object_list "-dq" $queue_list "cluster queue(s)"
}

###
# @brief delete the host groups a test may have left behind
#
# Two kinds of host group are left alone, because the qmaster refuses to delete
# them - and asking anyway does not just fail for them: cluster_delete_object_list()
# sends one request per chunk of the list and judges it by the exit status, so a
# single denied name fails the whole deletion.
#
#   - "@admin_hosts", "@submit_hosts" and "@exec_hosts" back the admin, submit
#     and execution host lists since CS-2438. The qmaster answers "remove its
#     members instead".
#   - "@@<queue>" carries the host list of the cluster queue of that name
#     (CS-2677) and is bound to its lifetime. It disappears with its queue,
#     which cluster_delete_all_queues() has already removed by the time we get
#     here; a leftover would still be refused on its own.
#
# They are in the same category as the reserved usersets in
# cluster_delete_all_usersets(), the builtin complexes and the global host:
# part of the cluster, not a test's leftovers.
#
# @return 1 on success, 0 on failure
##
proc cluster_delete_all_hostgroups {} {
   get_hostgroup_list hgroup_list "" "" 0

   # exit if list is already empty
   if {[llength $hgroup_list] == 1 && [lindex $hgroup_list 0] == "no host group list defined"} {
      return 1
   }

   set to_delete {}
   foreach hgroup_name $hgroup_list {
      if {$hgroup_name eq "@admin_hosts" || $hgroup_name eq "@submit_hosts" ||
          $hgroup_name eq "@exec_hosts" || [string match "@@*" $hgroup_name]} {
         continue
      }
      lappend to_delete $hgroup_name
   }

   return [cluster_delete_object_list "-dhgrp" $to_delete "host group(s)"]
}

proc cluster_delete_all_exechosts {} {
   get_exechost_list exec_host_list "" "" 0

   # exit if list is already empty
   if {[llength $exec_host_list] == 1 && [lindex $exec_host_list 0] == "no execution host defined"} {
      return
   }
   cluster_delete_object_list "-de" $exec_host_list "execution host(s)"
}

proc cluster_delete_all_calendars {} {
   get_calendar_list cal_list "" "" 0

   # exit if list is already empty
   if {[llength $cal_list] == 1 && [lindex $cal_list 0] == "no calendar defined"} {
      return
   }
   cluster_delete_object_list "-dcal" $cal_list "calendar(s)"
}

proc cluster_delete_all_ckpts {} {
   get_ckpt_list ckpt_list "" "" 0

   # exit if list is already empty
   if {[llength $ckpt_list] == 1 && [lindex $ckpt_list 0] == "no ckpt interface definition defined"} {
      return
   }
   cluster_delete_object_list "-dckpt" $ckpt_list "checkpointing interface(s)"
}

proc cluster_delete_all_configs {} {
   get_config_list conf_list "" "" 0

   # exit if list is already empty
   if {[llength $conf_list] == 1 && [lindex $conf_list 0] == "no config defined"} {
      return
   }
   cluster_delete_object_list "-dconf" $conf_list "local configuration(s)"
}

proc cluster_delete_all_pes {} {
   get_pe_list pe_list "" "" 0

   # exit if list is already empty
   if {[llength $pe_list] == 1 && [lindex $pe_list 0] == "no parallel environment defined"} {
      return
   }
   cluster_delete_object_list "-dp" $pe_list "parallel environment(s)"
}

proc cluster_delete_all_projects {} {
   get_project_list project_list "" "" 0

   # exit if list is already empty
   if {[llength $project_list] == 1 && [lindex $project_list 0] == "no project list defined"} {
      return
   }
   cluster_delete_object_list "-dprj" $project_list "project(s)"
}

proc cluster_delete_all_rqss {} {
   get_rqs_list rqs_list "" "" 0

   # exit if list is already empty
   if {[llength $rqs_list] == 1 && [lindex $rqs_list 0] == "no resource quota set list defined"} {
      return
   }
   cluster_delete_object_list "-drqs" $rqs_list "resource quota set(s)"
}

proc cluster_delete_all_users {} {
   global CHECK_USER
   get_user_list user_list "" "" 0

   # exit if list is already empty
   if {[llength $user_list] == 1 && [lindex $user_list 0] == $CHECK_USER} {
      return
   }
   # the testsuite user itself must survive the cleanup
   set to_delete {}
   foreach user_name $user_list {
      if {$user_name != $CHECK_USER} {
         lappend to_delete $user_name
      }
   }
   cluster_delete_object_list "-duser" $to_delete "user(s)"
}

proc cluster_delete_all_usersets {} {
   get_userset_list userset_list "" "" 0

   # exit if list is already empty
   if {[llength $userset_list] == 1 && [lindex $userset_list 0] == "no userset list defined"} {
      return
   }

   # "manager" and "operator" back the manager/operator lists since CS-2394 and
   # cannot be deleted - the qmaster denies it and tells the caller to remove the
   # members instead. They belong to the same category as the builtin complexes
   # and the global host below: part of the cluster, not of a test's leftovers.
   set to_delete {}
   foreach userset_name $userset_list {
      if {$userset_name eq "manager" || $userset_name eq "operator"} {
         continue
      }
      lappend to_delete $userset_name
   }
   cluster_delete_object_list "-dul" $to_delete "userset list(s)"
}

