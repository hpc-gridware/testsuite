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

proc is_host_resolvable {hostname} {
   if {[catch {exec ping -c 1 $hostname} result]} {
      return 0
   } else {
      return 1
   }
}

## @brief set the file permissions of the distribution on its file server
#
# The installer asks the user to run util/setfileperm.sh by hand whenever it cannot
# change file permissions itself, which is the case when the distribution is on an
# NFS filesystem that maps user root to nobody. Do what it asks for: look up the file
# server of the product root in the filesystem configuration and run setfileperm.sh
# there, where root does have the necessary privileges.
#
# Returns 1 if the permissions have been set, 0 if no file server is configured for
# the product root or if setfileperm.sh failed.
#
proc installer_set_file_permissions_on_fileserver {} {
   get_current_cluster_config_array ts_config

   set fileserver [fs_config_get_server_for_path $ts_config(product_root) 0]
   if {$fileserver == ""} {
      ts_log_info "no file server is configured for $ts_config(product_root), the file permissions of the distribution are left as they are"
      return 0
   }

   ts_log_fine "starting setfileperm.sh on file server $fileserver"
   set output [start_remote_prog $fileserver "root" "$ts_config(product_root)/util/setfileperm.sh" "-auto $ts_config(product_root)" prg_exit_state 120 0 $ts_config(product_root)]
   if {$prg_exit_state != 0} {
      ts_log_severe "setfileperm.sh on host $fileserver failed:\n$output"
      return 0
   }

   ts_log_fine "done"
   return 1
}

## @brief reinstall the cluster from scratch as the final test step
#
# The upgrade_config test loads old-version configuration into the
# running cluster, leaving it in a modified state. Perform a full fresh
# (re)installation - the same end result as main menu item (21)
# "install cluster" - so subsequent tests start from a clean cluster.
#
# This performs the same operation as main menu item (21) "install cluster":
# menu_item_install_cluster with check_use_installed_system == 0, i.e. a
# genuine fresh install (install_core_system runs kill_running_system and
# then reinstalls from scratch).
#
# An earlier implementation of this function re-used the existing installation
# (check_use_installed_system 1) and only fell back to a fresh install when the
# re-use run failed. On a healthy but config-dirtied cluster the re-use run
# "succeeds", so nothing was actually reinstalled - hence the unconditional
# fresh install here.
#
# menu_item_install_cluster runs run_tests -> run_test -> run_test_level,
# which calls clear_all_check_errors. That unsets the global error
# bookkeeping and overwrites the check_* globals of the currently running
# upgrade_config check. We therefore snapshot the relevant globals before
# the reinstall and restore them afterwards, so upgrade_config's own
# pass/fail verdict (from the earlier upgrade steps) is preserved. A
# failing reinstall is intentionally NOT propagated into the
# upgrade_config verdict.
#
# @return nothing
proc installer_reinstall_fresh_cluster {} {
   global check_errno check_errstr
   global check_name check_functions
   global check_setup_function check_cleanup_function
   global check_setup_level_function check_cleanup_level_function
   global check_category check_needs check_version_range
   global check_root_access_needs check_need_running_system
   global check_use_installed_system
   global CHECK_ACT_PATH
   global CHECK_NO_DESCEND
   global check_cleanup_baseline check_cleanup_baseline_valid
   global check_reinit_on_tcl_error

   # snapshot the state of the running upgrade_config check
   if {[info exists check_errno]}  { set saved_errno  [array get check_errno] }
   if {[info exists check_errstr]} { set saved_errstr [array get check_errstr] }
   set saved_name                   $check_name
   set saved_functions              $check_functions
   set saved_setup_function         $check_setup_function
   set saved_cleanup_function       $check_cleanup_function
   set saved_setup_level_function   $check_setup_level_function
   set saved_cleanup_level_function $check_cleanup_level_function
   set saved_category               $check_category
   set saved_needs                  $check_needs
   #if {[info exists check_version_range]} {
   #   set saved_version_range $check_version_range
   #}
   set saved_root_access_needs      $check_root_access_needs
   set saved_need_running_system    $check_need_running_system
   set saved_use_installed_system   $check_use_installed_system
   set saved_act_path               $CHECK_ACT_PATH

   # perform the full fresh (re)installation - same as main menu item (21).
   # Force a fresh install (not re-use of the existing installation) so the
   # running cluster is killed and reinstalled with a clean configuration.
   set check_use_installed_system 0

   # no_descend says which tests the USER asked to run. It must not decide which
   # checks the framework needs in order to repair its own cluster.
   #
   # menu_item_install_cluster runs "run_tests root", and with the flag set that
   # selects the root node ALONE - which carries no test of its own, so the
   # reinstall installed nothing, reported nothing and returned success. Every
   # caller was affected: the three spooling migration checks whose cleanup IS
   # this proc, and the reinstall after a failed check. gcs-run-unit passes
   # no_descend for every unit, so on the runners it never worked, while
   # interactively - where the flag is unset - it always did. That is why the
   # cluster of a migration check kept a foreign 9.1 configuration, execd_spool_dir
   # included (CS-2500 is what that costs).
   set saved_no_descend $CHECK_NO_DESCEND
   set CHECK_NO_DESCEND 0

   # CS-984: the cleanup verification globals belong in the snapshot above for
   # the same reason the check_* ones do - the nested run_test overwrites them.
   # An INSTALL check takes no baseline of its own, so without this it would
   # inherit the CALLER's, compare a freshly installed cluster against the state
   # from before the caller ran, and report the reinstall's own work as the
   # caller having failed to clean up. And its final unset would take the
   # caller's baseline with it, so the caller could no longer be checked either.
   if {[info exists check_cleanup_baseline]} {
      set saved_cleanup_baseline [array get check_cleanup_baseline]
   }
   set saved_cleanup_baseline_valid $check_cleanup_baseline_valid
   set check_cleanup_baseline_valid 0

   # A reinstall that installs nothing must not pass as one. This is the same
   # selection run_tests does, so if it comes back empty the run below would do
   # nothing at all - and silence is exactly how the defect above stayed hidden.
   set install_checks [get_tests_from_checktree "root"]
   if {[llength $install_checks] == 0} {
      ts_log_severe "reinstall found no check to run - the cluster is NOT reinstalled"
   }

   # This proc IS the recovery from a failed check: run_tests calls it when a
   # check fails and check_reinit_on_tcl_error is set. The reinstall runs its
   # INSTALL checks through run_tests as well, so with the flag still set a
   # failing installation would ask for another reinstall, which fails the same
   # way, and so on - the run ends in a recursion hundreds of frames deep with
   # the original error buried under it. A reinstall which cannot install has to
   # report once and give up.
   set saved_reinit_on_tcl_error $check_reinit_on_tcl_error
   set check_reinit_on_tcl_error 0

   # the INSTALL checks are recorded as units of their own, see tsrec_save_unit
   set saved_tsrec [tsrec_save_unit]

   menu_item_install_cluster

   tsrec_restore_unit $saved_tsrec

   set check_reinit_on_tcl_error $saved_reinit_on_tcl_error
   set CHECK_NO_DESCEND $saved_no_descend

   unset -nocomplain check_cleanup_baseline
   if {[info exists saved_cleanup_baseline]} {
      array set check_cleanup_baseline $saved_cleanup_baseline
   }
   set check_cleanup_baseline_valid $saved_cleanup_baseline_valid

   # restore the snapshot so the outer run_test evaluates upgrade_config
   if {[info exists saved_errno]} {
      unset -nocomplain check_errno
      array set check_errno $saved_errno
   }
   if {[info exists saved_errstr]} {
      unset -nocomplain check_errstr
      array set check_errstr $saved_errstr
   }
   set check_name                   $saved_name
   set check_functions              $saved_functions
   set check_setup_function         $saved_setup_function
   set check_cleanup_function       $saved_cleanup_function
   set check_setup_level_function   $saved_setup_level_function
   set check_cleanup_level_function $saved_cleanup_level_function
   set check_category               $saved_category
   set check_needs                  $saved_needs
   #if {[info exists saved_version_range]} {
   #   set check_version_range $saved_version_range
   #} else {
   #   unset -nocomplain check_version_range
   #}
   set check_root_access_needs      $saved_root_access_needs
   set check_need_running_system    $saved_need_running_system
   set check_use_installed_system   $saved_use_installed_system
   set CHECK_ACT_PATH               $saved_act_path
}

proc installer_get_diff_script {} {
   get_current_cluster_config_array ts_config
   return "$ts_config(testsuite_root_dir)/scripts/diff_backups.sh"
}

proc installer_get_hostname {} {
   get_current_cluster_config_array ts_config
   return $ts_config(master_host)
}

## @brief get the directory of a reference backup
#
# Without a version this is the cluster's own reference of the current version, below its
# results directory. save_config writes it from the cluster's live configuration, so it carries
# this cluster's execd_spool_dir and gid_range and is never read by another cluster (CS-2500).
# It used to live in the testsuite checkout, shared by every cluster that runs tests from it:
# a second cluster loading it started its execds in the first cluster's spool directory.
#
# With a version this is the reference of that version which is checked into the testsuite
# repository (resources/backups, or resources/backups_local outside the HPC-Gridware lab). It
# was taken on another cluster; installer_adapt_backup_to_cluster makes a copy of it loadable.
#
# @param cs_version version of the checked-in reference, "" for the own reference
# @return path of the backup directory
#
proc installer_get_backup_dir {{cs_version ""}} {
   get_current_cluster_config_array ts_config
   if {$cs_version == ""} {
      get_version_info version_array 1
      return "$ts_config(results_dir)/backups/$version_array(detected_version)"
   }

   if {[is_executed_in_hpc_gridware_lab_environment]} {
      set subpath "backups"
   } else {
      set subpath "backups_local"
   }
   return "$ts_config(testsuite_root_dir)/resources/$subpath/$cs_version"
}

