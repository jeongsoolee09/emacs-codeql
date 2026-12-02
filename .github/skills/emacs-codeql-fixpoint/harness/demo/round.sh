#!/bin/sh
# One demo round: fresh playground Emacs from the fork's HEAD, then every step.
cd /tmp/cfg-pg/demo || exit 1
PATH=/tmp/cfg-pg/bin:$PATH
E=./e.sh
wait_for() { # FORM TRIES
  for i in $(seq 1 ${2:-60}); do sleep 3; [ "$($E "$1" 10)" = "t" ] && return 0; done; echo "TIMEOUT waiting for $1"; }
step() {
  echo "=== $1"; $E "($1)" ${2:-120}
  echo "--- errors: $($E '(demo-errors)' 15)"; echo "--- said: $($E '(demo-said)' 15)"
  pr=$($E '(demo-prompts)' 15); [ "$pr" != "nil" ] && echo "--- PROMPTS: $pr"
  $E t 10 >/dev/null || { echo "!!! Emacs not responding after $1"; exit 2; }
}
timeout 20 emacsclient -s ecql-cfg --eval '(kill-emacs)' >/dev/null 2>&1; sleep 3
./rebuild.sh || exit 1
$E '(progn (load "/tmp/cfg-pg/demo/demo.el") (load "/tmp/cfg-pg/demo/table.el") (setq demo-messages-mark 1) (demo-errors) t)' >/dev/null
step demo-1
step demo-2
wait_for '(and (demo-server-ready) t)'
step demo-3
sleep 8
echo "db: $($E '(with-current-buffer "Scratch.ql" codeql--active-database)')"
step demo-4
wait_for '(and (demo-results-buffer "Scratch.ql") t)'
step demo-5
step demo-6
wait_for '(and (demo-results-buffer "Paths.ql") t)'; sleep 2
step demo-7
step demo-8
step demo-9
step demo-10
wait_for '(and (demo-ast-graph) t)'; sleep 2
step demo-11
step demo-12
wait_for '(and (get-buffer "*codeql-graph: print-cfg*") t)'; sleep 2
step demo-13
$E '(kill-buffer "*codeql-graph: print-cfg*")' >/dev/null
step demo-15
wait_for '(and (get-buffer "*codeql-graph: print-cfg*") t)'; sleep 2
step demo-16
step demo-17
step demo-18
wait_for '(and (demo-ast-graph) t)'; sleep 2
step demo-19
step demo-14
sleep 8
step demo-20
sleep 5
step demo-21
step demo-22
wait_for '(with-current-buffer "Paths.ql" (and codeql--query-server (jsonrpc-running-p codeql--query-server) t))'
echo "status: $($E '(list (with-current-buffer "Paths.ql" (codeql--control-panel-status)) (with-current-buffer "Scratch.ql" (codeql--control-panel-status)))')"
$E '(with-current-buffer "Paths.ql" (codeql-query-server-register-database demo-db) t)' >/dev/null; sleep 8
echo "status2: $($E '(list (with-current-buffer "Paths.ql" (codeql--control-panel-status)) (with-current-buffer "Scratch.ql" (codeql--control-panel-status)))')"
echo "errors: $($E '(demo-errors)')"
step demo-23
sleep 15
echo "after count: $($E '(list (current-message) (with-current-buffer "*Messages*" (buffer-substring-no-properties (max 1 (- (point-max) 300)) (point-max))))')"
step demo-24
wait_for '(and (get-buffer "* codeql-org-results:Paths.ql *<3>") t)' 20
echo "buffers: $($E '(mapcar (function buffer-name) (cl-remove-if-not (lambda (b) (string-match-p "codeql" (buffer-name b))) (buffer-list)))')"
step demo-25
step demo-26
step demo-27
step demo-28
step demo-29
step demo-30
wait_for '(and (tbl-buf "Table.ql") t)' 100
step demo-31 200
step demo-32 200
step demo-33 200
step demo-34 200
step demo-35 300
step demo-36
wait_for '(and (tbl-buf "Table2.ql") t)' 100
step demo-37 200
step demo-38
step demo-39
step demo-40
wait_for '(and (tbl-buf "Small.ql") t)' 100
step demo-41 200
