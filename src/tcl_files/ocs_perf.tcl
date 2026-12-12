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

global gperf_scenario_name
set gperf_scenario_name "default"

global gperf_threads_name
set gperf_threads_name "scheduler"

## @brief Quote one value for CSV output (RFC 4180: wrap in quotes, double any
#         embedded quote).
#
# @param value the value to quote
#
# @return the quoted field
proc perf_csv_field {value} {
   return "\"[string map {\" \"\"} $value]\""
}

## @brief Append one measured value to the cross-release result file.
#
# The gperf harness in this file answers "where did the time go" for ONE build.
# This answers the other question: "is this build faster than that one", which
# needs a scalar that survives being compared across releases.
#
# Why gperf cannot do that job: it needs libprofiler on every host and the
# binaries built with it, and an older release may satisfy neither. A number
# parsed out of the product's own PROFILE output needs nothing but the product.
#
# One row per SAMPLE, deliberately never an aggregate. The consumer can compute
# min or median itself and still see the spread - and the spread is what decides
# whether a difference between two releases is real or noise. Aggregating here
# would throw that away at the only point where it is still known.
#
# Rows carry the product version, so the files of several releases concatenate
# into one comparable table with no further work.
#
# @param check    check name, e.g. "sperf_hgroup_resolution"
# @param scenario scenario label within the check
# @param metric   what was measured, e.g. "schedd_run_s"
# @param value    the measured value
# @param sample   1-based sample number within the scenario
# @param params   free-form "key=value key=value" describing the configuration -
#                 host counts and job counts belong here, because a number is
#                 not comparable across releases without them
#
# @return the path written, or "" if it could not be written
proc perf_record_sample {check scenario metric value {sample 1} {params ""}} {
   get_current_cluster_config_array ts_config
   global CHECK_USER

   set dir "$ts_config(results_dir)/protocols/sperf"
   set file "$dir/${check}.csv"

   if {![file isdirectory $dir]} {
      file mkdir $dir
   }

   set write_header [expr {![file exists $file]}]
   if {[catch {set fh [open $file "a"]} err]} {
      ts_log_fine "perf_record_sample: cannot write $file: $err"
      return ""
   }
   if {$write_header} {
      puts $fh "version,check,scenario,metric,params,sample,value"
   }

   # the version is the whole point of the row - without it the file is a pile
   # of numbers with no releases attached
   set version [get_version_info]

   # Every text field is quoted, not just the ones that look like they need it:
   # scenario labels contain commas ("3 rules, small scope"), and an unquoted one
   # shifts every following column, turning a 7-column row into 8. A file that a
   # CSV parser misreads is worse than no file, because it still looks fine.
   #
   # Built with join rather than one long "..." string on purpose: a backslash
   # line continuation inside a quoted Tcl string collapses to a SPACE, which
   # puts that space in front of the field's opening quote. The quote is then no
   # longer at the field start, so a reader takes it literally and the column
   # comes out as { "schedd_run_s"} instead of {schedd_run_s} -- still parseable,
   # still the wrong value, and it would not compare equal across releases.
   set row {}
   foreach field [list $version $check $scenario $metric $params] {
      lappend row [perf_csv_field $field]
   }
   lappend row $sample $value

   puts $fh [join $row ","]
   close $fh

   ts_log_fine "perf_record_sample: $check/$scenario $metric\[$sample\] = $value ($params)"
   return $file
}

## @brief Set scenario name and name of threads to be profiled.
#
# This procedure sets the scenario name and the name of the threads to be profiled for the performance test.
# The scenario name is used to identify the performance test scenario, while the name of the threads is used to
# specify the category (threads/component/unit) to be profiled during the performance test.
# The procedure also updates the qmaster parameters to include the gperf_name and gperf_threads parameters,
# which are used by the performance testing framework to generate the appropriate performance reports.
#
# @param gperf_name The name of the performance test scenario. Default is "binding_with_pe_wildcard_and_reservation".
# @param gperf_threads The name of the threads to be profiled. Default is "scheduler". Note that this also
#                      needs to be available within the component that is profiled.app_path
#
proc perf_set_gperf_name {{gperf_name "default"} {gperf_threads "scheduler"}} {
   global gperf_scenario_name
   global gperf_threads_name

   # remember scenario name for later use
   set gperf_scenario_name $gperf_name
   set gperf_threads_name $gperf_threads

   # fetch current qmaster_params
   get_config cluster_config
   set qmaster_params $cluster_config(qmaster_params)

   # set or delete gperf_name and gperf_threads parameters
   if {$gperf_name != ""} {
      set qmaster_params [add_or_replace_param $qmaster_params "gperf_name" "gperf_name=$gperf_name"]
      set qmaster_params [add_or_replace_param $qmaster_params "gperf_threads" "gperf_threads=$gperf_threads"]
   } else {
      set qmaster_params [add_or_replace_param $qmaster_params "gperf_name" ""]
      set qmaster_params [add_or_replace_param $qmaster_params "gperf_threads" ""]
   }
   set cluster_config(qmaster_params) $qmaster_params
   reset_config_and_propagate cluster_config
}

