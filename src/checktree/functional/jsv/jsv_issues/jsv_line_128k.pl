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

# Client JSV of jsv_issues_line_above_128k (CS-3294), Perl version: see jsv_line_128k.sh.

use strict;
use warnings;
use Env qw(SGE_ROOT);
use lib "$SGE_ROOT/util/resources/jsv";
use JSV qw( :DEFAULT jsv_send_env );

my $size = 200000;

jsv_on_start(sub {
   jsv_send_env();
});

jsv_on_verify(sub {
   my $in = jsv_get_env('JSV_IN_LONG');
   my $length = defined($in) ? length($in) : 0;
   if ($length != $size) {
      jsv_reject("JSV_IN_LONG has $length characters instead of $size");
      return;
   }
   jsv_add_env('JSV_OUT_LONG', 'z' x $size);
   jsv_correct('added JSV_OUT_LONG');
});

jsv_main();
