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

# Setup, cleanup and assertion helpers shared by the qconf sub-tests under
# system_tests/clients/qconf/ (qconf_user, qconf_queue_host, qconf_rqs,
# qconf_config, qconf_calendar, qconf_sharetree, qconf_messages,
# qconf_backslash). They were one check until the split by object type; the
# setup that check did once for all of its scenarios is offered here in parts,
# so each sub-test prepares, and cleans up, only what its scenarios use.
#
# The state a part saves lives in the global array qconf_test_state.

## @brief Prepare the cluster for a qconf sub-test
#
# Every sub-test needs at least two execution hosts, as the single check did.
# The parts, in any combination:
#   hostgroups     remember the host groups, cleanup deletes the ones added
#   testhostgroup  add the host group @qconf_test with all execution hosts (implies hostgroups)
#   usersets       remember the usersets, cleanup deletes the ones added
#   userlist       add the access list qconf_userlist with CHECK_USER (implies usersets)
#   queues         remember the cluster queues, cleanup deletes the ones added
#   project        add the project qconf_project, cleanup deletes it
#   schedconf      save the scheduler configuration, cleanup restores it
#   complex        save the complex configuration, cleanup restores it
#   queue_names    set the global queue_names to the 1000 names q.0 .. q.999
#
# @param parts the parts to prepare, a list of the words above
# @return 0 on success, 99 if the cluster has fewer than two execution hosts
proc qconf_test_setup {parts} {
   global ts_config CHECK_USER
   global qconf_test_state qconf_project queue_names

   unset -nocomplain qconf_test_state
   set qconf_test_state(parts) $parts

   if {[llength $ts_config(execd_nodes)] < 2} {
      ts_log_config "need at least 2 execd hosts for this check"
      return 99
   }

   if {[lsearch -exact $parts "complex"] >= 0} {
      get_complex qconf_test_state_complex
      set qconf_test_state(complex) [array get qconf_test_state_complex]
   }

   if {[lsearch -exact $parts "queue_names"] >= 0} {
      set queue_names {}
      for {set i 0} {$i < 1000} {incr i} {
         lappend queue_names "q.$i"
      }
   }

   if {[lsearch -exact $parts "hostgroups"] >= 0 || [lsearch -exact $parts "testhostgroup"] >= 0} {
      set qconf_test_state(hostgroups) [string trim [start_sge_bin qconf -shgrpl]]
      ts_log_fine "known host groups: $qconf_test_state(hostgroups)"
   }
   if {[lsearch -exact $parts "testhostgroup"] >= 0} {
      set hgrp(group_name) "@qconf_test"
      set hgrp(hostlist)   "$ts_config(execd_nodes)"
      add_hostgroup "@qconf_test" hgrp
   }

   if {[lsearch -exact $parts "usersets"] >= 0 || [lsearch -exact $parts "userlist"] >= 0} {
      get_userset_list output
      set qconf_test_state(usersets) [string trim $output]
      ts_log_fine "known usersets: $qconf_test_state(usersets)"
   }
   if {[lsearch -exact $parts "userlist"] >= 0} {
      add_access_list $CHECK_USER qconf_userlist
   }

   if {[lsearch -exact $parts "queues"] >= 0} {
      get_queue_list queues
      set qconf_test_state(queues) $queues
   }

   if {[lsearch -exact $parts "project"] >= 0} {
      set qconf_project "qconf_project"
      add_project $qconf_project
   }

   if {[lsearch -exact $parts "schedconf"] >= 0} {
      get_schedd_config qconf_test_state_sched
      set qconf_test_state(schedconf) [array get qconf_test_state_sched]
   }

   return 0
}

