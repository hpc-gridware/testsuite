#!/bin/sh
#___INFO__MARK_BEGIN_NEW__
###########################################################################
#
#  Copyright 2025 HPC-Gridware GmbH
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

if [ $# -lt 1 ]; then
   echo "Usage: $0 <path to task.sh> [<job-args>]"
   exit 1
fi

TASK_SCRIPT=$1
shift

# path to the MPI implementation
if [ -z "$MPIR_HOME" ]; then
    echo "MPIR_HOME is not set"
    exit 1
fi
echo "MPIR_HOME=$MPIR_HOME"

PATH=$MPIR_HOME/bin:$PATH
export PATH
echo "PATH=$PATH"

LD_LIBRARY_PATH="$MPIR_HOME/lib:$LD_LIBRARY_PATH"
export LD_LIBRARY_PATH

# Intel MPI does not ship libfabric since 2021.19, it is a separate component of the oneAPI
# installation, next to the MPI installation
if [ -f "$MPIR_HOME/env/vars.sh" ] && [ ! -d "$MPIR_HOME/opt/mpi/libfabric" ]; then
   LIBFABRIC_ROOT=`readlink -f "$MPIR_HOME"`/../../libfabric/latest
   if [ -d "$LIBFABRIC_ROOT/lib" ]; then
      LIBFABRIC_ROOT=`readlink -f "$LIBFABRIC_ROOT"`
      LD_LIBRARY_PATH="$LIBFABRIC_ROOT/lib:$LD_LIBRARY_PATH"
      FI_PROVIDER_PATH="$LIBFABRIC_ROOT/lib/libfabric"
      export FI_PROVIDER_PATH
      echo "FI_PROVIDER_PATH=$FI_PROVIDER_PATH"
   fi
fi
echo "LD_LIBRARY_PATH=$LD_LIBRARY_PATH"

echo "Job $JOB_ID"

taskset="not available"
type taskset >/dev/null 2>&1
if [ $? -eq 0 ]; then
   taskset=`taskset -pc $$`
fi
echo "taskset output: $taskset"

echo "Starting in $PWD: mpirun $TASK_SCRIPT $@"

MPIRUN_OPTIONS=""
echo $MPIR_HOME | grep openmpi > /dev/null 2>&1
if [ $? -eq 0 ]; then
    # Open MPI binds every process to a core by default and refuses to start if a host gets
    # more processes than it has cores. Binding is not tested here, so switch it off.
    MPIRUN_OPTIONS="$MPIRUN_OPTIONS --bind-to none"
fi
#echo $MPIR_HOME | grep openmpi > /dev/null 2>&1
#if [ $? -eq 0 ]; then
#    MPIRUN_OPTIONS="$MPIRUN_OPTIONS --oversubscribe"
#    MPIRUN_OPTIONS="$MPIRUN_OPTIONS --mca routed binomial"
#    MPIRUN_OPTIONS="$MPIRUN_OPTIONS -mca plm_rsh_no_tree_spawn true"
#fi

exec mpirun $MPIRUN_OPTIONS $TASK_SCRIPT "$@"
