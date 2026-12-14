#!/bin/sh
# Run errors, superseded results, held sorts, flow exploration, the local flow graph,
# unresolved libraries, QL tests, pack commands, and a server stuck on an evaluation error.
cd /tmp/cfg-pg/demo || exit 1
PATH=/tmp/cfg-pg/bin:$PATH
E=./e.sh
R=/tmp/cfg-pg
wait_for() { # FORM TRIES
  for i in $(seq 1 ${2:-60}); do sleep 2; [ "$($E "$1" 10)" = "t" ] && return 0; done; echo "TIMEOUT waiting for $1"; }
errs() { # [expected]: the stage shows an error on purpose
  if [ -n "$1" ]; then echo "--- expected: $($E '(demo-errors)' 15)"; else echo "--- errors: $($E '(demo-errors)' 15)"; fi
  echo "--- said: $($E '(demo-said)' 15)"
  pr=$($E '(demo-prompts)' 15); [ "$pr" != "nil" ] && echo "--- PROMPTS: $pr"
  $E t 10 >/dev/null || { echo "Emacs not responding"; exit 2; }
}
stage() { echo "=== $1"; shift; $E "$@"; }
cleanup() {
  rm -rf $R/tests $R/dup $R/codeql-workspace.yml $R/pack/Models.ql $R/pack/Clash.ql
}
timeout 20 emacsclient -s ecql-cfg --eval '(kill-emacs)' >/dev/null 2>&1; sleep 3
cleanup
# an extensible predicate no model pack gives rows to, and one whose columns
# don't fit the data extensions of javascript-all
cat > $R/pack/Models.ql <<'EOF'
/**
 * @kind table
 */

import javascript

extensible predicate playSinkModel(string name);

from DataFlow::CallNode call
where playSinkModel(call.getCalleeName())
select call, call.getCalleeName()
EOF
sed 's/playSinkModel/sinkModel/g' $R/pack/Models.ql > $R/pack/Clash.ql
cp $R/pack/Small.ql
# a test pack, in a workspace with the query pack
printf 'provide:\n  - "*/qlpack.yml"\n' > $R/codeql-workspace.yml
mkdir -p $R/tests/Small
printf 'name: playground/tests\nversion: 0.0.1\ndependencies:\n  playground/queries: "*"\n  codeql/javascript-all: "*"\nextractor: javascript\n' > $R/tests/qlpack.yml
printf 'function quiet() {\n  return 1;\n}\n\nfunction busy(a, b) {\n  return quiet();\n}\n' > $R/tests/Small/test.js
echo Small.ql > $R/tests/Small/Small.qlref
(cd $R/tests && timeout 180 codeql pack install >/dev/null 2>&1) || echo "ERROR: pack install of the tests failed"
trap cleanup EXIT
./rebuild.sh || exit 1
$E '(progn (load "/tmp/cfg-pg/demo/demo.el") (load "/tmp/cfg-pg/demo/table.el") (load "/tmp/cfg-pg/demo/feats.el") (setq demo-messages-mark 1) (demo-errors) t)' >/dev/null

stage "start the server" '(ft-start)'
wait_for '(ft-server-of "Small.ql")'; errs
stage "register" '(ft-register)'
wait_for '(ft-ready-p "Small.ql")'; errs

stage "run error: an extensible predicate without rows" '(ft-run-error)'
wait_for '(and (get-buffer "* codeql-run-error:Models.ql *") t)' 60
$E '(ft-run-error-shown)'; errs expected

stage "supersede: first run" '(ft-supersede-1)'
wait_for '(and (ft-results "Small.ql") t)'; sleep 2; errs
stage "supersede: run again" '(ft-supersede-2)'
wait_for '(ft-said "^Rendering\\|results")' 60; sleep 4
$E '(ft-supersede-shown)'; errs

stage "held sort: run Table.ql" '(progn (setq tbl-query "Table.ql") (tbl-run "Table.ql"))'
wait_for '(and (tbl-buf "Table.ql") t)' 90; sleep 3; errs
stage "held sort: sort 60k rows" '(ft-confirm)'; errs
stage "held sort: C-c C-y" '(ft-confirm-proceed)'; errs

stage "explore: run Paths.ql" '(progn (ft-open "Paths.ql") (demo-key "C-c C-q r"))'
wait_for '(and (demo-results-buffer "Paths.ql") t)' 90; sleep 2; errs
stage "explore: open flow.js from a result" '(ft-open-source)'; errs
stage "explore: from xs.length" '(ft-explore "xs\\.\\(length\\)")'
wait_for '(ft-said "^No flow from\\|^Where the")' 90; errs
stage "explore: from the region name in greet" '(ft-explore "\"Hello, \" \\+ \\(name\\)" 1)'
wait_for '(ft-said "^No flow from\\|^Where the")' 90; sleep 3
$E '(ft-explored)'; errs
stage "explore: all paths as one graph" '(ft-explore-graph)'; errs

stage "local flow graph of sumTo" '(ft-local-flow)'
wait_for '(and (get-buffer "*codeql-graph: local-flow-graph*") t)' 60; sleep 2
$E '(ft-local-flow-shown)'; errs

stage "QL tests: run" '(ft-tests)'
wait_for '(ft-test-done)' 120
$E '(ft-test-report)'; errs expected
stage "QL tests: accept" '(ft-test-accept)'; errs
stage "QL tests: rerun" '(ft-test-rerun)'
wait_for '(ft-test-done)' 120
$E '(ft-test-report)'; errs

stage "pack install" '(ft-pack-install)'
wait_for '(ft-pack-done)' 90
$E '(ft-pack-shown)'; errs

mkdir -p $R/dup && cp $R/pack/qlpack.yml $R/dup/qlpack.yml
stage "unresolved libraries: two packs of one name" '(ft-resolve-error)'; sleep 8; errs expected
rm -rf $R/dup
stage "unresolved libraries: the second pack removed" '(ft-resolve-error)'
wait_for '(ft-said "^Rendering\\|results")' 60; errs

stage "stuck: run Clash.ql" '(ft-stuck)'
wait_for '(ft-said "reported an error while evaluating")' 90; errs expected
stage "stuck: cancel" '(ft-cancel)'; sleep 2; errs expected
stage "stuck: restart" '(ft-restart)'
wait_for '(ft-ready-p "Small.ql")' 60; sleep 4; errs
stage "after restart: run Small.ql" '(ft-after-restart)'
wait_for '(ft-said "^Rendering\\|results")' 60; errs
