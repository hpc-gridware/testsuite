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

# C compiler of the build_gnu_make check. During the build (QMAKE_BUILD_TRACE=1) it reports
# on stderr on which host and in which job it runs, then it calls the C compiler. configure
# runs without QMAKE_BUILD_TRACE, so its compiler tests get the plain compiler output.

if [ "$QMAKE_BUILD_TRACE" = "1" ]; then
   echo "QMAKE_BUILD_TASK host=`uname -n` job=${JOB_ID:-none}" >&2
fi

exec cc "$@"