## @brief Reset scenario name and name of thread/component/unit to be profiled.
proc perf_reset_gperf_name {} {
   global gperf_scenario_name
   global gperf_threads_name

   set gperf_scenario_name ""
   set gperf_threads_name ""
   perf_set_gperf_name $gperf_scenario_name
}

## @brief Get the appropriate pprof switch for the given output format.
#
# This procedure takes an output format extension (e.g., "pdf" or "txt") and returns the corresponding switch to be
# used with the pprof tool for generating performance reports in that format. If the provided format extension is not
# recognized, it logs a severe error message and returns a default switch indicating an unknown format.
#
# @param format_ext The output format extension for which to get the pprof switch (e.g., "pdf", "txt").
# @return The pprof switch corresponding to the given output format extension, or "--unknown" if the format is not recognized.
#
proc perf_get_switch_for_format {format_ext} {
   switch -- $format_ext {
      "pdf" {
         return "--pdf"
      }
      "txt" {
         return "--text"
      }
      default {
         ts_log_severe "Unknown output format $format. Cannot determine pprof switch for this format."
         return "--unknown"
      }
   }
}

# @brief Find the path of the first available application from a list of applications on a given host.
#
# This procedure takes a list of application names and an optional host name, and checks for the presence of each
# application on the specified host. If no host is provided, it defaults to checking on the master host. The procedure
# returns the path of the first application found on the host. If none of the applications are found, it logs a severe
# error message and returns an empty string.
#
# @param app_list A list of application names to check for (e.g., {"pprof-symbolize" "pprof"}).
# @param host (Optional) The host on which to check for the applications. If not provided, the master host will be used.
# @return The path of the first application found on the specified host, or an empty string if none of the applications are found.
#
proc perf_find_app {app_list {host ""}} {
   get_current_cluster_config_array ts_config

   # if no host is given then we look for the app on the master host
   if {$host == ""} {
      set host $ts_config(master_host)
   }

   # look for the app in the given order and return the path of the first one found
   foreach app $app_list {
      set app_path [get_binary_path $host $app]
      if {$app_path != $app} {
         return $app_path
      }
      set app_path ""
   }

   # if we are here, none of the apps was found
   if {$app_path == ""} {
      ts_log_severe "None of the applications in $app_list found on host $host"
   }
   return ""
}

## @brief Generate performance reports in specified formats while ignoring certain functions.
#
# This procedure generates performance reports in the specified output formats (e.g., "txt", "pdf") using the pprof
# tool. It takes into account a list of functions to ignore during report generation, which can help reduce noise in
# the reports by excluding irrelevant functions. The procedure determines the appropriate pprof binary to use,
# constructs the necessary arguments for report generation, and executes the command on the master host where the
# pprof profile files are located.
#
# @param output_formats A list of output formats for the reports (e.g., {"txt" "pdf"}).
# @param ignore_functions A list of function names to ignore in the reports (e.g., {"schedd_log" "rmon_mprintf"}).
#
proc perf_generate_reports {{output_formats {"txt" "pdf"}} {ignore_functions {"schedd_log" "rmon_mprintf" "mwrite"}}} {
   global CHECK_USER
   global gperf_scenario_name
   global gperf_threads_name
   get_current_cluster_config_array ts_config

   # find the master host. there also the pprof dumps are located and there we need to run pprof to generate the report
   set pprof_host $ts_config(master_host)
   set pprof_user $CHECK_USER

   # find pprof-symbolize or pprof binary. we prefer pprof-symbolize, but if it is not available we can also use pprof
   # which was the name some releases ago. if none of them is available, we cannot generate the report
   set app_list [list "pprof-symbolize" "pprof"]
   set pprof_path [perf_find_app $app_list $pprof_host]
   if {$pprof_path == ""} {
      return
   }

   # determine the correct qmaster binary for the master host architecture
   set ocs_arch [resolve_arch $pprof_host]
   set ocs_qmaster_path "$ts_config(product_root)/bin/${ocs_arch}/sge_qmaster"

   # pprof profile file and output directory on master host
   set pprof_profile_file "/tmp/${gperf_threads_name}-$gperf_scenario_name"
   set pprof_result_dir "$ts_config(results_dir)/protocols/sperf/${gperf_threads_name}"
   set pprof_ignore_args ""
   foreach pprof_ignore_switch $ignore_functions {
      append pprof_ignore_args " --ignore=$pprof_ignore_switch"
   }

   # ensure output directory exists
   remote_file_mkdir $pprof_host $pprof_result_dir

   # generate report for different output formats
   foreach pprof_output_format $output_formats {

      # output file
      set pprof_pdf_file "$pprof_result_dir/${gperf_scenario_name}.$pprof_output_format"


      # pprof arguments
      set pperf_switch [perf_get_switch_for_format $pprof_output_format]
      set pprof_args $pperf_switch; # output format
      append pprof_args " $pprof_ignore_args"; # avoid noise we are not interested in
      append pprof_args " $ocs_qmaster_path"
      append pprof_args " $pprof_profile_file"
      append pprof_args " >$pprof_pdf_file"; # redirection to output file
      ts_log_fine "Generating $pprof_output_format report with command: $pprof_path $pprof_args"

      # generate the report
      set output [start_remote_prog $pprof_host $pprof_user $pprof_path $pprof_args prg_exit_state 60]
   }
}

