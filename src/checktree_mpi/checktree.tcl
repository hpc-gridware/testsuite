#___INFO__MARK_BEGIN_NEW__
###########################################################################
#
#  Copyright 2025-2026 HPC-Gridware GmbH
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

global ts_checktree mpi_config
global CHECK_DEFAULTS_FILE
global mpi_checktree_nr
global ACT_CHECKTREE

ts_source $ACT_CHECKTREE/config

set mpi_config(initialized) 0
set mpi_checktree_nr $ts_checktree($ACT_CHECKTREE)

set ts_checktree($mpi_checktree_nr,setup_hooks_0_name)         "MPI configuration"
set ts_checktree($mpi_checktree_nr,setup_hooks_0_config_array) mpi_config
set ts_checktree($mpi_checktree_nr,setup_hooks_0_init_func)    mpi_init_config
set ts_checktree($mpi_checktree_nr,setup_hooks_0_verify_func)  mpi_verify_config
set ts_checktree($mpi_checktree_nr,setup_hooks_0_save_func)    mpi_save_configuration
set ts_checktree($mpi_checktree_nr,setup_hooks_0_filename)     [get_additional_config_file_path "mpi"]
set ts_checktree($mpi_checktree_nr,setup_hooks_0_version)      "1.0"

set ts_checktree($mpi_checktree_nr,start_runlevel_hooks_0)   "mpi_test_run_level_check"

#set ts_checktree($mpi_checktree_nr,required_hosts_hook)    ""

proc mpi_test_run_level_check {is_starting was_error} {
   # anything to do?
   return 0
}

# -------- procedures shared by the checks of this checktree ------------------------------

###
# @brief set up the cluster for an MPI check
#
# Raises the slot capacity of the exec hosts, makes accounting records be written immediately,
# remembers the existing parallel and checkpointing environments, so that mpi_cleanup_test can
# delete the ones a check creates, and creates the queue mpi.q on all hosts.
#
# @param with_ckpt - 1: also create the checkpointing environment of the MPI example and add it
#                    to mpi.q
##
proc mpi_setup_test {{with_ckpt 1}} {
   global mpi_test_backup mpi_test_global_conf

   # with 9.1.0 the default host slots capacity might be too low
   setup_host_slots_for_binding

   # make sure accounting records are written quickly
   get_config mpi_test_global_conf
   set conf(reporting_params) [add_or_replace_param $mpi_test_global_conf(reporting_params) \
                                  "accounting_flush_time" "accounting_flush_time=0"]
   set_config conf

   # parallel and checkpointing environments are created during the test, backup the current lists
   get_pe_list mpi_test_backup(pe_list)
   get_ckpt_list mpi_test_backup(ckpt_list)

   # create a test queue
   # With 4 slots per queue instance, the 8-slot job of mpi_basic cannot run on one host alone,
   # so mpi_basic_restart has to restart it on its former slave hosts after the migration.
   # Before 9.1.10 such a job stayed pending (CS-1157), so older versions get 8 slots,
   # which lets the scheduler place the restarted job on its master host alone.
   if {[is_version_in_range "9.1.10"]} {
      set q(slots) 4
   } else {
      set q(slots) 8
   }
   add_queue "mpi.q" [get_all_hosts_hostgroup] q

   if {$with_ckpt} {
      # create the example's checkpointing environment and add it to the queue
      mpi_configure_ckpt
   }
}

###
# @brief undo mpi_setup_test
#
# Deletes all jobs, waits for the systemd slices of the jobs to vanish, deletes the queue mpi.q and
# the parallel and checkpointing environments created during the check, and restores the global
# configuration and the slot capacity of the hosts.
##
proc mpi_cleanup_test {} {
   global mpi_test_backup mpi_test_global_conf

   delete_all_jobs
   wait_for_end_of_all_jobs

   # a slave host stops the slice of a tightly integrated job only when the qmaster has
   # acknowledged the end of the slave part of the job, which can be some seconds later
   systemd_wait_for_end_of_all_job_slices

   del_queue "mpi.q" "" 1 1

   get_pe_list pe_list
   foreach pe $pe_list {
      if {[lsearch -exact $mpi_test_backup(pe_list) $pe] == -1} {
         # this PE was created during the test
         ts_log_fine "deleting PE $pe"
         del_pe $pe
      }
   }

   get_ckpt_list ckpt_list
   foreach ckpt $ckpt_list {
      if {[lsearch -exact $mpi_test_backup(ckpt_list) $ckpt] == -1} {
         # this CKPT was created during the test
         ts_log_fine "deleting CKPT $ckpt"
         del_ckpt $ckpt
      }
   }

   reset_config mpi_test_global_conf

   cleanup_host_slots_for_binding

   unset -nocomplain mpi_test_backup mpi_test_global_conf
}

###
# @brief the MPI installations to test in the current runlevel
#
# @return the first configured MPI installation in runlevel 0, all of them in the other runlevels
##
proc mpi_get_test_mpi_list {} {
   global CHECK_ACT_LEVEL

   if {$CHECK_ACT_LEVEL == 0} {
      set mpi_list [lindex [config_mpi_get_mpi_list] 0]
   } else {
      set mpi_list [config_mpi_get_mpi_list]
   }

   return $mpi_list
}

###
# @brief the versions of an MPI installation to test in the current runlevel
#
# @param mpi - name of the MPI installation
# @return the latest version in runlevels 0 and 100, all versions in runlevel 200
##
proc mpi_get_test_versions {mpi} {
   global CHECK_ACT_LEVEL

   # sort the versions in dictionary order, so that the latest version is at the end
   set all_versions [lsort -dictionary [config_mpi_get_mpi_versions $mpi]]

   switch $CHECK_ACT_LEVEL {
      0 -
      100 {
         # only the latest version
         set mpi_versions [lindex $all_versions end]
      }
      200 {
         # all versions
         set mpi_versions $all_versions
      }
   }

   return $mpi_versions
}

###
# @brief build the error message for an MPI job that did not finish as expected
#
# @param job_id       - id of the MPI job
# @param mpi          - name of the MPI installation
# @param version      - version of the MPI installation
# @param master_host  - host the master task of the job runs on
# @param reason       - why waiting for the job output ended
# @param job_output   - the non-empty job output lines seen so far
# @param mpi_failures - the output lines in which mpirun reports a failed process
# @return the error message
##
proc mpi_job_error {job_id mpi version master_host reason job_output mpi_failures} {
   set msg "job $job_id ($mpi $version, master task on $master_host): $reason"

   if {[get_qstat_j_info $job_id qstat_j_info] == 1} {
      append msg "\nthe job is still in the cluster"
   } else {
      append msg "\nthe job has ended"
   }

   if {[llength $mpi_failures] > 0} {
      append msg "\nmpirun reported:\n   [join $mpi_failures "\n   "]"
   }

   set max_lines 30
   if {[llength $job_output] == 0} {
      append msg "\nthe job wrote no output"
   } else {
      append msg "\nlast $max_lines lines of the job output:\n   "
      append msg [join [lrange $job_output end-[expr $max_lines - 1] end] "\n   "]
   }

   return $msg
}
