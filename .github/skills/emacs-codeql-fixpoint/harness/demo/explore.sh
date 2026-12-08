#!/bin/sh
cd /tmp/cfg-pg/demo || exit 1
PATH=/tmp/cfg-pg/bin:$PATH
E=./e.sh
ready() { for i in $(seq 1 90); do sleep 2; [ "$($E '(xd-ready)' 10)" = t ] && return 0; done; echo "TIMEOUT"; }
newcosts() { for i in $(seq 1 150); do sleep 2; [ "$($E '(xp-new-costs)' 10)" = t ] && return 0; done; echo "TIMEOUT costs"; }
errs() { echo "--- errors: $($E '(demo-errors)' 15 | grep -v 'File mode')"; echo "--- said: $($E '(demo-said)' 15)"; }
timeout 20 emacsclient -s ecql-cfg --eval '(kill-emacs)' >/dev/null 2>&1; sleep 3
./rebuild.sh || exit 1
$E '(progn (load "/tmp/cfg-pg/demo/demo.el") (load "/tmp/cfg-pg/demo/xray.el") (load "/tmp/cfg-pg/demo/xprof.el") (load "/tmp/cfg-pg/demo/explore.el") (setq demo-messages-mark 1) (demo-errors) t)' >/dev/null
echo "=== Paths x-ray, before any server"; $E '(progn (setq xd-src "Paths.ql") (xd-open "Paths.ql") t)'; ready; errs
echo "=== B and ]h before a run"; $E '(list (xp-in-ra "B") (xp-in-ra "]h"))' | grep -v wrap-prefix; errs
echo "=== P without server"; $E '(xp-in-ra "P")' | grep -v wrap-prefix; errs
echo "=== server"; $E '(xd-server)'; for i in $(seq 1 60); do sleep 2; [ "$($E '(xd-server-ready)' 10)" = t ] && break; done
echo "=== P without database"; $E '(xp-in-ra "P")' | grep -v wrap-prefix; errs
$E '(xd-register)'; sleep 5
echo "=== P cold"; $E '(xp-mark)' >/dev/null; $E '(xp-in-ra "P")' >/dev/null; newcosts; sleep 2
$E '(list :hdr (xp-hdr) :hot (xp-hot))'; errs
echo "=== hot walk"; $E '(ex-hot-walk 6)'; errs
echo "=== fold everything, then ]h"; $E '(progn (select-window (get-buffer-window (xd-view "RA"))) (goto-char (point-min)) (list (demo-key "]h") (ex-vis)))' | grep -v wrap-prefix; errs
echo "=== pin, delete baseline log, rerun warm"; $E '(progn (xp-in-ra "B") (delete-file (plist-get codeql--performance-baseline :log-path)) (xp-mark) (xd-run) t)'; newcosts; sleep 2
$E '(list :hdr (xp-hdr) :baseline (and codeql--performance-baseline t))'; errs
echo "=== hotspots r"; $E '(progn (select-window (get-buffer-window (xd-view "RA"))) (list (demo-key "H") (buffer-name) (progn (goto-char (point-min)) (forward-line 1) (demo-key "r")) (buffer-name) (ex-vis)))' | grep -v wrap-prefix; errs
echo "=== quit x-ray, P from query buffer"; $E '(progn (select-window (get-buffer-window (xd-view "RA"))) (demo-key "q") (with-current-buffer xd-src (xp-mark-src)) t)' ; errs
echo "=== ]h in DIL, and after a warm run"; $E '(progn (setq xd-src "Paths.ql") (select-window (get-buffer-window xd-src)) (demo-key "C-c C-q x") t)' >/dev/null; ready; $E '(progn (select-window (get-buffer-window (xd-view "DIL"))) (list (demo-key "]h") (substring-no-properties (or (current-message) ""))))'; $E '(progn (xp-mark) (xd-run) t)' >/dev/null; newcosts; sleep 2; $E '(list (xp-hot) (progn (select-window (get-buffer-window (xd-view "RA"))) (demo-key "]h") (substring-no-properties (or (current-message) ""))))'; errs