## @brief set environment variables needed for the upgrade scripts
#
# @param array_name name of the array to store the environment variables
#
proc installer_set_env_for_upgrade {array_name} {
   get_current_cluster_config_array ts_config
   upvar env_array $array_name

   set env_array(SGE_ROOT) $ts_config(product_root)
   set env_array(SGE_CELL) $ts_config(cell)
   set env_array(SGE_QMASTER_PORT) $ts_config(commd_port)
   set env_array(SGE_EXECD_PORT) [expr $ts_config(commd_port) + 1]
   set env_array(SGE_CLUSTER_NAME) "p${ts_config(commd_port)}"
}

## @brief check whether a backup was taken from a cluster with the current execution hosts
#
# A backup carries one directory per execution host below execution/, named as the qmaster
# spools it. The current execution hosts come from the same qmaster (qconf -sel), so both
# lists use the same host name form and are compared as they are.
#
# @param hostname host where the backup directory is read
# @param user user who reads the backup directory
# @param backup_dir backup directory to check
# @return 1 if the backup holds exactly the current execution hosts, 0 if not
#
proc installer_backup_matches_exec_hosts {hostname user backup_dir} {
   set output [start_remote_prog $hostname $user "ls" "$backup_dir/execution" prg_exit_state \
                60 0 "" "" 0 0]
   if {$prg_exit_state != 0} {
      ts_log_fine "cannot list the execution hosts of backup $backup_dir:\n$output"
      return 0
   }
   set backup_hosts {}
   foreach name [split [string trim $output]] {
      if {$name != "" && $name != "global"} {
         lappend backup_hosts $name
      }
   }

   if {[get_exechost_list cluster_hosts] != 0} {
      return 0
   }

   set backup_hosts [lsort -unique $backup_hosts]
   set cluster_hosts [lsort -unique $cluster_hosts]
   if {$backup_hosts != $cluster_hosts} {
      ts_log_fine "backup $backup_dir has execution hosts \"$backup_hosts\",\
                   the cluster has \"$cluster_hosts\""
      return 0
   }
   return 1
}

## @brief check whether the own reference backup still describes the installed cluster
#
# The reference is taken from the live configuration, so it is outdated once the cluster was
# installed again: a new installation writes the cell's bootstrap file, which is then newer
# than the backup_date file save_config.sh writes. Without that check the reference would keep
# the configuration of an older build, and a product change would make every comparison
# against it fail. A reference from a cluster with other execution hosts is outdated as well;
# loading it would remove the current cluster's hosts.
#
# @param hostname host where the backup directory is read
# @param user user who reads the backup directory
# @param backup_dir own reference backup to check
# @return 1 if the reference can be used as it is, 0 if it has to be taken again
#
proc installer_own_reference_is_current {hostname user backup_dir} {
   get_current_cluster_config_array ts_config

   set bootstrap "$ts_config(product_root)/$ts_config(cell)/common/bootstrap"
   set output [start_remote_prog $hostname $user "sh" \
               "-c \"test -f $backup_dir/backup_date -a ! $bootstrap -nt $backup_dir/backup_date\"" \
               prg_exit_state 60 0 "" "" 0 0]
   if {$prg_exit_state != 0} {
      ts_log_fine "the reference backup $backup_dir is older than the installation ($bootstrap)"
      return 0
   }
   return [installer_backup_matches_exec_hosts $hostname $user $backup_dir]
}

## @brief backup current cluster configuration
#
# Without a backup_dir the backup becomes the cluster's own reference returned by
# installer_get_backup_dir. An existing reference is reused while it is current, see
# installer_own_reference_is_current, and taken again otherwise. A backup_dir given by the
# caller is never overwritten: if it exists, nothing is done.
#
# @param backup_dir directory where to store the backup, default is the own reference returned by
#                   installer_get_backup_dir
# @return exit code of the backup script, -1 if the own reference could not be put in place
#
proc installer_save_config {{backup_dir ""}} {
   get_current_cluster_config_array ts_config
   global CHECK_USER

   # backup script
   if {[is_version_in_range "9.0.0" "9.0.99"]} {
      set backup_script "$ts_config(product_root)/util/upgrade_modules/save_sge_config.sh"
   } else {
      set backup_script "$ts_config(product_root)/util/upgrade_modules/save_config.sh"
   }

   # backup location and backup user
   set hostname [installer_get_hostname]
   set admin_user $CHECK_USER
   set working_dir $ts_config(product_root)

   # environment for the backup script
   installer_set_env_for_upgrade env_array

   # default backup destination
   set own_reference 0
   if {$backup_dir == ""} {
      set backup_dir [installer_get_backup_dir]
      set own_reference 1
   }
   set arguments $backup_dir

   # an existing backup is kept, unless it is an outdated own reference
   set replace_reference 0
   if {[is_remote_path $hostname $admin_user $backup_dir]} {
      if {!$own_reference ||
          [installer_own_reference_is_current $hostname $admin_user $backup_dir]} {
         return 0
      }
      ts_log_info "the reference backup $backup_dir is outdated, taking it again"
      set replace_reference 1
   }

   # The reference is built under a name of its own and moved into place afterwards, so that
   # an interrupted backup never leaves a partial reference behind which the next check would
   # take for complete. The temporary directory is a sibling of the target: same parent means
   # same filesystem, which is what makes the move atomic.
   if {$own_reference} {
      set parent [file dirname $backup_dir]
      start_remote_prog $hostname $admin_user "mkdir" "-p $parent"
      set arguments "$parent/.tmp.[pid].[file tail $backup_dir]"
   }

   # start the backup
   set result [start_remote_prog $hostname $admin_user $backup_script $arguments prg_exit_state 60 0 $working_dir env_array]
   if {$prg_exit_state == 0 && $own_reference} {
      # Move the old reference aside instead of deleting it first, so that the reference is
      # missing only between the two moves, not while it is deleted.
      set old_reference "[file dirname $backup_dir]/.old.[pid].[file tail $backup_dir]"
      if {$replace_reference} {
         start_remote_prog $hostname $admin_user "mv" "-T $backup_dir $old_reference"
      }
      start_remote_prog $hostname $admin_user "mv" "-T $arguments $backup_dir"
      start_remote_prog $hostname $admin_user "rm" "-rf $old_reference $arguments"
      if {![is_remote_path $hostname $admin_user $backup_dir]} {
         ts_log_severe "could not put the reference backup $backup_dir in place"
         return -1
      }
      ts_log_fine "reference backup of this cluster written to $backup_dir"
      set prg_exit_state 0
   }
   set exit_state $prg_exit_state
   if {$exit_state != 0} {
      ts_log_severe "Save config script failed:\n$result"
      if {$own_reference} {
         # a partial backup must not stay behind
         start_remote_prog $hostname $admin_user "rm" "-rf $arguments"
      }
   }
   return $exit_state
}

## @brief Get a backup whose auto users the qmaster does not delete right after loading it
#
# A backup stores the delete_time of an auto user as an absolute time, so in a backup older than
# auto_user_delete_time it has expired. load_config.sh loads such users, and the qmaster deletes
# them again at its next cleanup pass, which runs about once a minute: a backup taken after the
# load may or may not contain them (CS-3226).
#
# If the backup holds an auto user with an expired delete_time, it is copied and the copy gets a
# delete_time one day ahead for each such user. The backup itself is never changed, it may be a
# reference tracked in git. A backup comparison does not see the difference, diff_backups.sh
# leaves delete_time out.
#
# @param backup_dir the backup
# @return the backup to load: backup_dir, or the copy, which the caller deletes; "" on error
#
proc installer_renew_auto_users {backup_dir} {
   get_current_cluster_config_array ts_config
   global CHECK_USER

   set hostname [installer_get_hostname]
   set script "$ts_config(testsuite_root_dir)/scripts/renew_auto_users.sh"
   set now [clock microseconds]
   set delete_time [expr {$now + 86400 * 1000000}]

   set users [start_remote_prog $hostname $CHECK_USER $script "-n $backup_dir $now $delete_time"]
   if {$prg_exit_state != 0} {
      ts_log_severe "$script failed on $backup_dir:\n$users"
      return ""
   }
   if {[string trim $users] eq ""} {
      return $backup_dir
   }

   set copy_dir [get_tmp_directory_name $hostname "renew_auto_users"]
   copy_directory $backup_dir $copy_dir
   set output [start_remote_prog $hostname $CHECK_USER $script "$copy_dir $now $delete_time"]
   if {$prg_exit_state != 0} {
      ts_log_severe "$script failed on $copy_dir:\n$output"
      delete_directory $copy_dir
      return ""
   }
   ts_log_fine "auto users with an expired delete_time in $backup_dir, loading $copy_dir with\
                delete_time $delete_time for: [string trim $output]"
   return $copy_dir
}

## @brief get the file that numbers the simulated hosts of the reference backups
#
# Every real host of a checked-in reference backup is replaced by a simulated host
# sim-eh-NNNNN before the backup is checked in (CS-3607). The file holds one line
# "<number> <real host name>" per host; it is kept next to the references, so that a host gets
# the same number in every reference, also in one that is added later.
#
# @return path of the map file
#
proc installer_get_sim_host_map {} {
   get_current_cluster_config_array ts_config
   return "$ts_config(testsuite_root_dir)/resources/backups/sim-eh-hosts.map"
}

