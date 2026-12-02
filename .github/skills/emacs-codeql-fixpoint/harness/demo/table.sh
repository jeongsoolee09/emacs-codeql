#!/bin/sh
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
$E '(setq codeql-max-raw-results 20)' >/dev/null
echo "run: $($E '(tbl-run "Table.ql")')"
wait_for '(and (tbl-buf) t)' 100
echo "errors: $($E '(demo-errors)')"
