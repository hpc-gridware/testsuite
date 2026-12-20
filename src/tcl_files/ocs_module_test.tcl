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

## @file
# @brief Running module test binaries, one binary per level (module_test_generic, module_test_tom,
#        module_test_uti, module_test_sgeobj, module_test_commlib)
#
# An entry of a list is {binary min_version needs_gcs max_version args}. The fields after the
# binary may be left out from the end. args are the fixed command line arguments of the binary;
# the word @HOST@ in them is replaced by the name of the host the binary runs on.

# A library file may be sourced from inside a proc, so the list is declared
# global before it is set.
global module_tests_with_report
# The binaries built on the shared module test frame (clusterscheduler
# test/common/ocs_module_test.h). When the testsuite records a run, they get
# the report options and their records become a stream of their own, so each
# scenario and CHECK shows up in the test report. Any other binary gets no
# extra arguments: some read their own.
set module_tests_with_report {test_comm_xml_parse test_comm_loopback test_sgeobj_rsmap test_sgeobj_ulong test_sgeobj_var
                              test_uti_peopen test_uti_lock_held test_uti_cpus test_uti_format_text
                              test_uti_cpp_features test_uti_exception test_sgeobj_AnswerException
                              test_sgeobj_unique_keys test_sgeobj_priority_key
                              test_sgeobj_priority_data test_sgeobj_sharetree_index test_sgeobj_sharetree_auto_users
                              test_sgeobj_sharetree_path test_mir_priority_events
                              test_mir_subscribe_error
                              test_mir_initial_events
                              test_sched_ticket_orders test_evm_event_payload
                              test_comm_compare_hosts test_common_procfs test_uti_output_buffer
                              test_comm_host_list test_spool_duplicates
                              test_comm_string_list test_cl_parameter_list test_cl_util
                              test_cl_thread test_cl_thread_list test_uti_lock_fifo_batch}

## @brief Leave out the levels whose binary the version of the cluster does not have
#
# Sets check_version_range(<level>) for every entry of the list with a min_version or a
# max_version, so the framework drops these levels when it reads the check tree. They are then
# neither run nor counted, and they cost no level overhead (daemon checks, mails). The index of
# an entry is its level, as in ocs_module_test_run_level, and the range has the same meaning as
# the check there: min_version is the first version with the binary, max_version the first one
# without it. Levels of entries without a version stay as they are.
#
# Called at file scope of a module test check.exp, after the list is complete.
#
# @param module_tests list of {binary min_version needs_gcs max_version args}, indexed by level; a
#                     shorter entry, e.g. {binary min_version}, has no max_version
# @return none
proc ocs_module_test_set_version_ranges {module_tests} {
   global check_version_range

   set level 0
   foreach entry $module_tests {
      lassign $entry module_test min_version needs_gcs max_version
      if {$min_version ne "" || $max_version ne ""} {
         set check_version_range($level) [list $min_version $max_version]
      }
      incr level
   }
}

## @brief Run the one module test binary the current level selects from a list
#
# The level is the index into the list; the binary always runs on the suited
# host. A binary whose version or feature requirement the cluster does not meet
# is skipped via ts_log_info (a configuration issue, not a failure). Used by the
# module test checks whose levels are one binary each (module_test_generic,
# module_test_tom, module_test_uti, module_test_sgeobj, module_test_commlib).
#
# @param module_tests list of {binary min_version needs_gcs max_version args}, indexed by level;
#                     args are the fixed arguments of the binary, @HOST@ stands for the test host
# @return none; reports failures through ts_log_severe
proc ocs_module_test_run_level {module_tests} {
   global ts_config CHECK_USER CHECK_ACT_LEVEL
   global module_tests_with_report

   set index $CHECK_ACT_LEVEL

   if {$index >= [llength $module_tests]} {
      ts_log_info "level $CHECK_ACT_LEVEL has no module test assigned"
      return
   }

   lassign [lindex $module_tests $index] module_test min_version needs_gcs max_version fixed_args

   # ------------------------------------------------------------------------
   # ts_log_info, NEVER ts_log_config, in a check function.
   #
   # ts_log_config records -3 in check_errno($CHECK_CUR_PROC_NAME), and the
   # framework turns any -3 into "level unsupported"
   # (private_check_error_run_test_level, check.exp). check_errno is keyed by
   # FUNCTION NAME and is not cleared between levels, and every level of this
   # check runs the same function -- so a single ts_log_config here marks every
   # FOLLOWING level unsupported too, including the ones that ran and passed.
   #
   # Observed 2026-08-04: level 23 skips test_RequestLimits on 9.2 (replaced by
   # test_sgeobj_RequestLimits). With ts_log_config, levels 24..149 all reported
   # UNSUPPORTED although their binaries ran and passed.
   #
   # The framework only sanctions ts_log_config in a setup function that then
   # returns 99 (check.exp: "setup_ret == 99 ... this means there was no
   # ts_log_config"). If a level should report "unsupported" rather than simply
   # be logged as skipped, add a check_setup_level_function that does both --
   # do not call ts_log_config from here.
   # ------------------------------------------------------------------------
   if {$min_version ne "" && ![is_version_in_range $min_version]} {
      ts_log_info "$module_test needs version $min_version or newer - skipped"
      return
   }
   if {$max_version ne "" && [is_version_in_range $max_version]} {
      ts_log_info "$module_test was replaced in $max_version - skipped"
      return
   }
   if {$needs_gcs && ![ge_has_feature "gcs"]} {
      ts_log_info "$module_test needs the gcs feature set - skipped"
      return
   }

   set hosts [host_conf_get_suited_hosts]
   ts_log_fine "$module_test on: $hosts"

   set error_text ""
   foreach host $hosts {
      ts_log_frame
      ts_log_fine "host $host, arch [resolve_arch $host]"

      # some tests (especially thread related ones) can take very long
      set time_in_sec 600

      # test_uti_peopen (CS-2333) exercises the root-only user-switch path of
      # sge_peopen*; it must run as root and is told which non-root user to
      # switch to (argv[1]), otherwise it only skips.
      set test_user $CHECK_USER
      set test_args ""
      if {$module_test eq "test_uti_peopen"} {
         global CHECK_FIRST_FOREIGN_SYSTEM_USER
         set test_user "root"
         set test_args $CHECK_FIRST_FOREIGN_SYSTEM_USER
      }
      # the fixed arguments of the list entry, read by position like the one above
      if {$fixed_args ne ""} {
         set test_args [concat $test_args [string map [list @HOST@ $host] $fixed_args]]
      }

      # appended, not prepended: a binary of a line not yet on the frame reads
      # its own arguments by position (test_uti_peopen: argv[1] is the user)
      if {[lsearch -exact $module_tests_with_report $module_test] >= 0} {
         set test_args [concat $test_args [tsrec_module_test_args]]
      }

      set output [start_test_bin $module_test $test_args $host $test_user ret $time_in_sec]
      set output [tsrec_module_test_output $output]
      if {$ret == 0} {
         ts_log_fine "   => $module_test ok"
         ts_log_fine $output
      } else {
         ts_log_fine "   => $module_test failed"
         append error_text "module test $module_test failed on $host:\n$output\n\n"
      }
   }

   if {$error_text ne ""} {
      ts_log_severe $error_text
   }
}
