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

# CS-3288: the master task of a tightly integrated job starts a pe task with qrsh -inherit for
# every host name it gets, in the form it gets it: the resolved name, a short name or an alias.
# With TLS, qrsh -inherit looked for the certificate of the execd under the name as given, so
# only the resolved name worked.
#
# exit status: 0 all pe tasks ran, otherwise the position (1, 2, ...) of the first host name
#              whose pe task failed
#
# usage: cs3288_job.sh <qrsh_binary> <host_name> ...

qrsh=$1
shift

pos=0
for host in "$@"; do
   pos=`expr $pos + 1`
   echo "qrsh -inherit $host"
   $qrsh -inherit $host /bin/true
   status=$?
   echo "exit status $status"
   [ $status -eq 0 ] || exit $pos
done
exit 0
