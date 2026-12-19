/*___INFO__MARK_BEGIN_NEW__*/
/***************************************************************************
 *
 *  Copyright 2026 HPC-Gridware GmbH
 *
 *  Licensed under the Apache License, Version 2.0 (the "License");
 *  you may not use this file except in compliance with the License.
 *  You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 *  Unless required by applicable law or agreed to in writing, software
 *  distributed under the License is distributed on an "AS IS" BASIS,
 *  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 *  See the License for the specific language governing permissions and
 *  limitations under the License.
 *
 ***************************************************************************/
/*___INFO__MARK_END_NEW__*/

/*
 * Preload library for the check bugs/jira_cs/3499: gethostbyname_r() sleeps before it resolves,
 * like with a resolver that does not answer.
 *
 *    SLOWRES_SECONDS  seconds to sleep, default 16
 *    SLOWRES_CALLS    number of calls that sleep, the later ones resolve at once, default 1
 *
 * Linux (glibc) only, the signature of gethostbyname_r() differs on other systems.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <netdb.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

typedef int (*gethostbyname_r_func_t)(const char *, struct hostent *, char *, size_t,
                                      struct hostent **, int *);

static int slowres_env_int(const char *name, int default_value) {
   const char *value = getenv(name);
   return value != NULL ? atoi(value) : default_value;
}

int gethostbyname_r(const char *name, struct hostent *ret, char *buf, size_t buflen,
                    struct hostent **result, int *h_errnop) {
   static gethostbyname_r_func_t real_func = NULL;
   static int calls = 0;

   if (real_func == NULL) {
      real_func = (gethostbyname_r_func_t)dlsym(RTLD_NEXT, "gethostbyname_r");
   }
   if (calls < slowres_env_int("SLOWRES_CALLS", 1)) {
      int seconds = slowres_env_int("SLOWRES_SECONDS", 16);
      calls++;
      fprintf(stderr, "slowres: gethostbyname_r(%s) sleeps %d seconds\n", name, seconds);
      sleep((unsigned)seconds);
   }
   return real_func(name, ret, buf, buflen, result, h_errnop);
}
