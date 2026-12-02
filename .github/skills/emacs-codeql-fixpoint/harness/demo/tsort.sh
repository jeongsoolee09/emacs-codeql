#!/bin/sh
# results sort-prompt round in a fresh playground Emacs
cd /tmp/cfg-pg/demo || exit 1
PATH=/tmp/cfg-pg/bin:$PATH
E=./e.sh
wait_for() { for i in $(seq 1 ${2:-60}); do sleep 3; [ "$($E "$1" 10)" = "t" ] && return 0; done; echo "TIMEOUT waiting for $1"; }
timeout 20 emacsclient -s ecql-cfg --eval '(kill-emacs)' >/dev/null 2>&1; sleep 3
./rebuild.sh || exit 1
$E '(progn (load "/tmp/cfg-pg/demo/demo.el") (load "/tmp/cfg-pg/demo/table.el") (setq demo-messages-mark 1) (demo-errors) t)' >/dev/null
$E '(demo-1)' >/dev/null; $E '(demo-2)' >/dev/null
wait_for '(and (demo-server-ready) t)'
$E '(demo-3)' >/dev/null; sleep 8
$E '(setq codeql-max-raw-results 20 codeql-results-large-threshold nil)' >/dev/null
echo "run: $($E '(tbl-run "Table.ql")')"
wait_for '(and (tbl-buf) t)' 100
echo "errors: $($E '(demo-errors)')"
echo "=== sort kind, len desc"; $E '(list (tbl-do "C-c C-s" "kind, len desc") (tbl-state) (tbl-table nil 4))'
echo "=== sort len asc, line"; $E '(list (tbl-do "C-c C-s" "len asc,line") (plist-get (tbl-state) :sort) (tbl-table nil 3))'
echo "=== completion: le<TAB> desc"; $E '(list (tbl-do "C-c C-s" "kind,len d\t") (plist-get (tbl-state) :sort))'
echo "=== bad column"; $E '(list (tbl-do "C-c C-s" "nope desc") (current-message) (plist-get (tbl-state) :sort))'
echo "=== prefix: directions read"; $E '(list (tbl-u "C-c C-s" "line,kind desc" "desc") (plist-get (tbl-state) :sort) (tbl-table nil 3))'
echo "=== filter + project on sorted"; $E '(list (tbl-do "C-c C-w" "kind" ">=" "V") (tbl-do "C-c C-v" "len,kind") (tbl-state) (tbl-table nil 3))'
echo "=== original order"; $E '(list (tbl-do "C-c C-s" "") (tbl-state) (tbl-do "C-c C-v" "") (plist-get (tbl-state) :proj))'
echo "=== reset"; $E '(list (tbl-do "C-c C-k") (tbl-state))'
echo "errors: $($E '(demo-errors)')"
