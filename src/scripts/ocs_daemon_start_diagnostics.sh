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
#
# Collects diagnostics of a daemon that did not come up in time (CS-3440).
# Called by ts_capture_daemon_start_timeout() in tcl_files/sge_procedures.tcl,
# on the daemon's host, as root where the testsuite has root access: the
# daemons change their credentials and are not dumpable, so ptrace and the
# kernel stacks in /proc need root.
#
# Usage:
#
#    ocs_daemon_start_diagnostics.sh <daemon> <pid_file> <messages_file> <port> <product_root>
#
#    daemon         binary name of the daemon, e.g. sge_qmaster
#    pid_file       the daemon's pid file in its spool directory
#    messages_file  the daemon's messages file
#    port           the port the daemon listens on
#    product_root   SGE_ROOT, used to find the daemon in ps if the pid file
#                   names no living process
#
# Everything goes to stdout, in sections headed by "=== <name> ===". The
# script never waits long: every command runs under a time limit, and a tool
# that is missing produces a line "TOOL_MISSING: <tool>" and nothing else.
# The exit status is always 0.

DAEMON="$1"
PID_FILE="$2"
MESSAGES_FILE="$3"
PORT="$4"
PRODUCT_ROOT="$5"

PATH="$PATH:/usr/sbin:/sbin:/usr/bin:/bin"
export PATH

# gdb must not ask for or fetch debug info from the network
DEBUGINFOD_URLS=""
export DEBUGINFOD_URLS

# number of trailing lines of the messages file that are saved
MESSAGES_LINES=3000

## @brief Tell whether a command is available
#
# @param 1 the command name
# @return 0 if the command is found in PATH, 1 otherwise
have_tool()
{
   command -v "$1" >/dev/null 2>&1
}

## @brief Run a command under a time limit
#
# Uses timeout(1) where it exists; elsewhere a watchdog kills the command
# when the limit has passed. Either way the call returns after at most the
# limit plus a few seconds.
#
# @param 1 the limit in seconds
# @param 2... the command and its arguments
# @return the exit status of the command, 124 or 137 if it was killed
run_limited()
{
   rl_secs=$1
   shift
   if have_tool timeout; then
      timeout -k 5 "$rl_secs" "$@"
      return $?
   fi
   "$@" &
   rl_cmd=$!
   ( sleep "$rl_secs"; kill -9 "$rl_cmd" 2>/dev/null ) &
   rl_dog=$!
   wait "$rl_cmd"
   rl_ret=$?
   kill "$rl_dog" 2>/dev/null
   return $rl_ret
}

## @brief Print a section header
#
# @param 1 the section name
# @return 0
section()
{
   echo ""
   echo "=== $1 ==="
}

## @brief Tell whether a pid names a living process of the daemon
#
# @param 1 the pid
# @return 0 if the process lives and its command line names the daemon
is_daemon_pid()
{
   case "$1" in
      ''|*[!0-9]*) return 1 ;;
   esac
   ps -p "$1" -o args= 2>/dev/null | grep "$DAEMON" >/dev/null 2>&1
}

section "summary"
echo "daemon:        $DAEMON"
echo "host:          `uname -n`"
echo "os:            `uname -sr`"
echo "date:          `date`"
echo "user:          `id`"
echo "pid file:      $PID_FILE"
echo "messages file: $MESSAGES_FILE"
echo "port:          $PORT"

# the pid: pid file first, else ps by name below the product root
DPID=""
if [ -r "$PID_FILE" ]; then
   DPID=`head -1 "$PID_FILE" 2>/dev/null | tr -d ' \r\n'`
   if is_daemon_pid "$DPID"; then
      echo "pid:           $DPID (from pid file)"
   else
      echo "pid file names $DPID, which is not a living $DAEMON"
      DPID=""
   fi
else
   echo "pid file is missing or not readable"
fi
if [ "$DPID" = "" ]; then
   DPID=`ps -e -o pid= -o args= 2>/dev/null | grep "$PRODUCT_ROOT/bin/[^ ]*/$DAEMON" | grep -v grep | awk '{print $1}' | head -1`
   if [ "$DPID" != "" ]; then
      echo "pid:           $DPID (from ps)"
   else
      echo "pid:           none - no $DAEMON process of $PRODUCT_ROOT on this host"
   fi
fi

section "ps"
if [ "$DPID" != "" ]; then
   if [ "`uname -s`" = "Linux" ]; then
      run_limited 10 ps -o pid,ppid,user,stat,wchan:32,time,etime,cmd -p "$DPID"
      section "ps threads"
      run_limited 10 ps -L -o pid,lwp,stat,wchan:32,time,comm -p "$DPID"
   else
      run_limited 10 ps -o pid,ppid,user,stat,wchan,time,args -p "$DPID"
   fi
fi
echo "--- all $DAEMON processes of $PRODUCT_ROOT:"
ps -e -o pid= -o stat= -o args= 2>/dev/null | grep "$PRODUCT_ROOT/bin/[^ ]*/$DAEMON" | grep -v grep

section "stack"
if [ "$DPID" = "" ]; then
   echo "no process, no stack"
elif have_tool gdb; then
   echo "tool: gdb"
   run_limited 60 gdb -batch -nx -ex "set pagination off" -ex "info threads" -ex "thread apply all bt" -p "$DPID" </dev/null 2>&1
   echo "gdb exit status: $?"
elif have_tool eu-stack; then
   echo "TOOL_MISSING: gdb"
   echo "tool: eu-stack"
   run_limited 30 eu-stack -p "$DPID" 2>&1
   echo "eu-stack exit status: $?"
elif have_tool pstack; then
   echo "TOOL_MISSING: gdb"
   echo "TOOL_MISSING: eu-stack"
   echo "tool: pstack"
   run_limited 30 pstack "$DPID" 2>&1
   echo "pstack exit status: $?"
else
   echo "TOOL_MISSING: gdb"
   echo "TOOL_MISSING: eu-stack"
   echo "TOOL_MISSING: pstack"
fi

if [ "$DPID" != "" -a -d "/proc/$DPID/task" ]; then
   section "kernel stacks"
   for t in /proc/$DPID/task/*; do
      echo "--- thread `basename $t` (`cat $t/comm 2>/dev/null`) state: `grep '^State:' $t/status 2>/dev/null`"
      if [ -r "$t/stack" ]; then
         run_limited 5 cat "$t/stack" 2>&1
      else
         echo "$t/stack is not readable (needs root)"
      fi
   done
fi

section "port $PORT"
if have_tool ss; then
   echo "--- ss -ltnp sport = :$PORT"
   run_limited 10 ss -ltnp "sport = :$PORT" 2>&1
   echo "--- ss -tanp sport or dport = :$PORT"
   run_limited 10 ss -tanp "( sport = :$PORT or dport = :$PORT )" 2>&1
elif have_tool netstat; then
   echo "TOOL_MISSING: ss"
   echo "--- netstat -an | grep $PORT"
   run_limited 10 netstat -an 2>&1 | grep "[.:]$PORT[ 	]"
else
   echo "TOOL_MISSING: ss"
   echo "TOOL_MISSING: netstat"
fi

section "messages"
if [ -r "$MESSAGES_FILE" ]; then
   echo "--- last $MESSAGES_LINES lines of $MESSAGES_FILE"
   run_limited 10 tail -n $MESSAGES_LINES "$MESSAGES_FILE"
else
   echo "$MESSAGES_FILE is missing or not readable"
fi

section "end"
exit 0