## @brief Sum the thread profiling summaries of the qmaster messages file.
#
# The qmaster threads switched on with the qmaster_params PROF_SIGNAL,
# PROF_SCHEDULER, PROF_LISTENER, PROF_WORKER, PROF_DELIVER (event master) and
# PROF_TEVENT (timer) write a summary about once a minute, one line per
# profiling level, e.g.
#
#   ...|worker|...|PROF(6): gdi            : wc =  1.230s, utime =  0.180s, stime =  0.070s, utilization =   2%
#
# Each summary covers the time since the previous one, so the summaries written
# during a phase add up to what the threads did in it, give or take the minute
# before the first one. The reader and mirror threads have no switch and never
# write a summary.
#
# @param text lines of the messages file, as read from it; lines without a
#             summary are ignored
#
# @return a dict: thread name -> profiling level -> dict with wc, utime and
#         stime in seconds, summed over all summaries of all threads of that
#         name; the level "total" is the sum of the others
proc perf_parse_prof_summary {text} {
   set result [dict create]
   foreach line [split $text "\n"] {
      set fields [split $line "|"]
      if {[llength $fields] < 6} {
         continue
      }
      set thread [string trim [lindex $fields 1]]
      set message [join [lrange $fields 5 end] "|"]
      if {![regexp {PROF\([0-9]+\):\s*(\S+)\s*:\s*wc\s*=\s*([0-9.]+)s,\s*utime\s*=\s*([0-9.]+)s,\s*stime\s*=\s*([0-9.]+)s} \
               $message match level wc utime stime]} {
         continue
      }
      foreach {key value} [list wc $wc utime $utime stime $stime] {
         set old 0.0
         if {[dict exists $result $thread $level $key]} {
            set old [dict get $result $thread $level $key]
         }
         dict set result $thread $level $key [expr {$old + $value}]
      }
   }
   return $result
}

# ===========================================================================
# Profiling a daemon with Linux perf, and the CPU of its threads from /proc
#
# The gperf harness above needs the profiler linked into the product. The
# procedures below need nothing from the product: perf is attached from
# outside, and the CPU per thread is read from /proc/<pid>/task/*/stat. Both
# work for every release, which is what a comparison across releases needs.
#
# The daemons run with the real uid root and the effective uid of the admin
# user and are therefore not dumpable: perf and /proc of another thread are
# only accessible to root. Every procedure here runs its remote part as root,
# so the calling check needs check_root_access_needs "yes".
#
# Measuring and profiling are kept apart: perf record costs CPU, and not the
# same share in every thread, so CPU times taken while perf runs are not
# comparable with times taken without it.
# ===========================================================================

global perf_thread_filters
# the thread classes the reports are made for: "all" is the whole process,
# every other entry is an OS thread name; a pool (worker, reader, listener,
# mirror) is one name for all of its threads
set perf_thread_filters {all scheduler worker timer event-master reader listener mirror \
                         qmaster_service qmaster_read qmaster_write}

global perf_report_tools
# what perf_reports() needs besides perf, per output format
set perf_report_tools(txt) {}
set perf_report_tools(pdf) {gprof2dot dot}
set perf_report_tools(svg) {stackcollapse-perf.pl flamegraph.pl}

## @brief Run a bash script on a host and return its output
#
# Complex remote commands are written to a script file instead of being passed
# through several quoting layers. The file lies in the results directory, which
# every host of the cluster sees; it is world readable, so that root can read
# it on a file system that squashes root.
#
# @param host      the host to run the script on
# @param user      the user to run it as, e.g. root or $CHECK_USER
# @param name      a name for the script file
# @param body      the bash script, without the #! line
# @param arguments the arguments of the script
# @param timeout   seconds the script may run
# @param exit_var  name of a variable in the caller that receives the exit status
#
# @return the output of the script
proc perf_remote_script {host user name body {arguments ""} {timeout 60} {exit_var ""}} {
   global CHECK_USER
   if {$exit_var != ""} {
      upvar $exit_var exit_state
   }

   set file [get_tmp_file_name "" "perf_$name" "sh"]
   set fh [open $file "w"]
   puts $fh "#!/bin/bash"
   puts $fh $body
   close $fh
   file attributes $file -permissions 0755
   wait_for_remote_file $host $CHECK_USER $file

   set output [start_remote_prog $host $user "/bin/bash" "$file $arguments" prg_exit_state $timeout]
   set exit_state $prg_exit_state
   return $output
}

