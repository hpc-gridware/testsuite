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

# Job script of the check issue_1157.
#
# Starts a pe task on the slave host. Then the first run ends with exit 99 (mode rerun), or waits
# for the migrate command of the checkpointing environment (mode migrate). The second run ends at
# once. A marker file on the master host tells the runs apart: exit 99 does not set RESTARTED.

mode=$1
marker=/tmp/issue_1157.$JOB_ID
migrate_file=/tmp/issue_1157.$JOB_ID.migrate

slave=`awk 'NR == 2 {print $1}' $PE_HOSTFILE`
$SGE_ROOT/bin/$ARC/qrsh -inherit $slave /bin/sleep 1
echo "qrsh -inherit $slave exited with $?"

if [ -f $marker ]; then
   echo "second run" >> $marker
   rm -f $migrate_file
   exit 0
fi
echo "first run" > $marker

if [ "$mode" = "rerun" ]; then
   exit 99
fi

# the migrate command creates the file when the job is suspended with qmod -s
i=0
while [ ! -f $migrate_file ] && [ $i -lt 600 ]; do
   sleep 1
   i=`expr $i + 1`
done
exit 0
