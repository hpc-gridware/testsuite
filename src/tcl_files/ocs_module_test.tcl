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
                              test_comm_compare_hosts test_common_procfs test_common_mail
                              test_uti_output_buffer
                              test_comm_host_list test_spool_duplicates test_spool_startup test_uti_startup_progress
                              test_comm_string_list test_cl_parameter_list test_uti_hex
                              test_comm_thread test_comm_thread_list test_uti_lock_fifo_batch
                              test_tom_core_stats test_comm_tcp_transport
                              test_comm_connection test_comm_handle}

global module_tests_build_option
# The binaries that only a build with a CMake option that is off by default builds and installs,
# as {binary option ...}. A level running one of them on a build without the option is reported
# unsupported by ocs_module_test_setup_level, not failed.
set module_tests_build_option {test_tom_core_stats ENABLE_TOM_STATS}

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

## @brief Read a boolean CMake option from the build information of a host's architecture
#
# The build writes $SGE_ROOT/util/build-info/<arch>.json (CS-3664) with the effective options, e.g.
# "ENABLE_TOM_STATS": false. An older installation has no such file.
#
# @param host the host whose architecture's build is asked for
# @param option the CMake option, e.g. ENABLE_TOM_STATS
# @param file_var optional: name of a variable in the caller that receives the path of the file
# @return 1 if the option is on, 0 if it is off, "" if there is no build information or it does
#         not name the option
proc ocs_build_option {host option {file_var ""}} {
   get_current_cluster_config_array ts_config
   global CHECK_USER

   if {$file_var ne ""} {
      upvar $file_var file
   }
   set file "$ts_config(product_root)/util/build-info/[resolve_arch $host].json"
   if {![is_remote_file $host $CHECK_USER $file]} {
      return ""
   }
   set output [start_remote_prog $host $CHECK_USER "cat" $file]
   if {[regexp "\"$option\":\\s*(true|false)" $output -> value]} {
      return [expr {$value eq "true" ? 1 : 0}]
   }
   return ""
}

## @brief Report the current level unsupported if its binary needs a build option that is off
#
# For a binary listed in module_tests_build_option, decided per suited host (the binary runs on
# every one of them, and each architecture has a build of its own):
# - the build information says the option is off: the level is unsupported (ts_log_config);
# - the option is on, but the binary is not installed: an installation problem, the level fails
#   (ts_log_severe);
# - there is no build information: a binary that is not installed means the option was off,
#   unsupported.
# This is the setup level function of a module test check (check_setup_level_function), the one
# place where ts_log_config is allowed, see the comment in ocs_module_test_run_level. Any other
# binary costs no remote call here.
#
# @param module_tests list of {binary min_version needs_gcs max_version args}, indexed by level
# @return 99 if the binary of the level is not built in this build, otherwise 0
proc ocs_module_test_setup_level {module_tests} {
   global CHECK_ACT_LEVEL CHECK_USER
   global module_tests_build_option

   set module_test [lindex [lindex $module_tests $CHECK_ACT_LEVEL] 0]
   if {$module_test eq "" || ![dict exists $module_tests_build_option $module_test]} {
      return 0
   }
   set option [dict get $module_tests_build_option $module_test]
   foreach host [host_conf_get_suited_hosts] {
      set test_bin [get_test_path $module_test $host]
      set enabled [ocs_build_option $host $option info_file]
      if {$enabled eq "0"} {
         ts_log_config "$module_test is built only with $option=ON, the build for host $host has it off ($info_file)"
         return 99
      }
      if {![is_remote_file $host $CHECK_USER $test_bin]} {
         if {$enabled eq "1"} {
            ts_log_severe "the build for host $host has $option=ON ($info_file), but $test_bin is not installed"
            return 0
         }
         ts_log_config "$module_test is built only with $option=ON, this build has no build information and no $test_bin"
         return 99
      }
   }
   return 0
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
   # do not call ts_log_config from here. ocs_module_test_setup_level is such a
   # function for the binaries of module_tests_build_option.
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
      } elseif {$module_test eq "test_common_mail"} {
         # only root can start the mailer as another user (CS-3734), the scenarios for
         # this are unsupported otherwise
         set test_user "root"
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
