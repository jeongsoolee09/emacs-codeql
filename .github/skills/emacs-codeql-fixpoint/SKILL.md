---
name: emacs-codeql-fixpoint
description: Run the emacs-codeql "fixpoint loop". Scripted user sessions drive real GUI Emacs instances with the user's full config and a fresh build of the fork. Fix every bug they surface (each on a branch, with a test that fails on the old code) and repeat until a round comes back clean. Use when the user asks for a fixpoint loop, wants bugs ironed out before a merge or push, or wants a ported feature soaked live.
---

# emacs-codeql fixpoint loop

What this skill is for:
- **Fork:** `jeongsoolee09/emacs-codeql`. The checkout under test is the repository holding this skill (or `FORK`).
- **Playground:** `/tmp/cfg-pg`. It has a JavaScript database built from `src/flow.js` and a query pack.
- **Rounds:** a round runs every demo script, each in a *fresh* playground Emacs, and logs to `/tmp/fp/N/`.
- **Goal:** you are done when a round produces no findings after the noise filter.

## Setup (after a reboot, `/tmp` is purged)

```sh
.github/skills/emacs-codeql-fixpoint/setup.sh   # from the repository root: copies harness/ to /tmp/cfg-pg, pack install, database
```

Environment overrides:
- `FORK` (default: this repository). `setup.sh` records it in `/tmp/cfg-pg/fork`, and `rebuild.sh` copies the **working tree** `*.el` and `queries/` from there.
- `EMACS_APP`: an `Emacs.app` or an Emacs binary (default: the first GUI Emacs found, e.g. emacs-mac or emacs-plus from Homebrew, or `/Applications/Emacs.app`, else `emacs` on `PATH`). Recorded in `/tmp/cfg-pg/emacs-bin`.
- `/tmp/cfg-pg/bin` comes first on the scripts' `PATH`. Its `emacs` runs that same Emacs, so the batch compiles in `rebuild.sh` and `check.sh` match the playground. It also gets `timeout` (GNU coreutils, which stock macOS lacks: `gtimeout` or a small Perl stand-in) and `emacsclient` (from the `Emacs.app`) when the system has none.
- `EMACS_LP`: `-L` flags for the dependencies (org-ql and friends). Default: from `~/.emacs.d/straight/build` or `~/.emacs.d/elpa`. Recorded in `/tmp/orgql-lp`.

How the playground Emacs is built:
- It is the user's **full** `~/.emacs.d` config plus `overlay.el`.
- `overlay.el` loads `/tmp/live-build/{emacs-codeql,ob-codeql}.elc`, sets `codeql-state-dir` to `/tmp/cfg-pg/state/` and starts the server `ecql-cfg`.
- It bypasses `codeql--search-paths-from-codeql-config`: a `--search-path` in `~/.config/codeql/config` that doesn't exist makes opening any query error.
- Don't use `-Q`: the user's config is part of what is being tested.
- The scripts type **evil** keys (normal state: `j`, `]h`, `gd`, `/`), so the config needs evil-mode on. `rebuild.sh` prints a `WARNING` that `scan.sh` reports when it's off.

Rerun `setup.sh` after a reboot, or to pick up harness changes committed from another machine.

## Running a round

```sh
cd /tmp/cfg-pg/demo
./all.sh N                 # round xray xcost xprof tsort explore feats, then ./scan.sh N
SCRIPTS="xray xprof" ./all.sh N   # a subset
./scan.sh N                # findings, minus the known noise
./diff.sh M N [script]     # normalized diff of round M's logs against round N's
```

- A full round takes about 15 minutes. Run it detached (bash `mode=async`, `detach: true`) and poll the logs.
- GUI Emacs windows open and close; warn the user if they're at the machine.
- Each script kills the previous `ecql-cfg` Emacs, runs `rebuild.sh` (fresh compile, fresh `state/`), starts a new Emacs and waits for its server.

What the scripts cover:

