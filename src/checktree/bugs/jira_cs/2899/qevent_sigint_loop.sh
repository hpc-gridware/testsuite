#!/bin/sh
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

# Start "qevent -ts" and stop it with SIGINT once it is registered, a number of times, and report the event
# clients it left behind (CS-3158). The SIGINT comes after a varying delay of 0 to 1.5 s after the registration.
#
# usage: qevent_sigint_loop.sh <settings.sh> <qevent binary> <cycles>
#
# Output: one line "LEFT <cycle> <ids>" per cycle that left an event client behind, one line "UNREGISTERED <cycle>"
# per qevent that did not register within 10 s, one line "KILLED <cycle>" per qevent that did not end within 10 s
# after SIGINT, at the end "RESULT cycles=<n> registered=<r> leftover=<l>".

. "$1"
qevent=$2
cycles=$3

# the ids of the registered event clients named qevent, sorted, one line
qevent_ids() {
   qconf -secl 2>/dev/null | awk '$2 == "qevent" { print $1 }' | sort -n | tr '\n' ' '
}

# the words of $2 that are not in $1
new_ids() {
   for id in $2; do
      case " $1 " in
         *" $id "*) ;;
         *) printf '%s ' "$id" ;;
      esac
   done
}

registered=0
leftover=0
cycle=1
while [ $cycle -le $cycles ]; do
   before=$(qevent_ids)
   "$qevent" -ts >/dev/null 2>&1 &
   pid=$!

   new=""
   tries=0
   while [ -z "$new" ] && [ $tries -lt 100 ]; do
      new=$(new_ids "$before" "$(qevent_ids)")
      [ -z "$new" ] && sleep 0.1
      tries=$((tries + 1))
   done
   if [ -n "$new" ]; then
      registered=$((registered + 1))
   else
      echo "UNREGISTERED $cycle"
   fi

   # 0 to 1.5 s, in steps of 0.1 s
   sleep "$(( (cycle * 7) % 16 / 10 )).$(( (cycle * 7) % 16 % 10 ))"
   kill -INT $pid 2>/dev/null

   # qevent ends at once after SIGINT; do not leave one running
   tries=0
   while kill -0 $pid 2>/dev/null && [ $tries -lt 100 ]; do
      sleep 0.1
      tries=$((tries + 1))
   done
   if kill -0 $pid 2>/dev/null; then
      echo "KILLED $cycle"
      kill -KILL $pid 2>/dev/null
   fi
   wait $pid 2>/dev/null

   # qmaster removes the event client when it handles the exit message, give it a moment
   left=""
   tries=0
   while [ $tries -lt 20 ]; do
      left=$(new_ids "$before" "$(qevent_ids)")
      [ -z "$left" ] && break
      sleep 0.5
      tries=$((tries + 1))
   done
   if [ -n "$left" ]; then
      leftover=$((leftover + 1))
      echo "LEFT $cycle $left"
   fi
   cycle=$((cycle + 1))
done

echo "RESULT cycles=$cycles registered=$registered leftover=$leftover"
