# shellcheck shell=bash
# What's new from the guesswork fixpoint loop: emacs-codeql says why, and what to do next.

NEWS_TITLE="Saying why, and what to do next"
NEWS_COVERS="main..quick-eval-unsaved"
NEWS_INTRO=("The latest fixpoint loop read every message emacs-codeql put in the echo area," \
            "asking of each: does it say why, and what to do next? Here's what changed.")
NEWS_FIN=("Fewer debugging traces; messages that say why nothing happened and what to press next;" \
          "a header line that tells when the x-ray is behind the query; honest quick eval; a crash" \
          "that explains itself. Keep the guesswork out of CodeQL development.")
NEWS_PARTS=(echo-area why stale what-runs crash)
# part 1 shows a server starting
NEWS_FRESH=1

#   1ac4a4c Say why a query server stopped, and what failed
#   2f30f43 Keep debugging traces out of the echo area
#   fd8a08b Say "Starting query server." once
#   b70bee5 Say why nothing happened, and what to do next
#   d92c602 Name the cleared database; say how to reach the RA
#   ed1498f X-ray: name the evil keys in messages
#   15a7d6d X-ray: show unsaved edits and costs of older code
#   79c9123 Refuse quick eval of an unsaved query; say a run omits edits

news_setup() {
  pristine Functions.ql
  mode_off auto-save-visited-mode
}

part_echo-area() {
  part "A quieter, clearer echo area" \
    "Starting a server used to print its whole command line, and jsonrpc's request" \
    "bookkeeping. Now that's only with codeql-verbose-commands; it says it once."
  open_file "$TOUR/pack/Functions.ql"
  ready Functions.ql
  echoed "^Start" "Starting a server used to print its whole command line, and jsonrpc's request" \
    "bookkeeping. Now that's only with codeql-verbose-commands; it says it once."
  pause 7
  say "A file of the source archive now says what it is, and what you can ask about it."
  keys "C-c C-q f" "C-c C-q f  source archive file"; pause 1
  typ "flow.js"; keys "RET"; pause 2
  echoed "source archive (read-only)" "A file of the source archive now says what it is, and what you can ask about it."
  pause 8
  keys "C-x b" "C-x b  back to the query"; typ "Functions.ql"; keys "RET"; pause 2
}

part_why() {
  part "Saying why nothing happened" \
    "In the x-ray, a key with nothing to do used to do nothing, silently."
  ready Functions.ql
  keys "C-x 1" "C-x 1"
  keys "C-c C-q x" "C-c C-q x  x-ray"
  waitfor '(tour-xray-compiled-p)' 120
  E '(tour-select "Functions.ql/RA")' >/dev/null
  pause 3
  if ! holds '(tour-xray-costed-p)'; then
    say "No run yet, so no tuple counts to walk: ] h says so, and which key runs the query."
    keys "] h" "] h  the step making most tuples"; pause 1
    echoed "^No counts" "No run yet, so no tuple counts to walk: ] h says so, and which key runs the query."
    pause 7
    say "Same for the hotspots of a query that never ran."
    keys "H" "H  hotspots"; pause 1
    echoed "No run of" "Same for the hotspots of a query that never ran."
    pause 7
    say "Now run it, and ] h goes through the steps."
    E '(tour-select "Functions.ql/RA")' >/dev/null
    keys "p" "p  run"
    waitfor '(tour-xray-costed-p)' 180
    E '(tour-select "Functions.ql/RA")' >/dev/null
    pause 4
  fi
  E '(tour-select "Functions.ql/DIL")' >/dev/null
  keys "] h" "] h  in the DIL"; pause 1
  echoed "counts are in the RA" "In the DIL there are no tuple counts. ] h there used to do nothing; now it says where" \
    "they are, and how to get there."
  pause 7
  keys "TAB" "TAB  over to the RA"; pause 2
  keys "] h" "] h"; pause 3
}

part_stale() {
  part "Which code do these costs belong to?" \
    "The x-ray header line now tells when the columns or the costs are behind the query."
  ready Functions.ql
  holds '(tour-xray-costed-p)' || {
    keys "C-c C-q x" "C-c C-q x  x-ray"; waitfor '(tour-xray-compiled-p)' 120
    E '(tour-select "Functions.ql/RA")' >/dev/null; keys "p" "p  run"; waitfor '(tour-xray-costed-p)' 180; }
  E '(tour-select "^Functions.ql$")' >/dev/null
  pause 4
  keys "g g" "g g"; keys "/" "/"; typ "> 0"; keys "RET"
  keys "w" "w"; keys "r 1" "r 1  > 1"; pause 2
  say "Edited, not saved: the header line says modified, and which key compiles it."
  pause 8
  keys "C-x C-s" "C-x C-s  save"
  waitfor '(string-match-p "changed" (tour-xray-header "RA"))' 120
  pause 2
  say "Compiled, but the costs are from the run before the save, of the old code." \
    "The header line says so, and which key runs it again."
  pause 9
  say "A cold run clears the cache first. That message used to be the server's" \
    "\"Purged everything.\" Now it names the database."
  E '(tour-select "Functions.ql/RA")' >/dev/null
  keys "P" "P  run cold"
  waitfor '(string-match-p "cold" (tour-xray-header "RA"))' 90
  E '(tour-select "Functions.ql/RA")' >/dev/null
  echoed "^Cleared the evaluation cache" "A cold run clears the cache first. That message used to be the server's" \
    "\"Purged everything.\" Now it names the database. And the costs are current again."
  pause 9
  keys "q" "q  close the x-ray"; pause 2
}

part_what-runs() {
  part "What exactly runs?" \
    "If you save by hand (codeql--run-query-always-save nil), runs ask first. Say no..."
  ready Functions.ql
  setting codeql--run-query-always-save nil
  E '(tour-select "^Functions.ql$")' >/dev/null
  keys "g g" "g g"; keys "/" "/"; typ "> [0-9]"; keys "RET"
  keys "w" "w"; keys "r 9" "r 9  > 9, unsaved"; pause 2
  say "Quick eval runs the saved file at the buffer's positions, which no longer match." \
    "It used to evaluate whatever was there. Now it refuses, and says how to fix it."
  keys "C-c C-q e" "C-c C-q e  quick eval"; pause 2
  keys "n" "n  don't save"; pause 1
  echoed "Not quick evaluating" "Quick eval runs the saved file at the buffer's positions, which no longer match." \
    "It used to evaluate whatever was there. Now it refuses, and says how to fix it."
  pause 9
  E '(tour-select "^Functions.ql$")' >/dev/null
  say "A full run goes ahead, but says that it's the saved query, without the edit."
  keys "C-c C-q r" "C-c C-q r  run"; pause 2
  keys "n" "n  don't save"; pause 1
  echoed "^Running the saved query" "A full run goes ahead, but says that it's the saved query, without the edit."
  pause 8
  E '(tour-select "^Functions.ql$")' >/dev/null
  keys "u" "u  undo the edit"; pause 2
}

part_crash() {
  part "When the query server dies" \
    "It used to vanish, with a jsonrpc warning at best. Let's kill it (signal 15)."
  ready Functions.ql
  pause 5
  kill_server Functions.ql
  pause 1
  echoed "^Query server .* was killed" "Now it says how the server ended, its last words on stderr and where they are," \
    "and which key starts a new one."
  pause 12
  say "Starting one registers the pack's last database again, and says so."
  E '(tour-select "^Functions.ql$")' >/dev/null
  ready Functions.ql
  echoed "^Registering the last database" "Starting one registers the pack's last database again, and says so."
  pause 7
}
