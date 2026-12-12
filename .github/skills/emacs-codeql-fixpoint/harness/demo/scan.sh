#!/bin/sh
# scan.sh N: the problems in the logs of round N, minus the known noise
LC_ALL=C grep -an 'TIMEOUT\|Emacs not responding\|PROMPTS\|\*ERROR\*\|^[^:]*:[0-9]*:ERROR\|WARNING\|errors: (\|did not come up' /tmp/fp/$1/*.log \
  | grep -v 'Unknown message\|Using LSP\|suppressTypeErrors\|progressUpdated' | cut -c1-250