## @brief Undo what qconf_test_setup() prepared, and remove what the scenarios typically leave behind
#
# Always: delete all jobs, the manager qconf_user, the resource quota sets and
# the execution hosts "stuff" and "universalNOTVALIDvalue" that some scenarios
# may leave over. Then each part prepared by qconf_test_setup() is undone, the
# queues before the host groups and usersets they may refer to.
#
# @return nothing
proc qconf_test_cleanup {} {
   global qconf_test_state qconf_project queue_names

   if {![info exists qconf_test_state(parts)]} {
      return
   }
   set parts $qconf_test_state(parts)

   delete_all_jobs
   wait_for_end_of_all_jobs 60

   del_manager "qconf_user" "" "" 0

   if {[get_rqs_list rqs_names "" "" 0] == 0} {
      foreach rqs $rqs_names {
         ts_log_fine "removing resource quota set $rqs"
         del_rqs $rqs
      }
   }

   # only the queues the test added; the single check compared every new queue
   # with every original one and so could delete an original queue as well
   if {[info exists qconf_test_state(queues)]} {
      get_queue_list queues
      foreach queue $queues {
         if {[lsearch -exact $qconf_test_state(queues) $queue] < 0} {
            ts_log_fine "deleting queue $queue added by the test"
            del_queue $queue ""
         }
      }
   }

   if {[info exists qconf_test_state(hostgroups)]} {
      foreach hg [string trim [start_sge_bin qconf -shgrpl]] {
         if {[lsearch -exact $qconf_test_state(hostgroups) $hg] < 0} {
            ts_log_fine "deleting host group $hg added by the test"
            del_hostgroup $hg
         }
      }
   }

   if {[info exists qconf_test_state(usersets)]} {
      start_sge_bin "qconf" "-dul qconf_userlist"
      foreach us [string trim [start_sge_bin qconf -sul]] {
         if {[lsearch -exact $qconf_test_state(usersets) $us] < 0} {
            ts_log_fine "deleting userset $us added by the test"
            start_sge_bin qconf "-dul $us"
         }
      }
   }

   if {[lsearch -exact $parts "project"] >= 0} {
      del_project "qconf_project" "" "" 0
      unset -nocomplain qconf_project
   }

   if {[info exists qconf_test_state(schedconf)]} {
      array set sched $qconf_test_state(schedconf)
      mod_schedd_config sched
   }

   if {[info exists qconf_test_state(complex)]} {
      array set cplx $qconf_test_state(complex)
      reset_complex cplx
   }

   start_sge_bin "qconf" "-de stuff"
   start_sge_bin "qconf" "-de universalNOTVALIDvalue"

   if {[lsearch -exact $parts "queue_names"] >= 0} {
      unset -nocomplain queue_names
   }
   unset -nocomplain qconf_test_state
}

#                                                      max. column:     |
#****** qconf/qconf_secl_check() ******
#
#  NAME
#     qconf_secl_check - Display the event client list
#
#  SYNOPSIS
#     qconf_secl_check { } - Call get_event_client_list
#
#  FUNCTION
#     Check basic functionality of qconf
#
#  SEE ALSO
# sge_event_client/get_event_client_list()
#*******************************

## @brief Reject an answer that is empty or carries an error message
#
# Shared by the five show scenarios below. They used to run their switch and log
# "succeded" in both branches of an if, asserting nothing at all - a tautology of
# the kind CS-2818 found in the GDI request limit checks. What they are for is a
# smoke test of qconf's basic read path, so what they have to establish is that
# the command succeeded, that it answered, and that the answer is a list rather
# than a diagnostic.
#
# Deliberately shape based and free of cluster specifics, because this check runs
# on 9.1 and on 9.2 out of one branch. The deeper assertions live in the gcs
# checktree, per switch.
#
# @param what   the switch, for the message
# @param status the exit status the helper returned
# @param lines  the answer as a list of lines
# @param min    the fewest lines a healthy answer has
# @return 1 when the answer is usable, 0 otherwise
proc qconf_show_expect {what status lines min} {
   if {$status != 0} {
      ts_log_severe "qconf $what failed with status $status: $lines"
      return 0
   }
   if {[llength $lines] < $min} {
      ts_log_severe "qconf $what answered [llength $lines] line(s), expected at least $min: $lines"
      return 0
   }
   foreach line $lines {
      if {[string match -nocase "*error*" $line] || [string match -nocase "*denied*" $line]} {
         ts_log_severe "qconf $what answered with what looks like a diagnostic: \"$line\""
         return 0
      }
   }
   ts_log_fine "qconf $what answered [llength $lines] line(s), as expected"
   return 1
}

###
# @brief Compare two configuration values the way the product compares them
#
# An attribute that holds nothing comes back as "none" from a freshly installed
# cluster and as "NONE" once the testsuite has written it back, and the product
# treats the two as the same empty value - so a test that distinguishes them
# asserts something the product does not promise.
#
# @param a first value
# @param b second value
# @return 1 when both values mean the same thing, 0 otherwise
##
proc qconf_value_equal {a b} {
   foreach v [list a b] {
      set t [string trim [set $v]]
      if {[string toupper $t] eq "NONE"} {
         set t ""
      }
      set $v $t
   }
   return [expr {$a eq $b}]
}

###
# @brief Assert that an attribute read back from the cluster has an expected value
#
# The counterpart of a write assertion: a modify that reports success has to be
# visible in the object afterwards, and a modify that was refused has to have
# left it alone. Both are the same comparison, with a different expectation.
#
# @param what     what was run, for the report, e.g. "qconf -Mckpt"
# @param name     the object's name, for the report
# @param arr_var  name of the caller's array holding the object's configuration
# @param attr     the attribute to look at
# @param expected the value it has to have
# @return none
##
proc qconf_assert_attr_value {what name arr_var attr expected} {
   upvar $arr_var arr

   if {![info exists arr($attr)]} {
      ts_log_severe "$what: \"$name\" has no attribute \"$attr\" in its configuration"
      return
   }
   if {![qconf_value_equal $arr($attr) $expected]} {
      ts_log_severe "$what: \"$name\" has $attr \"$arr($attr)\" after the write, expected \"$expected\""
   }
}