## @brief Describe the build under test
#
# The source revision comes from the source tree, the build type, LTO and the
# statistics of the list library from the CMake cache of the testsuite build of
# the master host's architecture. A value that cannot be determined is "unknown".
#
# @return "src=<revision>[+dirty] build=<type> lto=<on|off> stats=<on|off>"
proc perf_build_identity {} {
   global CHECK_USER
   get_current_cluster_config_array ts_config

   set src "unknown"
   set source_root [file dirname $ts_config(source_dir)]
   if {![catch {exec git -C $source_root rev-parse --short HEAD} revision]} {
      set src [string trim $revision]
      if {![catch {exec git -C $source_root status --porcelain --untracked-files=no} changes] &&
          [string trim $changes] != ""} {
         append src "+dirty"
      }
   }

   set build "unknown"
   set lto "unknown"
   set stats "unknown"
   set arch [resolve_arch $ts_config(master_host)]
   set compile_host [compile_search_compile_host $arch]
   if {$compile_host != "none" && $compile_host != ""} {
      set cache "[compile_source_cmake_get_build_dir $compile_host]/CMakeCache.txt"
      # 9.1 has no statistics switch; 9.2 named it ENABLE_CULL_STATS until CS-3197 renamed it ENABLE_TOM_STATS
      set output [start_remote_prog $compile_host $CHECK_USER "grep" \
                     "-E '^(CMAKE_BUILD_TYPE|ENABLE_LTO|ENABLE_CULL_STATS|ENABLE_TOM_STATS):' $cache" prg_exit_state 60 0 "" "" 1 0 0 0]
      foreach line [split $output "\n"] {
         if {[regexp {^([A-Z_]+):[A-Z]+=(.*)$} [string trim $line] match key value]} {
            switch -- $key {
               CMAKE_BUILD_TYPE  { set build $value }
               ENABLE_LTO        { set lto [expr {[string is true -strict $value] ? "on" : "off"}] }
               ENABLE_CULL_STATS - ENABLE_TOM_STATS { set stats [expr {[string is true -strict $value] ? "on" : "off"}] }
            }
         }
      }
      # LTO is only applied to Release builds
      if {$build != "Release" && $lto == "on"} {
         set lto "off"
      }
      # a cache from before the option existed
      if {$stats == "unknown" && $build != "unknown"} {
         set stats "off"
      }
   }

   return "src=$src build=$build lto=$lto stats=$stats"
}

## @brief Describe the machine a measurement ran on
#
# Numbers from two hosts, two CPU models or two frequency governors are not
# comparable. This goes into the params of every CSV row next to the build
# identity, so that a comparison can tell. Blanks and commas in a value become "_", the
# params are "key=value" pairs separated by blanks.
#
# @param host the host, usually the master host
#
# @return "host=<host> cpu=<model> cpus=<n> governor=<governor> kernel=<release>",
#         a value that cannot be read is "unknown"
proc perf_environment {host} {
   global CHECK_USER

   set body {
      model=$(awk -F': *' '/^model name/ {print $2; exit}' /proc/cpuinfo 2>/dev/null)
      gov=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null)
      echo "RESULT cpu ${model:-unknown}"
      echo "RESULT cpus $(getconf _NPROCESSORS_ONLN 2>/dev/null || echo unknown)"
      echo "RESULT governor ${gov:-unknown}"
      echo "RESULT kernel $(uname -r)"
   }
   set output [perf_remote_script $host $CHECK_USER "environment" $body "" 60]
   array set env {cpu unknown cpus unknown governor unknown kernel unknown}
   foreach line [split $output "\n"] {
      if {[regexp {^RESULT (\S+) (.*)$} [string trim $line] match key value]} {
         set env($key) [string map {" " "_" "," "_"} [string trim $value]]
      }
   }
   return "host=$host cpu=$env(cpu) cpus=$env(cpus) governor=$env(governor) kernel=$env(kernel)"
}

## @brief Take a snapshot of the CPU time of a daemon per thread class, its memory and the host's steal time
#
# Thread classes are the OS thread names without a trailing number. The main
# thread is "main"; threads that still carry the process name, such as those of
# the communication library, are "unnamed". Before 9.1.9 no thread has a name
# of its own and everything is booked on "unnamed".
#
# @param host         the host the daemon runs on
# @param pid          the process id of the daemon
# @param snapshot_var name of an array in the caller that receives
#                     cpu,<class> (seconds), thread,<class>,<tid> (seconds),
#                     vmhwm and vmrss (kB) and steal (seconds of the whole host)
#
# @return 1 on success, 0 if the daemon could not be read
proc perf_daemon_snapshot {host pid snapshot_var} {
   upvar $snapshot_var snapshot

   unset -nocomplain snapshot
   if {$pid == "" || ![string is integer -strict $pid] || $pid <= 0} {
      ts_log_severe "no valid process id \"$pid\" - nothing can be measured"
      return 0
   }
   set script "getconf CLK_TCK; cat /proc/$pid/comm; grep -E '^(VmHWM|VmRSS):' /proc/$pid/status;\
               grep '^cpu ' /proc/stat; cat /proc/$pid/task/*/stat"
   set output [start_remote_prog $host "root" "sh" "-c \"$script\""]
   if {$prg_exit_state != 0} {
      ts_log_severe "cannot read /proc/$pid on $host: $output"
      return 0
   }

   set lines [split [string trim $output] "\n"]
   set hz [string trim [lindex $lines 0]]
   set process [string trim [lindex $lines 1]]
   if {![string is integer -strict $hz] || $hz <= 0} {
      ts_log_severe "cannot read the clock tick of $host: $output"
      return 0
   }
   foreach line [lrange $lines 2 end] {
      set line [string trim $line]
      if {[regexp {^(VmHWM|VmRSS):\s+([0-9]+)} $line match key kb]} {
         set snapshot([string tolower $key]) $kb
         continue
      }
      # "cpu user nice system idle iowait irq softirq steal ..."
      if {[regexp {^cpu\s+(.*)$} $line match counters]} {
         set steal [lindex $counters 7]
         if {[string is integer -strict $steal]} {
            set snapshot(steal) [expr {double($steal) / $hz}]
         }
         continue
      }
      # "<tid> (<comm>) <state> ... utime stime ..." - the name may contain blanks
      if {![regexp {^([0-9]+) \((.*)\) (.*)$} $line match tid comm rest]} {
         continue
      }
      set fields [split $rest " "]
      set seconds [expr {double([lindex $fields 11] + [lindex $fields 12]) / $hz}]
      if {$tid == $pid} {
         set class "main"
      } elseif {$comm == $process} {
         set class "unnamed"
      } else {
         set class [string trimright $comm "0123456789"]
      }
      if {![info exists snapshot(cpu,$class)]} {
         set snapshot(cpu,$class) 0.0
      }
      set snapshot(cpu,$class) [expr {$snapshot(cpu,$class) + $seconds}]
      set snapshot(thread,$class,$tid) $seconds
   }
   return 1
}

