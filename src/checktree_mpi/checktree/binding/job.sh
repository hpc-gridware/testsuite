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

# The job of the check mpi_binding, it binds every rank to its share of the cores the job got on
# the host of the rank:
#
#    job.sh wrapper <rank script> <bind_rank.sh>
#       starts every rank with bind_rank.sh, which binds the rank according to SGE_BINDING_CPUSET
#    job.sh pe_hostfile <rank script>
#       binds the ranks according to the cores in the 4th column of the pe_hostfile:
#       Open MPI gets the rankfile and MPICH and MVAPICH get the host file the start_proc_args
#       of the PE templates write, for Intel MPI the job passes I_MPI_PIN_DOMAIN per host
#
# The job has to be submitted with -binstance pe. MPIR_HOME is the MPI installation,
# MPI_ENV_SCRIPT the script setting up its environment.
#
# Intel MPI takes CPU ids, not cores. The CPUs of a core are taken from the m_topology of the
# host, numbered in the order of the topology string. This matches the CPU ids of the operating
# system on hosts that number the CPUs in that order.

if [ $# -lt 2 ]; then
   echo "usage: $0 wrapper <rank script> <bind_rank.sh>"
   echo "       $0 pe_hostfile <rank script>"
   exit 1
fi

MODE=$1
RANK_SCRIPT=$2
BIND_RANK=$3

error() {
   echo "job.sh: error: $*"
   exit 1
}

if [ -z "$MPI_ENV_SCRIPT" ]; then
   error "MPI_ENV_SCRIPT is not set"
fi
. "$MPI_ENV_SCRIPT"

# no file name expansion, the Intel MPI pinning masks are in brackets
set -f

if [ -x "$MPIR_HOME/bin/ompi_info" ]; then
   mpi=openmpi
elif [ -f "$MPIR_HOME/env/vars.sh" ]; then
   mpi=intel
else
   mpi=hydra
fi
echo "MPI type: $mpi"

while read host slots queue cores rest; do
   echo "pe_hostfile: $host $slots $cores"
done < "$PE_HOSTFILE"

ARCH=`$SGE_ROOT/util/arch`

# prints the m_topology of host $1, without the topology in use qhost appends in brackets
host_topology() {
   $SGE_ROOT/bin/$ARCH/qhost -F m_topology -h $1 |
      awk -F= '/m_topology=/ {split($2, t, " "); print t[1]}'
}

# prints the CPU ids of the cores $2 (socket:core,...) of the topology $1, split into $3 groups
# of the same number of cores, one group per rank: the CPUs of a group are joined by +, the groups
# by ,
cores2cpus() {
   echo "$1 $2 $3" | awk '{
      topology = $1
      ncores = split($2, cores, ",")
      groups = $3
      socket = -1
      cpu = 0
      for (i = 1; i <= length(topology); i++) {
         c = toupper(substr(topology, i, 1))
         if (c == "S") {
            socket++
            core = -1
         } else if (c == "C" || c == "E") {
            core++
            key = socket ":" core
            threads = 0
            while (toupper(substr(topology, i + 1, 1)) == "T") {
               i++
               cpus[key] = cpus[key] (threads++ > 0 ? "+" : "") cpu++
            }
            if (threads == 0) {
               cpus[key] = cpu++
            }
         }
      }
      per_group = int(ncores / groups)
      if (per_group < 1) {
         per_group = 1
      }
      out = ""
      for (g = 0; g < groups; g++) {
         group = ""
         for (j = 1; j <= per_group; j++) {
            k = g * per_group + j
            if (k <= ncores && cores[k] in cpus) {
               group = group (group == "" ? "" : "+") cpus[cores[k]]
            }
         }
         if (group == "") {
            # a core missing in the topology or less cores than groups
            exit 1
         }
         out = out (g > 0 ? "," : "") group
      }
      print out
   }'
}

# prints the CPU groups $1 (see cores2cpus) as hex masks, joined by ,
cpus2masks() {
   echo "$1" | awk -F, '{
      for (g = 1; g <= NF; g++) {
         n = split($g, cpus, "+")
         max = 0
         for (j = 1; j <= n; j++) {
            if (cpus[j] + 0 > max) {
               max = cpus[j] + 0
            }
         }
         mask = ""
         for (digit = int(max / 4); digit >= 0; digit--) {
            value = 0
            for (j = 1; j <= n; j++) {
               if (int(cpus[j] / 4) == digit) {
                  value += 2 ^ (cpus[j] % 4)
               }
            }
            mask = mask sprintf("%x", value)
         }
         printf "%s0x%s", (g > 1 ? "," : ""), mask
      }
      print ""
   }'
}

case $MODE in
   wrapper)
      if [ -z "$BIND_RANK" ]; then
         error "the path of bind_rank.sh is missing"
      fi
      # the MPI must not bind the ranks, and every rank has to see the environment of its host
      case $mpi in
         openmpi) options="--bind-to none" ;;
         intel)   options="-genvnone -genv I_MPI_PIN 0" ;;
         *)       options="-genvnone" ;;
      esac
      # test bind_rank.sh alone, without the binding of the host file of mpich.pe
      unset HYDRA_HOST_FILE
      BIND_RANK_VERBOSE=1
      export BIND_RANK_VERBOSE
      echo "mpirun $options -np $NSLOTS $BIND_RANK $RANK_SCRIPT"
      mpirun $options -np $NSLOTS $BIND_RANK $RANK_SCRIPT
      ;;
   pe_hostfile)
      while read host slots queue cores rest; do
         case $cores in
            [0-9]*:[0-9]*) ;;
            *) error "the pe_hostfile shows no cores for host $host: $cores" ;;
         esac
      done < "$PE_HOSTFILE"
      case $mpi in
         openmpi)
            # the start_proc_args of openmpi.pe wrote the rankfile
            rankfile=$TMPDIR/rankfile
            if [ ! -s $rankfile ]; then
               error "the start_proc_args of the PE did not write the rankfile $rankfile"
            fi
            cat $rankfile
            echo "mpirun --rankfile $rankfile -np $NSLOTS $RANK_SCRIPT"
            mpirun --rankfile $rankfile -np $NSLOTS $RANK_SCRIPT
            ;;
         hydra)
            # the start_proc_args of mpich.pe wrote the host file and set HYDRA_HOST_FILE
            if [ -z "$HYDRA_HOST_FILE" ] || [ ! -s "$HYDRA_HOST_FILE" ]; then
               error "the start_proc_args of the PE did not write the host file"
            fi
            cat $HYDRA_HOST_FILE
            echo "mpirun -n $NSLOTS $RANK_SCRIPT"
            mpirun -n $NSLOTS $RANK_SCRIPT
            ;;
         intel)
            # Intel MPI does not take a binding in the host file, every host gets an own
            # section with the pinning domains of its ranks
            sections=""
            while read host slots queue cores rest; do
               topology=`host_topology $host`
               cpus=`cores2cpus "$topology" $cores $slots` ||
                  error "cannot find the cores $cores in the topology $topology of host $host"
               masks=`cpus2masks $cpus`
               section="-n $slots -host $host -env I_MPI_PIN_DOMAIN [$masks] $RANK_SCRIPT"
               if [ -z "$sections" ]; then
                  sections="$section"
               else
                  sections="$sections : $section"
               fi
            done < "$PE_HOSTFILE"
            echo "mpirun -genvnone $sections"
            mpirun -genvnone $sections
            ;;
      esac
      ;;
   *)
      error "unknown mode $MODE"
      ;;
esac
exit_status=$?
echo "mpirun exit $exit_status"
exit $exit_status
