#!/bin/sh
# One x-ray demo round in a fresh playground Emacs.
cd /tmp/cfg-pg/demo || exit 1
PATH=/tmp/cfg-pg/bin:$PATH
E=./e.sh
ready() { for i in $(seq 1 60); do sleep 2; [ "$($E '(xd-ready)' 10)" = t ] && return 0; done; echo "TIMEOUT"; }
done_compiling() { for i in $(seq 1 60); do sleep 2; [ "$($E '(not (codeql-xray-compiling (xd-state)))' 10)" = t ] && return 0; done; echo TIMEOUT; }
errs() { echo "--- errors: $($E '(demo-errors)' 15 | grep -v 'File mode')"; echo "--- said: $($E '(demo-said)' 15)"; }
timeout 20 emacsclient -s ecql-cfg --eval '(kill-emacs)' >/dev/null 2>&1; sleep 3
cp /tmp/cfg-pg/pack/XRay.ql.orig /tmp/cfg-pg/pack/XRay.ql
./rebuild.sh || exit 1
$E '(progn (load "/tmp/cfg-pg/demo/demo.el") (load "/tmp/cfg-pg/demo/xray.el") (setq demo-messages-mark 1) (demo-errors) t)' >/dev/null
echo "=== open XRay.ql"; $E '(xd-1)'; ready; $E '(xd-summary)'; errs
echo "=== moves"; for re in '"^select"' '"^predicate wide"' '"int arity"' '"^predicate unused"' '"^class"'; do $E "(xd-goto $re)"; done; errs
echo "=== view keys"; for k in TAB "]]" "]]" "[[" "g d" RET; do $E "(xd-in-view \"DIL\" \"$k\")" | cut -c1-200; done; errs
echo "=== edit+save"; $E '(with-current-buffer "XRay.ql" (goto-char (point-max)) (re-search-backward "^from") (insert "int twice(FlowFunction f) { result = 2 * f.arity() }\n\n") (re-search-forward "^select.*") (insert ", twice(f)") (save-buffer) t)'; ready; $E '(list (xd-marks xd-src) (with-current-buffer (xd-view "DIL") (codeql-xray--header-line)))'; errs
echo "=== error"; $E '(with-current-buffer "XRay.ql" (goto-char (point-max)) (re-search-backward "twice(f)") (insert "nope") (save-buffer) t)'; done_compiling; $E '(codeql-xray-error (xd-state))'; errs
echo "=== fix"; $E '(with-current-buffer "XRay.ql" (goto-char (point-max)) (re-search-backward "nopetwice") (delete-char 4) (save-buffer) t)'; ready; $E '(list (codeql-xray-error (xd-state)) (with-current-buffer (xd-view "DIL") (codeql-xray--header-line)))'; errs
echo "=== close"; $E '(progn (select-window (get-buffer-window "XRay.ql")) (demo-key "C-c C-q x") (list (xd-windows) (with-current-buffer "XRay.ql" codeql-xray--state)))'; errs
echo "=== Paths.ql"; $E '(progn (xd-open "Paths.ql") t)'; ready; $E '(list (codeql-xray-error (xd-state)) (xd-marks xd-src) (with-current-buffer (xd-view "DIL") (list (codeql-xray--header-line) (length (codeql-xray--view-folds codeql-xray--this-view)))))'
$E '(xd-goto "^module Flow")' | cut -c1-300; $E '(xd-goto "^select")'; for k in "]]" "o" "[[" "o" "TAB" "q"; do $E "(xd-in-view \"DIL\" \"$k\")" | cut -c1-200; done; $E '(list (xd-windows) (cl-remove-if-not (lambda (b) (string-match-p "xray" (buffer-name b))) (buffer-list)))'; errs