## @brief replace the real hosts of a new reference backup by simulated hosts
#
# A reference backup is checked into the testsuite repository and loaded in every lab, where
# the hosts of the cluster it was taken on either do not resolve or resolve only through the
# other lab. So before a backup is checked in, each of its real hosts - qmaster, execution,
# admin and submit hosts, wherever they stand - is replaced once by a simulated host
# sim-eh-NNNNN, which exists in the host database of every lab. The name keeps its form:
# host-0004.lab.bablick.de becomes sim-eh-00001.lab.bablick.de. The numbers come from
# installer_get_sim_host_map, which gets a new number for a host it does not know yet; check
# that file in together with the backup. Loading maps the simulated hosts to the loading
# cluster, see installer_map_backup_sim_hosts.
#
# The work is done by scripts/backup_sim_hosts.sh, which can also be run by hand:
#    backup_sim_hosts.sh convert <map_file> <backup_dir>...
#
# @param backup_dir the backup to convert in place
# @return 0 on success, 1 on error
#
proc installer_simulate_backup_hosts {backup_dir} {
   get_current_cluster_config_array ts_config
   global CHECK_USER

   set script "$ts_config(testsuite_root_dir)/scripts/backup_sim_hosts.sh"
   set output [start_remote_prog [installer_get_hostname] $CHECK_USER $script \
                  "convert [installer_get_sim_host_map] $backup_dir"]
   if {$prg_exit_state != 0} {
      ts_log_severe "$script convert failed on $backup_dir:\n$output"
      return 1
   }
   ts_log_fine "replaced the real hosts of $backup_dir by simulated hosts:\n$output"
   return 0
}

## @brief map the simulated hosts of a backup to the cluster that loads it
#
# A reference backup names simulated hosts sim-eh-NNNNN in the domain of the lab it was taken
# in, see installer_simulate_backup_hosts. Loading it in another lab would depend on that lab
# resolving names of the first one, so a simulated host of another domain is renamed to the
# same sim-eh-NNNNN in the domain of this cluster. The local domain is the one of the qmaster
# host's name as the resolver returns it; if that name has no domain, the simulated hosts get
# their short names. The decision is made by domain, not by trying to resolve the name: the
# simulated hosts of one lab do resolve in the other one through the shared resolver, and that
# dependency is the one the mapping removes.
#
# The host that was the qmaster of the backup (cell/act_qmaster) becomes the qmaster host of
# this cluster wherever it stands, in the host lists as in the names of its files.
#
# Only simulated hosts are mapped; a backup with real hosts is left as it is. Whether a name
# survives loading depends on the resolver and on ignore_fqdn and default_domain of the loading
# cluster: the qmaster stores the name the resolver returns, and with ignore_fqdn true it
# compares hosts by their short names, with ignore_fqdn false by the full name, a short name
# completed by default_domain. The mapped names are written in the form the resolver of this
# cluster returns, the full name in the local domain, so they come back unchanged in both
# cases.
#
# @param backup_dir the backup to change in place
# @param dry_run 1 to report the changes without making them
# @return the changes, one per line ("" if the backup fits already), or -1 on error
#
proc installer_map_backup_sim_hosts {backup_dir {dry_run 0}} {
   get_current_cluster_config_array ts_config
   global CHECK_USER

   set hostname [installer_get_hostname]
   set script "$ts_config(testsuite_root_dir)/scripts/backup_sim_hosts.sh"
   set output [start_remote_prog $hostname $CHECK_USER $script "hosts $backup_dir"]
   if {$prg_exit_state != 0} {
      ts_log_severe "$script hosts failed on $backup_dir:\n$output"
      return -1
   }
   set sim_hosts {}
   foreach host [split [string trim $output]] {
      if {[regexp {^sim-eh-[0-9]+(\.|$)} $host]} {
         lappend sim_hosts $host
      }
   }
   if {[llength $sim_hosts] == 0} {
      return ""
   }

   set backup_qmaster [string trim [start_remote_prog $hostname $CHECK_USER "cat" \
                                    "$backup_dir/cell/act_qmaster"]]
   if {$prg_exit_state != 0} {
      ts_log_severe "cannot read the qmaster of backup $backup_dir:\n$backup_qmaster"
      return -1
   }
   set master [resolve_host $ts_config(master_host) 1]
   set dot [string first "." $master]
   if {$dot > 0} {
      set local_domain [string range $master [expr {$dot + 1}] end]
   } else {
      set local_domain ""
   }

   set pairs {}
   foreach host $sim_hosts {
      if {$host eq $backup_qmaster} {
         set new_name $master
      } else {
         set new_name [lindex [split $host "."] 0]
         if {$local_domain ne ""} {
            append new_name ".$local_domain"
         }
      }
      if {$new_name eq $host} {
         continue
      }
      if {[info exists mapped($new_name)]} {
         ts_log_severe "backup $backup_dir: the hosts $mapped($new_name) and $host would both become\
                        $new_name"
         return -1
      }
      set mapped($new_name) $host
      lappend pairs $host $new_name
   }
   if {[llength $pairs] == 0} {
      return ""
   }

   set arguments "rename "
   if {$dry_run} {
      append arguments "-n "
   }
   append arguments "$backup_dir [join $pairs { }]"
   set output [start_remote_prog $hostname $CHECK_USER $script $arguments]
   if {$prg_exit_state != 0} {
      ts_log_severe "$script rename failed on $backup_dir:\n$output"
      return -1
   }
   return [string trim $output]
}

## @brief let the simulated execution hosts of a backup report load once it is loaded
#
# A simulated host runs no execd. Without host simulation its queue instances stay in state
# "au" (unknown, and alarm for the missing load values), and every later wait for load values
# of the cluster times out. So the backup gets SIMULATE_EXECDS=true in the qmaster_params of
# its global configuration, the complex load_report_host and, for every simulated execution
# host, a load_report_host taken from the execution hosts of this cluster, as simhost_add does
# for the simulation tests. It is the backup that gets the setting and not the running cluster,
# because loading the global configuration of the backup would replace a setting made before.
# Every check that loads a backup installs a fresh cluster afterwards, which takes the setting
# away again.
#
# @param backup_dir the backup to change in place
# @param dry_run 1 to report the changes without making them
# @return the changes, one per line ("" if the backup fits already), or -1 on error
#
proc installer_simulate_backup_execds {backup_dir {dry_run 0}} {
   get_current_cluster_config_array ts_config
   global CHECK_USER

   set real_hosts {}
   foreach host $ts_config(execd_nodes) {
      lappend real_hosts [resolve_host $host 1]
   }
   if {[llength $real_hosts] == 0} {
      return ""
   }

   set script "$ts_config(testsuite_root_dir)/scripts/backup_sim_hosts.sh"
   set arguments "simulate "
   if {$dry_run} {
      append arguments "-n "
   }
   append arguments "$backup_dir [join $real_hosts { }]"
   set output [start_remote_prog [installer_get_hostname] $CHECK_USER $script $arguments]
   if {$prg_exit_state != 0} {
      ts_log_severe "$script simulate failed on $backup_dir:\n$output"
      return -1
   }
   return [string trim $output]
}

## @brief give a backup taken on another cluster the values that belong to this cluster
#
# The simulated hosts of a reference backup are mapped to this cluster first, see
# installer_map_backup_sim_hosts, and get host simulation, see installer_simulate_backup_execds.
# The local configuration of the backup's qmaster is named after this cluster's qmaster host
# from then on, which is why the configurations are adapted after it.
#
# A backup carries the execd_spool_dir and gid_range of the cluster it was taken on, in the
# global configuration and in the local configurations. Loaded as stored, the execds of this
# cluster would spool into the other cluster's directory and overwrite its execd.pid, and the
# damage surfaces later in an unrelated test on the other cluster (CS-2500). load_config.sh
# has options for both values but does not apply them (CS-3547), so the backup is changed:
#
# - global: both attributes get the values of this cluster's global configuration
# - local configuration of an execution host or a host with a local configuration of this
#   cluster: an attribute this cluster sets locally gets its value, one it does not set is
#   removed, so that the global value applies as it does here
#
# Local configurations of other hosts are left as they are, no execd of this cluster reads them.
# Only a copy may be changed, never a reference that is tracked in git.
#
# @param backup_dir the backup to change in place
# @param dry_run 1 to report the changes without making them
# @return the changes, one per line ("" if the backup already fits), or -1 on error
#
proc installer_adapt_backup_to_cluster {backup_dir {dry_run 0}} {
   get_current_cluster_config_array ts_config
   global CHECK_USER

   set attribs {execd_spool_dir gid_range}
   set changes {}

   # the simulated hosts first, they rename the local configuration of the backup's qmaster
   set host_changes {}
   foreach step {installer_map_backup_sim_hosts installer_simulate_backup_execds} {
      set step_changes [$step $backup_dir $dry_run]
      if {$step_changes eq "-1"} {
         return -1
      }
      if {$step_changes ne ""} {
         lappend host_changes $step_changes
      }
   }

   if {[get_config global_conf "global"] != 0} {
      return -1
   }
   foreach attrib $attribs {
      if {![info exists global_conf($attrib)]} {
         ts_log_severe "the global configuration of this cluster has no $attrib"
         return -1
      }
      lappend changes "set" "global" $attrib [string trim $global_conf($attrib)]
   }

   # every host whose configuration an execd of this cluster reads
   if {[get_exechost_list hosts] != 0} {
      return -1
   }
   if {[get_queue_config_list conf_list "" "" "" 0] == 0} {
      foreach name $conf_list {
         lappend hosts $name
      }
   }
   foreach host [lsort -unique $hosts] {
      if {$host eq "" || $host eq "global"} {
         continue
      }
      if {[get_config local_conf $host 60 0] != 0} {
         unset -nocomplain local_conf
      }
      foreach attrib $attribs {
         if {[info exists local_conf($attrib)]} {
            lappend changes "set" $host $attrib [string trim $local_conf($attrib)]
         } else {
            lappend changes "unset" $host $attrib
         }
      }
   }

   set script "$ts_config(testsuite_root_dir)/scripts/adapt_backup_to_cluster.sh"
   set arguments ""
   if {$dry_run} {
      set arguments "-n "
   }
   append arguments "$backup_dir [join $changes { }]"
   set output [start_remote_prog [installer_get_hostname] $CHECK_USER $script $arguments]
   if {$prg_exit_state != 0} {
      ts_log_severe "$script failed on $backup_dir:\n$output"
      return -1
   }
   set output [string trim [join [concat $host_changes [list $output]] "\n"]]
   if {$output ne "" && !$dry_run} {
      ts_log_fine "adapted $backup_dir to this cluster:\n$output"
   }
   return $output
}

