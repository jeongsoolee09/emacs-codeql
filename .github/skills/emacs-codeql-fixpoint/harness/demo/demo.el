;;; demo.el --- scripted playground demo  -*- lexical-binding: t; -*-
;; Load in the playground: each (demo-N) does one user-level step and
;; returns a summary; (demo-errors) returns the error-ish *Messages* lines
;; since the last call.

(require 'cl-lib)

(defvar demo-messages-mark 1)
(defvar demo-pack "/tmp/cfg-pg/pack/")
(defvar demo-db "/tmp/cfg-pg/db")
(defvar demo-src
  ;; the archive has the true path of the source, /private/tmp/... on macOS
  (concat "/tmp/cfg-pg/db/src" (file-truename "/tmp/cfg-pg/src/flow.js")))

(setq debug-on-error nil)

(defvar demo-said nil
  "The *Messages* lines of the last stretch `demo-errors' looked at.")

(defun demo-errors ()
  "The *Messages* lines since the last call that look like problems.
All the lines since the last call are kept in `demo-said'."
  (with-current-buffer "*Messages*"
    (let ((lines (split-string (buffer-substring-no-properties
                                (max (point-min) (min demo-messages-mark (point-max))) (point-max))
                               "\n" t)))
      (setq demo-messages-mark (point-max)
            demo-said lines)
      (cl-remove-if-not
       (lambda (line)
         (string-match-p "error\\|Error\\|wrong\\|Wrong\\|invalid\\|Invalid\\|void\\|failed\\|Failed\\|args-out-of-range\\|nil, nil" line))
       lines))))

(defun demo-said ()
  "What the user was told in the echo area during the last step, as `demo-errors' saw it.
For reading the logs for guesswork: a step that does nothing should say why."
  (mapcar (lambda (l) (truncate-string-to-width l 160 nil nil "…"))
          (cl-remove-if (lambda (l) (string-match-p "Using LSP server cmd\\|progressUpdated\\|newer than byte-compiled\\|^Loading \\|^Saving file\\|^Wrote " l))
                        demo-said)))

(defun demo-show (buffer)
  "Show BUFFER in the selected window like a user would."
  (switch-to-buffer (if (stringp buffer) (get-buffer buffer) buffer))
  (current-buffer))

(defun demo-key (keys)
  "Run the command KEYS is bound to in the current buffer, like typing it."
  (let ((cmd (key-binding (kbd keys))))
    (unless (commandp cmd) (error "%s is unbound (%S)" keys cmd))
    (setq this-command cmd last-command-event (aref (kbd keys) (1- (length (kbd keys)))))
    (condition-case err
        (progn (call-interactively cmd) (list keys cmd 'ok))
      (error (list keys cmd 'error (error-message-string err))))))

(defun demo-graph-state ()
  (list :selected codeql--graph-selected
        :label (and codeql--graph-selected (codeql--graph-text-label codeql--graph-selected))
        :trail codeql--graph-trail
        :collapsed codeql--graph-collapsed
        :point-node (get-text-property (point) 'codeql-graph-node)
        :char (char-to-string (char-after))))

(defun demo-1 ()
  "Open Scratch.ql; run without a server should fail gracefully."
  (find-file (concat demo-pack "Scratch.ql"))
  (list major-mode
        (lookup-key (current-local-map) (kbd "C-c C-q"))
        (key-binding (kbd "C-c C-q r"))
        (demo-key "C-c C-q r")
        (codeql--control-panel-status)))

(defun demo-2 ()
  "Start the server (async)."
  (demo-show "Scratch.ql")
  (codeql-query-server-start)
  'started)

(defun demo-server-ready ()
  (with-current-buffer "Scratch.ql"
    (and codeql--query-server (jsonrpc-running-p codeql--query-server))))

(defun demo-3 ()
  "Register the database."
  (with-current-buffer (demo-show "Scratch.ql")
    (codeql-query-server-register-database demo-db)
    (list codeql--active-database codeql--active-database-language
          (codeql--control-panel-status))))

(defun demo-4 ()
  "Run Scratch.ql."
  (demo-show "Scratch.ql")
  (demo-key "C-c C-q r"))

(defun demo-results-buffer (name)
  (cl-find-if (lambda (b) (string-match-p (concat "codeql-org-results:" (regexp-quote name) " \\*\\'")
                                          (buffer-name b)))
              (buffer-list)))

(defun demo-5 ()
  "Look at Scratch results; open Paths.ql and run it."
  (let ((results (demo-results-buffer "Scratch.ql")))
    (prog1 (list (and results (buffer-name results))
                 (and results (with-current-buffer results
                                (buffer-substring-no-properties (point-min) (min (point-max) 600)))))
      (find-file (concat demo-pack "Paths.ql"))
      (demo-show "Paths.ql"))))

(defun demo-6 ()
  "Paths.ql shares the server? run it."
  (with-current-buffer (demo-show "Paths.ql")
    (list (and codeql--query-server t) codeql--active-database
          (demo-key "C-c C-q r"))))

(defun demo-7 ()
  "Path results: go to a step, build the path graph."
  (let ((results (demo-results-buffer "Paths.ql")))
    (demo-show results)
    (goto-char (point-min))
    (re-search-forward "^ +[0-9]+\\. " nil t)
    (list (buffer-substring-no-properties (line-beginning-position) (line-end-position))
          (condition-case err (progn (call-interactively #'codeql-results-path-graph)
                                     (with-current-buffer (window-buffer (selected-window))
                                       (list (buffer-name) (demo-graph-state)
                                             (buffer-substring-no-properties (point-min) (point-max)))))
            (error (list 'error (error-message-string err)))))))

(defun demo-8 ()
  "Navigate the path graph: n n p, RET, follow source."
  (let ((graph (cl-find-if (lambda (b) (string-prefix-p "*codeql-graph: paths-" (buffer-name b)))
                           (buffer-list))))
    (with-current-buffer (demo-show graph)
      (list (demo-key "j") (demo-graph-state)
            (demo-key "j") (demo-graph-state)
            (demo-key "k") (demo-graph-state)
            (demo-key "l") (demo-graph-state)
            (codeql--graph-header-line)
            (mapcar (lambda (w) (buffer-name (window-buffer w))) (window-list))
            (demo-key "RET")
            (buffer-name (window-buffer (selected-window)))
            (line-number-at-pos)))))

(defun demo-9 ()
  "Open flow.js from a result link."
  (let ((results (demo-results-buffer "Scratch.ql")))
    (demo-show results)
    (goto-char (point-min))
    (re-search-forward "\\[\\[codeql:" nil t)
    (condition-case err (org-open-at-point) (error (list 'error (error-message-string err))))
    (list (buffer-name) (buffer-file-name) (line-number-at-pos)
          (and (boundp 'codeql--org-query-buffer) codeql--org-query-buffer
               (buffer-name codeql--org-query-buffer)))))

(defun demo-10 ()
  "AST graph of flow.js (async)."
  (with-current-buffer (demo-show (get-file-buffer demo-src))
    (goto-char (point-min))
    (search-forward "greeting =")
    (codeql-view-ast-graph)
    'requested))

(defun demo-ast-graph ()
  (get-buffer "*codeql-graph: ast-flow.js*"))

(defun demo-11 ()
  "AST graph shown; selection is innermost node at point; sync; search; collapse."
  (let ((graph (demo-ast-graph))
        (src (get-file-buffer demo-src)))
    (list
     :windows (mapcar (lambda (w) (buffer-name (window-buffer w))) (window-list))
     :initial (with-current-buffer graph (demo-graph-state))
     :sync (progn
             (select-window (get-buffer-window src))
             (goto-char (point-min)) (search-forward "return")
             (run-hooks 'post-command-hook)
             (list (point) (with-current-buffer graph (demo-graph-state))))
     :search (progn
               (select-window (get-buffer-window graph))
               (let ((unread-command-events (append (kbd "Lit C-s RET") nil)))
                 (demo-key "s"))
               (demo-graph-state))
     :collapse (progn (codeql--graph-select 0)
                      (list (demo-key "TAB") (demo-graph-state)
                            (buffer-substring-no-properties (point-min) (min (point-max) 200))))
     :expand (list (demo-key "<backtab>") codeql--graph-collapsed))))

(defun demo-12 ()
  "CFG of the function at point (async)."
  (with-current-buffer (demo-show (get-file-buffer demo-src))
    (delete-other-windows)
    (goto-char (point-min))
    (search-forward "greeting =")
    (codeql-view-cfg)
    'requested))

(defun demo-13 ()
  "CFG graph: navigate, cycle formats."
  (let ((graph (cl-find-if (lambda (b) (string-match-p "^\\*codeql-graph: print-cfg" (buffer-name b)))
                           (buffer-list))))
    (with-current-buffer (demo-show graph)
      (list (buffer-name)
            (demo-graph-state)
            (demo-key "j") (demo-key "J") (demo-graph-state)
            (demo-key "TAB") (demo-graph-state)
            (demo-key "f") codeql--graph-format
            (demo-key "f") codeql--graph-format
            (demo-key "f") codeql--graph-format
            (demo-key "f") codeql--graph-format
            (buffer-substring-no-properties (point-min) (min (point-max) 300))))))

(defun demo-14 ()
  "AST org viewer, and transient control panel."
  (with-current-buffer (demo-show (get-file-buffer demo-src))
    (delete-other-windows)
    (codeql-view-ast)
    'requested))

(provide 'demo)

;;; round 2 edge cases

(defun demo-15 ()
  "CFG at point inside the if of sign (async)."
  (with-current-buffer (demo-show (get-file-buffer demo-src))
    (delete-other-windows)
    (goto-char (point-min))
    (search-forward "x > 0")
    (backward-char 3)
    (codeql-view-cfg)
    (list (point) 'requested)))

(defun demo-16 ()
  "CFG selection, fast f f, follow."
  (with-current-buffer (demo-show "*codeql-graph: print-cfg*")
    (list (demo-graph-state)
          (demo-key "f") (demo-key "f") codeql--graph-format
          (progn (accept-process-output nil 1) codeql--graph-format)
          (demo-key "f") (demo-key "f") (demo-key "f")
          (progn (accept-process-output nil 1) codeql--graph-format)
          (demo-graph-state)
          (demo-key "j") (demo-key "l") (demo-graph-state)
          (demo-key "J") (demo-graph-state)
          (demo-key "K") (demo-graph-state))))

(defun demo-17 ()
  "Kill the AST graph while the source sync hook is live, then move in the source."
  (let ((src (get-file-buffer demo-src)))
    (when (demo-ast-graph) (kill-buffer (demo-ast-graph)))
    (with-current-buffer (demo-show src)
      (goto-char (point-min))
      (forward-line 3)
      (run-hooks 'post-command-hook)
      (list (memq 'codeql--sync-src-to-ast-graph post-command-hook)
            codeql--ast-graph-buffer))))

(defun demo-18 ()
  "AST graph again, then collapse the node of point and move point inside it (async part 1)."
  (with-current-buffer (demo-show (get-file-buffer demo-src))
    (delete-other-windows)
    (goto-char (point-min))
    (search-forward "total += i")
    (codeql-view-ast-graph)
    'requested))

(defun demo-19 ()
  (let ((graph (demo-ast-graph))
        (src (get-file-buffer demo-src)))
    (list
     :initial (with-current-buffer graph (demo-graph-state))
     :collapse-root (with-current-buffer graph
                      (select-window (get-buffer-window graph))
                      (demo-key "K")
                      (list (demo-graph-state) (demo-key "TAB") (demo-graph-state)))
     :sync-into-collapsed (progn
                            (select-window (get-buffer-window src))
                            (goto-char (point-min)) (search-forward "total += i")
                            (run-hooks 'post-command-hook)
                            (with-current-buffer graph (demo-graph-state)))
     :search-hidden (with-current-buffer graph
                      (select-window (get-buffer-window graph))
                      (let ((unread-command-events (append (kbd "UpdateExpr RET") nil)))
                        (demo-key "/"))
                      (demo-graph-state))
     :format-roundtrip (with-current-buffer graph
                         (list (demo-key "f") (demo-key "f") (demo-key "f")
                               (progn (accept-process-output nil 1) (demo-key "f"))
                               codeql--graph-format (demo-graph-state)))
     :revert (with-current-buffer graph
               (list (demo-key "g r") (demo-graph-state))))))

(defun demo-20 ()
  "Stop the shared server from Scratch.ql."
  (with-current-buffer (demo-show "Scratch.ql")
    (codeql-transient-query-server-stop)
    'stopping))

(defun demo-21 ()
  "Commands fail gracefully without a server; graphs still navigate."
  (list (with-current-buffer (demo-show "Scratch.ql")
          (list (codeql--control-panel-status) (demo-key "C-c C-q r")))
        (with-current-buffer (demo-show "Paths.ql")
          (list (codeql--control-panel-status) (demo-key "C-c C-q r")))
        (with-current-buffer (demo-show "*codeql-graph: print-cfg*")
          (setq codeql--graph-format "text")
          (codeql--graph-render)
          (list (demo-key "j") (demo-graph-state) (demo-key "RET")
                (buffer-name (window-buffer (selected-window)))
                (line-number-at-pos)))))

(defun demo-22 ()
  "Restart the server from Paths.ql and re-register; run again."
  (with-current-buffer (demo-show "Paths.ql")
    (codeql-query-server-start)
    'started))

;;; round 4: everyday flows

(defun demo-23 ()
  "Quick eval count and quick eval of isSource in Paths.ql (async)."
  (with-current-buffer (demo-show "Paths.ql")
    (goto-char (point-min))
    (search-forward "predicate isSource")
    (backward-char 3)
    (list (demo-key "C-c C-q n"))))

(defun demo-24 ()
  (with-current-buffer (demo-show "Paths.ql")
    (goto-char (point-min))
    (search-forward "predicate isSource")
    (backward-char 3)
    (list (demo-key "C-c C-q e"))))

(defun demo-25 ()
  "Query history with the prompt answered by the first entry."
  (with-current-buffer (demo-show "Paths.ql")
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt collection &rest _) (car (all-completions "" collection)))))
      (list (demo-key "C-c C-q h") (buffer-name (window-buffer (selected-window)))))))

(defun demo-26 ()
  "Control panel shows status; quit it."
  (with-current-buffer (demo-show "Paths.ql")
    (let ((key (key-description (where-is-internal 'codeql-transient-query-server-interact nil t))))
      (call-interactively 'codeql-transient-query-server-interact)
      (prog1 (list key
                   (and (get-buffer " *transient*")
                        (with-current-buffer " *transient*"
                          (buffer-substring-no-properties 1 (min (point-max) 800)))))
        (transient-quit-all)))))

(defun demo-27 ()
  "Database grep for console.log."
  (with-current-buffer (demo-show "Paths.ql")
    (let ((xref-show-xrefs-function #'xref--show-xref-buffer))
      (codeql-database-grep "console\\.log"))
    (list (buffer-name (window-buffer (selected-window)))
          (with-current-buffer (window-buffer (selected-window))
            (buffer-substring-no-properties 1 (min (point-max) 400))))))

(defun demo-28 ()
  "Path graph off a result, quit and reopen the graph, graph from the header."
  (let ((results (demo-results-buffer "Paths.ql")))
    (with-current-buffer (demo-show results)
      (delete-other-windows)
      (goto-char (point-min))
      (list
       :off-result (condition-case err (progn (call-interactively #'codeql-results-path-graph) 'no-error)
                     (error (error-message-string err)))
       :reopen (progn
                 (goto-char (point-min))
                 (re-search-forward "^ +3\\. " nil t)
                 (call-interactively #'codeql-results-path-graph)
                 (set-buffer (window-buffer (selected-window)))
                 (let ((graph (current-buffer)))
                   (list (buffer-name) (demo-graph-state)
                         (let ((q (key-binding (kbd "q"))))
                           (if (memq q '(quit-window codeql-graph-quit))
                               (demo-key "q")
                             (list 'q-bound-to q)))
                         (buffer-name (window-buffer (selected-window)))
                         (progn (demo-show results)
                                (call-interactively #'codeql-results-path-graph)
                                (set-buffer (window-buffer (selected-window)))
                                (list (eq graph (current-buffer)) (demo-graph-state))))))))))

(defun demo-29 ()
  "What the extra Paths.ql results buffers hold."
  (mapcar (lambda (b)
            (with-current-buffer b
              (list (buffer-name)
                    (save-excursion
                      (goto-char (point-min))
                      (and (re-search-forward "^\\* Results" nil t)
                           (buffer-substring-no-properties (line-beginning-position)
                                                           (min (point-max) (+ (point) 300))))))))
          (cl-remove-if-not (lambda (b) (string-match-p "codeql-org-results:Paths" (buffer-name b)))
                            (buffer-list))))

;;; prompt trap: a prompt with no queued input is recorded and turned into an error

(defvar demo-prompts nil)

(defun demo--trap (orig &rest args)
  (if unread-command-events
      (apply orig args)
    (let ((bt (with-output-to-string (backtrace))))
      (push (list (car args) (substring bt 0 (min 2500 (length bt)))) demo-prompts)
      (error "demo: unexpected prompt %S" (car args)))))

(dolist (fn '(read-from-minibuffer completing-read read-string read-regexp
              y-or-n-p yes-or-no-p read-char-choice read-multiple-choice))
  (advice-add fn :around #'demo--trap))

(defun demo-prompts ()
  (prog1 (mapcar (lambda (p) (list (car p) (cadr p))) demo-prompts)
    (setq demo-prompts nil)))
