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

# ocs_mail.tcl
#
# Capturing the mails the cluster sends. ocs_mail_capture_enable() replaces the
# configured mailer by scripts/ocs_mail_capture.sh, which stores every mail as a
# JSON file in a capture directory instead of delivering it; ocs_mail_capture_get()
# returns the captured mails as dicts with the members argv, subject, recipients,
# body, user, uid, host and time (see the script for their meaning).
#
#    ocs_mail_capture_enable
#    ... provoke a mail ...
#    ocs_mail_capture_get mails 1
#    set subject [dict get [lindex $mails 0] subject]
#    ocs_mail_capture_disable
#
# Only one capture is active at a time. Its state is kept in the global array
# ocs_mail_capture, because source_tcl_files() redefines the procedures.
#
# Cluster-wide capture (CS-3581): when the testsuite parameter mail_application is
# set to the pseudo value SEND-TO-RESULTS, no mail leaves the test cluster at all.
# The cluster installation configures the capturing mailer as the global and the
# local mailer, storing every mail in
#
#    <results_dir>/mails/<commd_port>/mail.<time>.<host>.<pid>.json
#
# and the mails of the testsuite itself (reports) go to
#
#    <results_dir>/mails/testsuite/mail.<time>.<pid>.<n>.txt
#
# ocs_mail_capture_enable() then leaves the mailer alone and redirects the
# cluster's mails into a subdirectory of its own by writing that directory into
# the file "target" of the cluster capture directory, which ocs_mail_capture.sh
# reads; ocs_mail_capture_disable() empties "target" and removes the
# subdirectory again.

## @brief Tell whether the testsuite is configured to capture all mails of the cluster
#
# The pseudo value SEND-TO-RESULTS of the testsuite parameter mail_application
# switches the cluster-wide capture on (CS-3581).
#
# @return 1 if mail_application is SEND-TO-RESULTS, 0 otherwise
proc ocs_mail_capture_cluster_configured {} {
   get_current_cluster_config_array ts_config

   if {[info exists ts_config(mail_application)] && $ts_config(mail_application) eq "SEND-TO-RESULTS"} {
      return 1
   }
   return 0
}

## @brief Return the directory below the results directory the mails of the cluster are stored in
#
# One directory per cluster, named after its commd port, so that the clusters
# sharing a results directory never mix their mails.
#
# @return the cluster capture directory
proc ocs_mail_capture_cluster_dir {} {
   get_current_cluster_config_array ts_config

   return [file join $ts_config(results_dir) "mails" $ts_config(commd_port)]
}

## @brief Write the wrapper the cluster calls as its mailer
#
# @param dir     the capture directory the wrapper hands to ocs_mail_capture.sh
# @param wrapper the path of the wrapper script to create
# @return nothing, raises a Tcl error if the file cannot be written
proc ocs_mail_capture_write_wrapper {dir wrapper} {
   get_current_cluster_config_array ts_config

   set f [open $wrapper "w"]
   puts $f "#!/bin/sh"
   puts $f "exec \"$ts_config(testsuite_root_dir)/scripts/ocs_mail_capture.sh\" \"$dir\" \"\$@\""
   close $f
   file attributes $wrapper -permissions 0755
}

## @brief Write the redirection file of the cluster capture directory
#
# The file is rewritten in place and never removed or replaced by a rename: the
# capture directory is on NFS, and a reader on another host that once looked up
# the file sees new content of an existing file at its next open, whereas a newly
# created or renamed file may stay invisible for the lifetime of its cached lookup.
#
# @param target the directory the mails are to be stored in, "" for the cluster
#               capture directory itself
# @return nothing, raises a Tcl error if the file cannot be written
proc ocs_mail_capture_write_target {target} {
   set file [file join [ocs_mail_capture_cluster_dir] "target"]
   set f [open $file "w"]
   puts $f $target
   close $f
   file attributes $file -permissions 0644
}