## @brief load cluster configuration from backup
#
# A backup other than the cluster's own reference is loaded from a copy that carries this
# cluster's hosts in place of its simulated hosts, and its execd_spool_dir and gid_range, see
# installer_adapt_backup_to_cluster. The backup itself is never changed.
#
# @param backup_dir directory where the backup is stored, default is the own reference returned by
#                   installer_get_backup_dir
# @param on_error behavior in case of errors:
#        "cont_if_exist" (default) - continue only for errors that indicate
#                                    that an object to be created already exists
#                                    abort for all other errors
#        "abort"                   - exit on any error
#        "continue"                - continue on any error
# @param output_var name of a variable that receives the output of the load script, default is none
# @return exit code of the load script
#
proc installer_load_config {{backup_dir ""} {on_error "cont_if_exist"} {output_var ""}} {
   get_current_cluster_config_array ts_config
   global CHECK_USER

   if {$output_var ne ""} {
      upvar $output_var result
      set result ""
   }

   # backup script
   if {[is_version_in_range "9.0.0" "9.0.99"]} {
      set backup_script "$ts_config(product_root)/util/upgrade_modules/load_sge_config.sh"
   } else {
      set backup_script "$ts_config(product_root)/util/upgrade_modules/load_config.sh"
   }

   # backup location and backup user
   set hostname [installer_get_hostname]
   set admin_user $CHECK_USER
   set working_dir $ts_config(product_root)

   # environment for the backup script
   installer_set_env_for_upgrade env_array

   # backup destination
   set own_reference [installer_get_backup_dir]
   if {$backup_dir == ""} {
      set backup_dir $own_reference
   }
   # the expired delete_time of an auto user would get it deleted right after the load
   set load_dir [installer_renew_auto_users $backup_dir]
   if {$load_dir eq ""} {
      return 1
   }

   # A backup taken on another cluster - a checked-in reference or a copy of one - carries that
   # cluster's execd_spool_dir and gid_range. The own reference fits by construction, and it is
   # left alone: a check may have deleted the local configurations before loading it, and the
   # adaption would then remove the execd_spool_dir the reference rightly carries.
   if {$backup_dir ne $own_reference} {
      set changes [installer_adapt_backup_to_cluster $load_dir 1]
      if {$changes ne "" && $changes ne "-1" && $load_dir eq $backup_dir} {
         # never change the caller's backup, it may be a reference tracked in git
         set load_dir [get_tmp_directory_name $hostname "adapt_backup"]
         copy_directory $backup_dir $load_dir
      }
      if {$changes ne "" && $changes ne "-1"} {
         set changes [installer_adapt_backup_to_cluster $load_dir]
      }
      if {$changes eq "-1"} {
         if {$load_dir ne $backup_dir} {
            delete_directory $load_dir
         }
         return 1
      }
   }

   set log_file [get_tmp_file_name]
   set arguments "$load_dir $log_file -mode upgrade -log I"

   # continue only if an object already exists (default also for the upgrade)
   # all other errors will lead to a failure and an exit code != 0
   append arguments " -on_error $on_error"

   # start the backup
   set result [start_remote_prog $hostname $admin_user $backup_script $arguments prg_exit_state 60 0 $working_dir env_array]
   set exit_state $prg_exit_state
   if {$exit_state != 0} {
      ts_log_severe "Load config script failed, see log file $log_file for details:\n$result"
   }
   if {$load_dir ne $backup_dir} {
      delete_directory $load_dir
   }

   # the loaded configuration may differ from the installed one in what
   # ge_has_feature derives from the cluster, e.g. a backup of an older version
   # brings @allhosts along ("allhosts-hostgroup", CS-2749)
   clear_feature_cache

   return $exit_state
}

## @brief create a new backup and compares it with the original one
#
# The only file expected to be different is "backup_date" which contains a timestamp.
#
# @return exit code of the diff command (0 if no differences, != 0 otherwise
#
proc installer_create_and_compare_backup {{orig_backup_dir ""}} {
   global CHECK_USER

   set hostname [installer_get_hostname]
   if {$orig_backup_dir == ""} {
      set orig_backup_dir [installer_get_backup_dir]
   }
   set new_backup_dir [get_tmp_directory_name $hostname]

   puts "Command: ./src/scripts/diff_backups.sh $orig_backup_dir $new_backup_dir"

   # create backup of current configuration
   installer_save_config $new_backup_dir

   # compare backup after load_config with that one before load_config
   set command [installer_get_diff_script]
   set arguments "$orig_backup_dir $new_backup_dir"
   set output [start_remote_prog $hostname $CHECK_USER $command $arguments prg_exit_state]

   # The diff script returns 0 if no differences were found
   # The script automatically ignores the backup_date file
   # or attributes containing timestamps which are expected to be different
   # Extend the script if other files/attributes need to be ignored

   # check diff result
   if {$prg_exit_state != 0} {
      ts_log_severe "Backups differ:\nBefore: $orig_backup_dir\nAfter: $new_backup_dir\nDiff output: $output"
   } else {
      ts_log_info "Backups are identical: $output"
   }
   return $prg_exit_state
}

## @brief look up a connection parameter for postgres spooling
#
# Helper for the interactive installer's postgres-spooling prompts.
#
# CS-2522: host and port come from the base database named by
# ts_config(spool_database), while the database name and the user are this
# cluster's own spool_<commd_port> and the password is the base entry's -
# see the service functions in tcl_files/sge_spooling.tcl.
#
# @param field  one of dbhost, dbport, dbname, username, password
# @return       the value, or empty string when it is not configured (lets the
#               caller decide whether to treat absence as default-accept or as
#               an error)
##
proc postgres_install_get_field {field} {
   switch -exact $field {
      "dbname"   { return [spool_database_get_name] }
      "username" { return [spool_database_get_user] }
      "password" { return [spool_database_get_password] }
      default    { return [spool_database_get_base_field $field] }
   }
}