## @brief Reset the peak resident size of a daemon
#
# VmHWM is the peak over the life of the process. Writing 5 to clear_refs
# resets it to the current resident size (Linux 4.0 and later).
#
# @param host the host the daemon runs on
# @param pid  the process id of the daemon
#
# @return 1 if it was reset, 0 if not (the reason is logged)
proc perf_reset_peak_memory {host pid} {
   set output [start_remote_prog $host "root" "sh" "-c \"echo 5 > /proc/$pid/clear_refs\""]
   if {$prg_exit_state != 0} {
      ts_log_fine "cannot reset the peak resident size of process $pid on $host, VmHWM covers its whole life: $output"
      return 0
   }
   return 1
}

## @brief Record the CPU time per thread class between two snapshots
#
# Writes one row per class, "<phase>_cpu_s_<class>", and the sum,
# "<phase>_cpu_s_total". With extended set it also writes one row per thread,
# "<phase>_cpu_s_<class>#<n>" with the threads of a class numbered in the order
# of their thread ids, and the steal time of the host, "<phase>_steal_s". A
# thread that was not there in the first snapshot counts from 0; one that
# ended before the second is missing.
#
# @param check      the check name, the CSV file name
# @param scenario   the scenario label
# @param phase      name of the phase, part of the metric name
# @param before_var name of the snapshot array taken before
# @param after_var  name of the snapshot array taken after
# @param params     the params of the rows
# @param extended   1 to add the rows per thread and the steal time
#
# @return the total CPU seconds of the phase
proc perf_record_cpu_delta {check scenario phase before_var after_var params {extended 0}} {
   upvar $before_var before
   upvar $after_var after

   set total 0.0
   foreach key [lsort [array names after "cpu,*"]] {
      set class [string range $key 4 end]
      set start 0.0
      if {[info exists before($key)]} {
         set start $before($key)
      }
      set seconds [format "%.2f" [expr {$after($key) - $start}]]
      set total [expr {$total + $seconds}]
      perf_record_sample $check $scenario "${phase}_cpu_s_$class" $seconds 1 $params
      if {$extended} {
         set tids {}
         foreach tkey [array names after "thread,$class,*"] {
            lappend tids [lindex [split $tkey ","] 2]
         }
         set n 0
         foreach tid [lsort -integer $tids] {
            incr n
            set start 0.0
            if {[info exists before(thread,$class,$tid)]} {
               set start $before(thread,$class,$tid)
            }
            set seconds [format "%.2f" [expr {$after(thread,$class,$tid) - $start}]]
            perf_record_sample $check $scenario "${phase}_cpu_s_$class#$n" $seconds 1 $params
         }
      }
   }
   set total [format "%.2f" $total]
   perf_record_sample $check $scenario "${phase}_cpu_s_total" $total 1 $params
   if {$extended && [info exists before(steal)] && [info exists after(steal)]} {
      perf_record_sample $check $scenario "${phase}_steal_s" \
         [format "%.2f" [expr {$after(steal) - $before(steal)}]] 1 $params
   }
   ts_log_fine "$check $scenario $phase: CPU $total s"
   return $total
}

## @brief The thread ids of the threads of one class
#
# @param host the host the daemon runs on
# @param pid  the process id of the daemon
# @param name the thread class, the start of the OS thread name, e.g. scheduler or worker
#
# @return the thread ids joined with ",", "" if no thread name starts with the name
proc perf_thread_tids {host pid name} {
   set output [start_remote_prog $host "root" "sh" "-c \"grep -l '^$name' /proc/$pid/task/*/comm\""]
   set tids {}
   foreach {match tid} [regexp -all -inline {/task/([0-9]+)/comm} $output] {
      lappend tids $tid
   }
   return [join $tids ","]
}