## @brief Prepare the cluster-wide mail capture and return the mailer to configure
#
# Creates the cluster capture directory (writable for everybody, as the mailer
# runs as the user the daemon runs as - the admin user, root or the job owner),
# its redirection file and the wrapper script. Called by the cluster
# installation when ocs_mail_capture_cluster_configured() is true. An existing
# directory and the mails in it are kept.
#
# The result is also kept in the global ocs_mail_capture_cluster_mailer, from
# where setup_execd_conf() takes the mailer for the local configurations.
#
# @return the path of the wrapper to set as mailer, "" on error
proc ocs_mail_capture_cluster_setup {} {
   global ocs_mail_capture_cluster_mailer

   set ocs_mail_capture_cluster_mailer ""
   set dir [ocs_mail_capture_cluster_dir]
   set wrapper [file join $dir "mailer.sh"]
   if {[catch {
      file mkdir $dir
      file attributes $dir -permissions 0777
      ocs_mail_capture_write_wrapper $dir $wrapper
      ocs_mail_capture_write_target ""
   } err]} {
      ts_log_severe "cannot create the cluster mail capture directory $dir: $err"
      return ""
   }
   ts_log_fine "the cluster stores its mails in $dir"
   set ocs_mail_capture_cluster_mailer $wrapper
   return $wrapper
}

## @brief Return the first line of the redirection file of the cluster capture directory
#
# @return the directory the cluster's mails are redirected to, "" if they are not
#         redirected or the file cannot be read
proc ocs_mail_capture_read_target {} {
   set target ""
   catch {
      set f [open [file join [ocs_mail_capture_cluster_dir] "target"] "r"]
      gets $f target
      close $f
   }
   return [string trim $target]
}

## @brief Remove a capture directory, tolerating that NFS keeps it busy
#
# A file still open on another host is silly-renamed to .nfsXXXX by NFS, which
# makes the removal of its directory fail with "directory not empty". That is
# only logged: the capture is over in any case.
#
# @param dir the directory to remove
# @return nothing
proc ocs_mail_capture_remove_dir {dir} {
   if {[catch {file delete -force $dir} err]} {
      ts_log_fine "WARNING: cannot remove the mail capture directory $dir: $err"
   }
}

## @brief Tell whether the cluster-wide mail capture is set up and configured as global mailer
#
# @return 1 if mail_application is SEND-TO-RESULTS and the global mailer of the
#         cluster is the cluster capture wrapper, 0 otherwise
proc ocs_mail_capture_cluster_active {} {
   if {![ocs_mail_capture_cluster_configured]} {
      return 0
   }
   set dir [ocs_mail_capture_cluster_dir]
   if {![file isfile [file join $dir "target"]]} {
      return 0
   }
   if {[get_config conf "global" 60 0] != 0 || ![info exists conf(mailer)]} {
      return 0
   }
   if {$conf(mailer) ne [file join $dir "mailer.sh"]} {
      ts_log_fine "mail_application is SEND-TO-RESULTS, but the mailer is $conf(mailer)"
      return 0
   }
   return 1
}

## @brief Store a mail of the testsuite itself below the results directory instead of sending it
#
# Used for the report mails when mail_application is SEND-TO-RESULTS.
#
# @param to      the recipient(s)
# @param cc      the cc recipient(s), "" or "none" for none
# @param subject the subject
# @param body    the body
# @return 0 on success, -1 on error
proc ocs_mail_store_testsuite_mail {to cc subject body} {
   get_current_cluster_config_array ts_config
   global ocs_mail_store_count

   if {![info exists ocs_mail_store_count]} {
      set ocs_mail_store_count 0
   }
   incr ocs_mail_store_count
   set dir [file join $ts_config(results_dir) "mails" "testsuite"]
   set file [file join $dir "mail.[clock seconds].[pid].$ocs_mail_store_count.txt"]
   if {[catch {
      file mkdir $dir
      set f [open $file "w"]
      puts $f "To: $to"
      if {$cc ne "" && $cc ne "none"} {
         puts $f "Cc: $cc"
      }
      puts $f "Subject: $subject"
      puts $f ""
      puts $f $body
      close $f
   } err]} {
      ts_log_fine "cannot store the testsuite mail in $file: $err"
      return -1
   }
   ts_log_fine "stored the testsuite mail \"$subject\" in $file"
   return 0
}

