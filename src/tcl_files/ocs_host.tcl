#___INFO__MARK_BEGIN_NEW__
###########################################################################
#
#  Copyright 2024,2026 HPC-Gridware GmbH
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

## @brief check whether a host name resolves and the host answers a ping
#
# The ping waits at most 2 seconds, so that a host that resolves but does not answer
# does not hold up the testsuite start.
#
# @param hostname name of the host to check
# @return 1 if the host resolves and answers, 0 otherwise
#
proc host_is_resolvable {hostname} {
   if {[catch {exec ping -c 1 -W 2 $hostname} result]} {
      return 0
   } else {
      return 1
   }
}

## @brief check whether the testsuite runs in an HPC-Gridware lab
#
# The lab is recognised by a host that only resolves there: the file server h021 of
# the company lab, or server-00.lab.bablick.de of the second lab. The second name is
# checked as well because the second lab does not always resolve h021, and without
# it the backup based tests pick the empty resources/backups_local. The answer is
# cached for the testsuite run, because a name that does not resolve can take the
# full resolver timeout (about 20 seconds) on every call.
#
# @return 1 if one of the lab hosts resolves and answers, 0 otherwise
#
proc is_executed_in_hpc_gridware_lab_environment {} {
   global ts_hpc_gridware_lab_cached

   if {![info exists ts_hpc_gridware_lab_cached]} {
      set ts_hpc_gridware_lab_cached 0
      foreach lab_host {"h021" "server-00.lab.bablick.de"} {
         if {[host_is_resolvable $lab_host]} {
            set ts_hpc_gridware_lab_cached 1
            break
         }
      }
   }
   return $ts_hpc_gridware_lab_cached
}