## @brief The thread classes of a list that a daemon does not have
#
# perf attached to a process sees the threads that exist then and those
# created later, but a class a release does not have at all simply stays
# empty. A check that relies on a class asks here first.
#
# @param host  the host the daemon runs on
# @param pid   the process id of the daemon
# @param names the thread classes, the starts of OS thread names; "all" is ignored
#
# @return the names without a thread, an empty list if all exist
proc perf_missing_threads {host pid names} {
   set output [start_remote_prog $host "root" "sh" "-c \"cat /proc/$pid/task/*/comm\""]
   set comms [split [string trim $output] "\n"]
   set missing {}
   foreach name $names {
      if {$name == "all"} {
         continue
      }
      set found 0
      foreach comm $comms {
         if {[string first $name [string trim $comm]] == 0} {
            set found 1
            break
         }
      }
      if {!$found} {
         lappend missing $name
      }
   }
   return $missing
}

## @brief Check that perf and the report tools are usable on a host
#
# A check that cannot profile without them reports a configuration error
# instead of failing: the host lacks a tool, the product is not at fault.
#
# @param host    the host, usually the master host
# @param formats the report formats that will be made, see perf_reports()
# @param report  1 to report a missing tool with ts_log_config, which is only
#                right in a setup function that then returns 99; 0 to only log it
#
# @return 1 if everything is there, 0 if not
proc perf_events_available {host {formats {txt}} {report 1}} {
   global perf_report_tools

   set tools {perf}
   foreach format $formats {
      if {[info exists perf_report_tools($format)]} {
         lappend tools {*}$perf_report_tools($format)
      }
   }
   set body {
      for t in "$@"; do command -v "$t" >/dev/null 2>&1 || echo "MISSING $t"; done
      # perf has to be able to record at all, as root
      if command -v perf >/dev/null 2>&1; then
         perf record -q -o /dev/null -- true >/dev/null 2>&1 || echo "MISSING perf-record"
      fi
      exit 0
   }
   set output [perf_remote_script $host "root" "events_available" $body [join [lsort -unique $tools] " "] 120 exit_state]
   if {$exit_state != 0} {
      set message "cannot run a script as root on $host, perf needs root: $output"
   } else {
      set missing {}
      foreach {match tool} [regexp -all -inline {MISSING (\S+)} $output] {
         lappend missing $tool
      }
      if {[llength $missing] == 0} {
         return 1
      }
      set message "perf profiling is not possible on $host, missing: [join $missing ", "]"
   }
   if {$report} {
      ts_log_config $message
   } else {
      ts_log_fine $message
   }
   return 0
}

## @brief The file perf writes its data to, on a local file system of the host
#
# perf.data does not belong on NFS: it is written at the sampling rate and
# read back several times for the reports.
#
# @param name a name for the recording, unique within the check
#
# @return the path, below /var/tmp
proc perf_data_file {name} {
   global CHECK_USER
   return "/var/tmp/ts_perf_${CHECK_USER}/$name.data"
}

## @brief Attach perf record to a process
#
# perf runs detached until perf_record_stop(). Its pid is kept in <data>.pid.
#
# @param host    the host the process runs on
# @param pid     the process id
# @param data    the perf data file, see perf_data_file()
# @param options the options of perf record; call graphs with frame pointers
#                are enough for a Debug build, a Release build needs frame
#                pointers compiled in or dwarf
#
# @return 1 if perf was started, 0 if not (the reason is logged)
proc perf_record_start {host pid data {options "-F 999 --call-graph fp"}} {
   set body {
      pid=$1; data=$2; shift 2
      command -v perf >/dev/null || exit 3
      mkdir -p "$(dirname "$data")" || exit 4
      rm -f -- "${data:?}" "${data:?}.pid"
      nohup perf record -q "$@" -p "$pid" -o "$data" > "$data.log" 2>&1 < /dev/null &
      echo $! > "$data.pid"
      sleep 1
      if ! kill -0 "$(cat "$data.pid")" 2>/dev/null; then
         cat "$data.log"; rm -f -- "${data:?}.pid"; exit 5
      fi
      exit 0
   }
   set output [perf_remote_script $host "root" "record_start" $body "$pid $data $options" 60 exit_state]
   switch -- $exit_state {
      0 {
         return 1
      }
      3 {
         ts_log_fine "perf is not installed on $host, no profile"
      }
      default {
         ts_log_fine "perf could not be started on $host (exit $exit_state): $output"
      }
   }
   return 0
}

## @brief Stop perf record and wait until it has written its data
#
# perf writes the data file after SIGINT, which takes longer the more samples
# it has. Waiting for its pid to go away, instead of a fixed time, makes the
# data complete without wasting time on small recordings. The limit grows with
# the size of the data file: 30 s plus 1 s per 20 MB.
#
# @param host the host perf runs on
# @param data the perf data file given to perf_record_start()
#
# @return 1 if perf ended and the data is complete, 0 if not (the reason is logged)
proc perf_record_stop {host data} {
   set body {
      data=$1
      [ -f "$data.pid" ] || { echo "no $data.pid"; exit 3; }
      p=$(cat "$data.pid")
      kill -INT "$p" 2>/dev/null
      mb=$(( $(stat -c %s "$data" 2>/dev/null || echo 0) / 1048576 ))
      limit=$(( (30 + mb / 20) * 5 ))
      i=0
      while kill -0 "$p" 2>/dev/null; do
         i=$((i + 1))
         if [ $i -gt $limit ]; then
            kill -KILL "$p" 2>/dev/null; rm -f -- "${data:?}.pid"
            echo "perf $p did not end within $((limit / 5)) s"; exit 4
         fi
         sleep 0.2
      done
      rm -f -- "${data:?}.pid"
      echo "RESULT seconds $((i / 5))"
      exit 0
   }
   set output [perf_remote_script $host "root" "record_stop" $body $data 600 exit_state]
   if {$exit_state != 0} {
      ts_log_severe "perf record could not be stopped cleanly on $host: $output"
      return 0
   }
   if {[regexp {RESULT seconds (\d+)} $output match seconds]} {
      ts_log_fine "perf record on $host ended after $seconds s"
   }
   return 1
}

