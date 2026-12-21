QMAKE_MAKEFILE_VARIABLE="abc123"
export QMAKE_MAKEFILE_VARIABLE

variables:
	./echo_variable.sh MAKELEVEL ;\
	./echo_variable.sh MAKEFLAGS ;\
	./echo_variable.sh MFLAGS ;\
	./echo_variable.sh MAKEOVERRIDES ;\
	./echo_variable.sh QMAKE_MAKEFILE_VARIABLE ;\
	./echo_variable.sh QMAKE_TEST

rreq:
	SGE_RREQ="-v QMAKE_TEST=rreq" ./echo_variable.sh QMAKE_TEST

compile_1:
	echo "compiling 1" ; sleep 15 ; echo "done compiling 1"

compile_2:
	echo "compiling 2" ; sleep 20 ; echo "done compiling 2"

link: variables compile_1 compile_2
	echo "linking" ; sleep 2 ; echo "done linking"

recursive:
	$(MAKE) $(MFLAGS) link

# Shell fragments as Makefiles commonly use them. Every target prints
# FRAGMENT_<name>=<value> lines, which the check compares with the expected values.
FRAGMENTS = frag_semicolon frag_and frag_or frag_variable frag_subst frag_backtick \
            frag_single_quote frag_double_quote frag_redirect frag_stderr frag_subshell \
            frag_continuation frag_cd

fragments: $(FRAGMENTS)

frag_semicolon:
	@A=semicolon; echo "FRAGMENT_SEMICOLON=$$A"

frag_and:
	@true && echo "FRAGMENT_AND=and"

frag_or:
	@false || echo "FRAGMENT_OR=or"

frag_variable:
	@QMAKE_FRAGMENT=variable; export QMAKE_FRAGMENT; \
	   echo "FRAGMENT_VARIABLE=$$QMAKE_FRAGMENT $${QMAKE_FRAGMENT}s"

frag_subst:
	@echo "FRAGMENT_SUBST=$$(echo subst | tr a-z A-Z)"

frag_backtick:
	@echo "FRAGMENT_BACKTICK=`echo backtick`"

frag_single_quote:
	@echo 'FRAGMENT_SINGLE_QUOTE=$$HOME;a  b'

frag_double_quote:
	@A=double; echo "FRAGMENT_DOUBLE_QUOTE=$$A 'q' $$A"

frag_redirect:
	@F=fragment_redirect.`uname -n`.$$$$; echo redirect > $$F; \
	   echo "FRAGMENT_REDIRECT=`cat $$F`"; rm -f $$F

frag_stderr:
	@sh -c 'echo FRAGMENT_STDERR=stderr >&2' 2>&1 | sed 's/=stderr$$/=merged/'

frag_subshell:
	@A=outer; (A=inner; echo "FRAGMENT_SUBSHELL_INNER=$$A"); \
	   echo "FRAGMENT_SUBSHELL_OUTER=$$A"

frag_continuation:
	@A=continued; \
	   B=line; \
	   echo "FRAGMENT_CONTINUATION=$$A $$B"

frag_cd:
	@cd fragment_dir && echo "FRAGMENT_CD=`cat marker`"
