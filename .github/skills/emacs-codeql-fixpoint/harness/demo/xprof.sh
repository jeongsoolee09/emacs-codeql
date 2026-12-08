#!/bin/sh
# x-ray profiling round: warm run, cold run, pin, edit, cold run against baseline, hot steps, hotspots.
cd /tmp/cfg-pg/demo || exit 1
PATH=/tmp/cfg-pg/bin:$PATH
E=./e.sh
ready() { for i in $(seq 1 60); do sleep 2; [ "$($E '(xd-ready)' 10)" = t ] && return 0; done; echo "TIMEOUT"; }
newcosts() { for i in $(seq 1 120); do sleep 2; [ "$($E '(xp-new-costs)' 10)" = t ] && return 0; done; echo "TIMEOUT costs"; }
errs() { echo "--- errors: $($E '(demo-errors)' 15 | grep -v 'File mode')"; echo "--- said: $($E '(demo-said)' 15)"; }
timeout 20 emacsclient -s ecql-cfg --eval '(kill-emacs)' >/dev/null 2>&1; sleep 3
cp /tmp/cfg-pg/pack/XRay.ql.orig /tmp/cfg-pg/pack/XRay.ql
./rebuild.sh || exit 1
$E '(progn (load "/tmp/cfg-pg/demo/demo.el") (load "/tmp/cfg-pg/demo/xray.el") (load "/tmp/cfg-pg/demo/xprof.el") (setq demo-messages-mark 1) (demo-errors) t)' >/dev/null
echo "=== open XRay.ql"; $E '(xd-1)'; ready; errs
echo "=== server"; $E '(xd-server)'; for i in $(seq 1 60); do sleep 2; [ "$($E '(xd-server-ready)' 10)" = t ] && break; done; $E '(xd-register)'; errs
echo "=== warm run"; $E '(xp-mark)' >/dev/null; $E '(xd-run)'; newcosts; sleep 2
$E '(list :hdr (xp-hdr) :was (xp-was) :hot (xp-hot))'; errs
echo "=== P cold run"; $E '(xp-mark)' >/dev/null; $E '(xp-in-ra "P")'; newcosts; sleep 2
$E '(list :hdr (xp-hdr) :was (xp-was) :runs (xp-runs) :windows (xd-windows))'; errs
echo "=== hot steps"; $E '(xp-in-ra "]h")'; $E '(xp-in-ra "]h")'; $E '(xp-in-ra "[h")'; $E '(xp-in-ra "[h")'; errs
echo "=== B pin"; $E '(list (xp-in-ra "B") codeql--performance-baseline)'; sleep 3; $E '(xp-hdr)'; errs
echo "=== edit, save, P"; $E '(with-current-buffer xd-src (goto-char (point-min)) (re-search-forward "f.arity() > 1") (replace-match "f.arity() > 0") (save-buffer) t)'; ready
$E '(xp-mark)' >/dev/null; $E '(xp-in-ra "P")'; newcosts; sleep 2
$E '(list :hdr (xp-hdr) :was (xp-was) :src (xd-src-costs))'; errs
echo "=== warm rerun vs baseline"; $E '(xp-mark)' >/dev/null; $E '(xd-run)'; newcosts; sleep 2; $E '(xp-hdr)'; errs
echo "=== hotspots"; $E '(progn (select-window (get-buffer-window (xd-view "RA"))) (list (demo-key "H") (buffer-name) (buffer-substring-no-properties (point-min) (save-excursion (goto-char (point-min)) (line-end-position)))))'; errs
echo "=== b unpin in hotspots"; $E '(with-current-buffer (window-buffer (selected-window)) (list (buffer-name) (bound-and-true-p evil-state) (demo-key "b") (and codeql--performance-baseline t) (current-message)))'; sleep 3; $E '(progn (quit-window) (list (xp-hdr) (xd-windows)))'; errs
echo "=== clear-cache alone"; $E '(with-current-buffer xd-src (codeql-database-clear-cache (lambda (ok) (setq xp-cleared ok))) t)'; sleep 5; $E '(list (bound-and-true-p xp-cleared) (current-message))'; errs