| Script | Covers |
|---|---|
| `round.sh` (`demo.el` steps 1–29, `table.el` steps 30–41) | No-server errors, server start, database registration, runs, the shared server across a pack, path results and path graph, source archive links, AST graph (sync, search, collapse), CFG at point, AST org viewer, control panel, stop/restart server, quick eval and count, history, database grep, table ops (sort, filter, project, reset, large-result warning, multiple result sets, history reload). |
| `xray.sh` (`xray.el`) | X-ray open, source↔view sync, view keys (TAB `]]` `[[` `g d` RET), edit+save diff marks, compile error and fix, close, `Paths.ql`. |
| `xcost.sh` | Runs costs into the x-ray, windows after a run, hotspots, edit+rerun. |
| `xprof.sh` (`xprof.el`) | Warm run and cold `P` run, `]h`/`[h` hot steps, `B` baseline pin and "was N", edit then `P`, hotspots `b`, clear-cache. |
| `tsort.sh` | The sort spec prompt (`col desc`, completion, bad column, `C-u` directions, original order), filter and project on a sorted buffer, reset. |
| `explore.sh` (`explore.el`) | Edge cases: x-ray before any server or database, hot walk, folds plus `]h`, a deleted baseline log, quitting the x-ray then `P`. |
| `feats.sh` (`feats.el`) | Run errors (the run-error buffer), rerun results superseding earlier ones, a held 60k-row sort and `C-c C-y`, exploring flow from point and the region, all paths as one graph, the local flow graph, QL tests (run, accept, rerun), `codeql-pack-install`, unresolved libraries (two packs of one name, then one again, in a query resolved before), a server stuck on an evaluation error (cancel, restart). It creates its fixtures (`pack/{Models,Clash}.ql`, `codeql-workspace.yml`, `tests/`, `dup/`) and removes them at the end. |

`table.sh` is a standalone helper that runs `Table.ql` (60k rows), for poking at table ops by hand.

## Reading the results

`scan.sh` greps for these:
- `TIMEOUT`
- `Emacs not responding`
- `PROMPTS`: a prompt with no queued input. `demo.el` traps `completing-read`, `y-or-n-p` and the like, so an unexpected prompt shows up here instead of hanging.
- `ERROR`
- non-nil `errors: (...)`. A stage that shows an error on purpose logs `expected: (...)` instead (`errs expected` in `feats.sh`); read those too.: `*Messages*` lines since the last step that look like errors.

It then drops the **known noise**:
- `Unknown message`: emacsclient transport noise from large `--eval` results.
- `Using LSP server cmd`: it contains `--check-errors`.
- `suppressTypeErrors`: a DIL annotation the CLI emits.
- `progressUpdated`.

`diff.sh` normalizes timings, clocks, dates, hashes, pids and temp names. What remains between two clean rounds is expected: hotspot rows with equal blowup reorder by timing, and text-property offsets in header lines shift when a timing number changes width. Use `diff.sh` to check that behavior didn't drift silently, e.g. a step that now returns `nil`, or different counts or positions. A finding is either a package bug or a harness bug. Fix harness bugs in `/tmp/cfg-pg` and run `save.sh`.

Read the logs for **guesswork** as well, which `scan.sh` can't catch. After each step, the logs have a `--- said: (...)` line: the echo-area messages the step produced (from `(demo-said)` in `demo.el`, truncated, with transport noise dropped). Read those as the user would: does each one say what happened and what to do next? Summarize them across a round with

```sh
LC_ALL=C grep -h -- '--- said:' /tmp/fp/N/*.log | sort | uniq -c | sort -rn
```

The package's direction is "Keep the guesswork out of CodeQL development. See how your query works right in front of you." (README, "Direction"). So these are findings too:
- a step that does nothing and doesn't say why;
- a message that doesn't say what to do next;
- state that the user can't see, e.g. which server or database a buffer uses, or whether a run is stale;
- an answer that sends the user to a log or a terminal.

## The loop

