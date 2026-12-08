#!/bin/sh
# x-ray cost demo round in a fresh playground Emacs.
cd /tmp/cfg-pg/demo || exit 1
PATH=/tmp/cfg-pg/bin:$PATH
E=./e.sh
ready() { for i in $(seq 1 60); do sleep 2; [ "$($E '(xd-ready)' 10)" = t ] && return 0; done; echo "TIMEOUT"; }
costs() { for i in $(seq 1 90); do sleep 2; [ "$($E '(xd-costs-ready)' 10)" = t ] && return 0; done; echo "TIMEOUT costs"; }
errs() { echo "--- errors: $($E '(demo-errors)' 15 | grep -v 'File mode')"; echo "--- said: $($E '(demo-said)' 15)"; }
timeout 20 emacsclient -s ecql-cfg --eval '(kill-emacs)' >/dev/null 2>&1; sleep 3
cp /tmp/cfg-pg/pack/XRay.ql.orig /tmp/cfg-pg/pack/XRay.ql
./rebuild.sh || exit 1
$E '(progn (load "/tmp/cfg-pg/demo/demo.el") (load "/tmp/cfg-pg/demo/xray.el") (setq demo-messages-mark 1) (demo-errors) t)' >/dev/null
echo "=== open XRay.ql"; $E '(xd-1)'; ready; $E '(list (xd-regions "DIL") (xd-regions "RA"))'; errs
echo "=== server"; $E '(xd-server)'; for i in $(seq 1 60); do sleep 2; [ "$($E '(xd-server-ready)' 10)" = t ] && break; done; $E '(xd-register)'; errs
echo "=== run"; $E '(xd-run)'; costs; sleep 2
$E '(list :src (xd-src-costs) :dil (xd-view-costs "DIL") :ra (xd-view-costs "RA") :hdr (with-current-buffer (xd-view "RA") (codeql-xray--header-line)))'; errs
echo "=== windows after run"; $E '(xd-windows)'
echo "=== hotspots"; $E '(progn (select-window (get-buffer-window (xd-view "RA"))) (list (demo-key "H") (buffer-name) (buffer-substring-no-properties (point-min) (min (point-max) 900))))'; errs
echo "=== back, edit+save, rerun"; $E '(progn (quit-window) (xd-windows))' 
$E '(with-current-buffer xd-src (goto-char (point-min)) (re-search-forward "f.arity() > 1") (replace-match "f.arity() > 0") (save-buffer) t)'; ready
$E '(with-current-buffer xd-src (setf (codeql-xray-costs (xd-state)) nil) t)' >/dev/null
$E '(xd-run)'; costs; sleep 2
$E '(list :src (xd-src-costs) :hdr (with-current-buffer (xd-view "RA") (codeql-xray--header-line)) :windows (xd-windows) :bufs (mapcar (function buffer-name) (cl-remove-if-not (lambda (b) (string-match-p "xray" (buffer-name b))) (buffer-list))))'; errs
echo "=== close"; $E '(progn (select-window (get-buffer-window xd-src)) (demo-key "C-c C-q x") (list (xd-windows) (cl-remove-if-not (lambda (b) (string-match-p "xray" (buffer-name b))) (buffer-list))))'; errs