## @brief Remove a perf data file and what perf_record_start() left next to it
#
# @param host the host the data is on
# @param data the perf data file
#
# @return nothing
proc perf_data_remove {host data} {
   start_remote_prog $host "root" "rm" "-f -- $data $data.log $data.pid"
}

## @brief Attach perf to a restarted process
#
# perf record follows a pid; when the daemon is restarted (to load a spool
# that was written while it was down, for example) the recording ends with the
# old process. This stops the old recording, waits until the new process has
# the expected thread classes and attaches a new recording to it.
#
# @param host     the host the process runs on
# @param old_data the data file of the old recording, "" if there was none
# @param pid      the process id of the new process
# @param data     the data file for the new recording
# @param expected thread classes the new process must have before perf is
#                 attached, empty for none
# @param options  the options of perf record
#
# @return 1 if the new recording runs, 0 if not (the reason is logged)
proc perf_record_reattach {host old_data pid data {expected ""} {options "-F 999 --call-graph fp"}} {
   if {$old_data != ""} {
      perf_record_stop $host $old_data
   }
   set missing $expected
   for {set i 0} {$i < 60} {incr i} {
      set missing [perf_missing_threads $host $pid $expected]
      if {[llength $missing] == 0} {
         break
      }
      after 500
   }
   if {[llength $missing] > 0} {
      ts_log_severe "process $pid on $host has no thread named [join $missing ", "] - perf not attached"
      return 0
   }
   return [perf_record_start $host $pid $data $options]
}

## @brief Make the reports of a perf recording, one per thread filter
#
# Per filter, depending on the formats:
#   txt  perf report, flat, sorted by thread name and symbol;
#   pdf  call graph, perf script | gprof2dot | dot;
#   svg  flame graph, perf script | stackcollapse-perf.pl | flamegraph.pl.
# A filter without samples gets no report. The reports are made on the host,
# where the data is, and copied to
# $ts_config(results_dir)/protocols/sperf/<check>/<scenario>/<filter>.<format>.
# The data file is removed afterwards.
#
# @param host     the host the data is on
# @param data     the perf data file
# @param check    the check name
# @param scenario the scenario label, a directory name
# @param filters  the thread filters, see perf_thread_filters; empty for all of them
# @param formats  the report formats: txt, pdf, svg
#
# @return the list of report files written, empty on failure
proc perf_reports {host data check scenario {filters ""} {formats {txt pdf svg}}} {
   global perf_thread_filters CHECK_USER
   get_current_cluster_config_array ts_config

   if {$filters == ""} {
      set filters $perf_thread_filters
   }
   set scenario_dir [string map {" " "_" "/" "_"} $scenario]
   set dest "$ts_config(results_dir)/protocols/sperf/$check/$scenario_dir"

   # made as root next to the data and made readable, then copied by the admin
   # user - root cannot write into a results directory on NFS
   set body {
      data=$1; title=$2; formats=$3; shift 3
      out="${data:?}.reports"
      rm -rf -- "${out:?}"; mkdir -p "$out" || exit 3
      for f in "$@"; do
         if [ "$f" = all ]; then comms=""; else comms="--comms=$f"; fi
         script="${out:?}/${f:?}.script"
         perf script -i "$data" $comms 2>/dev/null > "$script"
         if [ ! -s "$script" ]; then rm -f -- "$script"; continue; fi
         case ",$formats," in *,txt,*)
            perf report -i "$data" --stdio --no-children --sort comm,sym $comms > "$out/$f.txt" 2>/dev/null ;;
         esac
         case ",$formats," in *,pdf,*)
            gprof2dot -f perf < "$script" 2>/dev/null | dot -Tpdf -o "$out/$f.pdf" 2>/dev/null ;;
         esac
         case ",$formats," in *,svg,*)
            stackcollapse-perf.pl < "$script" 2>/dev/null \
               | flamegraph.pl --title "$title $f" > "$out/$f.svg" 2>/dev/null ;;
         esac
         rm -f -- "$script"
         echo "FILTER $f"
      done
      chmod -R a+rX "$out"
      exit 0
   }
   set output [perf_remote_script $host "root" "reports" $body \
                  "$data '$check $scenario' [join $formats ,] [join $filters " "]" 1800 exit_state]
   if {$exit_state != 0} {
      ts_log_severe "perf reports could not be made on $host: $output"
      start_remote_prog $host "root" "rm" "-rf -- $data.reports"
      return {}
   }

   set copy [start_remote_prog $host $CHECK_USER "sh" "-c \"mkdir -p $dest && cp $data.reports/* $dest/\"" prg_exit_state 300]
   set copied $prg_exit_state
   start_remote_prog $host "root" "rm" "-rf -- $data.reports $data $data.log"
   if {$copied != 0} {
      ts_log_severe "perf reports could not be copied to $dest: $copy"
      return {}
   }

   set files {}
   foreach {match filter} [regexp -all -inline {FILTER (\S+)} $output] {
      foreach format $formats {
         lappend files "$dest/$filter.$format"
      }
   }
   ts_log_fine "perf reports of $check/$scenario in $dest: [llength $files] file(s)"
   return $files
}

