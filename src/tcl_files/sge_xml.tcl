# expect script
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

# sge_xml.tcl
#
# Helpers for validating the XML output of the clients (qstat -xml, qhost -xml, qquota -xml,
# qrstat -xml) against the XML schemas shipped in $SGE_ROOT/util/resources/schemas.
#
# Validation uses xmllint from libxml2. tDOM, which the testsuite uses for parsing XML, cannot
# do it: its tdom::schema has a schema language of its own and does not read XSD files.
#
# The validation runs on the host the testsuite runs on by default, so only that host needs
# xmllint, not the cluster hosts. A check calls ts_xml_xmllint_available in its setup and, if
# xmllint is missing, does ts_log_config followed by return 99.

## @brief is xmllint available on a host?
#
# @param[in] host - host to check; defaults to the host the testsuite runs on
# @return 1 if xmllint can be executed on the host, 0 otherwise
#
proc ts_xml_xmllint_available {{host ""}} {
   global CHECK_USER prg_exit_state

   if {$host == ""} {
      set host [gethostname]
   }
   start_remote_prog $host $CHECK_USER "xmllint" "--version" prg_exit_state 30 0 "" "" 0 0 0 0
   return [expr {$prg_exit_state == 0}]
}

## @brief write an XML document to a tmp file on a host
#
# @param[in] host - host the file must be readable on (by xmllint)
# @param[in] text - the XML document text
# @return the path of the written tmp file
#
proc ts_xml_write_tmpfile {host text} {
   global CHECK_USER

   set i 1
   foreach line [split $text "\n"] {
      set data($i) $line
      incr i
   }
   set data(0) [expr {$i - 1}]

   set tmpfile [get_tmp_file_name $host "xml" "xml" 1]
   if {$host == [gethostname]} {
      save_file $tmpfile data
   } else {
      write_remote_file $host $CHECK_USER $tmpfile data
   }
   return $tmpfile
}

## @brief validate an XML document against a schema shipped with the product
#
# Without a schema only checks that the document is well-formed. A document that is not
# well-formed fails validation as well. The function does not log errors: the caller decides
# how to report them.
#
# @param[in]  xml_text  - the XML document text
# @param[in]  schema    - the schema relative to $SGE_ROOT/util/resources/schemas, e.g.
#                         "qstat/detailed_job_info.xsd"; "" checks only that the document is
#                         well-formed
# @param[out] error_var - optional name of a variable that receives the xmllint messages
# @param[in]  host      - host to run xmllint on; defaults to the host the testsuite runs on
# @return 1 if the document is valid, 0 otherwise
#
proc ts_xml_validate {xml_text schema {error_var ""} {host ""}} {
   global CHECK_USER prg_exit_state
   get_current_cluster_config_array ts_config

   if {$error_var != ""} {
      upvar $error_var error_text
   }
   set error_text ""

   if {$host == ""} {
      set host [gethostname]
   }

   set tmpfile [ts_xml_write_tmpfile $host $xml_text]
   set args "--noout"
   if {$schema != ""} {
      append args " --schema $ts_config(product_root)/util/resources/schemas/$schema"
   }
   append args " $tmpfile"
   set output [start_remote_prog $host $CHECK_USER "xmllint" $args prg_exit_state 60 0 "" "" \
                  0 0 0 0]
   if {$prg_exit_state == 0} {
      return 1
   }
   set error_text [string trim $output]
   return 0
}