## @brief perform an interactive upgrade from a backup
#
# With refusal_var the caller expects that the upgrade refuses the backup: a critical message and an
# exit status other than 0 are no errors then, and the caller judges the output.
#
# @param bckp_dir directory where the backup is stored
# @param refusal_var name of a variable in the caller's scope that gets the output of the upgrade, "" when
#                    the upgrade is expected to succeed
# @return 0 if the upgrade ran to its end, 1 if not
#
proc installer_do_upgrade_from_backup {bckp_dir {refusal_var ""}} {
   get_current_cluster_config_array ts_config
   if {$refusal_var ne ""} {
      upvar $refusal_var refusal_output
   }

   global CHECK_DEBUG_LEVEL CHECK_ADMIN_USER_SYSTEM CHECK_USER

   set new_ijs 1

   ts_log_fine "performing upgrade ..."
   ts_log_fine "Backup config directory is set to: $bckp_dir"

   set do_log_output 0 ;# _LOG
   if { $CHECK_DEBUG_LEVEL == 2 } {
     set do_log_output  1 ;# 1
   }

   if {$CHECK_ADMIN_USER_SYSTEM == 0} {
      set install_user "root"
   } else {
      set install_user $CHECK_USER
      ts_log_fine "--> install as user $CHECK_USER <--"
   }


   set LICENSE_AGREEMENT            [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_LICENSE_AGREEMENT] ]
   set HIT_RETURN_TO_CONTINUE       [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_HIT_RETURN_TO_CONTINUE] ]
   set ANSWER_YES                   [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_ANSWER_YES] ]
   set ANSWER_NO                    [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_ANSWER_NO] ]

   set INSTALL_AS_ADMIN_USER        [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_INSTALL_AS_ADMIN_USER] "$CHECK_USER" ]
   set UNIQUE_CLUSTER_NAME          [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_UNIQUE_CLUSTER_NAME] ]
   set CURRENT_GRID_ROOT_DIRECTORY  [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_CURRENT_GRID_ROOT_DIRECTORY] "*" "*" ]
   set GRID_ROOT_DIRECTORY_NOT_SET  [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_GRID_ROOT_DIRECTORY_NOT_SET]]
   set CANT_CREATE_TMP_FILE         [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_CANT_CREATE_TMP_FILE]]
   set CELL_NAME_FOR_QMASTER        [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_CELL_NAME_FOR_QMASTER] "*"]
   set ENTER_SCHEDULER_SETUP        [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_ENTER_SCHEDLUER_SETUP] ]
   set ENTER_A_RANGE                [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_ENTER_A_RANGE] ]
   set USING_GID_RANGE_HIT_RETURN   [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_USING_GID_RANGE_HIT_RETURN] "*"]
   set CHANGE_PORT_QUESTION         [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_CHANGE_PORT_QUESTION] ]
   set COMMD_PORT                   [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_UNUSED_PORT] "sge_qmaster"]
   set EXECD_PORT                   [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_UNUSED_PORT] "sge_execd"]
   set ENTER_ADMIN_MAIL             [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_ENTER_ADMIN_MAIL] "*"]
   set ENTER_ADMIN_MAIL_SINCE_U3    [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_ENTER_ADMIN_MAIL_SINCE_U3] "*"]
   set SMF_IMPORT_SERVICE           [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_SMF_IMPORT_SERVICE] ]
   set DNS_DOMAIN_QUESTION          [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_DNS_DOMAIN_QUESTION] ]
   set ACCEPT_CONFIGURATION         [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_ACCEPT_CONFIGURATION] ]
   set ENTER_OVERRIDE_PROTECTION    [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINT_ENTER_OVERRIDE_PROTECTION] ]
   set INSTALL_SCRIPT               [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_INSTALL_SCRIPT] "*" ]

   # spooling
   set CHOOSE_SPOOLING_METHOD       [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_CHOOSE_SPOOLING_METHOD] "*"]
   set OTHER_SPOOL_DIR              [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_OTHER_SPOOL_DIR] ]
   set ENTER_SPOOL_DIR              [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_ENTER_SPOOL_DIR] "*"]
   set ENTER_QMASTER_SPOOL_DIR      [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_ENTER_QMASTER_SPOOL_DIR] "*"]
   set DELETE_DB_SPOOL_DIR          [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_DELETE_DB_SPOOL_DIR] ]
   set ENTER_DATABASE_DIRECTORY_LOCAL_SPOOLING [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_ENTER_DATABASE_DIRECTORY_LOCAL_SPOOLING] "*"]
   set DATABASE_DIR_NOT_ON_LOCAL_FS [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_DATABASE_DIR_NOT_ON_LOCAL_FS] "*"]
   # postgres-spooling prompts emitted by SetSpoolingOptionsPostgres in
   # source/dist/util/install_modules/inst_qmaster.sh (U7). Connection
   # parameters come from the ts_db_config entry named by
   # ts_config(spool_database); the matching auto-installer path
   # (checktree/install_core_system/automatic/qmaster.tcl) reads the same
   # entry to populate SPOOLING_PG_* in the auto-install template.
   set POSTGRES_HOST                [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_POSTGRES_HOST]]
   set POSTGRES_PORT                [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_POSTGRES_PORT] "*"]
   set POSTGRES_DBNAME              [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_POSTGRES_DBNAME]]
   set POSTGRES_USER                [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_POSTGRES_USER]]
   set POSTGRES_SSLMODE             [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_POSTGRES_SSLMODE]]
   set POSTGRES_PGPASS_SETUP        [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_POSTGRES_PGPASS_SETUP]]
   set POSTGRES_PGPASS_PATH         [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_POSTGRES_PGPASS_PATH] "*"]
   set POSTGRES_PASSWORD            [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_POSTGRES_PASSWORD]]
   set EXECD_SPOOLING_DIR_NOROOT_NOADMINUSER [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_EXECD_SPOOLING_DIR_NOROOT_NOADMINUSER]]
   set EXECD_SPOOLING_DIR_NOROOT    [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_EXECD_SPOOLING_DIR_NOROOT] "*"]
   set EXECD_SPOOLING_DIR_DEFAULT   [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_EXECD_SPOOLING_DIR_DEFAULT] "*"]

   # verify permissions
   set VERIFY_FILE_PERMISSIONS1     [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_VERIFY_FILE_PERMISSIONS1] ]
   set VERIFY_FILE_PERMISSIONS2     [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_VERIFY_FILE_PERMISSIONS2] ]
   set WILL_NOT_VERIFY_FILE_PERMISSIONS [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_WILL_NOT_VERIFY_FILE_PERMISSIONS] ]
   set DO_NOT_VERIFY_FILE_PERMISSIONS [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_DO_NOT_VERIFY_FILE_PERMISSIONS] ]
   set DONT_KNOW_HOW_TO_TEST_FOR_LOCAL_FS [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_DONT_KNOW_HOW_TO_TEST_FOR_LOCAL_FS]]

   # Certificate Authority
   set ENTER_CA_COUNTRY_CODE        [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINT_ENTER_CA_COUNTRY_CODE]]
   set ENTER_CA_STATE               [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINT_ENTER_CA_STATE]]
   set ENTER_CA_LOCATION            [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINT_ENTER_CA_LOCATION]]
   set ENTER_CA_ORGANIZATION        [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINT_ENTER_CA_ORGANIZATION]]
   set ENTER_CA_ORGANIZATION_UNIT   [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINT_ENTER_CA_ORGANIZATION_UNIT]]
   set ENTER_CA_ADMIN_EMAIL         [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINT_ENTER_CA_ADMIN_EMAIL]]
   set CA_RECREATE                  [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINT_CA_RECREATE]]

   # csp
   set CSP_COPY_CERTS [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_CSP_COPY_CERTS]]
   set CSP_COPY_CMD [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_CSP_COPY_CMD]]
   set CSP_COPY_FAILED [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_CSP_COPY_FAILED]]
   set CSP_COPY_RSH_FAILED [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_CSP_COPY_RSH_FAILED]]

   # upgrade
   set BCKP_DIR                     [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINT_UPGRADE_BCKP_DIR] ]
   set USE_BCKP_DIR                 [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINT_UPGRADE_USE_BCKP_DIR] ]
   set NEW_BCKP_DIR                 [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINT_UPGRADE_NEW_BCKP_DIR] ]
   set COMMD_PORT_SETUP             [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINT_UPGRADE_COMMD_PORT_SETUP] ]
   set IJS_SELECTION                [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINT_UPGRADE_IJS_SELECTION]]
   set NEXT_RANK_NUMBER             [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINCT_UPGRADE_NEXT_RANK_NUMBER]]
   set USE_EXISTING_SPOOLING        [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINCT_UPGRADE_USE_EXISTING_SPOOLING] "*"]
   set PKGADD_QUESTION              [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_PKGADD_QUESTION] ]
   set PKGADD_QUESTION_SINCE_U3     [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_PKGADD_QUESTION_SINCE_U3] ]
   set SET_FILE_PERM_ON_FILESERVER  [translate $ts_config(master_host) 0 1 0 [sge_macro DISTINST_SET_FILE_PERM_ON_FILESERVER]]


   set id [open_remote_spawn_process "$ts_config(master_host)" $install_user "./inst_sge" "-upd" 0 "$ts_config(product_root)"]
   set sp_id [ lindex $id 1 ]
   set return_value 0
   set timeout 60
   set old_log_user [log_user]
   log_user 1
   set script_exit_0_found 0
   set install_output ""
   expect {
      -i $sp_id full_buffer {
         ts_log_severe "buffer overflow please increment CHECK_EXPECT_MATCH_MAX_BUFFER value"
         set return_value 1
      }

      -i $sp_id eof {
         ts_log_severe "unexpected eof"
         set return_value 1
      }

      -i $sp_id -- "coredump" {
         ts_log_severe "coredump"
         set return_value 1
      }

      -i $sp_id timeout {
         if {[info exists expect_out(buffer)]} {
            set buffer_output [format_array expect_out]
         } else {
            set buffer_output "n.a."
         }
         ts_log_severe "timeout while waiting for output\n$buffer_output"
         set return_value 1
      }

      -i $sp_id -- "orry" {
         ts_log_severe "wrong root password"
         set return_value 1
      }

      -i $sp_id -- "issing" {
         ts_log_severe "missing binary error"
         set return_value 1
      }
      # one line only, the end markers of the remote command may already be in the buffer
      -i $sp_id -re "CRITICAL\[^\n\]*\n" {
         append install_output $expect_out(buffer)
         if {$refusal_var eq ""} {
            ts_log_severe "found critical error: \"$expect_out(buffer)\""
         }
         log_user 1
         exp_continue
      }
      -i $sp_id -- "xit." {
         ts_log_severe "installation failed"
         set return_value 1
      }

      # The installer could not create a temporary file in the SGE_ROOT directory. It asks
      # for the directory again after that, which the driver would answer, and the write
      # test would fail again - an endless loop. So the installation is given up here.
      # Matched before HIT_RETURN_TO_CONTINUE, which would otherwise swallow the message.
      -i $sp_id -- $CANT_CREATE_TMP_FILE {
         ts_log_severe "installer cannot create a temporary file in $ts_config(product_root)\nthe user it runs the write test as has no write permission there (e.g. NFS with root_squash)"
         set return_value 1
      }

      -i $sp_id -- "More" {
         ts_log_fine "\n -->testsuite: sending >space<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            gets stdin anykey
         }

         ts_send $sp_id " "
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      #  This is for More license output on darwin
      -i $sp_id -- "LICENSE ??%" {
         set found_darwin_more 1
         ts_log_fine "\n -->testsuite: sending >space< (darwin)"
         if {$do_log_output == 1} {
            puts "press RETURN"
            gets stdin anykey
         }

         ts_send $sp_id " "
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $LICENSE_AGREEMENT {
         ts_log_fine "\n -->testsuite: sending >$ANSWER_YES<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$ANSWER_YES\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $PKGADD_QUESTION {
         ts_log_fine "\n -->testsuite: sending >$ANSWER_NO<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$ANSWER_NO\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $PKGADD_QUESTION_SINCE_U3 {
         ts_log_fine "\n -->testsuite: sending >$ANSWER_NO<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$ANSWER_NO\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      # user root cannot change file permissions in the distribution, so the installer
      # asks to run util/setfileperm.sh elsewhere and to confirm once that is done
      -i $sp_id -- $SET_FILE_PERM_ON_FILESERVER {
         installer_set_file_permissions_on_fileserver
         ts_log_fine "\n -->testsuite: sending >RETURN<"
         ts_send $sp_id "\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $HIT_RETURN_TO_CONTINUE {
         ts_log_fine "\n -->testsuite: sending >RETURN<"
         if {$do_log_output == 1} {
            puts "-->testsuite: press RETURN (HIT_RETURN_TO_CONTINUE)"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $BCKP_DIR {
         ts_log_fine "\n -->testsuite: sending >${bckp_dir}<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "${bckp_dir}\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $USE_BCKP_DIR {
         ts_log_fine "\n -->testsuite: sending >$ANSWER_YES<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$ANSWER_YES\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $NEW_BCKP_DIR {
         ts_log_fine "\n -->testsuite: sending >$ANSWER_NO<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$ANSWER_NO\n"
         ts_log_severe "Not a valid backup directory!"
         set return_value 1
      }

      -i $sp_id -- $CURRENT_GRID_ROOT_DIRECTORY {
         ts_log_fine "\n -->testsuite: sending >RETURN<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      # the installer asks for the path instead of confirming it - it does that
      # when SGE_ROOT is empty in its environment. Its default comes from the
      # working directory, so the answer is sent explicitly
      -i $sp_id -- $GRID_ROOT_DIRECTORY_NOT_SET {
         ts_log_fine "\n -->testsuite: SGE_ROOT is not set, sending $ts_config(product_root)"
         ts_send $sp_id "$ts_config(product_root)\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $CELL_NAME_FOR_QMASTER {
         ts_log_fine "\n -->testsuite: sending  $ts_config(cell)"
         if {$do_log_output == 1} {
              puts "-->testsuite: press RETURN (CELL_NAME_FOR_QMASTER)"
              set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$ts_config(cell)\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $COMMD_PORT_SETUP {
         ts_log_fine "\n -->testsuite: sending >RETURN<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $CHANGE_PORT_QUESTION {
         ts_log_fine "\n -->testsuite: sending >$ANSWER_YES<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$ANSWER_YES\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $COMMD_PORT {
         ts_log_fine "\n -->testsuite: sending  $ts_config(commd_port)"
         if {$do_log_output == 1} {
              puts "-->testsuite: press RETURN (QMASTER_PORT)"
              set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$ts_config(commd_port)\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $EXECD_PORT {
         set execd_port [expr $ts_config(commd_port) + 1]
         ts_log_fine "\n -->testsuite: sending  $execd_port"
         if {$do_log_output == 1} {
              puts "-->testsuite: press RETURN (EXECD_PORT)"
              set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$execd_port\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $INSTALL_AS_ADMIN_USER {
         ts_log_fine "\n -->testsuite: sending >$ANSWER_YES<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$ANSWER_YES\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $OTHER_SPOOL_DIR {
         # TODO: Calling gobal functions are dangerous here: The cloned cluster might have different startup parameters!
         set spooldir [get_local_spool_dir $ts_config(master_host) qmaster]
         if { $spooldir != "" } {
           set answer $ANSWER_YES
         } else {
           set answer $ANSWER_NO
         }
         ts_log_fine "\n -->testsuite: sending >$answer<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$answer\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $DELETE_DB_SPOOL_DIR {
         ts_log_fine "\n -->testsuite: sending >$ANSWER_YES<"
         if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$ANSWER_YES\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $ENTER_OVERRIDE_PROTECTION {
         ts_log_fine "\n -->testsuite: sending >$ANSWER_YES<"
         if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$ANSWER_YES\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $UNIQUE_CLUSTER_NAME {

         # INFO cluster name has to be transfered
         ts_log_fine "\n -->testsuite: sending cluster_name >$ts_config(cluster_name)<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$ts_config(cluster_name)\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $VERIFY_FILE_PERMISSIONS1 {
        if { $ts_config(package_type) == "tar" || $ts_config(package_type) == "create_tar" } {
         set input "$ANSWER_YES"
        } else {
           set input "$ANSWER_NO"
        }
         ts_log_fine "\n -->testsuite: sending >$input<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$input\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $VERIFY_FILE_PERMISSIONS2 {
         set input "$ANSWER_YES"
         ts_log_fine "\n -->testsuite: sending >$input<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$input\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $WILL_NOT_VERIFY_FILE_PERMISSIONS {
          ts_log_fine "\n -->testsuite: sending >RETURN<"
          if {$do_log_output == 1} {
               puts "press RETURN"
               set anykey [wait_for_enter 1]
          }
          ts_send $sp_id "\n"
          append install_output $expect_out(buffer)
          log_user 1
          exp_continue
      }

      -i $sp_id -- $DO_NOT_VERIFY_FILE_PERMISSIONS {
          ts_log_fine "\n -->testsuite: sending >RETURN<"
          if {$do_log_output == 1} {
               puts "press RETURN"
               set anykey [wait_for_enter 1]
          }
          ts_send $sp_id "\n"
          append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $CHOOSE_SPOOLING_METHOD {
         set spooling_method $ts_config(spooling_method)
         ts_log_fine "\n -->testsuite: sending $spooling_method (choose spooling method)"

         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$spooling_method\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $DELETE_DB_SPOOL_DIR {
         ts_log_fine "\n -->testsuite: sending >$ANSWER_YES<"
         if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$ANSWER_YES\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $ENTER_SCHEDULER_SETUP {
         ts_log_fine "\n -->testsuite: sending >RETURN<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }

         ts_send $sp_id "\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $ENTER_DATABASE_DIRECTORY_LOCAL_SPOOLING {
         # get_bdb_spooldir rather than ts_config(bdb_dir): the configured value may be
         # "none", which means the master host's local spool directory rather than a
         # directory of that name. Sending it as it is types "none" into the installer,
         # which refuses it as not being on a local filesystem and asks again forever.
         # This is what the core installation does as well.
         set spooldir [get_bdb_spooldir $ts_config(master_host) 0]
         ts_log_fine "\n -->testsuite: sending >$spooldir<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$spooldir\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $DATABASE_DIR_NOT_ON_LOCAL_FS {
          ts_log_config "configured database directory not on a local disk\nPlease run testsuite setup and configure the Berkeley DB spool directory"
          set return_value 1
      }

      # ---- postgres-spooling prompts (matching SetSpoolingOptionsPostgres
      # in source/dist/util/install_modules/inst_qmaster.sh). Connection
      # parameters come from the ts_db_config entry named by
      # ts_config(spool_database); the matching auto-installer path
      # (checktree/install_core_system/automatic/qmaster.tcl) reads the
      # same entry to populate the SPOOLING_PG_* template variables.

      -i $sp_id -- $POSTGRES_HOST {
         set pg_host [postgres_install_get_field "dbhost"]
         ts_log_fine "\n -->testsuite: sending >$pg_host< (postgres host)"
         ts_send $sp_id "$pg_host\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $POSTGRES_PORT {
         set pg_port [postgres_install_get_field "dbport"]
         ts_log_fine "\n -->testsuite: sending >$pg_port< (postgres port)"
         ts_send $sp_id "$pg_port\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $POSTGRES_DBNAME {
         set pg_dbname [postgres_install_get_field "dbname"]
         ts_log_fine "\n -->testsuite: sending >$pg_dbname< (postgres dbname)"
         ts_send $sp_id "$pg_dbname\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $POSTGRES_USER {
         set pg_user [postgres_install_get_field "username"]
         ts_log_fine "\n -->testsuite: sending >$pg_user< (postgres user)"
         ts_send $sp_id "$pg_user\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $POSTGRES_SSLMODE {
         # Mirror the auto-install default: disable SSL in testsuite
         # clusters. Test PGs typically don't have SSL configured; libpq's
         # default "prefer" would try to load client cert files and fail.
         ts_log_fine "\n -->testsuite: sending >disable< (postgres sslmode)"
         ts_send $sp_id "disable\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $POSTGRES_PGPASS_SETUP {
         # If ts_db_config has a password, opt in to .pgpass setup; else
         # decline and rely on pg_hba.conf peer/trust auth.
         set pg_pw [postgres_install_get_field "password"]
         if {$pg_pw == ""} {
            ts_log_fine "\n -->testsuite: sending >$ANSWER_NO< (no .pgpass setup)"
            ts_send $sp_id "$ANSWER_NO\n"
         } else {
            ts_log_fine "\n -->testsuite: sending >$ANSWER_YES< (.pgpass setup)"
            ts_send $sp_id "$ANSWER_YES\n"
         }
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $POSTGRES_PGPASS_PATH {
         # Accept the installer's default (under $SGE_ROOT/$SGE_CELL/common).
         ts_log_fine "\n -->testsuite: sending >RETURN< (default .pgpass path)"
         ts_send $sp_id "\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $POSTGRES_PASSWORD {
         set pg_pw [postgres_install_get_field "password"]
         # Password input is read without echo (stty -echo) on the
         # installer side, so do NOT log it; only log a redacted notice.
         ts_log_fine "\n -->testsuite: sending postgres password (redacted)"
         ts_send $sp_id "$pg_pw\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $IJS_SELECTION {
         if {$new_ijs == 1} {
            set my_answer $ANSWER_NO
         } else {
            set my_answer $ANSWER_YES
         }
         ts_log_fine "\n -->testsuite: sending >$my_answer< (use existing IJS)"

         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$my_answer\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $ENTER_A_RANGE {
         set myrange [ get_gid_range $CHECK_USER $ts_config(commd_port)]
         ts_log_fine "\n -->testsuite: sending >${myrange}<"
         if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
         }

         ts_send $sp_id "${myrange}\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $USING_GID_RANGE_HIT_RETURN {
         ts_log_fine "\n -->testsuite: sending >RETURN<(17)"
         if {$do_log_output == 1} {
              puts "-->testsuite: press RETURN (USING_GID_RANGE_HIT_RETURN)"
              set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $ENTER_QMASTER_SPOOL_DIR {
         ts_log_fine "\n"
         # TODO: Calling gobal functions are dangerous here: The cloned cluster might have different startup parameters!
         set spooldir [get_local_spool_dir $ts_config(master_host) qmaster]
         if { $spooldir != "" } {
           # use local spool dir
           ts_log_fine "\n -->testsuite: sending >$spooldir<"
           if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
           }
           ts_send $sp_id "$spooldir\n"
         } else {
           # use default spool dir
           ts_log_fine "\n -->testsuite: sending >RETURN<"
           if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
           }
           ts_send $sp_id "\n"
         }
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $ENTER_SPOOL_DIR {
         ts_log_fine "\n"
         # TODO: Calling gobal functions are dangerous here: The cloned cluster might have different startup parameters!
         set spooldir [get_local_spool_dir $ts_config(master_host) qmaster]
         if { $spooldir != "" } {
           # use local spool dir
           ts_log_fine "\n -->testsuite: sending >$spooldir<"
           if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
           }
           ts_send $sp_id "$spooldir\n"
         } else {
           # use default spool dir
           ts_log_fine "\n -->testsuite: sending >RETURN<"
           if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
           }
           ts_send $sp_id "\n"
         }
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $EXECD_SPOOLING_DIR_NOROOT_NOADMINUSER {
         ts_log_fine "\n"
         # TODO: Calling gobal functions are dangerous here: The cloned cluster might have different startup parameters!
         set spooldir [get_local_spool_dir $ts_config(master_host) execd 0]
         if { $spooldir != "" } {
           # use local spool dir
           ts_log_fine "\n -->testsuite: sending >$spooldir<"
           if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
           }
           ts_send $sp_id "$spooldir\n"
           set local_execd_spool_set 1
         } else {
           # use default spool dir
           ts_log_fine "\n -->testsuite: sending >RETURN<"
           if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
           }
           ts_send $sp_id "\n"
         }
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
       }

      -i $sp_id -- $EXECD_SPOOLING_DIR_NOROOT {
         ts_log_fine "\n"
         # TODO: Calling gobal functions are dangerous here: The cloned cluster might have different startup parameters!
         set spooldir [get_local_spool_dir $ts_config(master_host) execd 0]
         if { $spooldir != "" } {
           # use local spool dir
           ts_log_fine "\n -->testsuite: sending >$spooldir<"
           if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
           }
           ts_send $sp_id "$spooldir\n"
           set local_execd_spool_set 1
         } else {
           # use default spool dir
           ts_log_fine "\n -->testsuite: sending >RETURN<"
           if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
           }
           ts_send $sp_id "\n"
         }
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $ENTER_ADMIN_MAIL {
         if { $ts_config(report_mail_to) == "none" } {
            set admin_mail "${CHECK_USER}@${CHECK_DNS_DOMAINNAME}"
         } else {
            set admin_mail $ts_config(report_mail_to)
         }
         ts_log_fine "\n -->testsuite: sending >$admin_mail<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$admin_mail\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $ENTER_ADMIN_MAIL_SINCE_U3 {
         if { $ts_config(report_mail_to) == "none" } {
            set admin_mail "${CHECK_USER}@${CHECK_DNS_DOMAINNAME}"
         } else {
            set admin_mail $ts_config(report_mail_to)
         }
         ts_log_fine "\n -->testsuite: sending >$admin_mail<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$admin_mail\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $ACCEPT_CONFIGURATION {
         ts_log_fine "\n -->testsuite: sending >$ANSWER_NO<"
         if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
         }

         ts_send $sp_id "$ANSWER_NO\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $NEXT_RANK_NUMBER {
         ts_log_fine "\n -->testsuite: sending >RETURN<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $SMF_IMPORT_SERVICE  {
         ts_log_fine "\n -->testsuite: sending >$ANSWER_NO<"
         if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
         }

         ts_send $sp_id "$ANSWER_NO\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $INSTALL_SCRIPT  {
         ts_log_fine "\n -->testsuite: sending >$ANSWER_NO<"
         if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
         }

         ts_send $sp_id "$ANSWER_NO\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $DNS_DOMAIN_QUESTION {
         ts_log_fine "\n -->testsuite: sending >$ANSWER_YES<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$ANSWER_YES\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $CSP_COPY_CERTS {
         set answer $ANSWER_YES
         ts_log_fine "\n -->testsuite: sending >$answer<"
         if {$do_log_output == 1} {
           puts "press RETURN"
           set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$answer\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $CSP_COPY_CMD {
         if {$ts_config(connection_type) == ssh} {
            ts_log_fine "\n -->testsuite: sending >$ANSWER_NO<"
            if {$do_log_output == 1} {
                 puts "press RETURN"
                 set anykey [wait_for_enter 1]
            }
            ts_send $sp_id "$ANSWER_NO\n"
         } else {
            ts_log_fine "\n -->testsuite: sending >$ANSWER_YES<"
            if {$do_log_output == 1} {
                 puts "press RETURN"
                 set anykey [wait_for_enter 1]
            }
            ts_send $sp_id "$ANSWER_YES\n"
         }
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $CSP_COPY_FAILED {
         ts_log_fine "\n -->testsuite: received copy failure"
         if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
         }
         ts_log_config "We received a failure during copy of certificates. This appears, when the\nrcp/scp command fails!"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $CSP_COPY_RSH_FAILED {
         ts_log_fine "\n -->testsuite: received rsh/ssh failure"
         if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
         }
         ts_log_config "We received a rsh/ssh failure. This error happends, if the rsh/ssh connection\nto any execution host was not possible, due to the missing permissions for user\nroot to connect via rsh/ssh without entering a password. This warning shows,\nthat the tested error handling code is working. To prevent this warning make\nsure the you qmaster host allows rsh/ssh connction for root without asking for\na password."
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $USE_EXISTING_SPOOLING {
         ts_log_fine "matched correct spooling question!"
         ts_log_fine "\n -->testsuite: sending >$ANSWER_NO< (use spooling method - OK)"
         if {$do_log_output == 1} {
              puts "press RETURN"
              set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$ANSWER_NO\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $CA_RECREATE {
         ts_log_fine "\n -->testsuite: sending >$ANSWER_NO<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$ANSWER_NO\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $ENTER_CA_COUNTRY_CODE {
         ts_log_fine "\n -->testsuite: sending >DE<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "DE\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $ENTER_CA_STATE {
         ts_log_fine "\n -->testsuite: sending >Bavaria<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "Bavaria\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $ENTER_CA_LOCATION {
         ts_log_fine "\n -->testsuite: sending >Regensburg<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "Regensburg\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $ENTER_CA_ORGANIZATION {
         ts_log_fine "\n -->testsuite: sending >Sun Microsystems<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "Sun Microsystems\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $ENTER_CA_ORGANIZATION_UNIT {
         ts_log_fine "\n -->testsuite: sending >Testsystem at qmaster port $ts_config(commd_port)<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "Testsystem at qmaster port $ts_config(commd_port)\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- $ENTER_CA_ADMIN_EMAIL {
         if { $ts_config(report_mail_to) == "none" } {
            set CA_admin_mail "${CHECK_USER}@${CHECK_DNS_DOMAINNAME}"
         } else {
            set CA_admin_mail $ts_config(report_mail_to)
         }
         ts_log_fine "\n -->testsuite: sending >$CA_admin_mail<"
         if {$do_log_output == 1} {
            puts "press RETURN"
            set anykey [wait_for_enter 1]
         }
         ts_send $sp_id "$CA_admin_mail\n"
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- "_exit_status_:(0)" {
         set script_exit_0_found 1
         append install_output $expect_out(buffer)
         log_user 1
         exp_continue
      }

      -i $sp_id -- "*(_END_OF_FILE_)" {
         append install_output $expect_out(buffer)
         ts_log_fine "upgrade done"
      }
      -i $sp_id default {
         ts_log_severe "undefined behaviour: $expect_out(buffer)"
         set return_value 1
      }
   }


   if {$script_exit_0_found != 1} {
      if {$refusal_var eq ""} {
         ts_log_severe "script exit status is not 0:\noutput:\n$install_output\n"
      }
      set return_value 1
   }
   if {$refusal_var ne ""} {
      set refusal_output [string map {"\r" ""} $install_output]
   }
   log_user $old_log_user
   ts_log_fine "return value of upgrade: $return_value"
   close_spawn_process $id
   return $return_value
}

## @brief  do 'inst_sge -upd-execd -noremote' on one execd host
#
#  @param host execd host where to do the upgrade
#  @return     0 on success, 1 on failure
#
proc installer_do_upgrade_execd_for_host {host} {
   get_current_cluster_config_array ts_config
   global CHECK_DEBUG_LEVEL CHECK_ADMIN_USER_SYSTEM CHECK_USER

   ts_log_fine "performing execd upgrade ..."

   set do_log_output 0 ;# _LOG
   if { $CHECK_DEBUG_LEVEL == 2 } {
     set do_log_output  1 ;# 1
   }

   if {$CHECK_ADMIN_USER_SYSTEM == 0} {
      set install_user "root"
   } else {
      set install_user $CHECK_USER
      ts_log_fine "--> install as user $CHECK_USER <--"
   }

   set id [open_remote_spawn_process $host $install_user "./inst_sge" "-upd-execd -noremote" 0 "$ts_config(product_root)"]
   set sp_id [ lindex $id 1 ]
   set return_value 0
   set timeout 60
   set old_log_user [log_user]
   if {$do_log_output} {
      log_user 1
   }
   set script_exit_0_found 0
   set install_output ""
   expect {
      -i $sp_id full_buffer {
         ts_log_severe "buffer overflow please increment CHECK_EXPECT_MATCH_MAX_BUFFER value"
         set return_value 1
      }

      -i $sp_id eof {
         ts_log_severe "unexpected eof"
         set return_value 1
      }

      -i $sp_id timeout {
         if {[info exists expect_out(buffer)]} {
            set buffer_output [format_array expect_out]
         } else {
            set buffer_output "n.a."
         }
         ts_log_severe "timeout while waiting for output\n$buffer_output"
         set return_value 1
      }

      -i $sp_id -- "_exit_status_:(0)" {
         set script_exit_0_found 1
         append install_output $expect_out(buffer)
         exp_continue
      }

      -i $sp_id -- "*(_END_OF_FILE_)" {
         append install_output $expect_out(buffer)
         ts_log_fine "upgrade done"
      }
      -i $sp_id default {
         ts_log_severe "undefined behaviour: $expect_out(buffer)"
         set return_value 1
      }
   }
   if {$script_exit_0_found != 1} {
      ts_log_severe "The script exit status is not 0!\noutput:\n$install_output"
      set return_value 1
   }
   log_user $old_log_user
   close_spawn_process $id

   # restart execd on host
   if {$return_value == 0} {
      startup_execd $host
   }

   return $return_value
}

## @brief  do 'inst_sge -upd-execd -noremote' on all execd hosts
#
# @return     0 on success, 1 on failure
#
proc installer_do_upgrade_execd {} {
   get_current_cluster_config_array ts_config

   # do '$SGE_ROOT/inst_sge -upd-execd -noremote' on all execds
   set ret 0
   foreach host $ts_config(execd_nodes) {
      set ret [installer_do_upgrade_execd_for_host $host]
      if {$ret != 0} {
         ts_log_severe "upgrade seems not to work correct for execd host $host"
         return $ret
      }
   }

   return 0
}

## @brief Verify that a classic spool tree carries the hardened permissions
#         after an upgrade (CS-2352).
#
# After an upgrade from a previous version the reused classic spool tree may
# still carry the old permissive modes (0755 directories, 0666 files), because
# a directory that already exists is not re-chmod'd and spool files that are not
# rewritten keep their old mode. The upgrade procedure hardens the qmaster spool
# object directories, the configuration files and local_conf to owner-only
# (0700 dirs / 0600 files). This check asserts that none of those objects is
# still accessible to
# group or other.
#
# Only relevant for classic spooling; a no-op for other spooling methods. The
# execd spool and the sequence-number files under the spool directory are
# outside the CS-2352 scope and therefore not inspected.
#
# @return 0 if all inspected objects are owner-only, 1 if any violation is found
proc installer_check_classic_spool_permissions {} {
   get_current_cluster_config_array ts_config

   if {$ts_config(spooling_method) != "classic"} {
      ts_log_fine "spooling_method is \"$ts_config(spooling_method)\" (not classic) - skipping spool permission check"
      return 0
   }

   set host $ts_config(master_host)

   # do_cleanup must be 0 - otherwise get_local_spool_dir would wipe the spool!
   set spooldir [get_local_spool_dir $host qmaster 0]
   if {$spooldir == ""} {
      set spooldir "$ts_config(product_root)/$ts_config(cell)/spool/qmaster"
   }
   set common_dir "$ts_config(product_root)/$ts_config(cell)/common"

   # CS-2352 hardening scope: the qmaster object directories (mirroring
   # spool_classic_default_startup_func), the configuration files and local_conf
   # (in the spool dir from 9.2.0, else common/local_conf). We inspect only these
   # named roots, so the seqnum files under the spool dir (644) and the execd
   # spool are not misreported.
   set obj_dirs {jobs cqueues qinstances exec_hosts admin_hosts submit_hosts \
                 centry job_scripts pe ckpt usersets calendars hostgroups \
                 users projects resource_quotas advance_reservations roles \
                 zombies}
   set roots {}
   foreach d $obj_dirs {
      lappend roots "$spooldir/$d"
   }
   # Configuration objects: from 9.2.0 the global and per-host configurations are
   # spooled in the "configs" directory and the scheduler configuration
   # (sched_configuration) as a file, both under the spool directory (owner-only);
   # before 9.2.0 the per-host configuration lived in common/local_conf. Gate the
   # inspected roots on the version under test.
   if {[is_version_in_range "9.2.0"]} {
      lappend roots "$spooldir/configs"
      lappend roots "$spooldir/sched_configuration"
   } else {
      lappend roots "$common_dir/local_conf"
   }
   # managers/operators are plain files at the spool root (they list the admin
   # accounts); find accepts file paths as roots, so -type f -perm /077 flags
   # them if they are still group/other accessible.
   lappend roots "$spooldir/managers"
   lappend roots "$spooldir/operators"
   set root_list [join $roots " "]

   set find_binary [get_binary_path $host "find"]

   # A directory or file with any group/other permission bit set (-perm /077)
   # is a leftover from a pre-CS-2352 spool and counts as a violation. Absent
   # roots (older layouts) are silently skipped via 2>/dev/null.
   set violations {}
   foreach type {d f} {
      set out [start_remote_prog $host "root" $find_binary \
               "$root_list -type $type -perm /077 -print 2>/dev/null"]
      foreach line [split $out "\n"] {
         set line [string trim $line]
         if {$line != "" &&
             ([string match "$spooldir/*" $line] || [string match "$common_dir/local_conf*" $line])} {
            lappend violations $line
         }
      }
   }

   if {[llength $violations] > 0} {
      ts_log_severe "classic spool objects still group/other accessible after upgrade (CS-2352, expected dirs 0700 / files 0600):\n[join $violations \n]"
      return 1
   }

   ts_log_fine "classic spool permissions correctly hardened after upgrade (no group/other access on objects or local_conf)"
   return 0
}

## @brief  test cluster after upgrade
#
# @param jobseqnum_before  the spooled job sequence number taken BEFORE the
#                          upgrade, or 0 when the caller did not record one
# @return     0 on success, 1 on failure
#
proc installer_test_cluster_after_upgrade {{jobseqnum_before 0}} {
   get_current_cluster_config_array ts_config

   ts_log_fine "testing cluster after upgrade ..."

   # What the upgrade has to preserve is the job counter: the first job of the
   # new cluster must not reuse a number the old one already handed out.
   #
   # CS-2766: this used to demand "divisible by 2000", and nothing in the
   # product promises that. sge_store_job_number() spools the counter on a
   # 15 second timer rather than per submit -- so a submit never waits for a
   # disk write -- and sge_init_job_number() restores
   # MAX(spooled value, guess_highest_job_number()). How far the counter has
   # moved past the last tick is a function of machine speed and load, nothing
   # else. Under eight clusters in parallel it drifted off the boundary and the
   # check reported a defect where there was none; rerunning it alone put it
   # back on a multiple often enough to look like a load artifact.
   set job_args "-b y sleep 120"
   set jid [submit_job $job_args]
   delete_all_jobs
   wait_for_end_of_all_jobs

   # 1 means the counter was lost entirely and numbering restarted
   if {$jid == 1} {
      ts_log_severe "Job submission after upgrade failed, the job counter restarted at 1"
      return 1
   }
   if {$jobseqnum_before > 0 && $jid < $jobseqnum_before} {
      ts_log_severe "Job submission after upgrade failed, jid $jid is below the job sequence number\
                     $jobseqnum_before the cluster had before the upgrade - the upgrade would hand\
                     out numbers a second time"
      return 1
   }
   ts_log_fine "first job after upgrade got id $jid (sequence number before the upgrade: $jobseqnum_before)"

   # CS-2352: verify the reused classic spool tree was re-hardened by the upgrade.
   # The hardening (CS-2384) is in 9.2.0 and was backported to 9.1.8 (CS-3129);
   # older clusters keep the modes they had and would report a defect that is none.
   if {[is_version_in_range "9.1.8"]} {
      set ret [installer_check_classic_spool_permissions]
      if {$ret != 0} {
         return $ret
      }
   }

   # @todo: here version specific tests could be added

   return 0
}
