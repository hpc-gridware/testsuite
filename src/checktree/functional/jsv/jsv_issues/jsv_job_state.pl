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

# Server JSV of jsv_issues_job_state (CS-3415), built on JSV.pm; see jsv_job_state.sh.

use strict;
use warnings;
use Env qw(SGE_ROOT);
use lib "$SGE_ROOT/util/resources/jsv";
use JSV qw( :DEFAULT jsv_send_env jsv_is_param jsv_get_param );

jsv_on_start(sub {
   jsv_send_env();
});

jsv_on_verify(sub {
   my $name = jsv_get_param('N');
   if (defined $name && $name eq 'first') {
      jsv_add_env('JSV_ADDED', '1');
      jsv_set_param('CMDARG5', 'x');
      jsv_correct('first');
      return;
   }
   my $leaked = '';
   foreach my $e ('JSV_LEAK_IN', 'JSV_ADDED') {
      $leaked .= " env:$e" if jsv_is_env($e);
   }
   foreach my $p ('CMDARG1', 'CMDARG5', 'bamount') {
      $leaked .= " param:$p" if jsv_is_param($p);
   }
   if ($leaked ne '') {
      jsv_reject("leaked$leaked");
   } else {
      jsv_accept('clean');
   }
});

jsv_main();