# ===========================================================================
# Statistics of repeated measurements
#
# Pure Tcl, without testsuite procedures, so that a comparison script running
# outside the testsuite (qmaster_perf_compare.tcl) can use them too.
# ===========================================================================

## @brief A quantile of a sorted list, by linear interpolation between the closest ranks
#
# @param sorted the values, sorted ascending, at least one
# @param q      the quantile, 0.0 to 1.0
#
# @return the quantile
proc perf_quantile {sorted q} {
   set n [llength $sorted]
   if {$n == 1} {
      return [lindex $sorted 0]
   }
   set h [expr {($n - 1) * double($q)}]
   set lo [expr {int(floor($h))}]
   set hi [expr {min($lo + 1, $n - 1)}]
   set a [lindex $sorted $lo]
   set b [lindex $sorted $hi]
   return [expr {$a + ($h - $lo) * ($b - $a)}]
}

## @brief The summary statistics of repeated measurements
#
# The median and the interquartile range rather than mean and standard
# deviation: a single disturbed run moves the mean, not the median. The
# coefficient of variation is there to compare with the noise threshold of a
# check.
#
# @param values the measured values, at least one
#
# @return a dict with n, median, min, max, q1, q3, iqr, mean and cv (the
#         standard deviation in percent of the mean, 0 for a single value)
proc perf_stats {values} {
   set sorted [lsort -real $values]
   set n [llength $sorted]
   if {$n == 0} {
      error "perf_stats: no values"
   }
   set sum 0.0
   foreach v $sorted {
      set sum [expr {$sum + $v}]
   }
   set mean [expr {$sum / $n}]
   set cv 0.0
   if {$n > 1 && $mean != 0} {
      set ss 0.0
      foreach v $sorted {
         set ss [expr {$ss + ($v - $mean) * ($v - $mean)}]
      }
      set cv [expr {100.0 * sqrt($ss / ($n - 1)) / abs($mean)}]
   }
   set q1 [perf_quantile $sorted 0.25]
   set q3 [perf_quantile $sorted 0.75]
   return [dict create n $n median [perf_quantile $sorted 0.5] min [lindex $sorted 0] \
              max [lindex $sorted end] q1 $q1 q3 $q3 iqr [expr {$q3 - $q1}] mean $mean cv $cv]
}

## @brief Bootstrap confidence interval of the ratio of two medians
#
# Answers "is build B faster than build A, or is the difference noise": the
# samples of both builds are resampled with replacement, the ratio of the
# medians median(B)/median(A) is computed each time, and the interval holds the
# central part of these ratios. An interval that contains 1.0 means the data
# cannot tell the builds apart. A practical threshold (e.g. 10 %) is still
# needed on top: a real difference can be too small to matter.
#
# The random numbers come from an own linear congruential generator with a
# fixed seed, so that the same samples always give the same interval and the
# generator of the interpreter is left alone.
#
# @param a          the samples of the first build, at least one
# @param b          the samples of the second build, at least one
# @param iterations the number of resamplings
# @param confidence the confidence level, e.g. 0.95
# @param seed       the seed of the generator
#
# @return a dict with ratio (of the medians of the samples), lo and hi
proc perf_bootstrap_median_ratio {a b {iterations 2000} {confidence 0.95} {seed 1}} {
   if {[llength $a] == 0 || [llength $b] == 0} {
      error "perf_bootstrap_median_ratio: no samples"
   }
   set ma [dict get [perf_stats $a] median]
   if {$ma == 0} {
      error "perf_bootstrap_median_ratio: the median of the first build is 0"
   }
   set ratio [expr {double([dict get [perf_stats $b] median]) / $ma}]

   set x [expr {$seed % 2147483648}]
   set ratios {}
   for {set i 0} {$i < $iterations} {incr i} {
      foreach src [list $a $b] which {a b} {
         set n [llength $src]
         set sample {}
         for {set k 0} {$k < $n} {incr k} {
            set x [expr {(1103515245 * $x + 12345) % 2147483648}]
            # the high bits of an LCG are the better ones
            lappend sample [lindex $src [expr {($x >> 16) % $n}]]
         }
         set med($which) [perf_quantile [lsort -real $sample] 0.5]
      }
      if {$med(a) != 0} {
         lappend ratios [expr {double($med(b)) / $med(a)}]
      }
   }
   set ratios [lsort -real $ratios]
   set tail [expr {(1.0 - $confidence) / 2.0}]
   return [dict create ratio $ratio lo [perf_quantile $ratios $tail] hi [perf_quantile $ratios [expr {1.0 - $tail}]]]
}