1. Make sure the fork's working tree is the code under test, i.e. the right branch is checked out. Run `./all.sh 1`.
2. For each finding, reproduce it with `./e.sh 'FORM'` in a playground started by `demo/rebuild.sh`, and find the root cause.
3. Fix each package bug with a commit on the feature branch under test, or on its own branch off `main` if it's an older bug. Every fix needs:
   - an ERT test that **fails on the old code**, in `test/emacs-codeql-test.el` or `test/emacs-codeql-ported-test.el`;
   - a README update if user-visible behavior changes;
   - a green check: `.github/skills/emacs-codeql-fixpoint/check.sh` byte-compiles and runs every test file in a copy of the checkout. Warnings must stay at the baseline.
4. If the fix lands low in a stack of branches, rebase the branches above it.
5. Run the next round, `./all.sh N+1`, then `./diff.sh N N+1`.
6. Repeat until `scan.sh` is empty and the diff only shows expected changes. That round is the fixpoint.
7. Push each touched branch (`git push origin BRANCH`), then verify that `git ls-remote origin BRANCH` shows the pushed commit. If the remote needs credentials that the shell can't prompt for, push over HTTPS with the GitHub CLI's helper:
   ```sh
   GIT_TERMINAL_PROMPT=0 git -c credential.helper= -c credential.helper='!gh auth git-credential' push -q "$(git remote get-url origin | sed 's#^git@github.com:#https://github.com/#')" BRANCH < /dev/null
   ```
   Never merge into `main` without the user's explicit approval.
8. Report:
   - rounds run;
   - bugs found and fixed (branch and commit);
   - harness-only fixes;
   - anything left unfixed, and why.

## Extending the harness

When a new feature lands or is ported, add coverage before looping:
- **A user-level step for `round.sh`:** add `(defun demo-N () "doc" ...)` to `demo.el` (or a new `*.el` file loaded by the script) and a `step demo-N [timeout]` line to `round.sh`. Use `wait_for 'FORM'` for async work.
  - Steps should act like a user: `demo-key "C-c C-q x"` runs the binding (and checks it is bound), `demo-show` switches buffers.
  - Steps return a small summary that is worth diffing.
- **A separate scenario:** copy the shape of `xprof.sh`: kill, `./rebuild.sh`, load the `.el` helpers, then `echo "=== title"; $E '(...)'; errs` per stage. Add the script to the list in `all.sh`.
- **Queries:** add them to `pack/`. `XRay.ql` is reset from `XRay.ql.orig` before each script, because the x-ray scripts edit it.
- Then run `.github/skills/emacs-codeql-fixpoint/save.sh` so the changes survive the next `/tmp` purge, and commit them.

## Gotchas

- **Never put `!` inside double quotes in bash** (e.g. `"!!!"`). History expansion silently drops the whole command, so a scan can "pass" without having run.
- Kill processes by PID only. To stop the playground: `timeout 20 emacsclient -s ecql-cfg --eval '(kill-emacs)'`.
- `e.sh FORM [timeout]` prints the form's value. Non-ASCII inside `--eval` forms is unreliable, so put such helpers in the `.el` files.
- When results are huge, `emacsclient` prints them in chunks that show up as `Unknown message`. That is noise. A chunk can split a UTF-8 character, so `scan.sh` and `diff.sh` read the logs in the C locale (otherwise `sed` stops at the bad byte and `grep` may call the log binary).
- The first x-ray compile takes about 16 s and the first cold run about 15 s. The waits in the scripts allow for this.
- Raw results/x-ray behavior depends on the CLI and `codeql/javascript-all` versions (e.g. 2.27.4 emits `overlayLocal`/`suppressTypeErrors` lines in DIL). A diff right after a CLI or pack upgrade may be environmental.
- `overlay.el` doesn't load `ql-tree-sitter.el`: its `tsc` module may be built for another architecture (an arm64 dylib in a straight build shared with an x86_64 Mac).
- `overlay.el` turns save-place off and points `save-place-file` into `state/`. Otherwise point is restored from earlier rounds, which makes the logs nondeterministic and fills the user's `~/.emacs.d/places` with `/tmp` paths.
- The user's main Emacs is a separate process. Never send commands to its server.