## @brief Capture the mails of the cluster for a check
#
# Without the cluster-wide capture: creates the capture directory and the
# wrapper the cluster calls as its mailer, and sets that wrapper as mailer in
# the global configuration and in every local configuration that defines a
# mailer of its own - the testsuite installs a local mailer on the hosts, and a
# local value hides the global one. The previous configurations are kept for
# ocs_mail_capture_disable().
#
# With the cluster-wide capture (ocs_mail_capture_cluster_active()): the mailer
# is left alone; a subdirectory of the cluster capture directory is created and
# the cluster's mails are redirected into it. A redirection left over by an
# aborted check is reset, and a local mailer other than the cluster's (a local
# configuration created after the installation) is replaced for the time of the
# capture. The global configuration is kept for ocs_mail_capture_disable() in
# both cases.
#
# The directory is in the testsuite results directory, which every host of the
# cluster mounts, and is writable for everybody: the mailer runs as the user the
# daemon runs as, not as the user running the testsuite.
#
# @param hosts the hosts whose local configuration is checked for a mailer;
#              "" means the execution hosts and the master host
# @return the capture directory, "" on error
proc ocs_mail_capture_enable {{hosts ""}} {
   get_current_cluster_config_array ts_config
   global ocs_mail_capture

   if {[info exists ocs_mail_capture(dir)]} {
      ts_log_severe "a mail capture is already active in $ocs_mail_capture(dir)"
      return ""
   }

   if {$hosts == ""} {
      set hosts [lsort -unique [concat $ts_config(execd_nodes) $ts_config(master_host)]]
   }

   if {[ocs_mail_capture_cluster_active]} {
      # the global configuration is kept and restored as without the cluster-wide
      # capture: checks rely on ocs_mail_capture_disable() undoing their changes
      if {[get_config global_backup] != 0} {
         return ""
      }
      set cluster_dir [ocs_mail_capture_cluster_dir]
      set wrapper [file join $cluster_dir "mailer.sh"]

      # a redirection no capture of this process made is left over from a check
      # that ended between enable and disable
      set orphan [ocs_mail_capture_read_target]
      if {$orphan ne "" && $orphan ne $cluster_dir} {
         ts_log_fine "WARNING: resetting the redirection of the cluster mails left over in $orphan"
         if {[catch {ocs_mail_capture_write_target ""} err]} {
            ts_log_severe "cannot reset the redirection of the cluster mails: $err"
            return ""
         }
      }

      # a local configuration created after the installation (a reinstalled or
      # added execution host) has the mailer of the installer, which delivers
      set host_backups {}
      foreach host $hosts {
         unset -nocomplain host_backup
         if {[get_config host_backup $host 60 0] != 0 || ![info exists host_backup(mailer)] ||
             $host_backup(mailer) eq $wrapper} {
            continue
         }
         ts_log_fine "WARNING: host $host has the local mailer $host_backup(mailer), using $wrapper"
         lappend host_backups $host [array get host_backup]
         unset -nocomplain hconf
         set hconf(mailer) $wrapper
         set_config_and_propagate hconf $host
      }

      set dir [file join $cluster_dir "check.[clock milliseconds].[pid]"]
      if {[catch {
         file mkdir $dir
         file attributes $dir -permissions 0777
         ocs_mail_capture_write_target $dir
      } err]} {
         ts_log_severe "cannot redirect the cluster mails into $dir: $err"
         catch {file delete -force $dir}
         foreach {host backup} $host_backups {
            unset -nocomplain host_backup
            array set host_backup $backup
            reset_config_and_propagate host_backup $host
         }
         return ""
      }
      set ocs_mail_capture(dir) $dir
      set ocs_mail_capture(cluster) 1
      set ocs_mail_capture(global) [array get global_backup]
      set ocs_mail_capture(hosts) $host_backups
      ts_log_fine "capturing mails in $dir (cluster-wide capture)"
      return $dir
   }

   set dir [get_tmp_directory_name "" "mail_capture"]
   set wrapper "$dir/mailer.sh"
   if {[catch {
      file mkdir $dir
      file attributes $dir -permissions 0777
      ocs_mail_capture_write_wrapper $dir $wrapper
   } err]} {
      ts_log_severe "cannot create the mail capture directory $dir: $err"
      return ""
   }

   if {[get_config global_backup] != 0} {
      file delete -force $dir
      return ""
   }
   set ocs_mail_capture(dir) $dir
   set ocs_mail_capture(global) [array get global_backup]
   set ocs_mail_capture(hosts) {}

   set conf(mailer) $wrapper
   set_config_and_propagate conf

   foreach host $hosts {
      unset -nocomplain host_backup
      if {[get_config host_backup $host 60 0] != 0 || ![info exists host_backup(mailer)]} {
         continue
      }
      lappend ocs_mail_capture(hosts) $host [array get host_backup]
      set hconf(mailer) $wrapper
      set_config_and_propagate hconf $host
   }

   ts_log_fine "capturing mails in $dir"
   return $dir
}

