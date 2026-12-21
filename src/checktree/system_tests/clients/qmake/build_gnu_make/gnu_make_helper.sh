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

# Helper of the build_gnu_make check.
#
#   gnu_make_helper.sh probe
#      prints the OS, the number of cores and whether a working C compiler, make
#      and a download tool are available
#   gnu_make_helper.sh list <url>
#      prints the GNU make source tar files offered at <url>
#   gnu_make_helper.sh fetch <url> <tar file> <dir>
#      downloads <url>/<tar file> into <dir> and extracts it there

usage() {
   echo "usage: `basename $0` probe | list <url> | fetch <url> <tar file> <dir>" >&2
   exit 1
}

# writes the content of URL $1 to stdout
download() {
   if command -v curl >/dev/null 2>&1; then
      curl -fsSL --max-time 300 "$1"
   elif command -v wget >/dev/null 2>&1; then
      wget -q -T 300 -O - "$1"
   else
      echo "neither curl nor wget is available" >&2
      return 1
   fi
}

probe() {
   os="unknown"
   if [ -r /etc/os-release ]; then
      os=`. /etc/os-release; echo "$ID-$VERSION_ID"`
   fi
   echo "PROBE_OS=$os-`uname -s`-`uname -m`"

   cores=`nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1`
   echo "PROBE_CORES=$cores"

   tmp=`mktemp -d /tmp/gnu_make_probe.XXXXXX` || exit 1

   # a working C compiler builds a program which runs
   printf 'int main(void) {\n   return 0;\n}\n' > $tmp/probe.c
   if cc -o $tmp/probe $tmp/probe.c >/dev/null 2>&1 && $tmp/probe; then
      echo "PROBE_CC=ok"
   else
      echo "PROBE_CC=missing"
   fi

   # a working make runs a recipe
   printf 'all:\n\t@echo probe_make_ok\n' > $tmp/Makefile
   if make -f $tmp/Makefile 2>/dev/null | grep probe_make_ok >/dev/null; then
      echo "PROBE_MAKE=ok"
   else
      echo "PROBE_MAKE=missing"
   fi

   if command -v curl >/dev/null 2>&1; then
      echo "PROBE_FETCH=curl"
   elif command -v wget >/dev/null 2>&1; then
      echo "PROBE_FETCH=wget"
   else
      echo "PROBE_FETCH=none"
   fi

   rm -rf $tmp
}

case "$1" in
   probe)
      [ $# -eq 1 ] || usage
      probe
      ;;
   list)
      [ $# -eq 2 ] || usage
      listing=`download "$2"` || exit 1
      echo "$listing" | grep -o 'make-[0-9][0-9.]*[0-9]\.tar\.gz' | sort -u | \
         sed 's/^/GNU_MAKE_TAR_FILE=/'
      ;;
   fetch)
      [ $# -eq 4 ] || usage
      cd "$4" || exit 1
      download "$2/$3" > "$3" || exit 1
      gzip -dc "$3" | tar xf - || exit 1
      echo "GNU_MAKE_FETCHED=$3"
      ;;
   *)
      usage
      ;;
esac

exit 0
