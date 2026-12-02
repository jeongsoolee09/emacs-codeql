#!/bin/sh
# check.sh: byte-compile emacs-codeql and run all its tests, in a copy of the checkout.
#   FORK (default: the repository holding this skill); load path from /tmp/orgql-lp (setup.sh writes it)
set -e
# the playground's emacs (setup.sh), so the tests run in the Emacs the playground uses
[ -d /tmp/cfg-pg/bin ] && PATH=/tmp/cfg-pg/bin:$PATH
SRC=${FORK:-$(git -C "$(dirname "$0")" rev-parse --show-toplevel)}
LP=$(cat /tmp/orgql-lp)
rm -rf /tmp/ecql-check && mkdir /tmp/ecql-check && cp "$SRC"/*.el /tmp/ecql-check && cp -r "$SRC"/test /tmp/ecql-check
[ -d "$SRC"/queries ] && cp -r "$SRC"/queries /tmp/ecql-check
cd /tmp/ecql-check
echo "warnings: $(emacs -Q --batch -L . $LP -f batch-byte-compile emacs-codeql.el 2>&1 | grep -c Warning || true)"
echo "ob warnings: $(emacs -Q --batch -L . $LP -f batch-byte-compile ob-codeql.el 2>&1 | grep -c Warning || true)"
for t in test/*.el; do
  echo "$t: $(emacs -Q --batch -L . $LP -l $t -f ert-run-tests-batch-and-exit 2>&1 | grep -E '^Ran|^   FAILED  [a-z]' | tr '\n' ' ')"
done