## @brief Return the mails captured so far, waiting for a minimum number
#
# Each mail is one JSON file in the capture directory. The files are written
# under a hidden name and renamed when complete, so a file that is visible is
# complete. The directory is on NFS: a mail written on another host may take a
# moment to become visible here, which the wait covers.
#
# @param mails_var name of the variable the mails are returned in, a list of
#                  dicts ordered by the time they were sent
# @param min       the number of mails to wait for; 0 returns at once
# @param timeout   seconds to wait for them
# @param raise_error whether to report a timeout as an error
# @return the number of mails found, -1 on error
proc ocs_mail_capture_get {mails_var {min 1} {timeout 60} {raise_error 1}} {
   global ocs_mail_capture
   upvar $mails_var mails

   set mails {}
   if {![info exists ocs_mail_capture(dir)]} {
      ts_log_severe "no mail capture is active" $raise_error
      return -1
   }
   package require json

   set end [expr {[clock seconds] + [ts_scale_timeout $timeout]}]
   while {1} {
      set files [glob -nocomplain -directory $ocs_mail_capture(dir) "mail.*.json"]
      if {[llength $files] >= $min || [clock seconds] >= $end} {
         break
      }
      after 1000
   }

   set entries {}
   foreach file $files {
      if {[catch {
         set f [open $file "r"]
         set text [read $f]
         close $f
         set mail [::json::json2dict $text]
      } err]} {
         ts_log_severe "cannot read the captured mail $file: $err" $raise_error
         return -1
      }
      lappend entries [list [dict get $mail time] $file $mail]
   }
   foreach entry [lsort -integer -index 0 [lsort -index 1 $entries]] {
      lappend mails [lindex $entry 2]
   }

   if {[llength $mails] < $min} {
      ts_log_severe "expected at least $min mail(s) in $ocs_mail_capture(dir), got [llength $mails]" \
                    $raise_error
   }
   return [llength $mails]
}

## @brief Remove the mails captured so far, keeping the capture active
#
# @return nothing
proc ocs_mail_capture_clear {} {
   global ocs_mail_capture

   if {[info exists ocs_mail_capture(dir)]} {
      foreach file [glob -nocomplain -directory $ocs_mail_capture(dir) "mail.*.json"] {
         file delete -force $file
      }
   }
}

## @brief Restore the mailer configuration and remove the capture directory
#
# With the cluster-wide capture the global mailer was not changed: the global
# configuration and any local mailer replaced by ocs_mail_capture_enable() are
# restored, the redirection is reset to the cluster capture directory and the
# check's subdirectory removed.
# Safe to call when no capture is active, so that a cleanup function can call
# it unconditionally.
#
# @return nothing
proc ocs_mail_capture_disable {} {
   global ocs_mail_capture

   if {![info exists ocs_mail_capture(dir)]} {
      return
   }

   if {[info exists ocs_mail_capture(cluster)]} {
      if {[catch {ocs_mail_capture_write_target ""} err]} {
         ts_log_severe "cannot reset the redirection of the cluster mails: $err"
      }
      foreach {host backup} $ocs_mail_capture(hosts) {
         unset -nocomplain host_backup
         array set host_backup $backup
         reset_config_and_propagate host_backup $host
      }
      array set global_backup $ocs_mail_capture(global)
      reset_config_and_propagate global_backup
      set dir $ocs_mail_capture(dir)
      unset ocs_mail_capture
      ocs_mail_capture_remove_dir $dir
      return
   }

   foreach {host backup} $ocs_mail_capture(hosts) {
      unset -nocomplain host_backup
      array set host_backup $backup
      reset_config_and_propagate host_backup $host
   }
   array set global_backup $ocs_mail_capture(global)
   reset_config_and_propagate global_backup

   set dir $ocs_mail_capture(dir)
   unset ocs_mail_capture
   ocs_mail_capture_remove_dir $dir
}
