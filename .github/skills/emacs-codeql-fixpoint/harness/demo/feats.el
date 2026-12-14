;;; feats.el --- steps for run errors, superseded results, flow exploration, tests, packs  -*- lexical-binding: t -*-
;; Loaded after demo.el and table.el by feats.sh.

(defvar ft-root "/tmp/cfg-pg/")

(defun ft-open (file)
  "Visit pack FILE in the selected window, alone."
  (find-file (concat demo-pack file))
  (delete-other-windows)
  (buffer-name))

(defun ft-do (buffer keys &rest input)
  "Type KEYS in BUFFER, answering its prompts with the INPUT strings."
  (with-current-buffer (demo-show buffer)
    (let ((timer (run-with-timer 20 nil (lambda () (throw 'ft-timeout 'prompt-timeout)))))
      (unwind-protect
          (catch 'ft-timeout
            (setq unread-command-events
                  (apply #'append (mapcar (lambda (s) (append (listify-key-sequence s) '(return))) input)))
            (demo-key keys))
        (cancel-timer timer)
        (setq unread-command-events nil)))))

(defun ft-call (buffer command &rest input)
  "Call COMMAND interactively in BUFFER, answering its prompts with INPUT."
  (with-current-buffer (demo-show buffer)
    (let ((timer (run-with-timer 20 nil (lambda () (throw 'ft-timeout 'prompt-timeout)))))
      (unwind-protect
          (catch 'ft-timeout
            (setq unread-command-events
                  (apply #'append (mapcar (lambda (s) (append (listify-key-sequence s) '(return))) input)))
            (condition-case err
                (progn (call-interactively command) (list command 'ok))
              (error (list command 'error (error-message-string err)))))
        (cancel-timer timer)
        (setq unread-command-events nil)))))

(defun ft-head (buffer &optional n)
  "The first N (6) lines of BUFFER, without properties."
  (and (get-buffer buffer)
       (with-current-buffer buffer
         (save-excursion
           (goto-char (point-min))
           (forward-line (or n 6))
           (split-string (buffer-substring-no-properties (point-min) (point)) "\n" t)))))

(defun ft-header (buffer)
  (and (get-buffer buffer)
       (with-current-buffer buffer
         (and header-line-format
              (let ((h (format-mode-line header-line-format nil nil (current-buffer))))
                (substring-no-properties h 0 (min 160 (length h))))))))

(defun ft-results (name)
  "The live results buffers whose name starts with that of query NAME."
  (mapcar #'buffer-name
          (cl-remove-if-not (lambda (b) (string-prefix-p (concat "* codeql-org-results:" name) (buffer-name b)))
                            (buffer-list))))

(defun ft-said (re)
  "Whether a *Messages* line since the last step matches RE."
  (with-current-buffer "*Messages*"
    (save-excursion
      (goto-char (point-max))
      (and (re-search-backward re (max (point-min) (min demo-messages-mark (point-max))) t) t))))

(defun ft-server-of (file)
  (with-current-buffer (find-file-noselect (concat demo-pack file))
    (and codeql--query-server (jsonrpc-running-p codeql--query-server) t)))

(defun ft-ready-p (file)
  (with-current-buffer (find-file-noselect (concat demo-pack file))
    (and codeql--query-server (jsonrpc-running-p codeql--query-server)
         codeql--active-database t)))

;;; stages

(defun ft-start ()
  "Open Small.ql and start its server."
  (ft-open "Small.ql")
  (list (demo-key "C-c C-q r") (codeql-query-server-start) 'started))

(defun ft-register ()
  (with-current-buffer (demo-show "Small.ql")
    (codeql-query-server-register-database demo-db)
    (list codeql--active-database (codeql--control-panel-status))))

(defun ft-run-error ()
  "Run Models.ql, whose extensible predicate has no rows anywhere."
  (ft-open "Models.ql")
  (demo-key "C-c C-q r"))

(defun ft-run-error-shown ()
  (list :buffers (mapcar #'buffer-name
                         (cl-remove-if-not (lambda (b) (string-match-p "codeql-run-error" (buffer-name b)))
                                           (buffer-list)))
        :windows (mapcar (lambda (w) (buffer-name (window-buffer w))) (window-list))
        :head (ft-head "* codeql-run-error:Models.ql *" 12)))

(defun ft-supersede-1 ()
  "Run Small.ql: the first results."
  (ft-open "Small.ql")
  (demo-key "C-c C-q r"))

(defun ft-supersede-2 ()
  "Run Small.ql again, with its first results shown."
  (ft-open "Small.ql")
  (list (ft-results "Small.ql")
        (demo-key "C-c C-q r")))

(defun ft-supersede-shown ()
  (list :results (ft-results "Small.ql")
        :headers (mapcar #'ft-header (ft-results "Small.ql"))
        :windows (mapcar (lambda (w) (buffer-name (window-buffer w))) (window-list))))

(defun ft-confirm ()
  "Sort the 60k rows of Table.ql: held for a key."
  (setq tbl-query "Table.ql")
  (let ((buf (tbl-buf)))
    (list (ft-do buf "C-c C-s" "kind,len")
          (current-message)
          (plist-get (tbl-state) :sort))))

(defun ft-confirm-proceed ()
  (let ((buf (tbl-buf)))
    (list (ft-do buf "C-c C-y")
          (plist-get (tbl-state) :sort)
          (tbl-table nil 3))))

(defun ft-open-source ()
  "Open flow.js from a Paths.ql result link."
  (let ((results (demo-results-buffer "Paths.ql")))
    (demo-show results)
    (delete-other-windows)
    (goto-char (point-min))
    (re-search-forward "\\[\\[codeql:" nil t)
    (condition-case err (org-open-at-point) (error (list 'error (error-message-string err))))
    (list (buffer-name) (line-number-at-pos)
          (and codeql--org-query-buffer (buffer-name codeql--org-query-buffer)))))

(defun ft-explore (re &optional region)
  "Explore flow from the first match of RE in flow.js, or from its REGION group."
  (with-current-buffer (demo-show (get-file-buffer demo-src))
    (deactivate-mark)
    (goto-char (point-min))
    (re-search-forward re)
    (if region
        (progn (goto-char (match-beginning region)) (push-mark (match-end region) t t))
      (goto-char (match-beginning 0)))
    (prog1 (list (line-number-at-pos) (current-column)
                 (ft-call (current-buffer) #'codeql-explore-flow))
      (deactivate-mark))))

(defun ft-explored ()
  (let ((b (car (cl-remove-if-not (lambda (n) (string-match-p "(flow from" n)) (ft-results "Paths.ql")))))
    (list :buffer b
          :head (and b (with-current-buffer b
                         (save-excursion (goto-char (point-min))
                                         (and (re-search-forward "^\\*\\* " nil t)
                                              (buffer-substring-no-properties (line-beginning-position)
                                                                              (line-end-position)))))))))

(defun ft-explore-graph ()
  (let ((b (car (cl-remove-if-not (lambda (n) (string-match-p "(flow from" n)) (ft-results "Paths.ql")))))
    (with-current-buffer (demo-show b)
      (goto-char (point-min))
      (let ((current-prefix-arg '(4)))
        (list (ft-call b #'codeql-results-path-graph)
              (buffer-name (window-buffer (selected-window)))
              (with-current-buffer (window-buffer (selected-window))
                (list (and (boundp 'codeql--graph-nodes) (length codeql--graph-nodes))
                      (ft-header (current-buffer)))))))))

(defun ft-local-flow ()
  "Draw the local flow graph of sumTo."
  (with-current-buffer (demo-show (get-file-buffer demo-src))
    (delete-other-windows)
    (goto-char (point-min))
    (re-search-forward "total \\+= i")
    (ft-call (current-buffer) #'codeql-view-local-flow)))

(defun ft-local-flow-shown ()
  (let ((b (get-buffer "*codeql-graph: local-flow-graph*")))
    (list :buffer (and b (buffer-name b))
          :header (and b (ft-header b))
          :lines (and b (with-current-buffer b (count-lines (point-min) (point-max)))))))

(defun ft-resolve-error ()
  "Run Small.ql, resolved by its earlier runs, with a second pack of its name in the workspace."
  (ft-open "Small.ql")
  (demo-key "C-c C-q r"))

(defun ft-tests ()
  "Run the QL tests of the test directory."
  (find-file (concat ft-root "tests/Small/test.js"))
  (delete-other-windows)
  (ft-call (current-buffer) #'codeql-test-run))

(defun ft-test-report ()
  (let ((b (ft-test-report-buffer)))
    (list :buffer (and b (buffer-name b))
          :header (and b (ft-header b))
          :head (and b (ft-head b 10)))))

(defun ft-test-report-buffer ()
  (cl-find-if (lambda (b) (with-current-buffer b (derived-mode-p 'codeql-test-mode))) (buffer-list)))

(defun ft-test-done ()
  (let ((b (ft-test-report-buffer)))
    (and b (with-current-buffer b
             (and (plist-get codeql--test-state :exit)
                  (not (plist-get codeql--test-state :process)) t)))))

(defun ft-test-accept ()
  (let ((b (ft-test-report-buffer)))
    (with-current-buffer (demo-show b)
      (goto-char (point-min))
      (list (ft-call b #'codeql-test-next)
            (ft-call b #'codeql-test-accept)
            (file-exists-p (concat ft-root "tests/Small/Small.expected"))))))

(defun ft-test-rerun ()
  (ft-call (ft-test-report-buffer) #'codeql-test-rerun))

(defun ft-pack-install ()
  (ft-open "Small.ql")
  (ft-call (current-buffer) #'codeql-pack-install))

(defun ft-pack-buffer ()
  (cl-find-if (lambda (b) (string-match-p "codeql-pack" (buffer-name b))) (buffer-list)))

(defun ft-pack-done ()
  (let ((b (ft-pack-buffer)))
    (and b (with-current-buffer b
             (and codeql--pack-state (not (plist-get codeql--pack-state :process))
                  (> (length (plist-get codeql--pack-state :output)) 0) t)))))

(defun ft-pack-shown ()
  (let ((b (ft-pack-buffer)))
    (list :buffer (and b (buffer-name b)) :header (and b (ft-header b)) :head (and b (ft-head b 8)))))

(defun ft-stuck ()
  "Run Clash.ql, whose sinkModel clashes with the data extensions."
  (ft-open "Clash.ql")
  (demo-key "C-c C-q r"))

(defun ft-cancel ()
  (ft-call (get-buffer "Clash.ql") #'codeql-query-server-cancel-query))

(defun ft-restart ()
  (ft-call (get-buffer "Clash.ql") #'codeql-query-server-restart ""))

(defun ft-after-restart ()
  (ft-open "Small.ql")
  (list codeql--active-database (demo-key "C-c C-q r")))
