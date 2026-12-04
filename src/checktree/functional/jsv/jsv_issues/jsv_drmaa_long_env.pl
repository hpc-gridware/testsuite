#!/usr/bin/perl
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

# Server JSV of jsv_issues_drmaa_long_env (GS-107), Perl version: like the JSV of the
# report, it requests the job environment in its start handler. It rejects the job
# unless JSV_LONG_ENV arrived with its full length of 30000 characters.

use strict;
use warnings;
use Env qw(SGE_ROOT);
use lib "$SGE_ROOT/util/resources/jsv";
use JSV qw( :DEFAULT jsv_send_env );

my $size = 30000;

jsv_on_start(sub {
   jsv_send_env();
});

jsv_on_verify(sub {
   my $value = jsv_get_env('JSV_LONG_ENV');
   my $length = defined($value) ? length($value) : 0;
   if ($length != $size) {
      jsv_reject("JSV_LONG_ENV has $length characters instead of $size");
      return;
   }
   jsv_accept('JSV_LONG_ENV arrived complete');
});

jsv_main();
