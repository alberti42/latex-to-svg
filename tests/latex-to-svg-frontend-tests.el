;;; latex-to-svg-frontend-tests.el --- Tests for latex-to-svg-frontend -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Andrea Alberti

;; Author: Andrea Alberti <a.alberti82@gmail.com>
;; Maintainer: Andrea Alberti <a.alberti82@gmail.com>
;; Assisted-by: Claude:claude-opus-4-8
;; URL: https://github.com/alberti42/latex-to-svg

;;; Commentary:
;;
;; Run via:
;;
;;   emacs -batch -l ert -l tests/latex-to-svg-frontend-tests.el \
;;         -f ert-run-tests-batch-and-exit
;;
;; The backend (`latex-to-svg-backend') is stubbed to return a synchronous fake image,
;; so no TeX toolchain or graphical display is needed.  Math detection is a
;; regexp scanner, so most tests run in a plain temp buffer with no tree-sitter
;; grammar required; only the minor-mode enable/disable test needs a real
;; Markdown major mode.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'lisp-mnt)
;; `display-warning' is autoloaded, and `cl-letf' resolving that autoload loads
;; warnings.el, which redefines it -- clobbering a stub installed in the same
;; `cl-letf'.  Load it up front so stubbing it is deterministic.
(require 'warnings)

(add-to-list 'load-path
             (expand-file-name ".." (file-name-directory
                                     (or load-file-name buffer-file-name))))

;; `latex-to-svg-backend' (the backend) is a sibling repo; add it to `load-path' so the
;; module's `(require 'latex-to-svg-backend)' resolves when running from a checkout.
(let ((dir (or (getenv "LATEX_TO_SVG_DIR")
               (expand-file-name "../../latex-to-svg-backend"
                                 (file-name-directory
                                  (or load-file-name buffer-file-name))))))
  (when (file-directory-p dir)
    (add-to-list 'load-path dir)))

;; AUCTeX is optional: the LaTeX adaptor's tests that need it skip
;; themselves without it.  Point `AUCTEX_DIR' at an AUCTeX checkout or build
;; to run them.
(when-let* ((dir (getenv "AUCTEX_DIR")))
  (add-to-list 'load-path dir))

(defconst l2sf-tests--book
  (expand-file-name "fixtures/latex-book/"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "A LaTeX book with two `\\include'd chapters, and the `.aux' files LaTeX
wrote for it (with hyperref, cleveref and `\\numberwithin').  To write
them again: `latex main.tex' twice in that directory, keeping only the
`.aux' files.")

(require 'latex-to-svg-backend)
(require 'latex-to-svg-frontend)
(require 'latex-to-svg-for-markdown)
(require 'latex-to-svg-for-org)
(require 'latex-to-svg-for-latex)
(require 'latex-to-svg-for-gnus)
(require 'latex-to-svg-for-elfeed)
;; Built-in; defines `gnus-article-mode' and `article-emphasize' for the Gnus
;; adaptor's tests.
(require 'gnus-art)
;; Built-in; defines `latex-mode' and `latex-mode-hook' for the LaTeX adaptor's tests.
(require 'tex-mode)
;; Built-in on Emacs 31+; only needed for the minor-mode enable/disable test,
;; which skips itself when it (or the `markdown' grammar) is unavailable.
(require 'markdown-ts-mode nil t)
;; Declared for an Emacs without it, on which that test skips itself: the
;; test binds the hook dynamically and calls the mode.
(defvar markdown-ts-mode-hook)
;; A test binds it dynamically before Org is loaded.
(defvar org-emphasis-alist)
(defvar org-startup-with-latex-preview)
;; Buffer-local in their modes; tests set them without loading them.
(defvar markdown-hide-markup)
(defvar markdown-ts-hide-markup)
(declare-function markdown-ts-mode "markdown-ts-mode")
;; From MELPA, not built in: the Elfeed adaptor's tests skip themselves
;; without it.  They bind these dynamically and call the mode.
(require 'elfeed-show nil t)
(defvar elfeed-show-mode-hook)
(defvar elfeed-show-update-hook)
(defvar elfeed-show-refresh-function)
(declare-function elfeed-show-mode "elfeed-show")
(declare-function elfeed-show-refresh "elfeed-show")

;; --- Stub the backend: synchronous, deterministic, no TeX / no display -------

(defvar l2sf-tests--image 'fake-image)


;; What the stubbed backend returns and records; `l2sf-tests--with-stub'
;; binds each of them.
(defvar l2sf-tests--appearance)
(defvar l2sf-tests--invalidated)
(defvar l2sf-tests--invalidated-engines)
(defvar l2sf-tests--formats-invalidated)
(defvar l2sf-tests--metadata)
(defvar l2sf-tests--metadata-engines)
(defvar l2sf-tests--last-rescale)
(defvar l2sf-tests--last-args)
(defvar l2sf-tests--calls)
(defvar l2sf-tests--cancelled nil
  "The callbacks the stubbed `latex-to-svg-backend-cancel' was given.")
(defvar l2sf-tests--engine-used)

(defconst l2sf-tests--failure
  '(:kind formula :engine latex :message "Undefined control sequence."
    :line 1 :column 13 :log "/cache/key.log" :program nil)
  "The plist the backend gives for `$\\notacommand$'.")

(defun l2sf-tests--check-colors (args)
  "Signal an error unless ARGS meet `latex-to-svg-backend' 0.15.0.
That is: `:color' and `:background' are nil or `#rrggbb' strings,
`:x-height' is nil or a positive number, and `:color' is non-nil
whenever `:x-height' is.  The removed `:font-height' and `:font-size'
are an error.  `:callback' takes one argument, the outcome."
  (when-let* ((callback (plist-get args :callback))
              (arity (func-arity callback))
              ((not (and (<= (car arity) 1)
                         (or (eq (cdr arity) 'many) (>= (cdr arity) 1))))))
    (error ":callback does not take one argument: %S" arity))
  (dolist (key '(:font-height :font-size))
    (when (plist-member args key)
      (error "%s is removed: pass :x-height" key)))
  (let ((hex "\\`#[[:xdigit:]]\\{6\\}\\'"))
    (dolist (key '(:color :background))
      (let ((value (plist-get args key)))
        (when (and value (not (and (stringp value) (string-match-p hex value))))
          (error "%s is not a #rrggbb string: %S" key value))))
    (let ((x-height (plist-get args :x-height)))
      (unless (or (null x-height) (and (numberp x-height) (> x-height 0)))
        (error ":x-height is not a positive number: %S" x-height))
      (when (and x-height (not (plist-get args :color)))
        (error ":color is nil with :x-height %S" x-height)))))

(defmacro l2sf-tests--with-stub (&rest body)
  "Run BODY with the backend stubbed to return `l2sf-tests--image'.
The stub signals as the backend does when the colors break its contract
\(`l2sf-tests--check-colors')."
  (declare (indent 0) (debug t))
  `(let ((l2sf-tests--appearance '("#000" "#fff" 20))
         (l2sf-tests--invalidated nil)
         (l2sf-tests--invalidated-engines nil)
         (l2sf-tests--formats-invalidated 0)
         (l2sf-tests--metadata nil)
         (l2sf-tests--metadata-engines nil)
         (l2sf-tests--last-rescale nil)
         (l2sf-tests--last-args nil)
         (l2sf-tests--calls nil)
         (l2sf-tests--engine-used nil)
         (l2sf-tests--cancelled nil)
         (latex-to-svg-backend-metadata-prefix nil))
     (cl-letf (((symbol-function 'latex-to-svg-backend)
                (lambda (latex &rest args)
                  (l2sf-tests--check-colors args)
                  (setq l2sf-tests--last-rescale (plist-get args :rescale-by)
                        l2sf-tests--last-args args)
                  (push (cons latex (plist-get args :engine)) l2sf-tests--calls)
                  l2sf-tests--image))
               ((symbol-function 'latex-to-svg-backend-engine-used)
                (lambda (_latex &optional engine _fallback)
                  (or l2sf-tests--engine-used engine)))
               ((symbol-function 'latex-to-svg-frontend--appearance)
                (lambda (&optional _buffer) l2sf-tests--appearance))
               ;; Batch has no graphical frame, which would close the gate.
               ((symbol-function 'latex-to-svg-frontend--graphical-p)
                (lambda () t))
               ((symbol-function 'latex-to-svg-backend-metadata)
                (lambda (value &optional engine)
                  (push engine l2sf-tests--metadata-engines)
                  (cdr (assoc value l2sf-tests--metadata))))
               ((symbol-function 'latex-to-svg-backend-invalidate)
                (lambda (latex &optional engine)
                  (push latex l2sf-tests--invalidated)
                  (push engine l2sf-tests--invalidated-engines)))
               ((symbol-function 'latex-to-svg-backend-invalidate-format)
                (lambda () (cl-incf l2sf-tests--formats-invalidated)))
               ((symbol-function 'latex-to-svg-backend-cancel)
                (lambda (callback) (push callback l2sf-tests--cancelled) t)))
       ,@body)))

(defmacro l2sf-tests--md (text &rest body)
  "In a temp buffer containing TEXT, run BODY.
A plain buffer suffices — detection is a regexp scanner."
  (declare (indent 1) (debug t))
  `(with-temp-buffer
     (insert ,text)
     (goto-char (point-min))
     ,@body))

(defun l2sf-tests--overlays ()
  "Return this package's overlays in the current buffer, sorted by start."
  (sort (latex-to-svg-frontend--overlays-in (point-min) (point-max))
        (lambda (a b) (< (overlay-start a) (overlay-start b)))))

(defun l2sf-tests--values (&optional overlays)
  "Return the `-value' property of OVERLAYS (default all)."
  (mapcar (lambda (o) (overlay-get o 'latex-to-svg-frontend-value))
          (or overlays (l2sf-tests--overlays))))

;;;; Detection

(ert-deftest l2sf-detects-fragments-and-environments ()
  ;; The scanner finds inline `$…$' / `\(…\)', display `\[…\]' / `$$…$$', and
  ;; environments, returning each element's verbatim source (delimiters and
  ;; all — exactly what the verbatim backend wants).
  (l2sf-tests--md
      "Inline $E=mc^2$ and \\(a+b\\).\n\nDisplay \\[F=ma\\] then $$g$$\n\n\\begin{equation}\nx=1\n\\end{equation}\n"
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("$E=mc^2$"
                     "\\(a+b\\)"
                     "\\[F=ma\\]"
                     "$$g$$"
                     ;; Unlike Org's `latex-environment', our record keeps no
                     ;; trailing newline — bounds cover exactly the source.
                     "\\begin{equation}\nx=1\n\\end{equation}")))))

(defun l2sf-tests--span-texts (spans)
  "Return (KIND TEXT) for each of SPANS, (KIND START END) lists."
  (mapcar (lambda (s)
            (list (nth 0 s) (buffer-substring-no-properties (nth 1 s) (nth 2 s))))
          spans))

(ert-deftest l2sf-spans ()
  "`latex-to-svg-frontend-spans' returns the spans overlapping the range
with their kind, from the blank-line blocks around it, without excluded
regions."
  (l2sf-tests--md
      (concat "a $x$ \\(y\\) $$z$$ \\[w\\]\n\n"
              "\\begin{equation}\ny\n\\end{equation}\n\n"
              "see \\eqref{e}, $\\ref{e}$ CODE $z$\n")
    (setq-local latex-to-svg-frontend-exclude-function
                (lambda (_beg _end)
                  (save-excursion
                    (goto-char (point-min))
                    (when (search-forward "CODE" nil t)
                      (list (cons (match-beginning 0) (point-max)))))))
    (should (equal (l2sf-tests--span-texts
                    (latex-to-svg-frontend-spans (point-min) (point-max)))
                   '((inline "$x$") (inline "\\(y\\)")
                     (display "$$z$$") (display "\\[w\\]")
                     (environment "\\begin{equation}\ny\n\\end{equation}")
                     (reference "\\eqref{e}") (reference "$\\ref{e}$"))))
    ;; A range inside an equation of several lines returns all of it.
    (goto-char (point-min))
    (search-forward "\ny\n")
    (should (equal (l2sf-tests--span-texts
                    (latex-to-svg-frontend-spans (- (point) 2) (1- (point))))
                   '((environment "\\begin{equation}\ny\n\\end{equation}"))))
    ;; A range that only touches a span does not overlap it.
    (should-not (latex-to-svg-frontend-spans (+ (point-min) 5)
                                             (+ (point-min) 6)))))

(ert-deftest l2sf-spans-reference-off ()
  "With `latex-to-svg-frontend-detect-references' off, `$\\ref{e}$' is
inline math and a bare `\\ref' is no span."
  (l2sf-tests--md "see \\ref{e} and $\\ref{e}$\n"
    (setq-local latex-to-svg-frontend-detect-references nil)
    (should (equal (l2sf-tests--span-texts
                    (latex-to-svg-frontend-spans (point-min) (point-max)))
                   '((inline "$\\ref{e}$"))))))

(ert-deftest l2sf-span-at ()
  "`latex-to-svg-frontend-span-at' takes START..END, both included, and
prefers the span that starts at POS."
  (l2sf-tests--md "a $x$\\(y\\) b\n"
    (let ((x '(inline 3 6)) (y '(inline 6 11)))
      (should (equal (l2sf-tests--span-texts (list x y))
                     '((inline "$x$") (inline "\\(y\\)"))))
      (should-not (latex-to-svg-frontend-span-at 2))
      (should (equal (latex-to-svg-frontend-span-at 3) x))
      (should (equal (latex-to-svg-frontend-span-at 4) x))
      (should (equal (latex-to-svg-frontend-span-at 6) y))
      (should (equal (latex-to-svg-frontend-span-at 11) y))
      (should-not (latex-to-svg-frontend-span-at 12)))))

(ert-deftest l2sf-spans-cache ()
  "`latex-to-svg-frontend-spans' detects a block once until the text
or a detection option changes."
  (l2sf-tests--md "a $x$ and $y$ b\nc $z$\n\nd $w$\n"
    (let ((calls 0))
      (cl-letf* ((scan (symbol-function 'latex-to-svg-frontend--scan))
                 ((symbol-function 'latex-to-svg-frontend--scan)
                  (lambda (beg end) (cl-incf calls) (funcall scan beg end))))
        (should (equal (latex-to-svg-frontend-spans 1 4) '((inline 3 6))))
        (should (equal (latex-to-svg-frontend-spans 6 20)
                       '((inline 11 14) (inline 19 22))))
        (should (= calls 1))
        ;; `--element-at' takes the records from the same cache.
        (should (equal (latex-to-svg-frontend--math-value
                        (latex-to-svg-frontend--element-at 12))
                       "$y$"))
        (should-not (latex-to-svg-frontend--element-at 8))
        (should (= calls 1))
        ;; Another block.
        (should (equal (latex-to-svg-frontend-spans 26 27) '((inline 26 29))))
        (should (= calls 2))
        ;; An edit.
        (goto-char 1)
        (insert "$v$ ")
        (should (equal (latex-to-svg-frontend-spans 1 8)
                       '((inline 1 4) (inline 7 10))))
        (should (= calls 3))
        ;; A text property is not an edit.
        (put-text-property 1 4 'face 'bold)
        (latex-to-svg-frontend-spans 1 8)
        (should (= calls 3))
        ;; A detection option.
        (let ((latex-to-svg-frontend-detect-dollar-inline nil))
          (should-not (latex-to-svg-frontend-spans 1 8)))
        (should (= calls 4))))))

(ert-deftest l2sf-in-math-p ()
  "`latex-to-svg-frontend-in-math-p' takes START < POS < END, defaults to
point, and leaves out references and code."
  (l2sf-tests--md "a $x$ \\eqref{e} `$c$`\n\\[\ny\n\\]\n"
    (setq-local latex-to-svg-frontend-exclude-function
                #'latex-to-svg-for-markdown--exclusions)
    (should-not (latex-to-svg-frontend-in-math-p 3))
    (should (equal (latex-to-svg-frontend-in-math-p 4) '(inline 3 6)))
    (should (equal (latex-to-svg-frontend-in-math-p 5) '(inline 3 6)))
    (should-not (latex-to-svg-frontend-in-math-p 6))
    (should (latex-to-svg-frontend-span-at 9))
    (should-not (latex-to-svg-frontend-in-math-p 9))
    (search-forward "$c")
    (should-not (latex-to-svg-frontend-in-math-p))
    (search-forward "y")
    (should (eq (car (latex-to-svg-frontend-in-math-p)) 'display))))

(ert-deftest l2sf-exclude-function-honored ()
  ;; The core skips any opener inside a region returned by the buffer-local
  ;; `exclude-function' (grammar-independent: a trivial region-returning fn).
  (l2sf-tests--md "keep $a$ then DROP $b$ end\n"
    (setq-local latex-to-svg-frontend-exclude-function
                (lambda (_beg _end)
                  (save-excursion
                    (goto-char (point-min))
                    (when (search-forward "DROP" nil t)
                      (list (cons (match-beginning 0) (point-max)))))))
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("$a$")))))

(ert-deftest l2sf-scan-advancing-cursor-multiple-regions ()
  ;; The sorted-region advancing cursor must exclude openers inside every code
  ;; region and keep the ones between/after them, across many regions and with
  ;; a nested region (start-sorted, overlapping) thrown in.
  (l2sf-tests--md
      (concat "$a$ CODE1 $skip1$ END "      ; region 1
              "$b$ "                          ; kept, between regions
              "CODE2 $skip2$ NEST $skip3$ END " ; region 2, with a nested region
              "$c$\n")                        ; kept, after all regions
    (setq-local latex-to-svg-frontend-exclude-function
                (lambda (_beg _end)
                  (save-excursion
                    (let (regions)
                      ;; Intentionally return them out of order and with one
                      ;; region nested inside another to exercise the sort +
                      ;; overlap-correctness of the cursor.
                      (goto-char (point-min))
                      (when (search-forward "CODE2" nil t)
                        (let ((b (match-beginning 0)))
                          (search-forward "END" nil t)
                          (push (cons b (point)) regions)))
                      (goto-char (point-min))
                      (when (search-forward "NEST" nil t)
                        (let ((b (match-beginning 0)))
                          (search-forward "skip3$" nil t)
                          (push (cons b (point)) regions))) ; nested in CODE2
                      (goto-char (point-min))
                      (when (search-forward "CODE1" nil t)
                        (let ((b (match-beginning 0)))
                          (search-forward "END" nil t)
                          (push (cons b (point)) regions)))
                      regions))))
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("$a$" "$b$" "$c$")))))

(ert-deftest l2sf-markdown-adaptor-skips-code ()
  ;; The Markdown adaptor's exclude-function skips inline code spans (always)
  ;; and fenced code blocks (when the `markdown' grammar is available).
  (l2sf-tests--md "span `code $skip$` and $a$\n"
    (setq-local latex-to-svg-frontend-exclude-function
                #'latex-to-svg-for-markdown--exclusions)
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("$a$"))))
  (when (and (fboundp 'treesit-available-p) (treesit-available-p)
             (treesit-language-available-p 'markdown))
    (l2sf-tests--md "before $a$\n\n```\ncode $skip$\n```\n\nafter $b$\n"
      (setq-local latex-to-svg-frontend-exclude-function
                  #'latex-to-svg-for-markdown--exclusions)
      (should (equal (mapcar #'latex-to-svg-frontend--math-value
                             (latex-to-svg-frontend--elements (point-min) (point-max)))
                     '("$a$" "$b$"))))))

(ert-deftest l2sf-markdown-code-block-query ()
  ;; The query is compiled once, and finds the code blocks the list query
  ;; finds.  A grammar that does not know its nodes signals at first use:
  ;; the exclusions warn once and fall back to the regexps.
  (skip-unless (and (fboundp 'treesit-available-p) (treesit-available-p)
                    (treesit-language-available-p 'markdown)))
  (should (treesit-compiled-query-p latex-to-svg-for-markdown--code-block-query))
  (l2sf-tests--md "a $a$\n\n```\n$x$\n```\n\n    $y$\n\nb $b$\n"
    (let ((root (treesit-parser-root-node (treesit-parser-create 'markdown))))
      (should (equal (treesit-query-capture
                      root latex-to-svg-for-markdown--code-block-query)
                     (treesit-query-capture
                      root '((fenced_code_block) @c (indented_code_block) @c)))))
    (setq-local latex-to-svg-frontend-exclude-function
                #'latex-to-svg-for-markdown--exclusions)
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("$a$" "$b$")))
    (let ((latex-to-svg-for-markdown--code-block-query
           (treesit-query-compile 'markdown '((not_a_node) @c)))
          (warnings 0))
      (cl-letf (((symbol-function 'display-warning)
                 (lambda (&rest _) (cl-incf warnings))))
        (dotimes (_ 2)
          (should (equal (mapcar #'latex-to-svg-frontend--math-value
                                 (latex-to-svg-frontend--elements
                                  (point-min) (point-max)))
                         '("$a$" "$b$")))))
      (should (= warnings 1)))))

(defmacro l2sf-tests--no-treesit (&rest body)
  "Run BODY with tree-sitter reported unavailable (exercise the fallback)."
  (declare (indent 0) (debug t))
  `(cl-letf (((symbol-function 'treesit-available-p) (lambda () nil)))
     ,@body))

(defun l2sf-tests--md-values ()
  "Return the detected math of the current buffer under the Markdown adaptor."
  (setq-local latex-to-svg-frontend-exclude-function
              #'latex-to-svg-for-markdown--exclusions)
  (mapcar #'latex-to-svg-frontend--math-value
          (latex-to-svg-frontend--elements (point-min) (point-max))))

(ert-deftest l2sf-markdown-adaptor-fallback-block-code ()
  ;; With no `markdown' grammar, block code is still excluded by regexp:
  ;; both fence characters (CommonMark allows 3+ tildes as well as backticks)
  ;; and 4-space / tab indented code blocks.
  (l2sf-tests--no-treesit
    (l2sf-tests--md
        (concat "before $a$\n\n```\n$skip1$\n```\n\n~~~python\n$skip2$\n~~~\n\n"
                "    indented $skip3$\n    more $skip4$\n\nafter $b$\n")
      (should (equal (l2sf-tests--md-values) '("$a$" "$b$"))))))

(ert-deftest l2sf-markdown-adaptor-fallback-longer-fence ()
  ;; A fence may be quoted inside a longer one of the same character: the
  ;; close must be at least as long as the open, so the inner `~~~' lines are
  ;; body, not delimiters.
  (l2sf-tests--no-treesit
    (l2sf-tests--md "~~~~\n~~~\n$skip$\n~~~\n~~~~\n\nafter $b$\n"
      (should (equal (l2sf-tests--md-values) '("$b$"))))
    ;; An unclosed fence swallows the rest of the buffer (as Markdown does).
    (l2sf-tests--md "```\n$skip$\n"
      (should (equal (l2sf-tests--md-values) '())))))

(ert-deftest l2sf-markdown-adaptor-fallback-indent-false-positives ()
  ;; Indentation is only code when it may be: not as list continuation, and
  ;; not interrupting a paragraph.  Strikethrough (`~~…~~') is emphasis, not
  ;; a fence.
  (l2sf-tests--no-treesit
    (l2sf-tests--md "- item\n\n    continuation $a$\n\npara $b$\n"
      (should (equal (l2sf-tests--md-values) '("$a$" "$b$"))))
    (l2sf-tests--md "1. item\n\n    continuation $a$\n\npara $b$\n"
      (should (equal (l2sf-tests--md-values) '("$a$" "$b$"))))
    (l2sf-tests--md "paragraph\n    lazy continuation $a$\n\npara $b$\n"
      (should (equal (l2sf-tests--md-values) '("$a$" "$b$"))))
    (l2sf-tests--md "text ~~struck $a$~~ more $b$\n"
      (should (equal (l2sf-tests--md-values) '("$a$" "$b$"))))))

(ert-deftest l2sf-markdown-adaptor-many-inline-spans ()
  ;; One blank-line block with 6000 inline code spans and a fence holding
  ;; a stray backtick.  The exclusions are each span, of one and of two
  ;; backticks, and the fence; the stray backtick pairs with nothing.
  ;; Checking each backtick against every region found so far took about
  ;; 2.7 s here; the bound is 1 s.
  (l2sf-tests--no-treesit
    (with-temp-buffer
      (let ((spans '()))
        (dotimes (i 3000)
          (when (= i 1500)
            (insert "```\nstray ` tick $skip$\n```\n"))
          (insert "- item ")
          (let ((b (point)))
            (insert "`code $c$`")
            (push (cons b (point)) spans))
          (insert " and $m$ ")
          (let ((b (point)))
            (insert "``x`y``")
            (push (cons b (point)) spans))
          (insert "\n"))
        (let* ((fences (latex-to-svg-for-markdown--fence-regions (point-max)))
               (t0 (float-time))
               (regions (latex-to-svg-for-markdown--exclusions
                         (point-min) (point-max)))
               (elapsed (- (float-time) t0))
               (by-start (lambda (x y) (< (car x) (car y)))))
          (should (= (length fences) 1))
          (should (equal (sort regions by-start)
                         (sort (append fences spans) by-start)))
          (should (< elapsed 1.0)))))))

(ert-deftest l2sf-org-adaptor-skips-code-and-comments ()
  ;; The Org adaptor's exclude-function skips #+begin_src blocks and comment
  ;; lines (pure regexp — no grammar needed).
  (l2sf-tests--md
      "text $a$\n\n#+begin_src python\nprint($skip$)\n#+end_src\n\n# comment $skip$\n\nmore $b$\n"
    (setq-local latex-to-svg-frontend-exclude-function
                #'latex-to-svg-for-org--exclusions)
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("$a$" "$b$")))))

(ert-deftest l2sf-org-adaptor-skips-table-formulas-and-fixed-width ()
  ;; `#+TBLFM:' lines refer to columns as `$1', `$2' ..., and fixed-width
  ;; lines (`: …') are literal examples, such as shell commands with `${VAR}'
  ;; (issue #4).  A property drawer (`:PROPERTIES:') is not fixed-width.
  (l2sf-tests--md
      (concat "| 1 | 2 |\n#+TBLFM: $2=$1*2\n#+tblfm: $3=$1+$2\n\n"
              ": echo ${VARNAME}\n  : x=$HOME$PATH\n:\ntext $a$\n\n"
              ":PROPERTIES:\n:END:\nmore $b$\n")
    (setq-local latex-to-svg-frontend-exclude-function
                #'latex-to-svg-for-org--exclusions)
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("$a$" "$b$")))))

(ert-deftest l2sf-org-adaptor-skips-inline-verbatim ()
  ;; `=verbatim=' / `~code~' spans are literal text: a math delimiter typed
  ;; inside them (e.g. writing about `=\(=') must not be previewed, while real
  ;; math on the same line still is.  Uses Org's own `org-verbatim-re'.
  (skip-unless (and (require 'org nil t)
                    (boundp 'org-verbatim-re) (stringp org-verbatim-re)))
  (l2sf-tests--md
      "I typed =\\(= and =\\)= but \\(y\\) is math, ~\\[z\\]~ is not.\n"
    (setq-local latex-to-svg-frontend-exclude-function
                #'latex-to-svg-for-org--exclusions)
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("\\(y\\)")))))

;; Org's; declared so the test below binds it dynamically without Org.
(defvar org-verbatim-re)

(ert-deftest l2sf-org-adaptor-inline-verbatim-fallback ()
  ;; Same, with Org's own `org-verbatim-re' unavailable: the built-in fallback
  ;; regexp must cover it (and must not swallow `=' used as an operator).
  (l2sf-tests--md
      "Prose =\\(= here; x = 1 and y = 2; $a=b$ then $c=d$.\n"
    (let ((org-verbatim-re nil))         ; force the fallback
      (setq-local latex-to-svg-frontend-exclude-function
                  #'latex-to-svg-for-org--exclusions)
      (should (equal (mapcar #'latex-to-svg-frontend--math-value
                             (latex-to-svg-frontend--elements (point-min) (point-max)))
                     '("$a=b$" "$c=d$"))))))

(ert-deftest l2sf-org-adaptor-block-straddling-end ()
  ;; A bounded scan (as `--element-at' does) whose END falls *inside* a
  ;; `#+begin_src' block must not signal: the unbounded `#+end_src' search
  ;; leaves point past END, and the next bounded search would then complain
  ;; "Invalid search bound (wrong side of point)".
  (l2sf-tests--md
      "#+begin_src python\nprint($skip$)\n#+end_src\n\nmore $b$\n"
    (setq-local latex-to-svg-frontend-exclude-function
                #'latex-to-svg-for-org--exclusions)
    (let ((end (save-excursion (goto-char (point-min)) (line-end-position 2))))
      (should (equal (latex-to-svg-for-org--exclusions (point-min) end)
                     (list (cons (point-min)
                                 (save-excursion
                                   (goto-char (point-min))
                                   (line-end-position 3)))))))
    ;; And the scanner itself survives such a region.
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("$b$")))))

(ert-deftest l2sf-inline-dollar-currency-guards ()
  ;; pandoc's guards on inline `$…$': an opener must be followed by a
  ;; non-space, a closer preceded by one and not followed by a digit, and
  ;; `\$' is escaped.  As in TeX, the first `$' after an opener ends the
  ;; span, so a rejected closer leaves no span and a currency `$' never pairs
  ;; with an equation's `$' further on.  Shell variables are the residual the
  ;; toggle is for.
  (dolist (case '(("I have $30 and you have $50" . ())      ; closer after space
                  ("cost 30$ and 50$ each"       . ())      ; opener before space
                  ("escaped \\$5 and \\$9 here"   . ())      ; escaped \$
                  ("some $\\alpha$ inline"        . ("$\\alpha$"))
                  ("real $x+y$ math"             . ("$x+y$"))
                  ("a range $100-$200 wide"      . ())      ; closer before a digit
                  ("math $x$2 then"              . ())      ; the price of that rule
                  ("it costs $5 and $x$ here"    . ("$x$")) ; no pairing past " $"
                  ("$100-$200 and $x$ here"      . ("$x$")) ; no pairing past "$2"
                  ("two $a$ and $b$"             . ("$a$" "$b$"))
                  ("vars $HOME/$USER here"       . ("$HOME/$")))) ; residual misfire
    (l2sf-tests--md (concat (car case) "\n")
      (should (equal (mapcar #'latex-to-svg-frontend--math-value
                             (latex-to-svg-frontend--elements (point-min) (point-max)))
                     (cdr case))))))

(ert-deftest l2sf-inline-dollar-without-guards ()
  ;; With `latex-to-svg-frontend-dollar-guards' nil, the first `$' after an
  ;; opener ends the span, as in TeX: whitespace and digits around a `$' do
  ;; not matter.  `\$' is still escaped.
  (dolist (case '(("xlabel={$\\lambda $}, ylabel={$v$}" . ("$\\lambda $" "$v$"))
                  ("a $ x $ b"                       . ("$ x $"))
                  ("math $x$2 then"                  . ("$x$"))
                  ("escaped \\$5 and \\$9 here"       . ())))
    (l2sf-tests--md (concat (car case) "\n")
      (setq-local latex-to-svg-frontend-dollar-guards nil)
      (should (equal (mapcar #'latex-to-svg-frontend--math-value
                             (latex-to-svg-frontend--elements (point-min) (point-max)))
                     (cdr case))))))

(ert-deftest l2sf-toggle-dollar-inline-off ()
  ;; Disabling inline `$…$' leaves display `$$…$$' (and brackets) detected —
  ;; the point of the split: kill the currency-prone inline dollar only.
  (l2sf-tests--md "$a$ and $$b$$ and \\(c\\)\n"
    (let ((latex-to-svg-frontend-detect-dollar-inline nil))
      (should (equal (mapcar #'latex-to-svg-frontend--math-value
                             (latex-to-svg-frontend--elements (point-min) (point-max)))
                     '("$$b$$" "\\(c\\)"))))))

(ert-deftest l2sf-toggle-dollar-display-off ()
  ;; Disabling display `$$…$$' leaves inline `$…$' detected.
  (l2sf-tests--md "$a$ and $$b$$\n"
    (let ((latex-to-svg-frontend-detect-dollar-display nil))
      (should (equal (mapcar #'latex-to-svg-frontend--math-value
                             (latex-to-svg-frontend--elements (point-min) (point-max)))
                     '("$a$"))))))

(ert-deftest l2sf-toggle-bracket-inline-off ()
  ;; Disabling inline `\(…\)' leaves display `\[…\]' (and dollars) detected.
  (l2sf-tests--md "$a$ and \\(b\\) and \\[c\\]\n"
    (let ((latex-to-svg-frontend-detect-bracket-inline nil))
      (should (equal (mapcar #'latex-to-svg-frontend--math-value
                             (latex-to-svg-frontend--elements (point-min) (point-max)))
                     '("$a$" "\\[c\\]"))))))

(ert-deftest l2sf-toggle-bracket-display-off ()
  ;; Disabling display `\[…\]' leaves inline `\(…\)' detected.
  (l2sf-tests--md "\\(b\\) and \\[c\\]\n"
    (let ((latex-to-svg-frontend-detect-bracket-display nil))
      (should (equal (mapcar #'latex-to-svg-frontend--math-value
                             (latex-to-svg-frontend--elements (point-min) (point-max)))
                     '("\\(b\\)"))))))

(ert-deftest l2sf-toggle-environments-off ()
  (l2sf-tests--md "$a$\n\n\\begin{equation}\nx\n\\end{equation}\n"
    (let ((latex-to-svg-frontend-detect-environments nil))
      (should (equal (mapcar #'latex-to-svg-frontend--math-value
                             (latex-to-svg-frontend--elements (point-min) (point-max)))
                     '("$a$"))))))

(ert-deftest l2sf-environment-must-start-its-line ()
  ;; `\begin{ENV}' opens a block-level environment, so it is only an opener
  ;; when nothing but whitespace precedes it on its line.  Prose that merely
  ;; mentions `\begin{...}' mid-sentence stays prose — and the scan resumes
  ;; after it, so later math on the same line is still found.
  (l2sf-tests--md
      (concat "Type \\begin{equation} to open one, as in $a$\n\n"
              "\\begin{equation}\nx\n\\end{equation}\n\n"
              "  \t\\begin{align}\ny&=1\n\\end{align}\n")
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("$a$"
                     "\\begin{equation}\nx\n\\end{equation}"
                     ;; Indentation (spaces and tabs) is allowed.
                     "\\begin{align}\ny&=1\n\\end{align}")))))

(ert-deftest l2sf-environment-mid-line-close-still-closes ()
  ;; The line-start rule applies to the *opener* only: the matching
  ;; `\end{ENV}' may sit anywhere, including after content on its line.
  (l2sf-tests--md "\\begin{equation}\nx=1 \\end{equation}\n"
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("\\begin{equation}\nx=1 \\end{equation}")))))

(ert-deftest l2sf-environments-list-filters-by-name ()
  ;; Only environments named in `latex-to-svg-frontend-environments' are
  ;; rendered; anything else is left as literal source even at line start.
  (l2sf-tests--md
      (concat "\\begin{equation}\nx\n\\end{equation}\n\n"
              "\\begin{itemize}\n\\item a\n\\end{itemize}\n\n"
              "\\begin{tikzpicture}\n\\draw (0,0);\n\\end{tikzpicture}\n")
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("\\begin{equation}\nx\n\\end{equation}")))
    ;; Extending the list opts an environment in.
    (let ((latex-to-svg-frontend-environments
           (cons "tikzpicture" latex-to-svg-frontend-environments)))
      (should (equal (mapcar #'latex-to-svg-frontend--math-value
                             (latex-to-svg-frontend--elements (point-min) (point-max)))
                     '("\\begin{equation}\nx\n\\end{equation}"
                       "\\begin{tikzpicture}\n\\draw (0,0);\n\\end{tikzpicture}"))))
    ;; t means any environment.
    (let ((latex-to-svg-frontend-environments t))
      (should (= 3 (length (latex-to-svg-frontend--elements
                            (point-min) (point-max))))))))

(ert-deftest l2sf-environments-list-ignores-trailing-star ()
  ;; A starred form is enabled by its unstarred name (the common case), and an
  ;; explicitly starred entry matches as written.
  (l2sf-tests--md
      (concat "\\begin{equation*}\nx\n\\end{equation*}\n\n"
              "\\begin{align*}\ny&=1\n\\end{align*}\n")
    (should (= 2 (length (latex-to-svg-frontend--elements (point-min) (point-max)))))
    (let ((latex-to-svg-frontend-environments '("align*")))
      (should (equal (mapcar #'latex-to-svg-frontend--math-value
                             (latex-to-svg-frontend--elements (point-min) (point-max)))
                     '("\\begin{align*}\ny&=1\n\\end{align*}"))))))

(ert-deftest l2sf-environments-list-subordinate-to-toggle ()
  ;; `-detect-environments' nil switches the whole family off, whatever the
  ;; name list says.
  (l2sf-tests--md "\\begin{equation}\nx\n\\end{equation}\n"
    (let ((latex-to-svg-frontend-detect-environments nil)
          (latex-to-svg-frontend-environments t))
      (should (null (latex-to-svg-frontend--elements (point-min) (point-max)))))))

(ert-deftest l2sf-environments-default-matches-numbered-set ()
  ;; Drift guard: the default render list is exactly the set of environments
  ;; the numbering code knows how to count.
  (should (equal (sort (copy-sequence
                        (default-value 'latex-to-svg-frontend-environments))
                       #'string<)
                 (sort (copy-sequence
                        latex-to-svg-frontend--numbered-environments-all)
                       #'string<))))

(ert-deftest l2sf-inner-environment-not-a-top-level-opener ()
  ;; Environments that are only valid inside a display (`pmatrix', `cases')
  ;; are not top-level previews, but still render as part of the span that
  ;; encloses them.
  (l2sf-tests--md
      (concat "\\begin{equation}\n"
              "A=\\begin{pmatrix}a\\\\b\\end{pmatrix}\n"
              "\\end{equation}\n\n"
              "\\begin{pmatrix}a\\\\b\\end{pmatrix}\n")
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("\\begin{equation}\nA=\\begin{pmatrix}a\\\\b\\end{pmatrix}\n\\end{equation}")))))

(ert-deftest l2sf-toggle-references-off ()
  (l2sf-tests--md "see \\eqref{eq:a} and $x$\n"
    (let ((latex-to-svg-frontend-detect-references nil))
      (should (equal (mapcar #'latex-to-svg-frontend--math-value
                             (latex-to-svg-frontend--elements (point-min) (point-max)))
                     '("$x$"))))))

(ert-deftest l2sf-ignores-escaped-dollar ()
  ;; A backslash-escaped `\$' is not a math delimiter.
  (l2sf-tests--md "price \\$5 and \\$9, then real $x$\n"
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("$x$")))))

(ert-deftest l2sf-close-search-stops-at-blank-line ()
  ;; A LaTeX math span may not contain a blank line, so an unbalanced opener
  ;; never runs away into a later paragraph: `$a' (open) and `b$' (in the next
  ;; paragraph) do not pair up, and neither is detected.
  (l2sf-tests--md "$a\n\nb$ more\n"
    (should (null (latex-to-svg-frontend--elements (point-min) (point-max)))))
  ;; A complete fragment is still found, and a stray `$' in another paragraph
  ;; is not merged into it.
  (l2sf-tests--md "text $a$ end\n\nprice is $5 today\n"
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("$a$"))))
  ;; An unterminated environment does not swallow a following equation.
  (l2sf-tests--md
      "\\begin{equation}\nx\n\nprose\n\n\\begin{equation}\ny\n\\end{equation}\n"
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("\\begin{equation}\ny\n\\end{equation}")))))

(ert-deftest l2sf-element-bounds-cover-source ()
  (l2sf-tests--md "$x$   after\n"
    (let* ((el (car (latex-to-svg-frontend--elements (point-min) (point-max))))
           (bounds (latex-to-svg-frontend--element-bounds el)))
      (should (equal (buffer-substring-no-properties (car bounds) (cdr bounds))
                     "$x$")))))

;;;; Rendering / overlays

(ert-deftest l2sf-renders-overlay-per-element ()
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$ and \\[b\\]\n"
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((ovs (l2sf-tests--overlays)))
        (should (= (length ovs) 2))
        (should (equal (l2sf-tests--values ovs) '("$a$" "\\[b\\]")))
        (should (cl-every (lambda (o) (eq (overlay-get o 'display) 'fake-image)) ovs))
        (should (equal (buffer-substring-no-properties
                        (overlay-start (car ovs)) (overlay-end (car ovs)))
                       "$a$"))))))

(ert-deftest l2sf-overlay-neutralizes-strike-through ()
  "Preview overlays carry a face that turns off strike-through/underline,
so markup font-lock (e.g. Org emphasis) never draws a line across the image."
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$ and \\[b\\]\n"
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (dolist (ov (l2sf-tests--overlays))
        (let ((face (overlay-get ov 'face)))
          (should (eq (plist-get face :strike-through) nil))
          (should (eq (plist-get face :underline) nil))
          (should (eq (plist-get face :overline) nil))
          ;; Bold / italic emphasis is spurious inside math too.
          (should (eq (plist-get face :weight) 'normal))
          (should (eq (plist-get face :slant) 'normal))
          ;; Explicitly present (not merely absent) so it overrides the
          ;; text-property face beneath.
          (should (plist-member face :strike-through))
          (should (overlay-get ov 'priority)))))))

(defun l2sf-tests--suppress-keyword-p ()
  "Non-nil if the buffer's font-lock keywords run `--suppress-emphasis'.
`font-lock-keywords' may be compiled, as (t ORIGINAL . COMPILED)."
  (seq-some (lambda (k) (eq (car-safe k) 'latex-to-svg-frontend--suppress-emphasis))
            (if (eq (car-safe font-lock-keywords) t)
                (cadr font-lock-keywords)
              font-lock-keywords)))

(ert-deftest l2sf-font-lock-keywords-only-with-font-lock-defaults ()
  ;; The keywords undo a markup's font-lock, so the mode adds them only when
  ;; the major mode sets `font-lock-defaults', and removes them when off.
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$\n"
      (setq-local font-lock-defaults '(nil))
      (latex-to-svg-frontend-mode 1)
      (should (l2sf-tests--suppress-keyword-p))
      (latex-to-svg-frontend-mode -1)
      (should-not (l2sf-tests--suppress-keyword-p)))))

(ert-deftest l2sf-font-lock-keeps-faces-without-font-lock-defaults ()
  ;; Without `font-lock-defaults', the mode adds no keyword, so fontifying
  ;; keeps the faces the major mode put on the text itself (Gnus's header
  ;; faces, shr's `shr-text').  With a keyword, fontifying would first
  ;; remove every `face' property.
  (l2sf-tests--with-stub
    (l2sf-tests--md "text $a$\n"
      (put-text-property (point-min) (+ (point-min) 4) 'face 'bold)
      (latex-to-svg-frontend-mode 1)
      (should-not font-lock-keywords)
      (font-lock-ensure)
      (should (eq (get-text-property (point-min) 'face) 'bold))
      (latex-to-svg-frontend-mode -1))))

;;;; The colour of the text an equation is in

(defface l2sf-tests--gold '((t :foreground "gold"))
  "A test face with a foreground."
  :group 'latex-to-svg-frontend)

(defface l2sf-tests--inherits-gold '((t :inherit l2sf-tests--gold))
  "A test face whose foreground comes through `:inherit'."
  :group 'latex-to-svg-frontend)

(defconst l2sf-tests--face-values
  '(nil
    bold                                  ; a face without a foreground
    l2sf-tests--gold
    l2sf-tests--inherits-gold
    (bold l2sf-tests--gold)               ; the first with a foreground wins
    (l2sf-tests--inherits-gold bold)
    (:foreground "red")
    (:weight bold :foreground "red")
    (foreground-color . "blue"))
  "Values of the `face' property our reader and Emacs's must agree on.")

(ert-deftest l2sf-text-foreground-matches-emacs ()
  ;; Drift guard: on text with no overlay, `--text-foreground' gives what
  ;; Emacs's `foreground-color-at-point' gives, for the forms a `face'
  ;; property takes, from the `face' and the `font-lock-face' property.
  ;; Where ours is nil, Emacs gives the foreground of the `default' face.
  (dolist (prop '(face font-lock-face))
    (dolist (value l2sf-tests--face-values)
      (with-temp-buffer
        (insert "$x$")
        (put-text-property 1 2 prop value)
        (let ((font-lock-mode (eq prop 'font-lock-face)))
          (goto-char 1)
          (should (equal (list prop value
                               (or (latex-to-svg-frontend--text-foreground 1)
                                   (face-attribute 'default :foreground)))
                         (list prop value (foreground-color-at-point)))))))))

(ert-deftest l2sf-text-foreground-ignores-overlays ()
  ;; The preview overlay covers the opening delimiter, with a face of its
  ;; own; the reader reads the text's face under it, where Emacs's function
  ;; reads the overlay's.
  (with-temp-buffer
    (insert "$x$")
    (put-text-property 1 2 'face 'l2sf-tests--gold)
    (overlay-put (make-overlay 1 4) 'face '(:foreground "red"))
    (goto-char 1)
    (should (equal (foreground-color-at-point) "red"))
    (should (equal (latex-to-svg-frontend--text-foreground 1) "gold"))))

(ert-deftest l2sf-text-foreground-skips-ignored-faces ()
  ;; A face in `latex-to-svg-frontend-foreground-ignored-faces' is skipped
  ;; and the next face with a foreground is read; with none left, nil.  A
  ;; face that inherits from an ignored face is not skipped.  The option
  ;; is watched, like the other appearance options.
  (with-temp-buffer
    (insert "$a$ $b$ $c$")
    (put-text-property 1 2 'face '(l2sf-tests--gold (:foreground "red")))
    (put-text-property 5 6 'face 'l2sf-tests--gold)
    (put-text-property 9 10 'face 'l2sf-tests--inherits-gold)
    (let ((latex-to-svg-frontend-foreground-ignored-faces nil))
      (should (equal (latex-to-svg-frontend--text-foreground 1) "gold"))
      (should (equal (latex-to-svg-frontend--text-foreground 5) "gold")))
    (let ((latex-to-svg-frontend-foreground-ignored-faces '(l2sf-tests--gold)))
      (should (equal (latex-to-svg-frontend--text-foreground 1) "red"))
      (should-not (latex-to-svg-frontend--text-foreground 5))
      (should (equal (latex-to-svg-frontend--text-foreground 9) "gold"))))
  (should (memq 'latex-to-svg-frontend-foreground-ignored-faces
                latex-to-svg-frontend--watched-options)))

(defconst l2sf-tests--colors
  '(("gold" 65535 55255 0)
    ("red" 65535 0 0)
    ("white" 65535 65535 65535)
    ("black" 0 0 0)
    ("gray97" 63479 63479 63479))
  "The values `color-values' gives these names on a graphical frame.
A batch Emacs resolves a name to the nearest of its terminal's colors.")

(defconst l2sf-tests--x-height-ratios
  '(("l2sf-tests-font" . 0.5)
    ("l2sf-tests-plain" . 0.5)
    ("l2sf-tests-big" . 0.75))
  "The x-height of each test font as a share of its size.
A font not listed, such as \"l2sf-tests-symbols\", has no glyph for `x'.")

(defmacro l2sf-tests--with-frame (&rest body)
  "Run BODY with every buffer shown on the selected frame, as if graphical.
The `default' face is white on black there, `color-values' resolves
the names in `l2sf-tests--colors' and `#rrggbb' strings, and the
`default' face's font, \"l2sf-tests-font\", has a pixel size of 20 and
a height of 23.  `latex-to-svg-frontend--x-height-ratio' reads
`l2sf-tests--x-height-ratios'."
  (declare (indent 0) (debug t))
  `(let ((fg (face-attribute 'default :foreground))
         (bg (face-attribute 'default :background)))
     (unwind-protect
         (progn
           (set-face-attribute 'default nil :foreground "white" :background "black")
           (cl-letf (((symbol-function 'latex-to-svg-frontend--display-window)
                      (lambda (buffer)
                        (set-window-buffer (selected-window) buffer)
                        (selected-window)))
                     ((symbol-function 'color-values)
                      (lambda (color &optional _frame)
                        (if (string-match-p "\\`#[[:xdigit:]]\\{6\\}\\'" color)
                            (mapcar (lambda (i)
                                      (* 257 (string-to-number
                                              (substring color i (+ i 2)) 16)))
                                    '(1 3 5))
                          (cdr (assoc color l2sf-tests--colors)))))
                     ((symbol-function 'face-font)
                      (lambda (&rest _) "l2sf-tests-font"))
                     ((symbol-function 'font-info)
                      (lambda (name &rest _)
                        (and (equal name "l2sf-tests-font")
                             [name nil 20 23 18 5 nil nil nil])))
                     ((symbol-function 'latex-to-svg-frontend--x-height-ratio)
                      (lambda (name _frame)
                        (cdr (assoc name l2sf-tests--x-height-ratios)))))
             ,@body))
       (set-face-attribute 'default nil :foreground fg :background bg))))

(ert-deftest l2sf-foreground-for-rule ()
  ;; An equation in coloured text takes the text's colour.  In text with no
  ;; foreground of its own, or the `default' face's, it takes
  ;; `latex-to-svg-frontend-foreground-color', and when that is nil the
  ;; `default' face's.  Each is a `#rrggbb' string; with no frame, nil.
  (l2sf-tests--with-frame
    (with-temp-buffer
      (insert "$a$ $b$ $c$")
      (put-text-property 5 6 'face 'l2sf-tests--gold)
      (put-text-property 9 10 'face '(:foreground "#ffffff"))
      (let ((frame (selected-frame)))
        (let ((latex-to-svg-frontend-foreground-color nil))
          (should (equal (latex-to-svg-frontend--foreground-for 1 frame) "#ffffff"))
          (should (equal (latex-to-svg-frontend--foreground-for 5 frame) "#ffd700"))
          (should (equal (latex-to-svg-frontend--foreground-for 9 frame) "#ffffff"))
          (should-not (latex-to-svg-frontend--foreground-for 5 nil)))
        (let ((latex-to-svg-frontend-foreground-color "#123456"))
          (should (equal (latex-to-svg-frontend--foreground-for 1 frame) "#123456"))
          (should (equal (latex-to-svg-frontend--foreground-for 5 frame) "#ffd700"))
          (should (equal (latex-to-svg-frontend--foreground-for 9 frame)
                         "#123456")))
        (let ((latex-to-svg-frontend-foreground-color "red"))
          (should (equal (latex-to-svg-frontend--foreground-for 1 frame)
                         "#ff0000")))))))

(ert-deftest l2sf-unresolved-option-color-is-ignored-silently ()
  ;; When equations are drawn, a color option the frame cannot resolve, or
  ;; one that is not a string, gives the `default' face's foreground and
  ;; no box, with no warning: this runs for every equation.
  (l2sf-tests--with-frame
    (let ((warnings nil)
          (frame (selected-frame)))
      (cl-letf (((symbol-function 'display-warning)
                 (lambda (_type message &rest _) (push message warnings))))
        (with-temp-buffer
          (insert "$a$")
          (dolist (values '(("no-such-color" . "no-such-color")
                            (black . white)))
            (let ((latex-to-svg-frontend-foreground-color (car values))
                  (latex-to-svg-frontend-background-color (cdr values)))
              (should (equal (latex-to-svg-frontend--foreground-for 1 frame)
                             "#ffffff"))
              (should-not (latex-to-svg-frontend--background-for frame))))))
      (should-not warnings))))

(ert-deftest l2sf-mode-checks-color-options-when-it-turns-on ()
  ;; The mode warns about each color option that is not a color, each time
  ;; it turns on.  A good value, or nil, gives no warning; with no
  ;; graphical frame it checks nothing.
  (let ((warnings nil))
    (cl-letf (((symbol-function 'display-warning)
               (lambda (_type message &rest _) (push message warnings))))
      (l2sf-tests--with-stub
        (l2sf-tests--with-frame
          (let ((latex-to-svg-frontend-foreground-color "no-such-color")
                (latex-to-svg-frontend-background-color 'white))
            (l2sf-tests--md "$a$\n"
              (latex-to-svg-frontend-mode 1)
              (should (= (length warnings) 2))
              (should (seq-some (lambda (w)
                                  (string-match-p
                                   "`latex-to-svg-frontend-foreground-color' is \"no-such-color\""
                                   w))
                                warnings))
              (latex-to-svg-frontend-mode -1)
              (latex-to-svg-frontend-mode 1)
              (should (= (length warnings) 4))
              ;; Setting an option checks again, in each buffer updated.
              (setq warnings nil)
              (setq-local latex-to-svg-frontend-foreground-color "red")
              (latex-to-svg-frontend--update-after-option)
              (should (= (length warnings) 1))
              (should (string-match-p "background-color" (car warnings)))))
          (setq warnings nil)
          (let ((latex-to-svg-frontend-foreground-color "red")
                (latex-to-svg-frontend-background-color nil))
            (l2sf-tests--md "$a$\n"
              (latex-to-svg-frontend-mode 1)
              (should-not warnings))))
        (let ((latex-to-svg-frontend-foreground-color "no-such-color"))
          (l2sf-tests--md "$a$\n"
            (latex-to-svg-frontend-mode 1)
            (should-not warnings)))))))

(ert-deftest l2sf-color-options-checked-when-a-graphical-window-shows-the-buffer ()
  ;; A mode turned on with no graphical frame, as in a daemon, checks no
  ;; color option.  When a graphical window first shows the buffer, the
  ;; options are checked before the math is drawn.  A buffer checked
  ;; when the mode turned on is not checked again then.
  (let ((warnings nil))
    (cl-letf (((symbol-function 'display-warning)
               (lambda (_type message &rest _) (push message warnings))))
      (l2sf-tests--with-stub
        (let ((latex-to-svg-frontend-foreground-color "no-such-color"))
          (l2sf-tests--md "$a$\n"
            (cl-letf (((symbol-function 'latex-to-svg-frontend--graphical-p)
                       (lambda () nil)))
              (latex-to-svg-frontend-mode 1))
            (should-not warnings)
            (should latex-to-svg-frontend--undrawn)
            (l2sf-tests--with-frame
              (latex-to-svg-frontend--refresh-if-changed))
            (should (= (length warnings) 1))
            (should (string-match-p "foreground-color" (car warnings)))
            (should-not latex-to-svg-frontend--options-unchecked))
          (setq warnings nil)
          (l2sf-tests--with-frame
            (l2sf-tests--md "$a$\n"
              (latex-to-svg-frontend-mode 1)
              (should (= (length warnings) 1))
              (setq latex-to-svg-frontend--undrawn t)
              (latex-to-svg-frontend--refresh-if-changed)
              (should (= (length warnings) 1)))))))))

(ert-deftest l2sf-appearance-reads-the-display-frame ()
  ;; The signature is the `default' face's colors on the frame that shows
  ;; the buffer, and the x-height there; nil, nil, nil on no frame.
  (with-temp-buffer
    (should (equal (latex-to-svg-frontend--appearance) '(nil nil nil)))
    (l2sf-tests--with-frame
      (should (equal (latex-to-svg-frontend--appearance)
                     '("white" "black" 10.0))))))

(defmacro l2sf-tests--with-colors (var &rest body)
  "Run BODY with VAR bound to a list of the (LATEX . COLOR) backend calls.
The newest call is first.  Use inside `l2sf-tests--with-stub'."
  (declare (indent 1) (debug t))
  `(let ((,var nil)
         (stub (symbol-function 'latex-to-svg-backend)))
     (cl-letf (((symbol-function 'latex-to-svg-backend)
                (lambda (latex &rest args)
                  (push (cons latex (plist-get args :color)) ,var)
                  (apply stub latex args))))
       ,@body)))

(ert-deftest l2sf-equation-tinted-like-its-text ()
  ;; Each equation is tinted with the foreground of the text at its opening
  ;; delimiter, when it is drawn and when it is fetched again on refresh:
  ;; the face is read then, so a face changed in the meantime is followed.
  (l2sf-tests--with-stub
    (l2sf-tests--with-frame
      (l2sf-tests--with-colors colors
        (l2sf-tests--md "$a$ $b$\n"
          (put-text-property 5 6 'face 'l2sf-tests--gold)
          (latex-to-svg-frontend--render-region (point-min) (point-max))
          (should (equal (reverse colors)
                         '(("$a$" . "#ffffff") ("$b$" . "#ffd700"))))
          (setq colors nil)
          (put-text-property 5 6 'face '(:foreground "red"))
          (latex-to-svg-frontend--refresh-buffer (current-buffer))
          (should (equal (sort colors (lambda (x y) (string< (car x) (car y))))
                         '(("$a$" . "#ffffff") ("$b$" . "#ff0000")))))))))

(ert-deftest l2sf-color-with-every-x-height ()
  ;; The backend requires a `#rrggbb' `:color' whenever `:x-height' is
  ;; given, and accepts nil for both when the buffer is shown nowhere.
  (l2sf-tests--with-stub
    (let ((calls nil)
          (stub (symbol-function 'latex-to-svg-backend)))
      (cl-letf (((symbol-function 'latex-to-svg-backend)
                 (lambda (latex &rest args)
                   (push (list (plist-get args :color)
                               (plist-get args :x-height))
                         calls)
                   (apply stub latex args))))
        (l2sf-tests--md "$a$ \\[b\\]\n"
          (latex-to-svg-frontend--render-region (point-min) (point-max))
          (latex-to-svg-frontend--refresh-buffer (current-buffer))
          (should (equal calls (make-list 4 '(nil nil))))
          (setq calls nil)
          (l2sf-tests--with-frame
            (latex-to-svg-frontend--refresh-buffer (current-buffer)))
          (should (= (length calls) 2))
          (dolist (call calls)
            (should (cadr call))
            (should (string-match-p "\\`#[[:xdigit:]]\\{6\\}\\'"
                                    (car call)))))))))

(ert-deftest l2sf-equation-sized-like-its-text ()
  ;; Each equation is sized by the font at its opening delimiter: its
  ;; x-height, the pixel size (slot 2 of `query-font') times the share of
  ;; it `x' rises to, when drawn and on refresh.  A font with no glyph for
  ;; `x' gives the `default' face's x-height.  Batch has no graphical
  ;; window, so the window (`l2sf-tests--with-frame') and the fonts are
  ;; stubbed: text with the face `bold' gets a font of 24 pixels whose `x'
  ;; is 0.75 of that, text with the face `italic' a symbol font, other
  ;; text one of 18 pixels whose `x' is half of that.  The `default'
  ;; face's x-height is 10.
  (l2sf-tests--with-stub
    (l2sf-tests--with-frame
      (let ((heights nil)
            (stub (symbol-function 'latex-to-svg-backend)))
        (cl-letf (((symbol-function 'latex-to-svg-backend)
                   (lambda (latex &rest args)
                     (push (cons latex (plist-get args :x-height)) heights)
                     (apply stub latex args)))
                  ((symbol-function 'font-at)
                   (lambda (pos &rest _)
                     (pcase (get-text-property pos 'face)
                       ('bold 'big) ('italic 'symbols) (_ 'plain))))
                  ((symbol-function 'query-font)
                   (lambda (font)
                     (pcase font
                       ('big ["l2sf-tests-big" nil 24 nil 25 7 nil nil nil])
                       ('symbols ["l2sf-tests-symbols" nil 24 nil 25 7 nil nil nil])
                       (_ ["l2sf-tests-plain" nil 18 nil 18 5 nil nil nil])))))
          (l2sf-tests--md "$a$ $b$ $c$\n"
            (put-text-property 5 6 'face 'bold)
            (put-text-property 9 10 'face 'italic)
            (latex-to-svg-frontend--render-region (point-min) (point-max))
            (should (equal (reverse heights)
                           '(("$a$" . 9.0) ("$b$" . 18.0) ("$c$" . 10.0))))
            (setq heights nil)
            (put-text-property 5 6 'face nil)
            (latex-to-svg-frontend--refresh-buffer (current-buffer))
            (should (equal (sort heights (lambda (x y) (string< (car x) (car y))))
                           '(("$a$" . 9.0) ("$b$" . 9.0) ("$c$" . 10.0))))))))))

(ert-deftest l2sf-x-height-at-outside-the-buffer ()
  ;; A POS outside the accessible part of the buffer, such as the marker of
  ;; a deleted equation at `point-max', or text outside a narrowing, gets
  ;; the `default' face's x-height (10 in `l2sf-tests--with-frame').  The
  ;; stub of `font-at' signals there, as the real one does.
  (l2sf-tests--with-frame
    (cl-letf (((symbol-function 'font-at)
               (lambda (pos &rest _)
                 (unless (and (<= (point-min) pos) (< pos (point-max)))
                   (signal 'args-out-of-range
                           (list pos (point-min) (point-max))))
                 'big))
              ((symbol-function 'query-font)
               (lambda (_font) ["l2sf-tests-big" nil 20 nil 20 5 nil nil nil])))
      (with-temp-buffer
        (insert "abc")
        (should (equal (latex-to-svg-frontend--x-height-at 2) 15.0))
        (should (equal (latex-to-svg-frontend--x-height-at 4) 10.0))
        (narrow-to-region 2 3)
        (should (equal (latex-to-svg-frontend--x-height-at 1) 10.0))))))

(ert-deftest l2sf-x-height-ratio-from-the-x-glyph ()
  ;; The ratio is the ascent of `x' with the font opened at 1000 pixels,
  ;; divided by 1000; nil for a font with no glyph for `x', and for a name
  ;; the frame finds no font for.
  (let ((sizes nil))
    (cl-letf (((symbol-function 'find-font)
               (lambda (spec &optional _frame)
                 (cdr (assoc (font-get spec :name)
                             '(("Mono" . mono) ("Symbols" . symbols))))))
              ((symbol-function 'open-font)
               (lambda (entity &optional size _frame)
                 (push size sizes)
                 entity))
              ((symbol-function 'font-get-glyphs)
               (lambda (font _from _to &optional _object)
                 (vector (and (eq font 'mono)
                              [0 0 ?x 89 600 0 600 550 0 nil])))))
      (should (= (latex-to-svg-frontend--x-height-ratio "Mono" nil) 0.55))
      (should-not (latex-to-svg-frontend--x-height-ratio "Symbols" nil))
      (should-not (latex-to-svg-frontend--x-height-ratio "None" nil))
      (should (equal sizes '(1000 1000))))))

(ert-deftest l2sf-scan-ends-inside-an-equation ()
  ;; END inside an equation, as font-lock's limit or the end of a changed
  ;; range can be: the equation is returned whole, with no error.
  (l2sf-tests--md "a\n\\begin{equation}\nx\n\\end{equation}\nb $y$ c\n"
    (dolist (end '(25 33 40))
      (should (equal (mapcar (lambda (el)
                               (list (latex-to-svg-frontend--math-begin el)
                                     (latex-to-svg-frontend--math-end el)))
                             (latex-to-svg-frontend--scan 1 end))
                     (if (< end 39) '((3 36)) '((3 36) (39 42))))))
    (setq-local latex-to-svg-frontend-emphasis-faces '(bold))
    (goto-char 1)
    (latex-to-svg-frontend--suppress-emphasis 25)))

(ert-deftest l2sf-suppress-emphasis-chunk-starts-inside-an-equation ()
  ;; Font-lock fontifies a chunk that starts inside a display equation:
  ;; the emphasis there is removed, as when the whole buffer is fontified.
  (l2sf-tests--md "Text.\n\\begin{equation}\nE_32 = m c^2 + \\sum_{k=0} k\n\\end{equation}\n"
    (setq-local latex-to-svg-frontend-emphasis-faces '(italic))
    (let* ((u (1+ (string-match "_32" (buffer-string))))
           (chunk (+ u 3)))
      (put-text-property u (+ u 16) 'face 'italic)
      (goto-char chunk)
      (latex-to-svg-frontend--suppress-emphasis (point-max))
      (should-not (get-text-property chunk 'face)))))

(ert-deftest l2sf-suppress-emphasis-neutralizes-source ()
  "The font-lock pass removes spurious emphasis face from raw math source
(no overlay), colour and all."
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\[a^{(+)} + b^{(+)}\\]\n"
      (setq-local latex-to-svg-frontend-emphasis-faces
                  '((:strike-through t) org-verbatim bold))
      ;; Simulate a markup emphasis fontifier having struck part of the math.
      (put-text-property (+ (point-min) 3) (- (point-max) 3)
                         'face '(:strike-through t))
      (goto-char (point-min))
      (latex-to-svg-frontend--suppress-emphasis (point-max))
      ;; The spurious face is gone entirely.
      (should (null (get-text-property (+ (point-min) 5) 'face))))))

(ert-deftest l2sf-suppress-emphasis-clears-cross-equation-bridge ()
  "A verbatim/emphasis run opened by a marker inside one equation and closed
inside the next paints the prose in between; the whole run is neutralized."
  (l2sf-tests--with-stub
    (l2sf-tests--md "XX \\(\\Delta{=}0\\)\nIso \\(\\Delta{=}1\\)\n"
      (setq-local latex-to-svg-frontend-emphasis-faces
                  '((:strike-through t) org-verbatim bold))
      ;; Emulate org: verbatim face from the `=' in line 1 to the `=' in line 2,
      ;; spanning the prose "Iso " between the two equations.
      (let* ((eq1= (1+ (string-match "{=}" (buffer-string))))
             (eq2= (1+ (string-match "{=}" (buffer-string) (1+ eq1=)))))
        (put-text-property eq1= (1+ eq2=) 'face 'org-verbatim)
        (goto-char (point-min))
        (latex-to-svg-frontend--suppress-emphasis (point-max))
        ;; The prose "Iso" between the equations must be fully cleared.
        (let* ((iso (1+ (string-match "Iso" (buffer-string))))
               (face (get-text-property iso 'face)))
          (should (null face)))))))

(ert-deftest l2sf-suppress-emphasis-keeps-prose-emphasis-around-math ()
  "Legitimate prose emphasis whose markers are outside every math span (it
merely *contains* inline math) is left untouched."
  (l2sf-tests--with-stub
    (l2sf-tests--md "a *bold with \\(x\\) inside* b\n"
      (setq-local latex-to-svg-frontend-emphasis-faces
                  '((:strike-through t) org-verbatim bold))
      ;; Emphasis run spans the whole `*...*', markers in prose, math nested in.
      (let ((beg (string-match "\\*" (buffer-string))))
        (put-text-property (1+ beg)
                           (1+ (string-match "\\* b" (buffer-string)))
                           'face 'bold)
        (goto-char (point-min))
        (latex-to-svg-frontend--suppress-emphasis (point-max))
        ;; "bold" (prose, before the math) keeps its bold face untouched.
        (let ((face (get-text-property
                     (1+ (string-match "bold" (buffer-string))) 'face)))
          (should (eq face 'bold)))))))

(ert-deftest l2sf-suppress-emphasis-respects-toggle ()
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\[a^{(+)} + b^{(+)}\\]\n"
      (setq-local latex-to-svg-frontend-emphasis-faces
                  '((:strike-through t) org-verbatim bold))
      (let ((latex-to-svg-frontend-suppress-emphasis nil))
        (put-text-property (+ (point-min) 3) (- (point-max) 3)
                           'face '(:strike-through t))
        (goto-char (point-min))
        (latex-to-svg-frontend--suppress-emphasis (point-max))
        (should (equal (get-text-property (+ (point-min) 5) 'face)
                       '(:strike-through t)))))))

(ert-deftest l2sf-suppress-emphasis-keeps-other-faces ()
  "Only the emphasis faces are removed from a run with an edge inside math.
The face a markup gives math (`markdown-ts-latex' on the whole equation,
`org-latex-and-related' from the space before `$') stays, also under an
emphasis face from a marker inside the equation.  Issue #8."
  (l2sf-tests--with-stub
    (l2sf-tests--md "Text $x^2+1$ and $a_i b_j$.\n"
      (setq-local latex-to-svg-frontend-emphasis-faces '(italic))
      (let* ((text (buffer-string))
             (x (1+ (string-match "\\$x" text)))
             (a (1+ (string-match "\\$a" text)))
             (i (1+ (string-match "_i" text))))
        (put-text-property x (+ x 7) 'face 'markdown-ts-latex)
        (put-text-property (1- a) (+ a 9) 'face '(org-latex-and-related))
        (put-text-property i (+ i 5) 'face '(italic org-latex-and-related))
        (goto-char (point-min))
        (latex-to-svg-frontend--suppress-emphasis (point-max))
        (should (eq (get-text-property x 'face) 'markdown-ts-latex))
        (should (eq (get-text-property (+ x 6) 'face) 'markdown-ts-latex))
        (should (equal (get-text-property a 'face) '(org-latex-and-related)))
        (should (equal (get-text-property i 'face) '(org-latex-and-related)))
        (should (equal (get-text-property (+ a 8) 'face)
                       '(org-latex-and-related)))))))

(ert-deftest l2sf-suppress-emphasis-without-emphasis-faces ()
  "With no emphasis faces, as in LaTeX buffers, no face is removed:
AUCTeX's `font-latex-math-face' and `font-latex-script-char-face' stay."
  (l2sf-tests--with-stub
    (l2sf-tests--md "Text $x^2$.\n"
      (put-text-property 6 11 'face 'font-latex-math-face)
      (put-text-property 8 9 'face '(font-latex-script-char-face
                                     font-latex-math-face))
      (latex-to-svg-frontend--suppress-emphasis (point-max))
      (should (eq (get-text-property 6 'face) 'font-latex-math-face))
      (should (equal (get-text-property 8 'face)
                     '(font-latex-script-char-face font-latex-math-face))))))

(ert-deftest l2sf-adaptors-set-the-emphasis-faces ()
  ;; Org's come from `org-emphasis-alist'; turning the adaptor off removes
  ;; the buffer-local list.
  (l2sf-tests--with-stub
    (with-temp-buffer
      (org-mode)
      (let ((org-emphasis-alist '(("*" bold) ("+" (:strike-through t))
                                  ("=" org-verbatim verbatim))))
        (latex-to-svg-for-org-mode 1))
      (should (equal latex-to-svg-frontend-emphasis-faces
                     '(bold (:strike-through t) org-verbatim)))
      (latex-to-svg-for-org-mode -1)
      (should-not (local-variable-p 'latex-to-svg-frontend-emphasis-faces)))
    (l2sf-tests--md "$a$\n"
      (setq major-mode 'markdown-mode)
      (latex-to-svg-for-markdown-mode 1)
      (should (memq 'markdown-ts-emphasis latex-to-svg-frontend-emphasis-faces))
      (should (memq 'markdown-italic-face latex-to-svg-frontend-emphasis-faces))
      (latex-to-svg-for-markdown-mode -1))))

(defun l2sf-tests--invisible-chars ()
  "Return the characters of the buffer with a non-nil `invisible' property."
  (let (chars)
    (dotimes (i (1- (point-max)))
      (when (get-text-property (1+ i) 'invisible)
        (push (char-after (1+ i)) chars)))
    (concat (nreverse chars))))

(defun l2sf-tests--hide (&rest strings)
  "Put `invisible' on every occurrence of each of STRINGS in the buffer."
  (dolist (s strings)
    (goto-char (point-min))
    (while (search-forward s nil t)
      (put-text-property (match-beginning 0) (match-end 0) 'invisible t))))

(ert-deftest l2sf-unhide-markup-in-math-removes-invisible ()
  "With markup hidden, the markup inside math becomes visible: the
delimiters, and the backslash of `\\{' inside `\\(...\\)'; an escape
outside math stays hidden."
  (l2sf-tests--with-stub
    (l2sf-tests--md "a $x$ and \\(\\{y\\) and \\*z\n"
      (setq-local markdown-hide-markup t)
      (l2sf-tests--hide "$" "\\")
      (goto-char (point-min))
      (latex-to-svg-for-markdown--unhide-markup-in-math (point-max))
      (should (equal (l2sf-tests--invisible-chars) "\\")))))

(ert-deftest l2sf-unhide-markup-in-math-needs-hidden-markup ()
  "With markup hiding off, the keyword leaves `invisible' alone."
  (l2sf-tests--with-stub
    (l2sf-tests--md "a $x$ b\n"
      (l2sf-tests--hide "$")
      (goto-char (point-min))
      (latex-to-svg-for-markdown--unhide-markup-in-math (point-max))
      (should (equal (l2sf-tests--invisible-chars) "$$")))))

(ert-deftest l2sf-unhide-markup-in-math-chunk-inside-equation ()
  "A chunk that starts inside an equation of several lines unhides both
of its delimiters."
  (l2sf-tests--with-stub
    (l2sf-tests--md "$$\nx\n$$\n"
      (setq-local markdown-ts-hide-markup t)
      (l2sf-tests--hide "$$")
      (goto-char (point-min))
      (forward-line 1)
      (put-text-property (point) (1+ (point)) 'invisible t)
      (latex-to-svg-for-markdown--unhide-markup-in-math (line-end-position))
      (should (equal (l2sf-tests--invisible-chars) "")))))

(ert-deftest l2sf-unhide-markup-in-math-markdown-ts-hide-markup ()
  "In `markdown-ts-mode' with `markdown-ts-hide-markup' on, the adaptor
keeps the delimiters of math visible and an escape outside math hidden;
turned off, the markup hides them again."
  (skip-unless (and (require 'markdown-ts-mode nil t)
                    (treesit-language-available-p 'markdown)
                    (treesit-language-available-p 'markdown-inline)))
  (l2sf-tests--with-stub
    (l2sf-tests--md "a $x$ and \\(y\\) and \\*z\n"
      (let ((markdown-ts-mode-hook nil))
        (markdown-ts-mode))
      (setq-local markdown-ts-hide-markup t)
      (font-lock-ensure)
      (should (equal (l2sf-tests--invisible-chars) "$$\\\\\\"))
      (latex-to-svg-for-markdown-mode 1)
      (font-lock-ensure)
      (should (equal (l2sf-tests--invisible-chars) "\\"))
      (latex-to-svg-for-markdown-mode -1)
      (font-lock-ensure)
      (should (equal (l2sf-tests--invisible-chars) "$$\\\\\\")))))

(ert-deftest l2sf-markdown-ts-math-face ()
  "In `markdown-ts-mode', every equation gets the face of `$$...$$':
between `\\[' and `\\]', and with a line holding only `=' inside, which
the grammar reads as a setext underline (issue #10).  A real setext
heading keeps its face, and so does the math in it."
  (skip-unless (and (require 'markdown-ts-mode nil t)
                    (treesit-language-available-p 'markdown)
                    (treesit-language-available-p 'markdown-inline)))
  (l2sf-tests--with-stub
    (l2sf-tests--md
        "\\[\na = b\n\\]\n\n$$\na\n=\nb\n$$\n\nText \\(x\\).\n\nE \\(F\\)\n===\n"
      (let ((markdown-ts-mode-hook nil))
        (markdown-ts-mode))
      (setq-local markdown-ts-hide-markup t)
      (latex-to-svg-for-markdown-mode 1)
      (font-lock-ensure)
      (cl-flet ((face-at (text)
                  (goto-char (point-min))
                  (search-forward text)
                  (get-text-property (match-beginning 0) 'face)))
        (dolist (text '("\\[" "a = b" "\\]" "$$" "a\n=" "=\nb" "b\n$$" "\\(x"))
          (should (equal (face-at text) '(markdown-ts-latex))))
        (should (equal (face-at "E ") '(markdown-ts-setext-heading)))
        (should (equal (face-at "\\(F")
                       '(markdown-ts-setext-heading markdown-ts-latex))))
      (latex-to-svg-for-markdown-mode -1)
      (font-lock-ensure)
      (goto-char (point-min))
      (should (equal (get-text-property (point) 'face)
                     '(markdown-ts-delimiter))))))

(ert-deftest l2sf-markdown-ts-math-face-on-leave ()
  "Leaving an edited equation fontifies it before it is drawn.
Changing `\\[' to `$$' makes the lines above `=' a setext heading;
changing `\\]' to `$$' makes them an equation again, and font-lock
fontifies only the edited line.  Leaving the equation gives the
opening line the math face again (issue #10)."
  (skip-unless (and (require 'markdown-ts-mode nil t)
                    (treesit-language-available-p 'markdown)
                    (treesit-language-available-p 'markdown-inline)))
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\[\nx\n=\ny\n\\]\n\nAfter\n"
      (let ((markdown-ts-mode-hook nil))
        (markdown-ts-mode))
      ;; `font-lock-mode' stays off in batch and in a buffer whose name
      ;; starts with a space.
      (rename-buffer "l2sf-tests-font-lock" t)
      (let ((noninteractive nil))
        (font-lock-mode 1))
      (latex-to-svg-for-markdown-mode 1)
      (font-lock-ensure)
      (dolist (pair '(("\\[" . "$$") ("\\]" . "$$")))
        (goto-char (point-min))
        (search-forward (car pair))
        (replace-match (cdr pair) t t)
        (font-lock-ensure (line-beginning-position) (line-end-position))
        (run-hooks 'post-command-hook))
      (should (equal (get-text-property (point-min) 'face)
                     '(markdown-ts-setext-heading)))
      (search-forward "After")
      (run-hooks 'post-command-hook)
      (should (equal (get-text-property (point-min) 'face)
                     '(markdown-ts-latex))))))

(ert-deftest l2sf-clears-overlays ()
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$ $b$\n"
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (should (= 2 (length (l2sf-tests--overlays))))
      (latex-to-svg-frontend--clear-region (point-min) (point-max))
      (should (null (l2sf-tests--overlays))))))

(ert-deftest l2sf-overlay-reveals-on-edit ()
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$\n"
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (goto-char (+ (point-min) 1))
      (insert "x")
      (let ((ov (car (l2sf-tests--overlays))))
        (should ov)
        (should (null (overlay-get ov 'display)))
        (should (overlay-get ov 'latex-to-svg-frontend-modified))))))

(ert-deftest l2sf-reveals-preview-under-cursor ()
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$ after\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((ov (car (l2sf-tests--overlays))))
        (goto-char (+ (point-min) 1))
        (latex-to-svg-frontend--handle-cursor)
        (should (null (overlay-get ov 'display)))
        (goto-char (point-max))
        (latex-to-svg-frontend--handle-cursor)
        (should (eq (overlay-get ov 'display) 'fake-image))))))

(ert-deftest l2sf-reveals-preview-with-point-after-it ()
  "Point right after the closing delimiter is on the preview; one
character further it is not."
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$ after\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((ov (car (l2sf-tests--overlays))))
        (goto-char (overlay-end ov))
        (latex-to-svg-frontend--handle-cursor)
        (should (null (overlay-get ov 'display)))
        (forward-char 1)
        (latex-to-svg-frontend--handle-cursor)
        (should (eq (overlay-get ov 'display) 'fake-image))))))

(ert-deftest l2sf-reveals-preview-starting-at-point ()
  "Where one preview ends and the next starts, point is on the next."
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$\\(b\\) after\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (pcase-let ((`(,first ,second) (l2sf-tests--overlays)))
        (should (= (overlay-end first) (overlay-start second)))
        (goto-char (overlay-start second))
        (latex-to-svg-frontend--handle-cursor)
        (should (eq (overlay-get first 'display) 'fake-image))
        (should (null (overlay-get second 'display)))))))

(ert-deftest l2sf-text-typed-before-math-stays-outside ()
  "Text typed with point on the opening delimiter is not part of the
preview.  Once typed, as `d'; with a deletion too, as electric-pair
inserting `()' and `)' then deleted."
  (dolist (edit (list (lambda () (insert "d"))
                      (lambda ()
                        (insert "()")
                        (delete-char -1)
                        (insert "d"))))
    (l2sf-tests--with-stub
      (l2sf-tests--md "Hello $a$ after\n"
        (setq-local latex-to-svg-frontend-mode t)
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (let ((ov (car (l2sf-tests--overlays))))
          (goto-char (overlay-start ov))
          (latex-to-svg-frontend--handle-cursor)
          (funcall edit)
          (latex-to-svg-frontend--handle-cursor)
          (should (equal (buffer-substring-no-properties
                          (overlay-start ov) (overlay-end ov))
                         "$a$"))
          (should-not (overlay-get ov 'latex-to-svg-frontend-modified))
          (goto-char (point-max))
          (latex-to-svg-frontend--handle-cursor)
          (should (overlay-buffer ov))
          (should (eq (overlay-get ov 'display) 'fake-image)))))))

(ert-deftest l2sf-revert-into-math-keeps-the-preview-on-it ()
  "A revert that replaces the text from above the math up to inside it
leaves the lines above off the preview, so point there is on none."
  (let ((file (make-temp-file "l2sf-revert")))
    (unwind-protect
        (progn
          (with-temp-file file
            (insert "top\nnew line\nmore new\nfoo $c+b$ end\n"))
          (l2sf-tests--with-stub
            (l2sf-tests--md "top\nold line\nfoo $a+b$ end\n"
              (setq-local latex-to-svg-frontend-mode t)
              (latex-to-svg-frontend--render-region (point-min) (point-max))
              (insert-file-contents file nil nil nil t)
              (goto-char (point-min))
              (forward-line 1)
              (latex-to-svg-frontend--handle-cursor)
              (should-not (latex-to-svg-frontend--revealable-overlay-at
                           (point))))))
      (delete-file file))))

(ert-deftest l2sf-reveal-follows-option-and-read-only ()
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$ after\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((ov (car (l2sf-tests--overlays))))
        (dolist (case '((writable nil t) (writable t nil)
                        (always t t) (nil nil nil)))
          (pcase-let ((`(,reveal ,read-only ,shown) case))
            (setq-local latex-to-svg-frontend-reveal reveal)
            (setq buffer-read-only read-only)
            (goto-char (point-max))
            (latex-to-svg-frontend--handle-cursor)
            (goto-char (+ (point-min) 1))
            (latex-to-svg-frontend--handle-cursor)
            (should (eq (null (overlay-get ov 'display)) shown))))))))

(ert-deftest l2sf-isearch-reveals-in-read-only-buffer ()
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$ after\n"
      (setq-local latex-to-svg-frontend-mode t)
      (setq-local latex-to-svg-frontend-reveal nil)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (setq buffer-read-only t)
      (let ((ov (car (l2sf-tests--overlays))))
        (goto-char (point-max))
        (latex-to-svg-frontend--handle-cursor)
        (let ((isearch-mode " Isearch"))
          (goto-char (+ (point-min) 1))
          (latex-to-svg-frontend--handle-cursor)
          (should (null (overlay-get ov 'display))))
        ;; The Isearch ends with point on the preview: it is drawn again.
        (latex-to-svg-frontend--handle-cursor)
        (should (eq (overlay-get ov 'display) 'fake-image))))))

(ert-deftest l2sf-edited-preview-stays-revealed-when-reveal-is-off ()
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$ after\n"
      (setq-local latex-to-svg-frontend-mode t)
      (setq-local latex-to-svg-frontend-reveal nil)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((ov (car (l2sf-tests--overlays))))
        (goto-char (+ (point-min) 1))
        (latex-to-svg-frontend--handle-cursor)
        (should (eq (overlay-get ov 'display) 'fake-image))
        (insert "b")
        (latex-to-svg-frontend--handle-cursor)
        (should (null (overlay-get ov 'display)))
        (should (overlay-get ov 'latex-to-svg-frontend-modified))))))

(defvar l2sf-tests--insert-state nil
  "Stand-in for a modal editor's insert state, read by a reveal function.")

(defmacro l2sf-tests--modal (text &rest body)
  "Run BODY on rendered TEXT with revealing only in the insert state.
The insert state is `l2sf-tests--insert-state', off at the start."
  (declare (indent 1) (debug t))
  `(l2sf-tests--with-stub
     (l2sf-tests--md ,text
       (setq-local latex-to-svg-frontend-mode t)
       (setq-local latex-to-svg-frontend-reveal
                   (lambda (_kind) l2sf-tests--insert-state))
       (let ((l2sf-tests--insert-state nil))
         (latex-to-svg-frontend--render-region (point-min) (point-max))
         ,@body))))

(ert-deftest l2sf-reveal-function-opens-and-closes-in-place ()
  "With a function as `latex-to-svg-frontend-reveal', the preview point is
on opens when the function turns non-nil and closes when it turns nil,
with point not moving."
  (l2sf-tests--modal "$a$ after\n"
    (let ((ov (car (l2sf-tests--overlays))))
      (goto-char (+ (point-min) 1))
      (latex-to-svg-frontend--handle-cursor)
      (should (eq (overlay-get ov 'display) 'fake-image))
      (setq l2sf-tests--insert-state t)
      (latex-to-svg-frontend--handle-cursor)
      (should (null (overlay-get ov 'display)))
      (setq l2sf-tests--insert-state nil)
      (latex-to-svg-frontend--handle-cursor)
      (should (eq (overlay-get ov 'display) 'fake-image)))))

(ert-deftest l2sf-reveal-after-global-post-command ()
  "The preview is opened after the global `post-command-hook' functions.
A function value of `latex-to-svg-frontend-reveal' can read a state one
of them sets, as Evil does when it returns to Insert state after C-o."
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$ after\n"
      (latex-to-svg-frontend-mode 1)
      (let* ((insert nil)
             (set-insert (lambda () (setq insert t)))
             (ov (car (l2sf-tests--overlays))))
        (setq-local latex-to-svg-frontend-reveal (lambda (_kind) insert))
        (goto-char (+ (point-min) 1))
        (latex-to-svg-frontend--handle-cursor)
        (should (eq (overlay-get ov 'display) 'fake-image))
        (unwind-protect
            (progn
              (add-hook 'post-command-hook set-insert)
              (run-hooks 'post-command-hook))
          (remove-hook 'post-command-hook set-insert))
        (should (null (overlay-get ov 'display)))))))

(ert-deftest l2sf-reveal-function-stop-renders-edited-preview ()
  "An equation edited while the function is non-nil is rendered again
when it turns nil, with point still in it."
  (l2sf-tests--modal "$a$ after\n"
    (goto-char (+ (point-min) 2))
    (setq l2sf-tests--insert-state t)
    (latex-to-svg-frontend--handle-cursor)
    (insert "b")
    (latex-to-svg-frontend--handle-cursor)
    (should (null (overlay-get (car (l2sf-tests--overlays)) 'display)))
    (setq l2sf-tests--insert-state nil)
    (latex-to-svg-frontend--handle-cursor)
    (let ((ov (car (l2sf-tests--overlays))))
      (should (equal (overlay-get ov 'latex-to-svg-frontend-source) "$ab$"))
      (should (eq (overlay-get ov 'display) 'fake-image))
      (should-not (overlay-get ov 'latex-to-svg-frontend-modified)))))

(ert-deftest l2sf-reveal-function-stop-renders-new-math ()
  "Math typed while the function is non-nil is rendered when it turns
nil, with point still in it."
  (l2sf-tests--modal "intro\n"
    (goto-char (point-max))
    (setq l2sf-tests--insert-state t)
    (latex-to-svg-frontend--handle-cursor)
    (insert "$x$")
    (backward-char 1)
    (latex-to-svg-frontend--handle-cursor)
    (should (null (l2sf-tests--overlays)))
    (setq l2sf-tests--insert-state nil)
    (latex-to-svg-frontend--handle-cursor)
    (let ((ov (car (l2sf-tests--overlays))))
      (should ov)
      (should (eq (overlay-get ov 'display) 'fake-image)))))

(ert-deftest l2sf-reveal-function-gets-the-kind ()
  "The reveal function receives the kind of the span point is on, so it
can reveal equations and leave references as text."
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}\n\n"
                "As in \\eqref{eq:a} and $y$.\n")
      (setq-local latex-to-svg-frontend-mode t)
      (let ((kinds nil))
        (setq-local latex-to-svg-frontend-reveal
                    (lambda (kind) (push kind kinds) (not (eq kind 'reference))))
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (pcase-let ((`(,equation ,ref ,y) (l2sf-tests--overlays)))
          (goto-char (1+ (overlay-start ref)))
          (latex-to-svg-frontend--handle-cursor)
          (should (overlay-get ref 'display))
          (goto-char (1+ (overlay-start y)))
          (latex-to-svg-frontend--handle-cursor)
          (should (null (overlay-get y 'display)))
          (goto-char (1+ (overlay-start equation)))
          (latex-to-svg-frontend--handle-cursor)
          (should (null (overlay-get equation 'display)))
          (should (equal (reverse kinds) '(reference inline environment))))))))

(ert-deftest l2sf-reveal-function-not-called-off-spans ()
  "Away from every span, the reveal function is not called."
  (l2sf-tests--with-stub
    (l2sf-tests--md "text $a$ text\n"
      (setq-local latex-to-svg-frontend-mode t)
      (let ((calls 0))
        (setq-local latex-to-svg-frontend-reveal
                    (lambda (_kind) (setq calls (1+ calls)) t))
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (goto-char (point-min))
        (latex-to-svg-frontend--handle-cursor)
        (forward-char 1)
        (latex-to-svg-frontend--handle-cursor)
        (should (= calls 0))))))

(ert-deftest l2sf-reveal-function-that-fails-counts-as-nil ()
  "A reveal function that signals counts as nil and is reported each time."
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$ after\n"
      (setq-local latex-to-svg-frontend-mode t)
      (setq-local latex-to-svg-frontend-reveal
                  (lambda (_kind) (error "Not loaded")))
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((warnings '()))
        (cl-letf (((symbol-function 'display-warning)
                   (lambda (_type message &rest _) (push message warnings))))
          (goto-char (+ (point-min) 1))
          (latex-to-svg-frontend--handle-cursor)
          (let ((after-one (length warnings)))
            (should (> after-one 0))
            (latex-to-svg-frontend--handle-cursor)
            (should (= (length warnings) (* 2 after-one))))
          (should (eq (overlay-get (car (l2sf-tests--overlays)) 'display)
                      'fake-image))
          (should (string-match-p "Not loaded" (car warnings)))
          (should (string-match-p "`always', `writable' or nil"
                                  (car warnings))))))))

(ert-deftest l2sf-cursor-jump-between-previews ()
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$ $b$\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((ovs (l2sf-tests--overlays)))
        (goto-char (+ (point-min) 1))
        (latex-to-svg-frontend--handle-cursor)
        (should (null (overlay-get (nth 0 ovs) 'display)))
        (goto-char (overlay-start (nth 1 ovs)))
        (latex-to-svg-frontend--handle-cursor)
        (should (eq (overlay-get (nth 0 ovs) 'display) 'fake-image))
        (should (null (overlay-get (nth 1 ovs) 'display)))))))

(ert-deftest l2sf-heal-rerenders-left-edit ()
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$ after\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (goto-char (+ (point-min) 1))
      (insert "b")
      (goto-char (point-max))
      (let ((l2sf-tests--image 'healed))
        (latex-to-svg-frontend--heal-modified))
      (let ((ov (car (l2sf-tests--overlays))))
        (should (eq (overlay-get ov 'display) 'healed))
        (should (equal (overlay-get ov 'latex-to-svg-frontend-value) "$ba$"))
        (should-not (overlay-get ov 'latex-to-svg-frontend-modified))))))

(ert-deftest l2sf-rerenders-after-reveal-edit ()
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$ after\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (goto-char (+ (point-min) 1))
      (latex-to-svg-frontend--handle-cursor)
      (insert "b")
      (let ((l2sf-tests--image 'redrawn))
        (goto-char (point-max))
        (latex-to-svg-frontend--handle-cursor))
      (let ((ov (car (l2sf-tests--overlays))))
        (should (eq (overlay-get ov 'display) 'redrawn))
        (should (equal (overlay-get ov 'latex-to-svg-frontend-value) "$ba$"))))))

(ert-deftest l2sf-auto-renders-new-equation-on-leave ()
  ;; A brand-new equation typed after the initial render renders itself the
  ;; moment point leaves its span (event-driven; no idle timer).
  (l2sf-tests--with-stub
    (l2sf-tests--md "intro text\n\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (should (null (l2sf-tests--overlays)))
      (goto-char (point-max))
      (insert "\\begin{equation}\nx=1\n\\end{equation}")
      (goto-char (- (point) 3))                  ; put point inside the new block
      (latex-to-svg-frontend--handle-cursor) ; register cursor inside
      (should (null (l2sf-tests--overlays)))   ; not rendered while inside
      (goto-char (point-min))                    ; leave the span
      (latex-to-svg-frontend--handle-cursor) ; -> renders on leave
      (let ((ovs (l2sf-tests--overlays)))
        (should (= 1 (length ovs)))
        (should (string-prefix-p "\\setcounter{equation}{0}%\n\\begin{equation}"
                                 (overlay-get (car ovs)
                                              'latex-to-svg-frontend-value)))
        (should (eq (overlay-get (car ovs) 'display) 'fake-image))))))

(ert-deftest l2sf-leave-reconciles-downstream-synchronously ()
  ;; Leaving a newly typed equation renumbers downstream previews right then,
  ;; on the cursor-leave event itself — no debounced timer, no explicit
  ;; `--reconcile' call (that path is now synchronous).
  (l2sf-tests--with-stub
    (l2sf-tests--md "text\n\n\\begin{equation}\nb\n\\end{equation}\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      ;; The lone equation is number 1.
      (should (string-prefix-p
               "\\setcounter{equation}{0}%"
               (overlay-get (car (l2sf-tests--overlays))
                            'latex-to-svg-frontend-value)))
      ;; Type a new numbered equation above it and leave the new span.
      (goto-char (point-min))
      (insert "\\begin{equation}\na\n\\end{equation}\n\n")
      (goto-char 20)                             ; inside the new block
      (latex-to-svg-frontend--handle-cursor) ; register cursor inside
      (goto-char (point-max))                    ; leave the span
      (latex-to-svg-frontend--handle-cursor) ; renders + reconciles now
      (let ((ovs (l2sf-tests--overlays)))
        (should (= 2 (length ovs)))
        ;; The pre-existing equation is now number 2, updated on leave.
        (should (string-prefix-p
                 "\\setcounter{equation}{1}%"
                 (overlay-get (car (last ovs))
                              'latex-to-svg-frontend-value)))))))

(ert-deftest l2sf-incremental-leave-updates-reference ()
  ;; The incremental leave path (default) re-resolves references from the
  ;; overlay-derived label map, not a buffer scan: inserting a numbered
  ;; equation above a labelled one bumps an `\eqref' to it.
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "intro\n\n\\begin{equation}\\label{eq:b}\nb\n\\end{equation}\n\n"
                "See \\eqref{eq:b}.\n")
      (setq-local latex-to-svg-frontend-mode t)
      (should latex-to-svg-frontend-incremental-reconcile) ; default on
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((ref (seq-find (lambda (o) (overlay-get o 'latex-to-svg-frontend-ref))
                           (l2sf-tests--overlays))))
        (should (equal (substring-no-properties (overlay-get ref 'display)) "(1)"))
        ;; Insert a numbered equation above eq:b and leave it.
        (goto-char (point-min))
        (insert "\\begin{equation}\na\n\\end{equation}\n\n")
        (goto-char 27)
        (latex-to-svg-frontend--handle-cursor)
        (goto-char (point-max))
        (latex-to-svg-frontend--handle-cursor)
        ;; eq:b is now (2); the reference followed via `--overlay-labels'.
        (should (equal (substring-no-properties (overlay-get ref 'display))
                       "(2)"))))))

(ert-deftest l2sf-incremental-in-place-edit-early-exits ()
  ;; Editing an equation's body without changing its count must not renumber
  ;; (nor recompile) downstream equations: the incremental reconcile stops as
  ;; soon as numbers realign.  We prove it by leaving with a sentinel image:
  ;; only the edited block picks it up; the downstream overlay is untouched.
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\na\n\\end{equation}\n\n"
                "\\begin{equation}\nb\n\\end{equation}\n")
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((eq2 (car (last (l2sf-tests--overlays)))))
        (should (string-prefix-p "\\setcounter{equation}{1}%"
                                 (overlay-get eq2 'latex-to-svg-frontend-value)))
        ;; Reveal the first equation, edit its body (count unchanged), leave.
        (goto-char (+ (point-min) 18))         ; inside eq1 (on the "a" line)
        (latex-to-svg-frontend--handle-cursor) ; reveal
        (insert "a")                           ; "a" -> "aa", still consumes 1
        (let ((l2sf-tests--image 'sentinel))
          (goto-char (point-max))
          (latex-to-svg-frontend--handle-cursor)) ; leave -> incremental reconcile
        (let ((ovs (l2sf-tests--overlays)))
          ;; eq1 re-rendered (sentinel); eq2 NOT touched (still fake-image, {1}).
          (should (eq (overlay-get (car ovs) 'display) 'sentinel))
          (should (eq (overlay-get (car (last ovs)) 'display) 'fake-image))
          (should (string-prefix-p
                   "\\setcounter{equation}{1}%"
                   (overlay-get (car (last ovs)) 'latex-to-svg-frontend-value))))))))

(ert-deftest l2sf-incremental-disabled-still-renumbers ()
  ;; With the incremental path off, the leave still renumbers downstream via a
  ;; full `--reconcile' \=-- same observable result.
  (l2sf-tests--with-stub
    (l2sf-tests--md "text\n\n\\begin{equation}\nb\n\\end{equation}\n"
      (setq-local latex-to-svg-frontend-mode t)
      (setq-local latex-to-svg-frontend-incremental-reconcile nil)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (goto-char (point-min))
      (insert "\\begin{equation}\na\n\\end{equation}\n\n")
      (goto-char 20)
      (latex-to-svg-frontend--handle-cursor)
      (goto-char (point-max))
      (latex-to-svg-frontend--handle-cursor)
      (should (= 2 (length (l2sf-tests--overlays))))
      (should (string-prefix-p
               "\\setcounter{equation}{1}%"
               (overlay-get (car (last (l2sf-tests--overlays)))
                            'latex-to-svg-frontend-value))))))

(ert-deftest l2sf-clean-leave-cancels-redundant-scan ()
  ;; When every pending edit is inside the equation we just left, the
  ;; incremental leave has already brought numbers up to date, so the pending
  ;; whole-buffer catch-up pass is cancelled.
  (l2sf-tests--with-stub
    (l2sf-tests--md "text\n\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (goto-char (point-max))
      (insert "\\begin{equation}\nx=1\n\\end{equation}")
      (goto-char (- (point) 3))                  ; inside the new block
      (latex-to-svg-frontend--handle-cursor)     ; seed last-point inside
      (let ((el (latex-to-svg-frontend--element-at (point))))
        ;; Simulate the edit's after-change over the equation's own span.
        (latex-to-svg-frontend--schedule-reconcile
         (latex-to-svg-frontend--math-begin el)
         (latex-to-svg-frontend--math-end el)))
      (should (timerp latex-to-svg-frontend--reconcile-timer))
      (should latex-to-svg-frontend--dirty)
      (goto-char (point-min))                    ; leave
      (latex-to-svg-frontend--handle-cursor)     ; render + reconcile + maybe-cancel
      (should (null latex-to-svg-frontend--reconcile-timer))
      (should (null latex-to-svg-frontend--dirty)))))

(ert-deftest l2sf-leave-keeps-scan-when-edit-outside ()
  ;; If text also changed outside the left equation (e.g. a paste elsewhere the
  ;; incremental walk cannot see), the pending catch-up pass is kept.
  (l2sf-tests--with-stub
    (l2sf-tests--md "text\n\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (goto-char (point-max))
      (insert "\\begin{equation}\nx=1\n\\end{equation}")
      (goto-char (- (point) 3))
      (latex-to-svg-frontend--handle-cursor)
      ;; Pending change reaches back to the buffer start, outside the equation.
      (latex-to-svg-frontend--schedule-reconcile (point-min) (1+ (point-min)))
      (should (timerp latex-to-svg-frontend--reconcile-timer))
      (goto-char (point-min))
      (latex-to-svg-frontend--handle-cursor)
      (should (timerp latex-to-svg-frontend--reconcile-timer)) ; kept
      (should latex-to-svg-frontend--dirty)
      (latex-to-svg-frontend--cancel-reconcile)))) ; cleanup

(ert-deftest l2sf-no-render-while-inside-equation ()
  ;; While point is still inside a just-typed (complete) equation, nothing is
  ;; compiled — we wait until the cursor leaves.
  (l2sf-tests--with-stub
    (l2sf-tests--md "intro\n\n"
      (setq-local latex-to-svg-frontend-mode t)
      (goto-char (point-max))
      (insert "$x$")
      (goto-char (1+ (point-min)))               ; unrelated spot, seed last-point
      (latex-to-svg-frontend--handle-cursor)
      (goto-char (1- (point-max)))               ; move inside $x$ (between x and $)
      (latex-to-svg-frontend--handle-cursor)
      (should (null (l2sf-tests--overlays)))))) ; still inside -> not rendered

(ert-deftest l2sf-render-replaces-existing-overlay ()
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$\n"
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (should (= 1 (length (l2sf-tests--overlays)))))))

;;;; Command

(ert-deftest l2sf-old-command-runs-refresh ()
  ;; `latex-to-svg-frontend' is an obsolete alias: it runs the refresh, which
  ;; renders an equation with no preview.
  (should (eq (indirect-function 'latex-to-svg-frontend)
              (indirect-function 'latex-to-svg-frontend-refresh)))
  (should (get 'latex-to-svg-frontend 'byte-obsolete-info))
  (l2sf-tests--with-stub
    (l2sf-tests--md "text\n\n$a$\n"
      (setq-local latex-to-svg-frontend-mode t)
      (with-suppressed-warnings ((obsolete latex-to-svg-frontend))
        (latex-to-svg-frontend))
      (should (equal (l2sf-tests--values) '("$a$"))))))

(ert-deftest l2sf-org-mode-remaps-org-latex-preview ()
  ;; In an Org buffer with the mode on, `org-latex-preview' is remapped to a
  ;; message, whatever key runs it; with the mode off, Org's own command is
  ;; back.  The Markdown adaptor remaps nothing.
  (l2sf-tests--with-stub
    (with-temp-buffer
      (org-mode)
      (latex-to-svg-for-org-mode 1)
      (should (eq (command-remapping 'org-latex-preview)
                  #'latex-to-svg-for-org-preview-disabled))
      (latex-to-svg-for-org-mode -1)
      (should-not (command-remapping 'org-latex-preview))))
  (should-not (assq 'latex-to-svg-for-markdown-mode minor-mode-map-alist)))

(ert-deftest l2sf-org-mode-warns-about-org-preview ()
  ;; The mode warns when Org's own preview ran as the buffer opened,
  ;; because of the file's `#+startup: latexpreview' or the user's
  ;; config, each time the mode turns on.  With neither, and with
  ;; `#+startup: nolatexpreview' over a config value t, it says nothing.
  (let ((warnings '()))
    (cl-letf (((symbol-function 'display-warning)
               (lambda (_type message &rest _) (push message warnings)))
              ((symbol-function 'org-latex-preview) #'ignore))
      (cl-flet ((open (text)
                  (setq warnings '())
                  (with-temp-buffer
                    (insert text)
                    (org-mode)
                    (latex-to-svg-for-org-mode 1)
                    warnings)))
        (l2sf-tests--with-stub
          (should-not (open "$a$\n"))
          (let ((ws (open "#+startup: latexpreview\n$a$\n")))
            (should (= (length ws) 1))
            (should (string-match-p "#\\+startup: latexpreview" (car ws)))
            (should (string-match-p
                     "#opening-a-file-with-startup-latexpreview-fails"
                     (car ws))))
          (let ((org-startup-with-latex-preview t))
            (should (string-match-p "in your config" (car (open "$a$\n"))))
            (should (string-match-p "in your config" (car (open "$a$\n"))))
            (should-not (open "#+startup: nolatexpreview\n$a$\n"))))))))

;; `org-latex-preview-mode' is in Org's main branch, not in a release yet:
;; stand in for it when the installed Org lacks it.  `eval', so that the
;; compiled tests do not define it when Org has it.
(defvar org-mode-hook)
(defvar org-latex-preview-mode)
(declare-function org-latex-preview-mode "org-latex-preview")
(unless (fboundp 'org-latex-preview-mode)
  (eval '(define-minor-mode org-latex-preview-mode
           "Stand-in for Org's `org-latex-preview-mode', for the tests."
           :lighter nil)
        t))

(ert-deftest l2sf-org-mode-warns-about-org-latex-preview-mode ()
  ;; The mode warns when `org-latex-preview-mode' is on with it, whichever
  ;; turned on first, each time one of them turns on.  On the global
  ;; `org-mode-hook': "remove it from `org-mode-hook'".  Otherwise: "turn
  ;; it off with M-x".  It turns Org's mode off in no case.
  (let ((warnings '())
        (org-mode-hook nil))
    (cl-letf (((symbol-function 'display-warning)
               (lambda (_type message &rest _) (push message warnings))))
      (l2sf-tests--with-stub
        ;; Org's mode first, then ours.
        (with-temp-buffer
          (org-mode)
          (org-latex-preview-mode 1)
          (latex-to-svg-for-org-mode 1)
          (should (= (length warnings) 1))
          (should (string-match-p "M-x org-latex-preview-mode" (car warnings)))
          (should (string-match-p
                   "#org-latex-preview-mode-previews-the-math-too"
                   (car warnings)))
          (should org-latex-preview-mode)
          ;; Again when Org's mode turns on again.
          (org-latex-preview-mode -1)
          (org-latex-preview-mode 1)
          (should (= (length warnings) 2)))
        ;; Ours first, then Org's.
        (setq warnings '())
        (with-temp-buffer
          (org-mode)
          (latex-to-svg-for-org-mode 1)
          (should-not warnings)
          (org-latex-preview-mode 1)
          (should (string-match-p "M-x org-latex-preview-mode" (car warnings)))
          ;; With our mode off, Org's mode turns on with no warning.
          (setq warnings '())
          (latex-to-svg-for-org-mode -1)
          (org-latex-preview-mode -1)
          (org-latex-preview-mode 1)
          (should-not warnings))
        ;; On the global `org-mode-hook', in both orders.
        (setq warnings '())
        (dolist (hook '((org-latex-preview-mode latex-to-svg-for-org-mode)
                        (latex-to-svg-for-org-mode org-latex-preview-mode)))
          (setq org-mode-hook hook)
          (with-temp-buffer
            (org-mode)
            (should org-latex-preview-mode)))
        (should (= (length warnings) 2))
        (dolist (w warnings)
          (should (string-match-p "Remove it from `org-mode-hook'" w)))))))

;; `preview-auto-mode' comes from the `preview-auto' package, which the
;; tests do not install: stand in for it when it is missing.
(defvar preview-auto-mode)
(defvar latex-mode-hook)
(declare-function preview-auto-mode "preview-auto")
(unless (fboundp 'preview-auto-mode)
  (eval '(define-minor-mode preview-auto-mode
           "Stand-in for `preview-auto-mode', for the tests."
           :lighter nil)
        t))

(ert-deftest l2sf-latex-mode-and-preview-auto-mode ()
  ;; The LaTeX adaptor warns when `preview-auto-mode' is on with it, each
  ;; time one of the two turns on while the other is on: "remove it from
  ;; `latex-mode-hook'" when that hook turned it on, else "turn it off with
  ;; M-x".  It turns `preview-auto-mode' off in no case.
  (let ((warnings '()))
    (cl-letf (((symbol-function 'display-warning)
               (lambda (_type message &rest _) (push message warnings))))
      (l2sf-tests--with-stub
        ;; preview-auto first, then ours; then preview-auto again.
        (with-temp-buffer
          (let ((latex-mode-hook nil)) (latex-mode))
          (preview-auto-mode 1)
          (latex-to-svg-for-latex-mode 1)
          (should (= (length warnings) 1))
          (should (string-match-p "M-x preview-auto-mode" (car warnings)))
          (should (string-match-p "#preview-auto-mode-previews-the-math-too"
                                  (car warnings)))
          (preview-auto-mode -1)
          (preview-auto-mode 1)
          (should (= (length warnings) 2))
          (should preview-auto-mode)
          ;; With our mode off, no warning.
          (latex-to-svg-for-latex-mode -1)
          (preview-auto-mode -1)
          (preview-auto-mode 1)
          (should (= (length warnings) 2)))
        ;; On the global `latex-mode-hook'.
        (setq warnings '())
        (with-temp-buffer
          (let ((latex-mode-hook '(preview-auto-mode))) (latex-mode)
               (should preview-auto-mode)
               (latex-to-svg-for-latex-mode 1))
          (should (string-match-p "Remove it from `latex-mode-hook'"
                                  (car warnings))))))))

(ert-deftest l2sf-latex-exclusions ()
  ;; The LaTeX adaptor skips the preamble, comments (not an escaped `\%'),
  ;; `\verb' with any delimiter, verbatim and `comment' environments,
  ;; `\iffalse' ... `\fi' (not a commented-out `\iffalse'), and what follows
  ;; `\end{document}'.
  (l2sf-tests--md
      (concat "\\documentclass{article}\n"
              "\\newcommand{\\ket}[1]{$|#1\\rangle$}\n"
              "\\begin{document}\n"
              "Keep $a$. % drop $b$\n"
              "Escaped \\% keep $c$.\n"
              "\\verb|$d$| and \\verb*+$e$+ keep $f$.\n"
              "\\begin{verbatim}\n$g$\n\\end{verbatim}\n"
              "\\begin{comment}\n$h$\n\\end{comment}\n"
              "% \\iffalse\n"
              "Keep $m$.\n"
              "\\iffalse\n$i$\n\\fi\n"
              "Keep $j$.\n"
              "\\end{document}\n"
              "$k$\n")
    (setq-local latex-to-svg-frontend-exclude-function
                #'latex-to-svg-for-latex--exclusions)
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("$a$" "$c$" "$f$" "$m$" "$j$")))))

(ert-deftest l2sf-latex-file-without-document-is-all-body ()
  ;; A chapter file, with no `\begin{document}', has no preamble to skip.
  (l2sf-tests--md "\\section{A}\nKeep $a$.\n"
    (setq-local latex-to-svg-frontend-exclude-function
                #'latex-to-svg-for-latex--exclusions)
    (should (equal (mapcar #'latex-to-svg-frontend--math-value
                           (latex-to-svg-frontend--elements (point-min) (point-max)))
                   '("$a$")))))

(ert-deftest l2sf-latex-mode-setup ()
  ;; The adaptor refuses outside LaTeX buffers.  In `latex-mode' it turns
  ;; the core on, sets the engine to `latex' unless the buffer already has
  ;; a local value or the global value is `texres', turns off the pandoc
  ;; guards on `$', and remaps the preview-latex commands; turning it off
  ;; undoes what it set.
  (l2sf-tests--with-stub
    (with-temp-buffer
      (fundamental-mode)
      (should-error (latex-to-svg-for-latex-mode 1) :type 'user-error)
      (should-not latex-to-svg-for-latex-mode))
    (with-temp-buffer
      (let ((latex-mode-hook nil)) (latex-mode))
      (let ((latex-to-svg-frontend-engine 'ratex))
        (latex-to-svg-for-latex-mode 1)
        (should latex-to-svg-frontend-mode)
        (should (local-variable-p 'latex-to-svg-frontend-engine))
        (should (eq latex-to-svg-frontend-engine 'latex))
        (should-not latex-to-svg-frontend-dollar-guards)
        (dolist (command '(preview-at-point preview-region preview-buffer
                           preview-document preview-environment preview-section))
          (should (eq (command-remapping command)
                      #'latex-to-svg-for-latex-preview-disabled)))
        (latex-to-svg-for-latex-mode -1)
        (should-not latex-to-svg-frontend-mode)
        (should-not (local-variable-p 'latex-to-svg-frontend-engine))
        (should-not (local-variable-p 'latex-to-svg-frontend-dollar-guards))
        (should-not (command-remapping 'preview-at-point))))
    (with-temp-buffer
      (let ((latex-mode-hook nil)) (latex-mode))
      (setq-local latex-to-svg-frontend-engine 'ratex)
      (latex-to-svg-for-latex-mode 1)
      (should (eq latex-to-svg-frontend-engine 'ratex))
      (latex-to-svg-for-latex-mode -1)
      (should (eq latex-to-svg-frontend-engine 'ratex)))
    ;; A global `texres' stays: texres reads the preamble.
    (with-temp-buffer
      (let ((latex-mode-hook nil)) (latex-mode))
      (let ((latex-to-svg-frontend-engine 'texres))
        (latex-to-svg-for-latex-mode 1)
        (should (eq latex-to-svg-frontend-engine 'texres))
        (latex-to-svg-for-latex-mode -1)))))

(ert-deftest l2sf-latex-aux-file-template ()
  ;; Without AUCTeX the `.aux' is next to the file; a template fills `%b'
  ;; with the base name and `%r' with the project root, else the file's
  ;; directory, and a relative result is relative to the file's directory.
  (with-temp-buffer
    (setq buffer-file-name "/p/chapters/paper.tex")
    (let ((project-find-functions nil))
      (let ((latex-to-svg-for-latex-aux-file nil))
        (should (equal (latex-to-svg-for-latex--aux-file) "/p/chapters/paper.aux")))
      (let ((latex-to-svg-for-latex-aux-file "._aux/%b.aux"))
        (should (equal (latex-to-svg-for-latex--aux-file) "/p/chapters/._aux/paper.aux")))
      (let ((latex-to-svg-for-latex-aux-file "%r/build/main.aux"))
        (should (equal (latex-to-svg-for-latex--aux-file) "/p/chapters/build/main.aux"))))
    (let ((project-find-functions (list (lambda (_dir) (cons 'transient "/p/"))))
          (latex-to-svg-for-latex-aux-file "%r/build/main.aux"))
      (should (equal (latex-to-svg-for-latex--aux-file) "/p/build/main.aux")))
    (setq buffer-file-name nil)
    (should-not (latex-to-svg-for-latex--aux-file))))

;; AUCTeX's; declared so the tests below bind them dynamically without AUCTeX.
(defvar TeX-output-dir)
(defvar LaTeX-mode-hook)

(ert-deftest l2sf-latex-aux-file-from-auctex ()
  ;; In `LaTeX-mode' the `.aux' comes from `TeX-master-output-file', whose
  ;; name is relative to the master's directory with `TeX-output-dir' set,
  ;; else to the buffer's.  A template overrides it.
  (with-temp-buffer
    (setq buffer-file-name "/p/chapters/ch1.tex"
          default-directory "/p/chapters/"
          major-mode 'LaTeX-mode)
    (cl-letf (((symbol-function 'TeX-master-directory) (lambda () "/p/")))
      (let ((TeX-output-dir nil))
        (cl-letf (((symbol-function 'TeX-master-output-file)
                   (lambda (_ext) "../main.aux")))
          (should (equal (latex-to-svg-for-latex--aux-file) "/p/main.aux"))))
      (let ((TeX-output-dir "._aux/"))
        (cl-letf (((symbol-function 'TeX-master-output-file)
                   (lambda (_ext) "._aux/main.aux")))
          (should (equal (latex-to-svg-for-latex--aux-file) "/p/._aux/main.aux"))
          (let ((latex-to-svg-for-latex-aux-file "%b.aux"))
            (should (equal (latex-to-svg-for-latex--aux-file)
                           "/p/chapters/ch1.aux"))))))))

(ert-deftest l2sf-latex-read-aux ()
  ;; The number is the first group of `\newlabel''s second argument, in the
  ;; hyperref form and the plain one, with `\relax' removed; cleveref's
  ;; `@cref' entries are skipped; `\@input' of a chapter `.aux' is followed,
  ;; and a cycle stops.  The lines are as LaTeX writes them.
  (let ((dir (make-temp-file "l2sf-aux" t)))
    (unwind-protect
        (progn
          (make-directory (expand-file-name "chapters" dir))
          (with-temp-file (expand-file-name "main.aux" dir)
            (insert "\\relax\n"
                    "\\@input{chapters/ch1.aux}\n"
                    "\\newlabel{sec:plain}{{3}{7}}\n"
                    "\\newlabel{sec:relax}{{\\relax 4.2}{9}}\n"))
          (with-temp-file (expand-file-name "chapters/ch1.aux" dir)
            (insert "\\@input{../main.aux}\n"
                    "\\newlabel{eq:x}{{1.1}{1}{S}{equation.1.1}{}}\n"
                    "\\newlabel{eq:x@cref}{{[equation][1][1]1.1}{[1][1][]1}{}{}{}}\n"))
          (let ((labels (latex-to-svg-for-latex--read-aux
                         (expand-file-name "main.aux" dir)
                         (make-hash-table :test 'equal)))
                (pairs nil))
            (maphash (lambda (k v) (push (cons k v) pairs)) labels)
            (should (equal (sort pairs (lambda (a b) (string< (car a) (car b))))
                           '(("eq:x" . "1.1") ("sec:plain" . "3")
                             ("sec:relax" . "4.2"))))))
      (delete-directory dir t))))

(ert-deftest l2sf-latex-references-follow-the-aux-file ()
  ;; References resolve from the `.aux' file, `??' for a label it lacks and
  ;; for all of them with no `.aux' file.  After the file changes,
  ;; `latex-to-svg-for-latex-update-references' re-resolves them.
  (let* ((dir (make-temp-file "l2sf-aux" t))
         (aux (expand-file-name "paper.aux" dir)))
    (unwind-protect
        (l2sf-tests--with-stub
          (with-temp-buffer
            (insert "See \\ref{sec:b}, \\eqref{eq:a} and \\ref{fig:none}.\n")
            (setq buffer-file-name (expand-file-name "paper.tex" dir))
            (let ((latex-mode-hook nil)) (latex-mode))
            (unwind-protect
                (progn
                  (latex-to-svg-for-latex-mode 1)
                  (sit-for 0.01)
                  (should (equal (l2sf-tests--ref-displays) '("??" "(??)" "??")))
                  (with-temp-file aux
                    (insert "\\newlabel{sec:b}{{2}{3}{B}{section.2}{}}\n"
                            "\\newlabel{eq:a}{{2.1}{3}{B}{equation.2.1}{}}\n"))
                  (latex-to-svg-for-latex-update-references)
                  (should (equal (l2sf-tests--ref-displays) '("2" "(2.1)" "??")))
                  (with-temp-file aux
                    (insert "\\newlabel{sec:b}{{3}{4}{B}{section.3}{}}\n"
                            "\\newlabel{eq:a}{{3.1}{4}{B}{equation.3.1}{}}\n"))
                  ;; Two writes within the file system's time resolution.
                  (set-file-times aux (time-add nil 10))
                  (latex-to-svg-for-latex-update-references)
                  (should (equal (l2sf-tests--ref-displays) '("3" "(3.1)" "??"))))
              (latex-to-svg-for-latex-mode -1)
              (set-buffer-modified-p nil)
              (setq buffer-file-name nil))))
      (delete-directory dir t))))

(ert-deftest l2sf-latex-jump-to-label ()
  ;; A reference to a label no equation defines jumps to its `\label'
  ;; elsewhere in the buffer (not one in a comment); failing that, it asks
  ;; xref with point on the label's name, unless the backend is etags
  ;; (which would prompt for a TAGS file); failing that, it is an error.
  (l2sf-tests--with-stub
    (with-temp-buffer
      (insert "% \\label{sec:b}\nSee \\ref{sec:b} and \\ref{sec:far}.\n\n"
              "\\section{B}\\label{sec:b}\n")
      (let ((latex-mode-hook nil)) (latex-mode))
      (latex-to-svg-for-latex-mode 1)
      (let* ((refs (seq-filter (lambda (o) (overlay-get o 'latex-to-svg-frontend-ref))
                               (l2sf-tests--overlays)))
             (target (save-excursion (goto-char (point-max))
                                     (search-backward "\\label{sec:b}")))
             (backend nil)
             (asked nil))
        (cl-letf (((symbol-function 'xref-find-backend) (lambda () backend))
                  ((symbol-function 'xref-backend-identifier-at-point)
                   (lambda (_backend) (buffer-substring (point) (+ (point) 7))))
                  ((symbol-function 'xref-find-definitions)
                   (lambda (identifier) (push identifier asked))))
          (goto-char (overlay-start (car refs)))
          (latex-to-svg-frontend-goto-reference)
          (should (= (point) target))
          (dolist (b '(nil etags tex-etags))
            (setq backend b)
            (goto-char (overlay-start (cadr refs)))
            (should-error (latex-to-svg-frontend-goto-reference) :type 'user-error))
          (should-not asked)
          (setq backend 'eglot)
          (goto-char (overlay-start (cadr refs)))
          (latex-to-svg-frontend-goto-reference)
          (should (equal asked '("sec:far"))))
        (latex-to-svg-for-latex-mode -1)))))

(ert-deftest l2sf-latex-reads-latexs-aux-files ()
  ;; The `.aux' files LaTeX wrote for the fixture book: every label comes
  ;; out with its printed number, from both chapters' `.aux' files.
  (let ((labels (latex-to-svg-for-latex--read-aux
                 (expand-file-name "main.aux" l2sf-tests--book)
                 (make-hash-table :test 'equal)))
        (pairs nil))
    (maphash (lambda (k v) (push (cons k v) pairs)) labels)
    (should (equal (sort pairs (lambda (a b) (string< (car a) (car b))))
                   '(("ch:one" . "1") ("eq:a" . "2.1") ("eq:b" . "2.2")
                     ("eq:x" . "1.1") ("fig:c" . "1.1") ("sec:s" . "1.1"))))))

(defmacro l2sf-tests--visit-book (file &rest body)
  "Visit FILE of the fixture book in `latex-mode' with the adaptor on; run BODY.
The backend must be stubbed.  The buffer is killed afterwards, with any
other buffer BODY opened."
  (declare (indent 1) (debug t))
  `(let ((before (buffer-list))
         (buffer (let ((latex-mode-hook nil)
                       (enable-local-variables nil))
                   (find-file-noselect (expand-file-name ,file l2sf-tests--book)))))
     (unwind-protect
         (with-current-buffer buffer
           (let ((latex-mode-hook nil)) (latex-mode))
           (latex-to-svg-for-latex-mode 1)
           (sit-for 0.01)
           ,@body)
       (dolist (b (buffer-list))
         (unless (memq b before) (kill-buffer b))))))

(ert-deftest l2sf-latex-book-references ()
  ;; A chapter of the fixture book, with the template pointing at the main
  ;; `.aux' file: its `\eqref' to an equation of the other chapter shows
  ;; the number LaTeX printed.
  (l2sf-tests--with-stub
    (let ((latex-to-svg-for-latex-aux-file "../main.aux"))
      (l2sf-tests--visit-book "chapters/ch2.tex"
        (should (equal (l2sf-tests--ref-displays) '("(1.1)")))))))

(require 'xref)

;; A stand-in for eglot's xref backend: it answers `xref-find-definitions'
;; with a location in another file, as texlab does.  The backend is only
;; active in a buffer that puts `l2sf-tests--xref' in its
;; `xref-backend-functions'.
(defun l2sf-tests--xref () 'l2sf-tests)

(cl-defmethod xref-backend-identifier-at-point ((_backend (eql 'l2sf-tests)))
  (save-excursion
    (let ((b (point)))
      (skip-chars-forward "^}")
      (buffer-substring-no-properties b (point)))))

(cl-defmethod xref-backend-definitions ((_backend (eql 'l2sf-tests)) label)
  (let ((file (expand-file-name "chapters/ch1.tex" l2sf-tests--book)))
    (with-temp-buffer
      (insert-file-contents file)
      (search-forward (format "\\label{%s}" label))
      (list (xref-make label (xref-make-file-location
                              file (line-number-at-pos)
                              (- (match-beginning 0) (line-beginning-position))))))))

(ert-deftest l2sf-latex-book-jump-through-xref ()
  ;; A reference to a label in another chapter goes through xref: the real
  ;; `xref-find-definitions', with a backend that answers as eglot running
  ;; texlab does, opens the other chapter at the `\label'.
  (require 'xref)
  (l2sf-tests--with-stub
    (let ((latex-to-svg-for-latex-aux-file "../main.aux"))
      (l2sf-tests--visit-book "chapters/ch2.tex"
        (add-hook 'xref-backend-functions #'l2sf-tests--xref nil t)
        (goto-char (overlay-start
                    (seq-find (lambda (o) (overlay-get o 'latex-to-svg-frontend-ref))
                              (l2sf-tests--overlays))))
        (latex-to-svg-frontend-goto-reference)
        (should (equal (file-name-nondirectory buffer-file-name) "ch1.tex"))
        (should (looking-at-p (regexp-quote "\\label{eq:x}")))))))

(ert-deftest l2sf-latex-book-with-auctex ()
  ;; With the real AUCTeX: a chapter whose `TeX-master' is the main file
  ;; finds the main `.aux' file, next to it or in `TeX-output-dir', and its
  ;; references resolve from it.  Skipped without AUCTeX (see `AUCTEX_DIR').
  (skip-unless (and (require 'tex-site nil t) (require 'latex nil t)))
  (l2sf-tests--with-stub
    (let ((before (buffer-list))
          (buffer (let ((enable-local-variables nil))
                    (find-file-noselect
                     (expand-file-name "chapters/ch2.tex" l2sf-tests--book)))))
      (unwind-protect
          (with-current-buffer buffer
            (let ((LaTeX-mode-hook nil)) (LaTeX-mode))
            (setq-local TeX-master "../main")
            (dolist (case `((nil . ,(expand-file-name "main.aux" l2sf-tests--book))
                            ("._aux/" . ,(expand-file-name "._aux/main.aux"
                                                           l2sf-tests--book))))
              (setq-local TeX-output-dir (car case))
              (should (equal (latex-to-svg-for-latex--aux-file) (cdr case))))
            (setq-local TeX-output-dir nil)
            (latex-to-svg-for-latex-mode 1)
            (sit-for 0.01)
            (should (equal (l2sf-tests--ref-displays) '("(1.1)"))))
        (dolist (b (buffer-list))
          (unless (memq b before) (kill-buffer b)))))))

(ert-deftest l2sf-mode-binds-no-key ()
  ;; The core mode binds no key, so it shadows none of the markup mode's own
  ;; (`markdown-mode' binds C-c C-x C-l).
  (should (null (cdr latex-to-svg-frontend-mode-map))))

(ert-deftest l2sf-clear-command ()
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$ $b$\n"
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (should (= 2 (length (l2sf-tests--overlays))))
      (latex-to-svg-frontend-clear)
      (should (null (l2sf-tests--overlays))))))

(ert-deftest l2sf-refresh-prefix-recompiles ()
  ;; A prefix argument recompiles the buffer's previews, bypassing the cache.
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$\n"
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((l2sf-tests--image 'fresh))
        (latex-to-svg-frontend-refresh nil '(4)))
      (should (equal l2sf-tests--invalidated '("$a$")))
      (let ((ovs (l2sf-tests--overlays)))
        (should (= 1 (length ovs)))
        (should (eq (overlay-get (car ovs) 'display) 'fresh))))))

(ert-deftest l2sf-regenerate-obsolete-still-works ()
  ;; The obsolete command still recompiles the region or the buffer.
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$\n"
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (with-suppressed-warnings ((obsolete latex-to-svg-frontend-regenerate))
        (latex-to-svg-frontend-regenerate))
      (should (equal l2sf-tests--invalidated '("$a$"))))))

(ert-deftest l2sf-refresh-renders-missing-and-changed ()
  ;; A refresh renders an equation with no preview, renders again one whose
  ;; engine changed, and leaves the equation containing point alone.
  (l2sf-tests--with-stub
    (l2sf-tests--md "text\n\n$a$\n\n$b$\n\n$c$\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-element
       (car (latex-to-svg-frontend--elements (point-min) (point-max))))
      (should (equal (l2sf-tests--values) '("$a$")))
      (goto-char (point-min))
      (search-forward "$c")
      (latex-to-svg-frontend-refresh)
      (should (equal (l2sf-tests--values) '("$a$" "$b$")))
      ;; A changed engine: both previews are rendered again with it.
      (setq l2sf-tests--calls nil)
      (setq-local latex-to-svg-frontend-engine 'ratex)
      (latex-to-svg-frontend-refresh)
      (should (equal (sort (delete-dups
                            (mapcar #'car
                                    (seq-filter (lambda (c) (eq (cdr c) 'ratex))
                                                l2sf-tests--calls)))
                           #'string<)
                     '("$a$" "$b$")))
      (should (cl-every (lambda (o) (eq (overlay-get o 'latex-to-svg-frontend-engine)
                                        'ratex))
                        (l2sf-tests--overlays))))))

(ert-deftest l2sf-option-watcher-updates-buffers ()
  ;; Setting a watched option updates the previews on its own: a buffer-local
  ;; value updates that buffer, a default value every buffer, and a
  ;; let-binding nothing.  The update runs from a timer; run it here directly.
  (l2sf-tests--with-stub
    (l2sf-tests--md "text\n\n$a$\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (unwind-protect
          (progn
            (setq-local latex-to-svg-frontend-engine 'ratex)
            (should (equal latex-to-svg-frontend--option-buffers
                           (list (current-buffer))))
            (should (timerp latex-to-svg-frontend--option-timer))
            (latex-to-svg-frontend--update-after-option)
            (should (eq (overlay-get (car (l2sf-tests--overlays))
                                     'latex-to-svg-frontend-engine)
                        'ratex))
            (should-not latex-to-svg-frontend--option-buffers)
            (let ((latex-to-svg-frontend-foreground-color nil))
              (should-not latex-to-svg-frontend--option-buffers)
              ;; `setq' of a variable with no local value sets its default.
              (setq latex-to-svg-frontend-foreground-color "red")
              (should-not latex-to-svg-frontend--option-buffers)
              (should (equal latex-to-svg-frontend--option-defaults
                             '(latex-to-svg-frontend-foreground-color)))))
        (when (timerp latex-to-svg-frontend--option-timer)
          (cancel-timer latex-to-svg-frontend--option-timer))
        (setq latex-to-svg-frontend--option-timer nil
              latex-to-svg-frontend--option-buffers nil
              latex-to-svg-frontend--option-defaults nil)))))

(ert-deftest l2sf-backend-options-are-watched ()
  ;; The backend's options in the cache key that a project sets in
  ;; `.dir-locals.el' (the three preambles, the files two of them load,
  ;; the width of numbered equations, RaTeX's macros) update the previews
  ;; like this package's own options.
  (dolist (option '(latex-to-svg-backend-preamble-base
                    latex-to-svg-backend-preamble-packages
                    latex-to-svg-backend-preamble-not-precompiled
                    latex-to-svg-backend-preamble-package-files
                    latex-to-svg-backend-preamble-not-precompiled-files
                    latex-to-svg-backend-line-width
                    latex-to-svg-backend-ratex-macros))
    (should (memq #'latex-to-svg-frontend--option-changed
                  (get-variable-watchers option))))
  ;; No backend option is named by an obsolete alias: users read the new
  ;; names.
  (dolist (option latex-to-svg-frontend--watched-options)
    (when (string-prefix-p "latex-to-svg-backend-" (symbol-name option))
      (should-not (get option 'byte-obsolete-variable)))))

(ert-deftest l2sf-option-default-skips-buffers-with-own-value ()
  ;; A change of `latex-to-svg-backend-preamble-packages''s default updates the
  ;; buffers that use the default, not a buffer with its own value (set by
  ;; its `.dir-locals.el').  A buffer-local change updates that buffer.
  (l2sf-tests--with-stub
    (let ((updated nil)
          (own (generate-new-buffer " l2sf-own"))
          (uses-default (generate-new-buffer " l2sf-default")))
      (unwind-protect
          (cl-letf (((symbol-function 'latex-to-svg-frontend--update-buffer)
                     (lambda (buf) (push buf updated))))
            (dolist (buf (list own uses-default))
              (with-current-buffer buf (setq-local latex-to-svg-frontend-mode t)))
            (with-current-buffer own
              (setq-local latex-to-svg-backend-preamble-packages "\\input{m}"))
            (should (equal latex-to-svg-frontend--option-buffers (list own)))
            (latex-to-svg-frontend--update-after-option)
            (should (equal updated (list own)))
            (setq updated nil)
            (let ((latex-to-svg-backend-preamble-packages ""))
              (setq latex-to-svg-backend-preamble-packages "\\input{g}")
              (latex-to-svg-frontend--update-after-option)
              (should (equal updated (list uses-default)))))
        (when (timerp latex-to-svg-frontend--option-timer)
          (cancel-timer latex-to-svg-frontend--option-timer))
        (setq latex-to-svg-frontend--option-timer nil
              latex-to-svg-frontend--option-buffers nil
              latex-to-svg-frontend--option-defaults nil)
        (kill-buffer own)
        (kill-buffer uses-default)))))

(ert-deftest l2sf-appearance-refresh-only-redraws ()
  ;; The automatic refresh after a theme or zoom change only redraws what is
  ;; on screen: it renders no new equation.
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$\n\n$b$\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-element
       (car (latex-to-svg-frontend--elements (point-min) (point-max))))
      (goto-char (point-max))
      (setq l2sf-tests--appearance '("#fff" "#000" 28))
      (latex-to-svg-frontend--refresh-if-changed)
      (should (equal (l2sf-tests--values) '("$a$"))))))

;;;; Minor mode

(ert-deftest l2sf-x-height-of-the-buffer-font ()
  ;; The buffer's x-height is the pixel size of the `default' face's font,
  ;; slot 2 of `font-info' (not its height, slot 3), times the share of it
  ;; `x' rises to.
  (with-temp-buffer
    (l2sf-tests--with-frame
      (should (= (latex-to-svg-frontend--x-height) 10.0)))))

(ert-deftest l2sf-x-height-reports-unmeasurable-font ()
  ;; A font the frame cannot open, or one with no glyph for `x', leaves the
  ;; x-height unknown, so the backend defers sizing -- but it is reported,
  ;; once per buffer, never swallowed.
  (let ((warnings 0))
    (with-temp-buffer
      (l2sf-tests--with-frame
        (cl-letf (((symbol-function 'font-info) (lambda (&rest _) nil))
                  ((symbol-function 'display-warning)
                   (lambda (&rest _) (cl-incf warnings))))
          (should-not (latex-to-svg-frontend--x-height))
          (should-not (latex-to-svg-frontend--x-height))
          ;; One diagnosis for the buffer, not one per equation.
          (should (= 1 warnings))))
      (setq latex-to-svg-frontend--font-warned nil
            warnings 0)
      (l2sf-tests--with-frame
        (cl-letf (((symbol-function 'latex-to-svg-frontend--x-height-ratio)
                   (lambda (&rest _) nil))
                  ((symbol-function 'display-warning)
                   (lambda (&rest _) (cl-incf warnings))))
          (should-not (latex-to-svg-frontend--x-height))
          (should (= 1 warnings)))))))

(ert-deftest l2sf-markdown-mode-renders-and-clears ()
  ;; The Markdown adaptor mode installs the protocol and turns on the core.
  (skip-unless (fboundp 'markdown-ts-mode))
  (l2sf-tests--with-stub
    (with-temp-buffer
      (let ((markdown-ts-mode-hook nil))
        (ignore-errors (markdown-ts-mode)))
      (skip-unless (derived-mode-p 'markdown-ts-mode))
      (insert "$a$ \\[b\\]\n")
      (latex-to-svg-for-markdown-mode 1)
      (should latex-to-svg-frontend-mode)          ; core enabled by the adaptor
      (should (= 2 (length (l2sf-tests--overlays))))
      (latex-to-svg-for-markdown-mode -1)
      (should-not latex-to-svg-frontend-mode)
      (should (null (l2sf-tests--overlays))))))

(ert-deftest l2sf-markdown-mode-refuses-non-markdown ()
  ;; The adaptor gates on the major mode (the core itself does not).
  (with-temp-buffer
    (fundamental-mode)
    (should-error (latex-to-svg-for-markdown-mode 1))
    (should-not latex-to-svg-for-markdown-mode)))

;;;; Gnus adaptor

(defmacro l2sf-tests--gnus (&rest body)
  "Run BODY in an empty `gnus-article-mode' buffer, read-only as Gnus has it."
  (declare (indent 0) (debug t))
  `(with-temp-buffer
     (let ((gnus-article-mode-hook nil))
       (gnus-article-mode))
     (setq buffer-read-only t)
     ,@body))

(defun l2sf-tests--gnus-prepared ()
  "Run `gnus-article-prepare-hook' as Gnus does, for the current buffer.
Gnus runs it with the summary buffer current, where `gnus-article-buffer'
names the article buffer."
  (let ((gnus-article-buffer (current-buffer)))
    (with-temp-buffer
      (run-hooks 'gnus-article-prepare-hook))))

(defun l2sf-tests--gnus-show (text)
  "Replace the article buffer's text with TEXT, as Gnus does for an article.
Leaves point at the start of the body, then runs `gnus-article-prepare-hook'."
  (let ((inhibit-read-only t))
    (erase-buffer)
    (insert text))
  (article-goto-body)
  (l2sf-tests--gnus-prepared))

(ert-deftest l2sf-gnus-mode-refuses-non-article ()
  ;; The adaptor gates on the major mode (the core itself does not).
  (with-temp-buffer
    (fundamental-mode)
    (should-error (latex-to-svg-for-gnus-mode 1) :type 'user-error)
    (should-not latex-to-svg-for-gnus-mode)))

(ert-deftest l2sf-gnus-mode-draws-each-article ()
  ;; The mode turns on in the empty article buffer, from
  ;; `gnus-article-mode-hook'.  Each article Gnus shows in the buffer is
  ;; drawn from `gnus-article-prepare-hook', including the equation point is
  ;; in; the previous article's previews are gone.  Numbering is off in the
  ;; buffer unless set there; turning the mode off restores it.  The
  ;; pandoc guards on `$' stay, so prices in a mail are not math.
  (l2sf-tests--with-stub
    (l2sf-tests--gnus
      (latex-to-svg-for-gnus-mode 1)
      (should latex-to-svg-frontend-mode)
      (should-not latex-to-svg-frontend-number-equations)
      (should latex-to-svg-frontend-dollar-guards)
      (l2sf-tests--gnus-show "Subject: on $x$\n\n$a$ and \\(b\\), $30 and $50\n")
      (should (equal (l2sf-tests--values) '("$x$" "$a$" "\\(b\\)")))
      (l2sf-tests--gnus-show "Subject: none\n\n$c$\n")
      (should (equal (l2sf-tests--values) '("$c$")))
      (latex-to-svg-for-gnus-mode -1)
      (should-not latex-to-svg-frontend-mode)
      (should-not (local-variable-p 'latex-to-svg-frontend-number-equations))
      (should-not (memq #'latex-to-svg-for-gnus--article-prepared
                        gnus-article-prepare-hook))
      (should (null (l2sf-tests--overlays)))))
  ;; A buffer-local value set before the mode is kept.
  (l2sf-tests--with-stub
    (l2sf-tests--gnus
      (setq-local latex-to-svg-frontend-number-equations t)
      (latex-to-svg-for-gnus-mode 1)
      (should latex-to-svg-frontend-number-equations)
      (latex-to-svg-for-gnus-mode -1)
      (should latex-to-svg-frontend-number-equations))))

(ert-deftest l2sf-gnus-keeps-article-faces ()
  ;; Gnus puts its header faces on the text as `face' properties, and
  ;; `gnus-article-mode' sets no `font-lock-defaults'.  The faces survive
  ;; the mode and a fontification.
  (l2sf-tests--with-stub
    (l2sf-tests--gnus
      (latex-to-svg-for-gnus-mode 1)
      (let ((inhibit-read-only t))
        (insert (propertize "Subject:" 'face 'gnus-header-name) " "
                (propertize "On $x$" 'face 'gnus-header-subject)
                "\n\nbody\n"))
      (l2sf-tests--gnus-prepared)
      (font-lock-ensure)
      (should (eq (get-text-property (point-min) 'face) 'gnus-header-name))
      (should (eq (get-text-property (+ (point-min) 9) 'face)
                  'gnus-header-subject))
      (should (equal (l2sf-tests--values) '("$x$"))))))

(ert-deftest l2sf-gnus-removes-emphasis-inside-math ()
  ;; `article-emphasize' reads `/b/' as italic inside math too: it hides the
  ;; slashes and puts the face on an overlay.  Inside math the adaptor shows
  ;; the slashes again and deletes the overlay; in prose it keeps both.
  (l2sf-tests--with-stub
    (l2sf-tests--gnus
      (latex-to-svg-for-gnus-mode 1)
      (let ((inhibit-read-only t))
        (insert "Subject: x\n\nsee $a /b/ c$ and /word/ here.\n"))
      (article-emphasize)
      (l2sf-tests--gnus-prepared)
      (let ((math (save-excursion (goto-char (point-min))
                                  (search-forward "/b/")))
            (prose (save-excursion (goto-char (point-min))
                                   (search-forward "/word/"))))
        (should-not (get-text-property (- math 3) 'invisible))
        (should-not (get-text-property (- math 1) 'invisible))
        (should-not (seq-find (lambda (ov) (eq (overlay-get ov 'face)
                                               'gnus-emphasis-italic))
                              (overlays-in (- math 3) math)))
        (should (get-text-property (- prose 6) 'invisible))
        (should (seq-find (lambda (ov) (eq (overlay-get ov 'face)
                                           'gnus-emphasis-italic))
                          (overlays-in (- prose 6) prose)))))))

;;;; Elfeed adaptor

(defvar l2sf-tests--elfeed-text ""
  "The text `elfeed-show-refresh' inserts in `l2sf-tests--elfeed'.")

(defmacro l2sf-tests--elfeed (&rest body)
  "Run BODY in an `elfeed-show-mode' buffer, as `elfeed-show-entry' sets it up.
The mode hook turns on `latex-to-svg-for-elfeed-mode', the global
`elfeed-show-update-hook' is empty, and `elfeed-show-refresh' inserts
the text of `l2sf-tests--elfeed-text' in place of an entry's."
  (declare (indent 0) (debug t))
  `(progn
     (skip-unless (fboundp 'elfeed-show-mode))
     (with-temp-buffer
       ;; The mode makes the update hook buffer-local, which Emacs warns
       ;; about while `let' binds it: bind its default value instead.
       (cl-letf (((default-value 'elfeed-show-update-hook) nil))
         (let ((elfeed-show-mode-hook (list #'latex-to-svg-for-elfeed-mode))
               (elfeed-show-refresh-function
                (lambda ()
                  (let ((inhibit-read-only t))
                    (erase-buffer)
                    (insert l2sf-tests--elfeed-text)
                    (goto-char (point-min))))))
           (elfeed-show-mode)
           ,@body)))))

(defun l2sf-tests--elfeed-show (text)
  "Show TEXT as `elfeed-show-entry' shows an entry in the current buffer.
It runs `elfeed-show-mode' again, then `elfeed-show-refresh'."
  (elfeed-show-mode)
  (let ((l2sf-tests--elfeed-text text))
    (elfeed-show-refresh)))

(ert-deftest l2sf-elfeed-mode-refuses-non-entry ()
  ;; The adaptor gates on the major mode (the core itself does not).
  (with-temp-buffer
    (fundamental-mode)
    (should-error (latex-to-svg-for-elfeed-mode 1) :type 'user-error)
    (should-not latex-to-svg-for-elfeed-mode)))

(ert-deftest l2sf-elfeed-mode-draws-each-entry ()
  ;; `elfeed-show-entry' runs `elfeed-show-mode' again for each entry,
  ;; which turns the mode on from the mode hook, then shows the entry.
  ;; Each entry is drawn from `elfeed-show-update-hook', the title
  ;; included; the previous entry's previews are gone.  A revert
  ;; (`elfeed-show-refresh' alone) draws the entry again.  Numbering is
  ;; off in the buffer unless set there; turning the mode off restores it.
  (l2sf-tests--with-stub
    (l2sf-tests--elfeed
      (should latex-to-svg-for-elfeed-mode)
      (should latex-to-svg-frontend-mode)
      (should-not latex-to-svg-frontend-number-equations)
      (should latex-to-svg-frontend-dollar-guards)
      (l2sf-tests--elfeed-show
       "Title: on $|T\\rangle$\nLink: x\n\n$a$ and \\(b\\), $30 and $50\n")
      (should (equal (l2sf-tests--values)
                     '("$|T\\rangle$" "$a$" "\\(b\\)")))
      (l2sf-tests--elfeed-show "Title: none\n\n$c$\n")
      (should (equal (l2sf-tests--values) '("$c$")))
      (let ((l2sf-tests--elfeed-text "Title: none\n\n$d$\n"))
        (elfeed-show-refresh))
      (should (equal (l2sf-tests--values) '("$d$")))
      (latex-to-svg-for-elfeed-mode -1)
      (should-not latex-to-svg-frontend-mode)
      (should-not (local-variable-p 'latex-to-svg-frontend-number-equations))
      (should-not (memq #'latex-to-svg-for-elfeed--entry-shown
                        elfeed-show-update-hook))
      (should (null (l2sf-tests--overlays)))))
  ;; A buffer-local value set before the mode is kept.
  (l2sf-tests--with-stub
    (l2sf-tests--elfeed
      (latex-to-svg-for-elfeed-mode -1)
      (setq-local latex-to-svg-frontend-number-equations t)
      (latex-to-svg-for-elfeed-mode 1)
      (should latex-to-svg-frontend-number-equations)
      (latex-to-svg-for-elfeed-mode -1)
      (should latex-to-svg-frontend-number-equations))))

;;;; Refresh

(ert-deftest l2sf-refresh-updates-image ()
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$\n"
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (should (eq (overlay-get (car (l2sf-tests--overlays)) 'display) 'fake-image))
      (let ((l2sf-tests--image 'retinted-image))
        (latex-to-svg-frontend-refresh))
      (should (eq (overlay-get (car (l2sf-tests--overlays)) 'display) 'retinted-image)))))

(ert-deftest l2sf-refresh-compiles-a-cache-miss ()
  ;; After a change of a backend option in the cache key (the preamble),
  ;; the refresh finds no picture: it passes a callback and the equation's
  ;; `:metadata', and the callback installs the compiled picture.  A
  ;; callback for an overlay deleted in the meantime does nothing.
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\begin{equation}\nx\n\\end{equation}\n\n$a$\n"
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((callbacks nil)
            (metadata nil))
        (cl-letf (((symbol-function 'latex-to-svg-backend)
                   (lambda (_latex &rest args)
                     (l2sf-tests--check-colors args)
                     (push (plist-get args :callback) callbacks)
                     (push (plist-get args :metadata) metadata)
                     nil)))
          (latex-to-svg-frontend-refresh))
        (should (= (length callbacks) 2))
        (should (seq-every-p #'functionp callbacks))
        (should (equal (sort (delq nil metadata) #'<) '(1)))
        (dolist (ov (l2sf-tests--overlays))
          (should (eq (overlay-get ov 'display) 'fake-image)))
        (delete-overlay (car (last (l2sf-tests--overlays))))
        (let ((l2sf-tests--image 'compiled))
          (dolist (callback callbacks)
            (funcall callback nil)))
        (should (equal (mapcar (lambda (ov) (overlay-get ov 'display))
                               (l2sf-tests--overlays))
                       '(compiled)))))))

(ert-deftest l2sf-refresh-whose-compile-fails ()
  ;; After a change of the preamble, the compile of a numbered equation
  ;; fails: its preview is replaced by a failed overlay that keeps its
  ;; numbers, engine and fallback.  An equation edited in the meantime is
  ;; left to the render of the edit.
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\begin{equation}\nx\n\\end{equation}\n\n$a$\n"
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((callbacks nil))
        (cl-letf (((symbol-function 'latex-to-svg-backend)
                   (lambda (_latex &rest args)
                     (push (plist-get args :callback) callbacks)
                     nil)))
          (latex-to-svg-frontend-refresh))
        (pcase-let ((`(,equation ,inline) (l2sf-tests--overlays)))
          (overlay-put inline 'latex-to-svg-frontend-modified t)
          (dolist (callback callbacks)
            (funcall callback l2sf-tests--failure))
          (should (eq (overlay-get inline 'display) 'fake-image))
          (should-not (overlay-buffer equation)))
        (let ((failed (car (l2sf-tests--overlays))))
          (should (equal (overlay-get failed 'latex-to-svg-frontend-failure)
                         l2sf-tests--failure))
          (should (equal (overlay-get failed 'latex-to-svg-frontend-source)
                         "\\begin{equation}\nx\n\\end{equation}"))
          (should (equal (overlay-get failed 'latex-to-svg-frontend-enums)
                         '(1 . 1)))
          (should (eq (overlay-get failed 'latex-to-svg-frontend-engine)
                      'latex))
          (should-not (overlay-get failed 'display)))))))

(defmacro l2sf-tests--with-pending (&rest body)
  "Run BODY with a backend whose compiles finish when the test says.
The backend returns the image of LATEX in the alist `ready' when there
is one, else records LATEX and its callback in the alist `pending' and
returns nil.  `(finish LATEX IMAGE)' makes IMAGE ready and runs the
callback recorded for LATEX.  `(fail LATEX FAILURE)' runs that callback
with the failure plist FAILURE.  Issue #5."
  (declare (indent 0) (debug t))
  `(let ((ready nil) (pending nil))
     (cl-letf (((symbol-function 'latex-to-svg-backend)
                (lambda (latex &rest args)
                  (l2sf-tests--check-colors args)
                  (or (cdr (assoc latex ready))
                      (progn (push (cons latex (plist-get args :callback))
                                   pending)
                             nil)))))
       (cl-flet ((finish (latex image)
                   (push (cons latex image) ready)
                   (funcall (cdr (assoc latex pending)) nil))
                 (fail (latex failure)
                   (funcall (cdr (assoc latex pending)) failure)))
         ,@body))))

(ert-deftest l2sf-late-picture-does-not-replace-newer-one ()
  ;; `$x$' is edited to `$y$' and rendered again; the compile of `$x$'
  ;; finishes last.
  (l2sf-tests--with-stub
    (l2sf-tests--with-pending
      (l2sf-tests--md "Before $x$ after\n"
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (goto-char 10) (delete-char -1) (insert "y")
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (finish "$y$" 'new-image)
        (finish "$x$" 'old-image)
        (should (equal (mapcar (lambda (ov)
                                 (list (overlay-get ov 'latex-to-svg-frontend-source)
                                       (overlay-get ov 'display)))
                               (l2sf-tests--overlays))
                       '(("$y$" new-image))))))))

(ert-deftest l2sf-late-picture-needs-the-same-source ()
  ;; `$x$' is edited to `$y$' and not rendered again yet.
  (l2sf-tests--with-stub
    (l2sf-tests--with-pending
      (l2sf-tests--md "Before $x$ after\n"
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (goto-char 10) (delete-char -1) (insert "y")
        (finish "$x$" 'old-image)
        (should-not (l2sf-tests--overlays))))))

(ert-deftest l2sf-late-picture-after-clear-is-dropped ()
  (l2sf-tests--with-stub
    (l2sf-tests--with-pending
      (l2sf-tests--md "Before $x$ after\n"
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (latex-to-svg-frontend-clear)
        (finish "$x$" 'image)
        (should-not (l2sf-tests--overlays))))))

(ert-deftest l2sf-late-picture-keeps-revealed-source ()
  ;; Point moved into `$x$' while it compiled, and its source is shown.
  (l2sf-tests--with-stub
    (l2sf-tests--with-pending
      (l2sf-tests--md "Before $x$ after\n"
        (latex-to-svg-frontend-mode 1)
        (goto-char 9)
        (latex-to-svg-frontend--handle-cursor)
        (finish "$x$" 'image)
        (let ((ov (car (l2sf-tests--overlays))))
          (should (eq (overlay-get ov 'latex-to-svg-frontend-image) 'image))
          (should-not (overlay-get ov 'display))
          (latex-to-svg-frontend--handle-cursor)
          (should-not (overlay-get ov 'display))
          (goto-char (point-max))
          (latex-to-svg-frontend--handle-cursor)
          (should (eq (overlay-get ov 'display) 'image)))
        (latex-to-svg-frontend-mode -1)))))

(ert-deftest l2sf-late-picture-after-point-moved-in-a-command ()
  ;; Point moved into `$x$' after the last `--handle-cursor', as inside a
  ;; command, when the picture arrived.
  (l2sf-tests--with-stub
    (l2sf-tests--with-pending
      (l2sf-tests--md "Before $x$ after\n"
        (latex-to-svg-frontend-mode 1)
        (goto-char (point-max))
        (latex-to-svg-frontend--handle-cursor)
        (goto-char 9)
        (finish "$x$" 'image)
        (should-not (overlay-get (car (l2sf-tests--overlays)) 'display))
        (latex-to-svg-frontend-mode -1)))))

(ert-deftest l2sf-request-the-backend-does-not-call-is-collected ()
  ;; The backend calls no callback for an equation it has compiled,
  ;; requested with no `:x-height' (no window shows the buffer).
  (l2sf-tests--with-stub
    (l2sf-tests--md "Before $x$ after\n"
      (cl-letf (((symbol-function 'latex-to-svg-backend)
                 (lambda (_latex &rest args)
                   (when (plist-get args :x-height)
                     (error "Unexpected :x-height"))
                   nil)))
        (latex-to-svg-frontend--render-region (point-min) (point-max)))
      (garbage-collect)
      (should (zerop (hash-table-count latex-to-svg-frontend--requests))))))

(ert-deftest l2sf-late-picture-after-mode-off-is-dropped ()
  (l2sf-tests--with-stub
    (l2sf-tests--with-pending
      (l2sf-tests--md "Before $x$ after\n"
        (latex-to-svg-frontend-mode 1)
        (latex-to-svg-frontend-mode -1)
        (finish "$x$" 'image)
        (should-not (l2sf-tests--overlays))
        ;; Turned off and on again: only the new request installs its
        ;; picture.
        (setq ready nil pending nil)
        (latex-to-svg-frontend-mode 1)
        (latex-to-svg-frontend-mode -1)
        (latex-to-svg-frontend-mode 1)
        (pcase-let ((`(,new ,old) (mapcar #'cdr pending)))
          (push '("$x$" . image) ready)
          (funcall old nil)
          (should-not (l2sf-tests--overlays))
          (funcall new nil)
          (should (equal (mapcar (lambda (ov) (overlay-get ov 'display))
                                 (l2sf-tests--overlays))
                         '(image))))
        (latex-to-svg-frontend-mode -1)))))

(ert-deftest l2sf-refresh-if-changed-gated-on-appearance ()
  (l2sf-tests--with-stub
    (l2sf-tests--with-frame
      (l2sf-tests--md "$a$\n"
        (setq-local latex-to-svg-frontend-mode t)
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (let ((l2sf-tests--image 'should-not-apply))
          (latex-to-svg-frontend--refresh-if-changed)
          (should (eq (overlay-get (car (l2sf-tests--overlays)) 'display) 'fake-image)))
        (setq l2sf-tests--appearance '("#fff" "#000" 28))
        (let ((l2sf-tests--image 'applied))
          (latex-to-svg-frontend--refresh-if-changed)
          (should (eq (overlay-get (car (l2sf-tests--overlays)) 'display) 'applied)))))))

(ert-deftest l2sf-appearance-refresh-needs-a-window ()
  ;; While no graphical window shows the buffer, a changed appearance
  ;; fetches nothing: no image could be drawn.  The appearance there is
  ;; (nil nil nil), as on a terminal frame of a daemon.
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$\n"
      (setq-local latex-to-svg-frontend-mode t)
      (l2sf-tests--with-frame
        (latex-to-svg-frontend--render-region (point-min) (point-max)))
      (should (latex-to-svg-frontend--present-p))
      (setq l2sf-tests--appearance '(nil nil nil))
      (cl-letf (((symbol-function 'latex-to-svg-frontend--refresh-buffer)
                 (lambda (_buffer) (error "Refreshed with no window"))))
        (latex-to-svg-frontend--refresh-if-changed)))))

(ert-deftest l2sf-graphical-p-any-frame ()
  ;; Some live frame is graphical, whichever frame is selected.
  (let ((graphical nil))
    (cl-letf (((symbol-function 'frame-list) (lambda () '(tty gui)))
              ((symbol-function 'display-graphic-p)
               (lambda (&optional frame) (memq frame graphical))))
      (should-not (latex-to-svg-frontend--graphical-p))
      (setq graphical '(gui))
      (should (latex-to-svg-frontend--graphical-p))
      (setq graphical '(tty))
      (should (latex-to-svg-frontend--graphical-p)))))

(ert-deftest l2sf-no-request-without-graphical-frame ()
  ;; While no frame is graphical, nothing is sent to the backend, on a
  ;; render or a refresh.
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$ \\[b\\]\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (setq l2sf-tests--calls nil)
      (cl-letf (((symbol-function 'latex-to-svg-frontend--graphical-p)
                 (lambda () nil)))
        (latex-to-svg-frontend--refresh-buffer (current-buffer))
        (latex-to-svg-frontend--clear-region (point-min) (point-max))
        (setq latex-to-svg-frontend--undrawn nil)
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (should-not l2sf-tests--calls)
        (should-not (l2sf-tests--overlays))
        (should latex-to-svg-frontend--undrawn)))))

(ert-deftest l2sf-request-for-a-buried-buffer ()
  ;; With a graphical frame and no window showing the buffer, the request
  ;; is sent with no color and no font height: the backend compiles.
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$\n"
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (should (equal l2sf-tests--calls '(("$a$" . latex))))
      (should (plist-member l2sf-tests--last-args :x-height))
      (should-not (plist-get l2sf-tests--last-args :x-height))
      (should (plist-member l2sf-tests--last-args :color))
      (should-not (plist-get l2sf-tests--last-args :color))
      (should latex-to-svg-frontend--undrawn))))

(ert-deftest l2sf-undrawn-math-drawn-when-shown ()
  ;; Math with no preview, because no window showed the buffer or because
  ;; no frame was graphical, is drawn when a graphical window shows it.
  ;; Like the backend, the stub returns no image without a font height.
  (dolist (graphical '(t nil))
    (l2sf-tests--with-stub
      (let ((stub (symbol-function 'latex-to-svg-backend)))
        (cl-letf (((symbol-function 'latex-to-svg-backend)
                   (lambda (latex &rest args)
                     (let ((image (apply stub latex args)))
                       (and (plist-get args :x-height) image)))))
          (l2sf-tests--md "$a$ \\[b\\]\n"
            (goto-char (point-max))
            (setq-local latex-to-svg-frontend-mode t)
            (cl-letf (((symbol-function 'latex-to-svg-frontend--graphical-p)
                       (lambda () graphical)))
              (latex-to-svg-frontend--render-region (point-min) (point-max)))
            (should-not (l2sf-tests--overlays))
            (should latex-to-svg-frontend--undrawn)
            ;; No window shows it yet: nothing to do.
            (latex-to-svg-frontend--refresh-if-changed)
            (should-not (l2sf-tests--overlays))
            (l2sf-tests--with-frame
              (latex-to-svg-frontend--refresh-if-changed))
            (should (equal (l2sf-tests--values) '("$a$" "\\[b\\]")))
            (should-not latex-to-svg-frontend--undrawn)))))))

(ert-deftest l2sf-on-appearance-change-refreshes-changed-buffers ()
  ;; A frame font change is global: the handler sweeps every mode buffer,
  ;; but still only refreshes the ones whose appearance actually changed.
  (l2sf-tests--with-stub
    (l2sf-tests--with-frame
      (l2sf-tests--md "$a$\n"
        (setq-local latex-to-svg-frontend-mode t)
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (let ((l2sf-tests--image 'should-not-apply))
          (latex-to-svg-frontend-on-appearance-change)
          (sit-for 0.1)
          (should (eq (overlay-get (car (l2sf-tests--overlays)) 'display)
                      'fake-image)))
        ;; Same font, bigger frame font -> new measured height.
        (setq l2sf-tests--appearance '("#000" "#fff" 40))
        (let ((l2sf-tests--image 'rescaled))
          (latex-to-svg-frontend-on-appearance-change)
          (sit-for 0.1)
          (should (eq (overlay-get (car (l2sf-tests--overlays)) 'display)
                      'rescaled)))))))

(ert-deftest l2sf-on-appearance-change-skips-buffers-without-the-mode ()
  (l2sf-tests--with-stub
    (l2sf-tests--with-frame
      (l2sf-tests--md "$a$\n"
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (setq-local latex-to-svg-frontend-mode nil)
        (setq l2sf-tests--appearance '("#000" "#fff" 40))
        (let ((l2sf-tests--image 'should-not-apply))
          (latex-to-svg-frontend-on-appearance-change)
          (sit-for 0.1)
          (should (eq (overlay-get (car (l2sf-tests--overlays)) 'display)
                      'fake-image)))))))

(ert-deftest l2sf-first-render-sees-dir-locals ()
  ;; Emacs runs a major mode's hooks before it applies `.dir-locals.el'.
  ;; In a buffer visiting a file the first render runs from a timer, so
  ;; the backend sees the preamble `.dir-locals.el' sets.
  (let* ((dir (make-temp-file "l2sf-dir-locals" t))
         (file (expand-file-name "a.txt" dir))
         (seen 'none)
         (buffer nil))
    (unwind-protect
        (l2sf-tests--with-stub
          (with-temp-file (expand-file-name ".dir-locals.el" dir)
            (prin1 '((text-mode
                      . ((latex-to-svg-backend-preamble-packages . "\\input{m}"))))
                   (current-buffer)))
          (with-temp-file file (insert "$a$\n"))
          (cl-letf (((symbol-function 'latex-to-svg-backend)
                     (lambda (_latex &rest args)
                       (l2sf-tests--check-colors args)
                       (setq seen latex-to-svg-backend-preamble-packages)
                       l2sf-tests--image)))
            (let ((enable-local-variables :all)
                  (text-mode-hook (list #'latex-to-svg-frontend-mode)))
              (setq buffer (find-file-noselect file))
              (with-current-buffer buffer
                (should latex-to-svg-frontend-mode)
                (should (eq seen 'none))
                (should-not (l2sf-tests--overlays))
                (sit-for 0.01)
                (should (equal seen "\\input{m}"))
                (should (l2sf-tests--overlays))))))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory dir t))))

(ert-deftest l2sf-major-mode-change-clears-previews ()
  ;; `normal-mode' (also run by `revert-buffer') changes the major mode,
  ;; which keeps overlays.  The mode clears its previews first, so the
  ;; mode hook renders again: the new picture when there is one, none when
  ;; the equation no longer compiles.
  (let* ((dir (make-temp-file "l2sf-normal-mode" t))
         (file (expand-file-name "a.txt" dir))
         (buffer nil))
    (unwind-protect
        (l2sf-tests--with-stub
          (with-temp-file file (insert "$a$\n"))
          (let ((text-mode-hook (list #'latex-to-svg-frontend-mode))
                (displayed (lambda ()
                             (mapcar (lambda (ov) (overlay-get ov 'display))
                                     (l2sf-tests--overlays)))))
            (setq buffer (find-file-noselect file))
            (with-current-buffer buffer
              (sit-for 0.01)
              (should (equal (funcall displayed) '(fake-image)))
              (let ((l2sf-tests--image 'new))
                (normal-mode)
                (sit-for 0.01)
                (should latex-to-svg-frontend-mode)
                (should (equal (funcall displayed) '(new))))
              (let ((l2sf-tests--image nil))
                (normal-mode)
                (sit-for 0.01)
                (should-not (funcall displayed))))))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory dir t))))

(ert-deftest l2sf-mode-off-cancels-first-render ()
  ;; Turning the mode off before the scheduled first render cancels it.
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$\n"
      (setq buffer-file-name (expand-file-name "l2sf-none.txt"
                                               temporary-file-directory))
      (unwind-protect
          (progn
            (latex-to-svg-frontend-mode 1)
            (should (timerp latex-to-svg-frontend--initial-render-timer))
            (latex-to-svg-frontend-mode -1)
            (should-not latex-to-svg-frontend--initial-render-timer)
            (sit-for 0.01)
            (should-not (l2sf-tests--overlays)))
        (set-buffer-modified-p nil)
        (setq buffer-file-name nil)))))

(ert-deftest l2sf-installs-no-global-hooks ()
  ;; Policy: theme / frame-font tracking is opt-in.  Loading the package
  ;; (and enabling the mode) must never touch a global hook.
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$\n"
      (latex-to-svg-frontend-mode 1)
      (should-not (memq 'latex-to-svg-frontend-on-appearance-change
                        (default-value 'after-setting-font-hook)))
      (should-not (memq 'latex-to-svg-frontend-on-appearance-change
                        (default-value 'enable-theme-functions)))
      (should-not (memq 'latex-to-svg-frontend--maybe-refresh
                        (default-value 'window-buffer-change-functions))))))

;;;; Buffers that share the text

(defmacro l2sf-tests--with-clone (text &rest body)
  "Run BODY with a buffer holding TEXT, the mode on, and an indirect clone.
BODY sees them as `base' and `clone'.  Point is at the end of both, and
`--handle-cursor' has run once in each."
  (declare (indent 1) (debug t))
  `(let ((base (generate-new-buffer " *l2sf-base*"))
         (clone nil))
     (unwind-protect
         (progn
           (with-current-buffer base
             (insert ,text)
             (latex-to-svg-frontend-mode 1)
             (goto-char (point-max))
             (latex-to-svg-frontend--handle-cursor)
             (setq clone (clone-indirect-buffer " *l2sf-clone*" nil)))
           (with-current-buffer clone
             (goto-char (point-max))
             (latex-to-svg-frontend--handle-cursor))
           ,@body)
       ;; Killing the base buffer kills its indirect buffers.
       (when (buffer-live-p base)
         (kill-buffer base)))))

(defun l2sf-tests--shared (buffer)
  "Return the buffers that share BUFFER's text with the mode on."
  (buffer-local-value 'latex-to-svg-frontend--shared-buffers buffer))

(ert-deftest l2sf-clone-renders-its-own-previews ()
  ;; A clone starts with copies of the base buffer's local variables and
  ;; overlays.  It takes its own marker and renders its own previews and
  ;; line breaks.  Each copied preview records the base buffer's
  ;; line-break overlays, which stay.
  (l2sf-tests--with-stub
    (let ((latex-to-svg-frontend-number-equations nil))
      (l2sf-tests--with-clone "a $x=\\mathrm\n{Tr}$ predicts $y$ c\n"
        (let ((base-ovs (with-current-buffer base (l2sf-tests--overlays))))
          (with-current-buffer clone
            (let ((ovs (l2sf-tests--overlays)))
              (should (equal (l2sf-tests--values ovs)
                             '("$x=\\mathrm\n{Tr}$" "$y$")))
              (dolist (ov ovs)
                (should (eq (overlay-buffer ov) clone))
                (should (eq (overlay-get ov 'display) l2sf-tests--image)))
              (should (equal (mapcar #'caddr (l2sf-tests--line-breaks (car ovs)))
                             '(" ")))
              (should (= 1 (seq-count
                            (lambda (o)
                              (overlay-get o 'latex-to-svg-frontend-line-break))
                            (overlays-in (point-min) (point-max)))))
              (should (eq (marker-buffer latex-to-svg-frontend--last-point)
                          clone))))
          (with-current-buffer base
            (should (equal (l2sf-tests--overlays) base-ovs))
            (should (equal (mapcar #'caddr
                                   (l2sf-tests--line-breaks (car base-ovs)))
                           '(" ")))
            (should (eq (marker-buffer latex-to-svg-frontend--last-point)
                        base)))
          (should (equal (l2sf-tests--shared base) (list clone base))))))))

(ert-deftest l2sf-clone-mode-off-leaves-base-alone ()
  ;; The clone started with the base buffer's own request table, timer
  ;; and marker.  Turning the mode off in the clone used to empty that
  ;; table, so a picture the base buffer was waiting for was never shown,
  ;; and to cancel the base buffer's reconcile.
  (l2sf-tests--with-stub
    (l2sf-tests--with-pending
      (l2sf-tests--with-clone "$x$ and $y$\n"
        (with-current-buffer base
          (insert "z"))
        (with-current-buffer clone
          (latex-to-svg-frontend-mode -1))
        (with-current-buffer base
          (should (eq (marker-buffer latex-to-svg-frontend--last-point) base))
          (should (memq latex-to-svg-frontend--reconcile-timer timer-idle-list))
          (should (= 2 (hash-table-count latex-to-svg-frontend--requests))))
        (should (equal (l2sf-tests--shared base) (list base)))
        ;; The base buffer and the clone each requested `$y$'.
        (push (cons "$y$" 'y-image) ready)
        (dolist (request pending)
          (when (equal (car request) "$y$")
            (funcall (cdr request) nil)))
        (with-current-buffer base
          (should (equal (mapcar (lambda (ov)
                                   (list (overlay-get ov 'latex-to-svg-frontend-value)
                                         (overlay-get ov 'display)))
                                 (l2sf-tests--overlays))
                         '(("$y$" y-image)))))))))

(ert-deftest l2sf-clone-hook-of-another-package-runs-after-ours ()
  ;; markdown-ts-appear turns the mode off in a clone from its own
  ;; `clone-indirect-buffer-hook'.  A function added to the hook after
  ;; the mode was turned on runs first at the default depth; it then
  ;; turned the mode off while the clone still held the base buffer's
  ;; request table, and emptied it.
  (l2sf-tests--with-stub
    (l2sf-tests--with-pending
      (let ((base (generate-new-buffer " *l2sf-base*")))
        (unwind-protect
            (with-current-buffer base
              (insert "$x$ and $y$\n")
              (latex-to-svg-frontend-mode 1)
              (add-hook 'clone-indirect-buffer-hook
                        (lambda () (latex-to-svg-frontend-mode -1)) nil t)
              (with-current-buffer (clone-indirect-buffer " *l2sf-clone*" nil)
                (should-not latex-to-svg-frontend-mode))
              (should (= 2 (hash-table-count latex-to-svg-frontend--requests)))
              (should (equal (l2sf-tests--shared base) (list base))))
          (kill-buffer base))))))

(defun l2sf-tests--edit-x-to-w (editor other)
  "In EDITOR, edit `$x$' to `$w$' and leave it; check OTHER follows.
While point is in the equation, OTHER shows its source and nothing is
compiled.  Once point leaves it, both show the new picture."
  (with-current-buffer editor
    (goto-char 9)
    (latex-to-svg-frontend--handle-cursor)
    (delete-char 1)
    (insert "w")
    (latex-to-svg-frontend--handle-cursor))
  (with-current-buffer other
    (let ((ov (car (l2sf-tests--overlays))))
      (should-not (overlay-get ov 'display))
      (should (overlay-get ov 'latex-to-svg-frontend-modified))))
  (should-not (assoc "$w$" l2sf-tests--calls))
  (with-current-buffer editor
    (goto-char (point-max))
    (latex-to-svg-frontend--handle-cursor))
  (dolist (buffer (list editor other))
    (with-current-buffer buffer
      (should (equal (l2sf-tests--values) '("$w$")))
      (should (eq (overlay-get (car (l2sf-tests--overlays)) 'display)
                  l2sf-tests--image)))))

(ert-deftest l2sf-edit-in-clone-reaches-base ()
  ;; Emacs runs the modification hooks of overlays only in the buffer
  ;; where the text changed, so the base buffer kept the picture of `$x$'
  ;; over the text `$w$'.
  (l2sf-tests--with-stub
    (l2sf-tests--with-clone "Before $x$ after\n"
      (l2sf-tests--edit-x-to-w clone base))))

(ert-deftest l2sf-edit-in-base-reaches-clone ()
  (l2sf-tests--with-stub
    (l2sf-tests--with-clone "Before $x$ after\n"
      (l2sf-tests--edit-x-to-w base clone))))

(ert-deftest l2sf-paste-in-clone-reaches-base ()
  ;; A paste has no clean leave: the debounced pass of the buffer it
  ;; happened in renders the new math in the other buffer too.  The
  ;; equation that contains point in the clone is not compiled in the
  ;; base buffer, whose own point is elsewhere.
  (l2sf-tests--with-stub
    (l2sf-tests--with-clone "Before $x$ after\n\n\n"
      (with-current-buffer clone
        (goto-char (point-max))
        (insert "$p$ and $q$")
        (backward-char 1)
        (latex-to-svg-frontend--debounced-pass clone))
      (should-not (assoc "$q$" l2sf-tests--calls))
      (dolist (buffer (list clone base))
        (with-current-buffer buffer
          (should (equal (l2sf-tests--values) '("$x$" "$p$"))))))))

(ert-deftest l2sf-shared-buffers-follow-the-mode ()
  ;; A buffer joins its base buffer's list when the mode turns on there,
  ;; and leaves it when the mode turns off or the buffer is killed.  An
  ;; indirect buffer made without CLONE starts with the mode off.  The
  ;; list survives a change of the base buffer's major mode.
  (l2sf-tests--with-stub
    (l2sf-tests--with-clone "$x$\n"
      (let ((plain (make-indirect-buffer base " *l2sf-plain*")))
        (with-current-buffer plain
          (should-not latex-to-svg-frontend-mode))
        (should (equal (l2sf-tests--shared base) (list clone base)))
        (with-current-buffer plain
          (latex-to-svg-frontend-mode 1))
        (should (equal (l2sf-tests--shared base) (list plain clone base)))
        (with-current-buffer base
          (text-mode))
        (should (equal (l2sf-tests--shared base) (list plain clone)))
        (kill-buffer clone)
        (should (equal (l2sf-tests--shared base) (list plain)))
        (with-current-buffer plain
          (latex-to-svg-frontend-mode -1))
        (should-not (l2sf-tests--shared base))))))

;;;; Numbering

(ert-deftest l2sf-counts-single-environments ()
  (should (= 1 (latex-to-svg-frontend--count-numbered-equations
                "\\begin{equation}\nx=1\n\\end{equation}")))
  (should (= 0 (latex-to-svg-frontend--count-numbered-equations
                "\\begin{equation*}\nx=1\n\\end{equation*}")))
  (should (= 0 (latex-to-svg-frontend--count-numbered-equations
                "\\begin{equation}\nx=1\\nonumber\n\\end{equation}"))))

(ert-deftest l2sf-multline-consumes-one ()
  (should (= 1 (latex-to-svg-frontend--count-numbered-equations
                "\\begin{multline}\na\\\\b\\\\c\n\\end{multline}"))))

(ert-deftest l2sf-counts-multi-rows ()
  (should (= 3 (latex-to-svg-frontend--count-numbered-equations
                "\\begin{align}\na&=b\\\\\nc&=d\\\\\ne&=f\n\\end{align}")))
  (should (= 2 (latex-to-svg-frontend--count-numbered-equations
                "\\begin{align}\na&=b\\\\\nc&=d\\nonumber\\\\\ne&=f\n\\end{align}"))))

(ert-deftest l2sf-nested-rows-not-counted ()
  (should (= 2 (latex-to-svg-frontend--count-numbered-equations
                (concat "\\begin{align}\n"
                        "x&=\\begin{pmatrix}a\\\\b\\end{pmatrix}\\\\\n"
                        "y&=2\n"
                        "\\end{align}")))))

(ert-deftest l2sf-numbering-table-threads-offsets ()
  (l2sf-tests--md
      (concat "\\begin{equation}\na\n\\end{equation}\n\n"
              "\\begin{align}\nb&=1\\\\\nc&=2\n\\end{align}\n\n"
              "\\begin{equation}\nd\n\\end{equation}\n")
    (let* ((table (latex-to-svg-frontend--numbering-table))
           (offsets (mapcar (lambda (el)
                              (gethash (latex-to-svg-frontend--math-begin el) table))
                            (latex-to-svg-frontend--environments))))
      (should (equal offsets '(0 1 3))))))

(ert-deftest l2sf-bakes-setcounter-into-overlay ()
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "$a$\n\n\\begin{equation}\nx\n\\end{equation}\n\n"
                "\\begin{equation}\ny\n\\end{equation}\n")
      (let ((latex-to-svg-frontend-number-equations t))
        (latex-to-svg-frontend--render-region (point-min) (point-max)))
      (let ((values (l2sf-tests--values)))
        (should (equal (nth 0 values) "$a$"))
        (should (string-prefix-p "\\setcounter{equation}{0}%\n\\begin{equation}"
                                 (nth 1 values)))
        (should (string-prefix-p "\\setcounter{equation}{1}%\n\\begin{equation}"
                                 (nth 2 values)))))))

(ert-deftest l2sf-help-echo-is-plain-source ()
  ;; Emacs shows a `help-echo' string after `substitute-command-keys', so
  ;; that is what the user reads: the engine, then the source as written,
  ;; with no `\setcounter' prefix.  Unquoted, `\[' would start a key
  ;; reference and `\[E=mc^2\]' would read "M-x E=mc^2\".
  (l2sf-tests--with-stub
    (dolist (source '("\\begin{equation}\nx\n\\end{equation}"
                      "\\[\nE=mc^2\n\\]"
                      "$\\{ x \\}$"
                      "$f`(x)$"))
      (l2sf-tests--md (concat source "\n")
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (let ((ov (car (l2sf-tests--overlays))))
          (should (equal (substitute-command-keys (overlay-get ov 'help-echo))
                         (concat "Typeset with LaTeX: " source))))))))

(ert-deftest l2sf-numbering-can-be-disabled ()
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\begin{equation}\nx\n\\end{equation}\n"
      (let ((latex-to-svg-frontend-number-equations nil))
        (latex-to-svg-frontend--render-region (point-min) (point-max)))
      (let ((ov (car (l2sf-tests--overlays))))
        (should (equal (overlay-get ov 'latex-to-svg-frontend-value)
                       "\\begin{equation}\nx\n\\end{equation}"))))))

(ert-deftest l2sf-regenerate-invalidates-numbered-value ()
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\begin{equation}\nx\n\\end{equation}\n"
      (let ((latex-to-svg-frontend-number-equations t))
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (latex-to-svg-frontend-refresh nil '(4)))
      (should (equal l2sf-tests--invalidated
                     '("\\setcounter{equation}{0}%\n\\begin{equation}\nx\n\\end{equation}\\typeout{L2S=\\arabic{equation}}%\n"))))))

(ert-deftest l2sf-reconcile-updates-downstream ()
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\na\n\\end{equation}\n\n"
                "\\begin{equation}\nb\n\\end{equation}\n")
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (should (string-prefix-p
               "\\setcounter{equation}{1}%"
               (overlay-get (nth 1 (l2sf-tests--overlays))
                            'latex-to-svg-frontend-value)))
      (goto-char (point-min))
      (search-forward "\\begin{equation}") (backward-char 1) (insert "*")
      (search-forward "\\end{equation}") (backward-char 1) (insert "*")
      (latex-to-svg-frontend--reconcile)
      (let ((ovs (l2sf-tests--overlays)))
        (should (string-prefix-p
                 "\\setcounter{equation}{0}%"
                 (overlay-get (car (last ovs)) 'latex-to-svg-frontend-value)))))))

(ert-deftest l2sf-scan-numbering-accepts-precomputed-environments ()
  ;; Passing a pre-computed environment list (so one scan feeds both the
  ;; reconcile counter threading and the reference re-resolution) must yield
  ;; the exact same LABELS map as a fresh internal scan.
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\n\\label{a}\nx\n\\end{equation}\n\n"
                "\\begin{equation}\n\\label{b}\ny\n\\end{equation}\n")
      (setq-local latex-to-svg-frontend-mode t)
      (let* ((envs (latex-to-svg-frontend--environments))
             (fresh (cdr (latex-to-svg-frontend--scan-numbering)))
             (shared (cdr (latex-to-svg-frontend--scan-numbering envs))))
        (should (= 1 (gethash "a" shared)))
        (should (= 2 (gethash "b" shared)))
        (should (equal (gethash "a" fresh) (gethash "a" shared)))
        (should (equal (gethash "b" fresh) (gethash "b" shared)))))))

(ert-deftest l2sf-reconcile-uses-ground-truth-consumed ()
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\na\n\\end{equation}\n\n"
                "\\begin{equation}\nb\n\\end{equation}\n")
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (overlay-put (nth 0 (l2sf-tests--overlays))
                   'latex-to-svg-frontend-enums '(1 . 2))
      (latex-to-svg-frontend--reconcile)
      (should (string-prefix-p
               "\\setcounter{equation}{2}%"
               (overlay-get (nth 1 (l2sf-tests--overlays))
                            'latex-to-svg-frontend-value))))))

;;;; RaTeX engine

(ert-deftest l2sf-ratex-tags-equation ()
  ;; With `ratex', a numbered `equation' carries its number as a `\tag'
  ;; before `\end', with no `\setcounter' prefix and no `\typeout' probe.
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\nx\n\\end{equation}\n\n"
                "\\begin{equation}\ny\n\\end{equation}\n")
      (let ((latex-to-svg-frontend-engine 'ratex))
        (latex-to-svg-frontend--render-region (point-min) (point-max)))
      (should (equal (l2sf-tests--values)
                     '("\\begin{equation}\nx\n\\tag{1}\\end{equation}"
                       "\\begin{equation}\ny\n\\tag{2}\\end{equation}")))
      (should (eq (plist-get l2sf-tests--last-args :engine) 'ratex)))))

(ert-deftest l2sf-ratex-suppressed-equation-untagged ()
  ;; A single-equation block with `\notag' takes no number, so it gets no tag
  ;; (RaTeX rejects `\tag' together with `\notag').
  (should (equal (latex-to-svg-frontend--tagged-value
                  4 "\\begin{equation}\nx \\notag\n\\end{equation}")
                 "\\begin{equation}\nx \\notag\n\\end{equation}")))

(ert-deftest l2sf-ratex-tags-align-rows ()
  ;; Each numbered row gets the next number before its `\\\\'; the `\notag'
  ;; row gets none.
  (should (equal (latex-to-svg-frontend--tagged-value
                  1 (concat "\\begin{align}\na &= 1 \\\\\n"
                            "b &= 2 \\notag \\\\\nc &= 3\n\\end{align}"))
                 (concat "\\begin{align}\na &= 1 \\tag{2}\\\\\n"
                         "b &= 2 \\notag \\\\\nc &= 3\n\\tag{3}\\end{align}"))))

(ert-deftest l2sf-ratex-keeps-user-tag ()
  ;; A row that already has `\tag{A}' is left alone (a second tag is a RaTeX
  ;; error), and the next row takes the next number.
  (should (equal (latex-to-svg-frontend--tagged-value
                  0 "\\begin{align}\na \\tag{A} \\\\\nb\n\\end{align}")
                 "\\begin{align}\na \\tag{A} \\\\\nb\n\\tag{1}\\end{align}")))

(ert-deftest l2sf-ratex-nested-environment-one-tag ()
  ;; The `\\\\' inside a nested `cases' does not end a row, so the row gets
  ;; one tag, after the `cases'.
  (should (equal (latex-to-svg-frontend--tagged-value
                  0 (concat "\\begin{align}\n"
                            "f &= \\begin{cases} 1 \\\\ 0 \\end{cases} \\\\\n"
                            "g &= 2\n\\end{align}"))
                 (concat "\\begin{align}\n"
                         "f &= \\begin{cases} 1 \\\\ 0 \\end{cases} \\tag{1}\\\\\n"
                         "g &= 2\n\\tag{2}\\end{align}"))))

(ert-deftest l2sf-ratex-trailing-break-tags-empty-row ()
  ;; A trailing `\\\\' leaves an empty last row.  `--count-multi-rows' counts
  ;; it, as LaTeX does, so it is tagged too and the two engines agree.
  (let ((source "\\begin{align}\na \\\\\nb \\\\\n\\end{align}"))
    (should (= (latex-to-svg-frontend--count-numbered-equations source) 3))
    (should (equal (latex-to-svg-frontend--tagged-value 0 source)
                   (concat "\\begin{align}\na \\tag{1}\\\\\n"
                           "b \\tag{2}\\\\\n\\tag{3}\\end{align}")))))

(ert-deftest l2sf-ratex-removes-labels-keeps-source ()
  ;; RaTeX has no `\label': it is removed from the value sent to the backend,
  ;; kept in the overlay's source, and `\eqref' still resolves from it.
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}\n\n"
                "See $\\eqref{eq:a}$.\n")
      (let ((latex-to-svg-frontend-engine 'ratex))
        (latex-to-svg-frontend--render-region (point-min) (point-max)))
      (let* ((ovs (l2sf-tests--overlays))
             (eq-ov (nth 0 ovs))
             (ref-ov (nth 1 ovs)))
        (should (equal (overlay-get eq-ov 'latex-to-svg-frontend-value)
                       "\\begin{equation}\nx\n\\tag{1}\\end{equation}"))
        (should (equal (overlay-get eq-ov 'latex-to-svg-frontend-source)
                       "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}"))
        (should (equal (overlay-get ref-ov 'latex-to-svg-frontend-ref-display)
                       "(1)"))))))

(ert-deftest l2sf-ratex-unnumbered-unchanged ()
  ;; Starred environments and `\[…\]' take no number: their value is the
  ;; source, untouched.
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\begin{align*}\na \\\\\nb\n\\end{align*}\n\n\\[x\\]\n"
      (let ((latex-to-svg-frontend-engine 'ratex))
        (latex-to-svg-frontend--render-region (point-min) (point-max)))
      (should (equal (l2sf-tests--values)
                     '("\\begin{align*}\na \\\\\nb\n\\end{align*}" "\\[x\\]"))))))

(ert-deftest l2sf-latex-engine-value-unchanged ()
  ;; The default engine keeps today's value byte for byte (labels included),
  ;; so no LaTeX user's cache is invalidated, and passes `:engine latex'.
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\begin{equation}\\label{a}\nx\n\\end{equation}\n"
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (should (equal (l2sf-tests--values)
                     '("\\setcounter{equation}{0}%\n\\begin{equation}\\label{a}\nx\n\\end{equation}\\typeout{L2S=\\arabic{equation}}%\n")))
      (should (eq (plist-get l2sf-tests--last-args :engine) 'latex)))))

(ert-deftest l2sf-engine-reaches-every-backend-call ()
  ;; `latex-to-svg-backend', `-metadata' and `-invalidate' all receive the
  ;; engine, and a refresh uses the one recorded on the overlay, not the
  ;; option's current value.
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\begin{equation}\nx\n\\end{equation}\n"
      (let ((latex-to-svg-frontend-engine 'ratex))
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (should (eq (plist-get l2sf-tests--last-args :engine) 'ratex))
        (should (equal l2sf-tests--metadata-engines '(ratex)))
        (should (eq (overlay-get (car (l2sf-tests--overlays))
                                 'latex-to-svg-frontend-engine)
                    'ratex))
        (let ((latex-to-svg-frontend-fallback nil))
          (latex-to-svg-frontend-refresh nil '(4)))
        (should (equal l2sf-tests--invalidated-engines '(ratex))))
      ;; A redraw (theme, zoom) uses the engine recorded on the overlay.
      (setq l2sf-tests--last-args nil)
      (let ((latex-to-svg-frontend-engine 'latex))
        (latex-to-svg-frontend--refresh-buffer (current-buffer)))
      (should (eq (plist-get l2sf-tests--last-args :engine) 'ratex)))))

(ert-deftest l2sf-ratex-reconcile-retags-downstream ()
  ;; Renumbering after an edit rebuilds the tagged value, not a `\setcounter'.
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\na\n\\end{equation}\n\n"
                "\\begin{equation}\nb\n\\end{equation}\n")
      (setq-local latex-to-svg-frontend-mode t)
      (setq-local latex-to-svg-frontend-engine 'ratex)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (goto-char (point-min))
      (search-forward "\\begin{equation}") (backward-char 1) (insert "*")
      (search-forward "\\end{equation}") (backward-char 1) (insert "*")
      (latex-to-svg-frontend--reconcile)
      (should (equal (overlay-get (car (last (l2sf-tests--overlays)))
                                  'latex-to-svg-frontend-value)
                     "\\begin{equation}\nb\n\\tag{1}\\end{equation}")))))

;;;; Per-equation cookies

(ert-deftest l2sf-cookie-forms ()
  ;; Each form the hand-over lists selects the right engine: on the opener
  ;; line or alone on the next line, with or without `latex-to-svg:', with
  ;; blanks around each part, after an environment's arguments.
  (l2sf-tests--with-stub
    (dolist (case '(("\\[% engine=skip\nx\\]" . skip)
                    ("\\[\n% engine=none\nx=1\n\\]" . skip)
                    ("\\begin{align}% latex-to-svg: engine = tex\na\n\\end{align}" . latex)
                    ("\\begin{alignat}{2}  %latex-to-svg:engine=latex\na\n\\end{alignat}" . latex)
                    ("$$ % engine=ratex\nx$$" . ratex)
                    ("\\[% engine=texres\nx\\]" . texres)))
      (should (eq (latex-to-svg-frontend--engine-for (car case)) (cdr case))))))

(ert-deftest l2sf-cookie-position-rule ()
  ;; Only a comment before any math is a cookie: one further down the body,
  ;; after math on the opener line, after `\%', or in inline math is not.
  (l2sf-tests--with-stub
    (let ((latex-to-svg-frontend-engine 'latex))
      (dolist (source '("\\begin{align}\na \\\\% engine=ratex\n\\end{align}"
                        "\\begin{align} x\n% engine=ratex\n\\end{align}"
                        "$$x = 10\\% engine=ratex$$"
                        "\\[% just a comment\nx\\]"
                        "$x % engine=ratex$"))
        (should (eq (latex-to-svg-frontend--engine-for source) 'latex))))))

(ert-deftest l2sf-cookie-removed-from-value ()
  ;; The backend receives the source without the cookie, and the cookie's
  ;; engine as `:engine'.  The tooltip still shows the source as written.
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\[% engine=ratex\nx\\]\n"
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (should (equal l2sf-tests--calls '(("\\[\nx\\]" . ratex))))
      (should (equal (substitute-command-keys
                      (overlay-get (car (l2sf-tests--overlays)) 'help-echo))
                     "Typeset with RaTeX: \\[% engine=ratex\nx\\]")))))

(ert-deftest l2sf-cookie-shares-cache-entry ()
  ;; A cookie that selects the engine the equation would get anyway leaves
  ;; the string sent to the backend unchanged, so it shares the cache entry
  ;; of the same equation written without one.  On its own line, the cookie
  ;; goes with its newline; on the opener line, the newline stays.
  (should (equal (latex-to-svg-frontend--backend-value
                  nil "\\[\n% engine=ratex\nE=mc^2\n\\]" 'ratex)
                 "\\[\nE=mc^2\n\\]"))
  (should (equal (latex-to-svg-frontend--backend-value
                  nil "\\begin{align*}% latex-to-svg: engine=ratex\na &= b\n\\end{align*}" 'ratex)
                 "\\begin{align*}\na &= b\n\\end{align*}"))
  ;; A comment further down is not a cookie and stays.
  (should (equal (latex-to-svg-frontend--backend-value
                  nil "\\begin{align*}\na \\\\% engine=latex\n\\end{align*}" 'ratex)
                 "\\begin{align*}\na \\\\% engine=latex\n\\end{align*}")))

(ert-deftest l2sf-cookie-skip-leaves-source ()
  ;; `skip' and `none' send nothing to the backend; the source stays as text.
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\[% engine=skip\nx\\]\n\n\\[% engine=none\ny\\]\n"
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (should-not l2sf-tests--calls)
      (dolist (ov (l2sf-tests--overlays))
        (should (overlay-get ov 'latex-to-svg-frontend-unrendered))
        (should-not (overlay-get ov 'display))))))

;;;; Failed equations

(ert-deftest l2sf-failed-overlay-keeps-the-source ()
  ;; A failed overlay shows nothing, keeps the engine and fallback the
  ;; request was sent with, and does not warn: the backend does.  An
  ;; update renders it again, so a change of the preamble retries it.
  (l2sf-tests--with-stub
    (l2sf-tests--md "Before $\\notacommand$ after\n"
      (let ((warnings nil))
        (cl-letf (((symbol-function 'display-warning)
                   (lambda (_type message &rest _) (push message warnings))))
          (latex-to-svg-frontend--set-unrendered-overlay
           8 22 "$\\notacommand$" nil 'latex nil l2sf-tests--failure))
        (should-not warnings))
      (let ((ov (car (l2sf-tests--overlays))))
        (should (overlay-get ov 'latex-to-svg-frontend-unrendered))
        (should (equal (overlay-get ov 'latex-to-svg-frontend-failure)
                       l2sf-tests--failure))
        (should (eq (overlay-get ov 'latex-to-svg-frontend-engine) 'latex))
        (should-not (overlay-get ov 'display))
        (should (eq (latex-to-svg-frontend--revealable-overlay-at 10) ov))
        (latex-to-svg-frontend--close-overlay ov)
        (should-not (overlay-get ov 'display))
        (goto-char (point-max))
        (should (latex-to-svg-frontend--needs-render-p
                 (latex-to-svg-frontend--element-at 10)))))))

(ert-deftest l2sf-failed-overlay-help-echo ()
  ;; `help-echo' names the engine and gives the message, as written:
  ;; Emacs runs it through `substitute-command-keys'.  It does not name
  ;; the log: `latex-to-svg-frontend-show-error-log' opens it.
  (dolist (case
           `((,l2sf-tests--failure
              . "LaTeX could not typeset it: Undefined control sequence.")
             ;; In a tooltip, the command that opens the log follows.
             ((tooltip . ,l2sf-tests--failure)
              . ,(concat "LaTeX could not typeset it: Undefined control sequence. "
                         "Call M-x latex-to-svg-frontend-show-error-log "
                         "with point in the equation to open the log."))
             ((:kind formula :engine ratex :message "Unknown command `\\x'")
              . "RaTeX could not parse it: Unknown command `\\x'.")
             ((:kind formula :engine ratex :message "Unexpected end!")
              . "RaTeX could not parse it: Unexpected end!")
             ((:kind formula :engine texres)
              . "texres could not typeset it.")
             ((:kind setup :engine texres :program "pdftocairo"
               :message "The texres engine could not run `pdftocairo': program not found.")
              . "The texres engine could not run `pdftocairo': program not found.")))
    (should (equal (substitute-command-keys
                    (if (eq (caar case) 'tooltip)
                        (latex-to-svg-frontend--failure-help-echo (cdar case) t)
                      (latex-to-svg-frontend--failure-help-echo (car case))))
                   (cdr case)))))

;; The backend stub of `l2sf-tests--with-stub', but failing every
;; LATEX that matches the regexp `l2sf-tests--failing': it returns nil
;; and calls the callback with `l2sf-tests--failure' from a timer, as the
;; backend does for a failure it recorded before.
(defvar l2sf-tests--failing)

(defmacro l2sf-tests--with-failing (regexp &rest body)
  "Run BODY with the backend failing every LATEX that matches REGEXP."
  (declare (indent 1) (debug t))
  `(let ((l2sf-tests--failing ,regexp)
         (stub (symbol-function 'latex-to-svg-backend)))
     (cl-letf (((symbol-function 'latex-to-svg-backend)
                (lambda (latex &rest args)
                  (if (string-match-p l2sf-tests--failing latex)
                      (progn
                        (l2sf-tests--check-colors args)
                        (push (cons latex (plist-get args :engine))
                              l2sf-tests--calls)
                        (run-at-time 0 nil (plist-get args :callback)
                                     l2sf-tests--failure)
                        nil)
                    (apply stub latex args)))))
       ,@body)))

(ert-deftest l2sf-failed-rerender-keeps-the-source ()
  ;; Issue #6: `$x$' is rendered, edited to `$\notacommand$' and left; the
  ;; compile fails.  The picture of `$x$' is not shown, after the failure
  ;; or after entering and leaving the equation again.
  (l2sf-tests--with-stub
    (l2sf-tests--with-pending
      (l2sf-tests--md "Before $x$ after\n"
        (latex-to-svg-frontend-mode 1)
        (finish "$x$" 'old-image)
        (goto-char (point-max))
        (latex-to-svg-frontend--handle-cursor)
        (goto-char 9)
        (latex-to-svg-frontend--handle-cursor)
        (delete-char 1)
        (insert "\\notacommand")
        (goto-char (point-max))
        (latex-to-svg-frontend--handle-cursor)
        (fail "$\\notacommand$" l2sf-tests--failure)
        (let ((ov (car (l2sf-tests--overlays))))
          (should (= (length (l2sf-tests--overlays)) 1))
          (should (equal (overlay-get ov 'latex-to-svg-frontend-source)
                         "$\\notacommand$"))
          (should (equal (overlay-get ov 'latex-to-svg-frontend-failure)
                         l2sf-tests--failure))
          (should-not (overlay-get ov 'latex-to-svg-frontend-image))
          (should-not (overlay-get ov 'display))
          (goto-char 9)
          (latex-to-svg-frontend--handle-cursor)
          (goto-char (point-max))
          (latex-to-svg-frontend--handle-cursor)
          (should-not (overlay-get ov 'display))
          (should (string-match-p "Undefined control sequence"
                                  (overlay-get ov 'help-echo))))
        (latex-to-svg-frontend-mode -1)))))

(ert-deftest l2sf-failed-rerender-edited-again-renders ()
  ;; A failed equation edited and left is rendered again.
  (l2sf-tests--with-stub
    (l2sf-tests--with-pending
      (l2sf-tests--md "Before $\\notacommand$ after\n"
        (latex-to-svg-frontend-mode 1)
        (fail "$\\notacommand$" l2sf-tests--failure)
        (goto-char 9)
        (latex-to-svg-frontend--handle-cursor)
        (delete-char 12)
        (insert "y")
        (goto-char (point-max))
        (latex-to-svg-frontend--handle-cursor)
        (finish "$y$" 'image)
        (should (equal (mapcar (lambda (ov)
                                 (list (overlay-get ov 'latex-to-svg-frontend-source)
                                       (overlay-get ov 'display)))
                               (l2sf-tests--overlays))
                       '(("$y$" image))))
        (latex-to-svg-frontend-mode -1)))))

(ert-deftest l2sf-recorded-failure-from-a-timer ()
  ;; A failure the backend recorded before comes back from a timer, after
  ;; `latex-to-svg-backend' returned nil.
  (l2sf-tests--with-stub
    (l2sf-tests--with-failing "notacommand"
      (l2sf-tests--md "Before $\\notacommand$ and $x$ after\n"
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (should (equal (mapcar (lambda (ov) (overlay-get ov 'display))
                               (l2sf-tests--overlays))
                       '(fake-image)))
        (sit-for 0.01)
        (should (equal (mapcar (lambda (ov)
                                 (list (overlay-get ov 'latex-to-svg-frontend-source)
                                       (overlay-get ov 'latex-to-svg-frontend-unrendered)
                                       (overlay-get ov 'display)))
                               (l2sf-tests--overlays))
                       '(("$\\notacommand$" t nil) ("$x$" nil fake-image))))
        (should (zerop (hash-table-count latex-to-svg-frontend--requests)))))))

(ert-deftest l2sf-refresh-renders-a-failed-equation-again ()
  ;; A refresh, as after a change of the preamble, renders a failed
  ;; equation again; it now compiles.
  (l2sf-tests--with-stub
    (l2sf-tests--with-failing "notacommand"
      (l2sf-tests--md "Before $\\notacommand$ after\n"
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (sit-for 0.01)
        (should (overlay-get (car (l2sf-tests--overlays))
                             'latex-to-svg-frontend-failure))
        (setq l2sf-tests--failing "\\`never\\'")
        (latex-to-svg-frontend-refresh)
        (should (equal (mapcar (lambda (ov) (overlay-get ov 'display))
                               (l2sf-tests--overlays))
                       '(fake-image)))))))

(ert-deftest l2sf-stale-failure-installs-nothing ()
  ;; `$x$' is edited to `$y$' and rendered again; the compile of `$x$'
  ;; fails last.  Its failure is not installed over the picture of `$y$'.
  (l2sf-tests--with-stub
    (l2sf-tests--with-pending
      (l2sf-tests--md "Before $x$ after\n"
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (goto-char 10) (delete-char -1) (insert "y")
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (finish "$y$" 'new-image)
        (fail "$x$" l2sf-tests--failure)
        (should (equal (mapcar (lambda (ov)
                                 (list (overlay-get ov 'latex-to-svg-frontend-source)
                                       (overlay-get ov 'latex-to-svg-frontend-failure)
                                       (overlay-get ov 'display)))
                               (l2sf-tests--overlays))
                       '(("$y$" nil new-image))))))))

(ert-deftest l2sf-failure-mark ()
  ;; A failed equation gets the icon before its source, with the tooltip
  ;; of the source.  Point entering the equation hides it; leaving it
  ;; unchanged shows it again.  An equation unrendered by `skip' or by a
  ;; cookie's warning gets no mark, and none shows with the option off.
  (l2sf-tests--with-stub
    (l2sf-tests--md "Before $\\notacommand$ after\n\n$y$\n"
      (latex-to-svg-frontend--set-unrendered-overlay
       8 22 "$\\notacommand$" nil 'latex nil l2sf-tests--failure)
      (let* ((ov (car (l2sf-tests--overlays)))
             (mark (overlay-get ov 'before-string)))
        (should (string-prefix-p
                 (substring-no-properties
                  (icon-string 'latex-to-svg-frontend-failure))
                 mark))
        ;; The tooltip of the source, which says how to open the log.
        (should (equal (get-text-property 0 'help-echo mark)
                       (overlay-get ov 'help-echo)))
        (should (string-suffix-p "to open the log."
                                 (substitute-command-keys
                                  (overlay-get ov 'help-echo))))
        (latex-to-svg-frontend--open-overlay ov)
        (should-not (overlay-get ov 'before-string))
        (latex-to-svg-frontend--close-overlay ov)
        (should (equal (overlay-get ov 'before-string) mark)))
      (dolist (engine '(skip "engine=nonsense is not an engine"))
        (cl-letf (((symbol-function 'display-warning) #'ignore))
          (latex-to-svg-frontend--set-unrendered-overlay
           30 33 "$y$" nil engine))
        (should-not (overlay-get (cadr (l2sf-tests--overlays)) 'before-string)))
      ;; With no log, the tooltip does not name the command.
      (latex-to-svg-frontend--set-unrendered-overlay
       8 22 "$\\notacommand$" nil 'latex nil
       (plist-put (copy-sequence l2sf-tests--failure) :log nil))
      (should (equal (get-text-property
                      0 'help-echo
                      (overlay-get (car (l2sf-tests--overlays)) 'before-string))
                     "LaTeX could not typeset it: Undefined control sequence."))
      (let ((latex-to-svg-frontend-failure-mark nil))
        (latex-to-svg-frontend--set-unrendered-overlay
         8 22 "$\\notacommand$" nil 'latex nil l2sf-tests--failure)
        (should-not (overlay-get (car (l2sf-tests--overlays)) 'before-string))))))

(ert-deftest l2sf-show-error-log ()
  ;; The command opens the log of the failed equation at point.  With no
  ;; log, or a log file that is gone, it shows the error.  Elsewhere it is
  ;; an error.
  (l2sf-tests--with-stub
    (l2sf-tests--md "Before $\\notacommand$ after\n"
      (let* ((log (make-temp-file "l2sf-log"))
             (opened nil)
             (messages nil)
             (failure (lambda (log)
                        (latex-to-svg-frontend--set-unrendered-overlay
                         8 22 "$\\notacommand$" nil 'latex nil
                         (plist-put (copy-sequence l2sf-tests--failure)
                                    :log log)))))
        (unwind-protect
            (cl-letf (((symbol-function 'find-file-other-window)
                       (lambda (file) (push file opened)))
                      ((symbol-function 'message)
                       (lambda (format &rest args)
                         (push (apply #'format-message format args) messages))))
              (funcall failure log)
              (goto-char 10)
              (latex-to-svg-frontend-show-error-log)
              (should (equal opened (list log)))
              (dolist (gone (list nil (concat log ".gone")))
                (funcall failure gone)
                (latex-to-svg-frontend-show-error-log)
                (should (string-prefix-p "LaTeX could not typeset it: Undefined"
                                         (car messages))))
              (should (= (length opened) 1))
              (goto-char 2)
              (should-error (latex-to-svg-frontend-show-error-log)
                            :type 'user-error))
          (delete-file log))))))

(ert-deftest l2sf-failure-mark-option-updates-buffers ()
  ;; Turning the option off in a buffer removes the marks there, through
  ;; the variable watcher; turning it on brings them back.
  (l2sf-tests--with-stub
    (l2sf-tests--with-failing "notacommand"
      (l2sf-tests--md "Before $\\notacommand$ after\n"
        (setq-local latex-to-svg-frontend-mode t)
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (sit-for 0.01)
        (unwind-protect
            (dolist (on '(nil t))
              (setq-local latex-to-svg-frontend-failure-mark on)
              (should (equal latex-to-svg-frontend--option-buffers
                             (list (current-buffer))))
              (latex-to-svg-frontend--update-after-option)
              (sit-for 0.01)
              (let ((ov (car (l2sf-tests--overlays))))
                (should (overlay-get ov 'latex-to-svg-frontend-failure))
                (should (eq (and (overlay-get ov 'before-string) t) on))))
          (when (timerp latex-to-svg-frontend--option-timer)
            (cancel-timer latex-to-svg-frontend--option-timer))
          (setq latex-to-svg-frontend--option-timer nil
                latex-to-svg-frontend--option-buffers nil
                latex-to-svg-frontend--option-defaults nil))))))

(ert-deftest l2sf-editing-preview-position ()
  ;; A frame 100 by 40 pixels in a text area from (10, 20) to (510, 320)
  ;; goes in the corner it names.  One wider or taller than the text area
  ;; starts at its left or top edge.
  (let ((edges '(10 20 510 320)))
    (should (equal (latex-to-svg-frontend--editing-preview-position
                    'top-left edges 100 40)
                   '(10 . 20)))
    (should (equal (latex-to-svg-frontend--editing-preview-position
                    'top-right edges 100 40)
                   '(410 . 20)))
    (should (equal (latex-to-svg-frontend--editing-preview-position
                    'bottom-left edges 100 40)
                   '(10 . 280)))
    (should (equal (latex-to-svg-frontend--editing-preview-position
                    'bottom-right edges 100 40)
                   '(410 . 280)))
    (should (equal (latex-to-svg-frontend--editing-preview-position
                    'bottom-right edges 600 400)
                   '(10 . 20)))
    ;; `right' puts its top at the top of the equation's rows, but no
    ;; lower than to end at the bottom edge, and no higher than the top.
    (should (equal (latex-to-svg-frontend--editing-preview-position
                    'right edges 100 40 '(100 . 130))
                   '(410 . 100)))
    (should (equal (latex-to-svg-frontend--editing-preview-position
                    'right edges 100 40 '(300 . 330))
                   '(410 . 280)))
    (should (equal (latex-to-svg-frontend--editing-preview-position
                    'right edges 100 400 '(100 . 130))
                   '(410 . 20)))
    ;; `below' and `above' start at the equation's start, GAP pixels
    ;; from its rows, moved left or up to stay in the text area.
    (should (equal (latex-to-svg-frontend--editing-preview-position
                    'below edges 100 40 '(100 . 130) 200 4)
                   '(200 . 134)))
    (should (equal (latex-to-svg-frontend--editing-preview-position
                    'above edges 100 40 '(100 . 130) 200 4)
                   '(200 . 56)))
    (should (equal (latex-to-svg-frontend--editing-preview-position
                    'below edges 100 40 '(290 . 310) 450 4)
                   '(410 . 280)))
    (should (equal (latex-to-svg-frontend--editing-preview-position
                    'above edges 100 40 '(30 . 50) nil 4)
                   '(10 . 20)))))

(ert-deftest l2sf-editing-preview-above-or-below ()
  ;; The first side when the frame fits there, else the other when it
  ;; fits there, else the first.
  (let ((edges '(10 20 510 320)))
    (should (eq (latex-to-svg-frontend--editing-preview-above-or-below
                 'above '(100 . 130) edges 4 40)
                'above))
    (should (eq (latex-to-svg-frontend--editing-preview-above-or-below
                 'above '(30 . 50) edges 4 40)
                'below))
    (should (eq (latex-to-svg-frontend--editing-preview-above-or-below
                 'above '(30 . 300) edges 4 40)
                'above))
    (should (eq (latex-to-svg-frontend--editing-preview-above-or-below
                 'below '(100 . 130) edges 4 40)
                'below))
    (should (eq (latex-to-svg-frontend--editing-preview-above-or-below
                 'below '(280 . 300) edges 4 40)
                'above))
    (should (eq (latex-to-svg-frontend--editing-preview-above-or-below
                 'below '(30 . 300) edges 4 40)
                'below))))

(defmacro l2sf-tests--editing-preview (text &rest body)
  "Run BODY on rendered TEXT, recording what the editing preview shows.
`l2sf-tests--shown' is the list (IMAGE CORNER) of the last show, nil
after a hide.  The selected frame counts as graphical."
  (declare (indent 1) (debug t))
  `(l2sf-tests--with-stub
     (l2sf-tests--with-frame
       (l2sf-tests--md ,text
         (set-window-buffer (selected-window) (current-buffer))
         (setq-local latex-to-svg-frontend-mode t)
         (setq-local latex-to-svg-frontend-reveal 'always)
         (let ((l2sf-tests--shown nil))
           (cl-letf (((symbol-function
                       'latex-to-svg-frontend--editing-preview-show)
                      (lambda (_window image corner &optional _ov)
                        (setq l2sf-tests--shown (list image corner))))
                     ((symbol-function
                       'latex-to-svg-frontend--editing-preview-hide)
                      (lambda () (setq l2sf-tests--shown nil))))
             (latex-to-svg-frontend--render-region (point-min) (point-max))
             ,@body))))))

(defvar l2sf-tests--shown nil
  "What `l2sf-tests--editing-preview' records the frame showing.")

(ert-deftest l2sf-editing-preview-frame-is-not-fullscreen ()
  ;; Without it, `fullscreen' comes from `default-frame-alist', and a
  ;; fullscreen child frame crashed Emacs on macOS.
  (should (equal (assq 'fullscreen
                       latex-to-svg-frontend--editing-preview-parameters)
                 '(fullscreen))))

(ert-deftest l2sf-editing-preview-buffer-has-no-margins ()
  ;; A default margin would take its width from the image's, which
  ;; would then be cut on the right.
  (let ((buffer (get-buffer " *latex-to-svg-frontend-editing-preview*")))
    (when buffer (kill-buffer buffer)))
  (let ((left (default-value 'left-margin-width)))
    (unwind-protect
        (progn
          (setq-default left-margin-width 1)
          (with-current-buffer (latex-to-svg-frontend--editing-preview-buffer)
            (should (= left-margin-width 0))
            (should (= right-margin-width 0))))
      (setq-default left-margin-width left)
      (kill-buffer " *latex-to-svg-frontend-editing-preview*"))))

(ert-deftest l2sf-editing-preview-image-padding ()
  ;; The frame's image is fetched with the padding of the option in
  ;; place of the preview's, and the preview's other arguments.  It is
  ;; fetched again only when the preview's image or the padding changes.
  (l2sf-tests--editing-preview "$a$ after\n"
    (setq-local latex-to-svg-frontend-padding-inline 1)
    (setq-local latex-to-svg-frontend-editing-preview-padding '(1 2 3 4))
    (let ((ov (car (l2sf-tests--overlays))))
      (setq l2sf-tests--calls nil)
      (goto-char (1+ (point-min)))
      (latex-to-svg-frontend--handle-cursor)
      (should (equal l2sf-tests--calls '(("$a$" . latex))))
      (should (equal (plist-get l2sf-tests--last-args :padding) '(1 2 3 4)))
      (should (equal (plist-get l2sf-tests--last-args :color) "#ffffff"))
      (latex-to-svg-frontend--handle-cursor)
      (should (= (length l2sf-tests--calls) 1))
      (setq-local latex-to-svg-frontend-editing-preview-padding 0)
      (latex-to-svg-frontend--handle-cursor)
      (should (= (length l2sf-tests--calls) 2))
      (should (equal (plist-get l2sf-tests--last-args :padding) 0))
      (should (eq (overlay-get ov 'latex-to-svg-frontend-image) 'fake-image)))))

(ert-deftest l2sf-editing-preview-text-edges ()
  ;; The left edge of the text is to the right of the line numbers.
  (cl-letf (((symbol-function 'window-inside-pixel-edges)
             (lambda (&optional _window) (list 10 20 510 320)))
            ((symbol-function 'line-number-display-width)
             (lambda (&optional _pixelwise) 66)))
    (should (equal (latex-to-svg-frontend--text-edges (selected-window))
                   '(76 20 510 320)))))

(ert-deftest l2sf-editing-preview-margin ()
  ;; The margin moves the edges of the text area inwards: the first
  ;; number at the top and bottom, the second at the left and right.
  (should (equal (latex-to-svg-frontend--inset-edges '(10 20 510 320) '(4 8))
                 '(18 24 502 316)))
  ;; A negative number moves them outwards.
  (should (equal (latex-to-svg-frontend--inset-edges '(10 20 510 320) '(-2 0))
                 '(10 18 510 322)))
  (should (funcall (get 'latex-to-svg-frontend-editing-preview-margin
                        'safe-local-variable)
                   '(-2 0))))

(ert-deftest l2sf-editing-preview-smart-right ()
  ;; `smart-right' keeps `right' unless the equation's lines end right
  ;; of the frame's left edge.
  (should (eq (latex-to-svg-frontend--editing-preview-smart-right 400 410)
              'right))
  (should (eq (latex-to-svg-frontend--editing-preview-smart-right 410 410)
              'right))
  (should (eq (latex-to-svg-frontend--editing-preview-smart-right 411 410)
              'smart-right-corner)))

(ert-deftest l2sf-editing-preview-smart-corner ()
  ;; `smart-right-corner' puts a frame 40 pixels high at the top right,
  ;; from the top edge at 20, unless an equation's rows start above its
  ;; bottom at 60.  `smart-left-corner' does the same on the left.
  (should (eq (latex-to-svg-frontend--editing-preview-smart-corner
               'right '(60 . 90) 20 40)
              'top-right))
  (should (eq (latex-to-svg-frontend--editing-preview-smart-corner
               'right '(59 . 90) 20 40)
              'bottom-right))
  (should (eq (latex-to-svg-frontend--editing-preview-smart-corner
               'right '(20 . 40) 20 40)
              'bottom-right))
  (should (eq (latex-to-svg-frontend--editing-preview-smart-corner
               'left '(60 . 90) 20 40)
              'top-left))
  (should (eq (latex-to-svg-frontend--editing-preview-smart-corner
               'left '(59 . 90) 20 40)
              'bottom-left)))

(ert-deftest l2sf-editing-preview-shows-while-source-shows ()
  ;; Point entering an equation shows its image in the frame, at the
  ;; corner of the option; leaving hides it.  The frame keeps the image
  ;; while the source is edited.  On a reference, on an equation shown
  ;; as its image, or with the option nil, the frame is hidden.
  (l2sf-tests--editing-preview "$a$ and \\eqref{x} after\n"
    (goto-char (1+ (point-min)))
    (latex-to-svg-frontend--handle-cursor)
    (should (equal l2sf-tests--shown '(fake-image smart-above-below)))
    (insert "b")
    (latex-to-svg-frontend--handle-cursor)
    (should (equal l2sf-tests--shown '(fake-image smart-above-below)))
    (goto-char (point-max))
    (latex-to-svg-frontend--handle-cursor)
    (should-not l2sf-tests--shown)
    (goto-char (1+ (point-min)))
    (latex-to-svg-frontend--handle-cursor)
    (setq-local latex-to-svg-frontend-reveal nil)
    (latex-to-svg-frontend--handle-cursor)
    (should-not l2sf-tests--shown)
    (setq-local latex-to-svg-frontend-reveal 'always)
    (search-forward "\\eqref{")
    (latex-to-svg-frontend--handle-cursor)
    (should-not l2sf-tests--shown)
    (setq-local latex-to-svg-frontend-editing-preview 'bottom-left)
    (goto-char (1+ (point-min)))
    (latex-to-svg-frontend--handle-cursor)
    (should (equal l2sf-tests--shown '(fake-image bottom-left)))
    (setq-local latex-to-svg-frontend-editing-preview nil)
    (latex-to-svg-frontend--handle-cursor)
    (should-not l2sf-tests--shown)))

(ert-deftest l2sf-editing-preview-follows-the-selected-window ()
  ;; When the selected window shows another buffer, the frame is hidden;
  ;; when it shows the equation's buffer again, with point in the
  ;; equation, the frame shows its image.
  (l2sf-tests--editing-preview "$a$ after\n"
    (goto-char (1+ (point-min)))
    (latex-to-svg-frontend--handle-cursor)
    (should l2sf-tests--shown)
    (let ((buffer (current-buffer)))
      (with-temp-buffer
        (set-window-buffer (selected-window) (current-buffer))
        (latex-to-svg-frontend--editing-preview-follow)
        (should-not l2sf-tests--shown)
        (set-window-buffer (selected-window) buffer)
        (latex-to-svg-frontend--editing-preview-follow)
        (should (equal l2sf-tests--shown '(fake-image smart-above-below)))))))

(ert-deftest l2sf-typing-typesets-the-edited-equation ()
  ;; An edit in the equation whose image the frame shows is typeset with
  ;; the equation's engine, the frame's padding and `:quiet' t, and the
  ;; frame shows the new image.  An equation not edited is not typeset.
  (l2sf-tests--editing-preview "$a$ after\n"
    (goto-char (1+ (point-min)))
    (latex-to-svg-frontend--handle-cursor)
    (setq l2sf-tests--calls nil)
    (latex-to-svg-frontend--request-while-typing)
    (should-not l2sf-tests--calls)
    (insert "b")
    (latex-to-svg-frontend--handle-cursor)
    (let ((l2sf-tests--image 'typed-image))
      (latex-to-svg-frontend--request-while-typing))
    (should (equal (car l2sf-tests--calls) '("$ba$" . latex)))
    (should (eq (plist-get l2sf-tests--last-args :quiet) t))
    (should (eq (plist-get l2sf-tests--last-args :tentative) t))
    (should (equal (plist-get l2sf-tests--last-args :padding) 4))
    (should-not (plist-get l2sf-tests--last-args :fallback))
    (should (equal l2sf-tests--shown '(typed-image smart-above-below)))
    ;; With its opening delimiter deleted, nothing is typeset.
    (save-excursion
      (goto-char (point-min))
      (delete-char 1))
    (setq l2sf-tests--calls nil)
    (latex-to-svg-frontend--request-while-typing)
    (should-not l2sf-tests--calls)
    (save-excursion
      (goto-char (point-min))
      (insert "$"))
    ;; Leaving the equation typesets it as before.
    (goto-char (point-max))
    (latex-to-svg-frontend--handle-cursor)
    (should-not l2sf-tests--shown)
    (should (equal (overlay-get (car (l2sf-tests--overlays))
                                'latex-to-svg-frontend-source)
                   "$ba$"))))

(ert-deftest l2sf-typing-cancels-the-request-before ()
  ;; A new request cancels the pending one, whose late picture is not
  ;; shown; leaving the equation cancels the pending one too.
  (l2sf-tests--editing-preview "$a$ after\n"
    (l2sf-tests--with-pending
      (goto-char (1+ (point-min)))
      (latex-to-svg-frontend--handle-cursor)
      (insert "b")
      (latex-to-svg-frontend--request-while-typing)
      (let ((first latex-to-svg-frontend--typing-request))
        (should first)
        (insert "c")
        (latex-to-svg-frontend--request-while-typing)
        (should (equal l2sf-tests--cancelled (list first)))
        (finish "$bca$" 'new-image)
        (should (equal l2sf-tests--shown '(new-image smart-above-below)))
        (push (cons "$ba$" 'old-image) ready)
        (funcall first nil)
        (should (equal l2sf-tests--shown '(new-image smart-above-below))))
      (insert "d")
      (latex-to-svg-frontend--request-while-typing)
      (let ((pending-request latex-to-svg-frontend--typing-request))
        (goto-char (point-max))
        (latex-to-svg-frontend--handle-cursor)
        (should (eq (car l2sf-tests--cancelled) pending-request))
        (should-not latex-to-svg-frontend--typing-request)))))

(ert-deftest l2sf-typing-failure-keeps-the-last-image ()
  ;; A request while typing that fails keeps the last image in the
  ;; frame and marks the failure; the next picture clears it.
  (l2sf-tests--editing-preview "$a$ after\n"
    (goto-char (1+ (point-min)))
    (latex-to-svg-frontend--handle-cursor)
    (let ((ov (car (l2sf-tests--overlays))))
      (insert "\\frac{")
      (l2sf-tests--with-failing "frac"
        (latex-to-svg-frontend--request-while-typing)
        (sit-for 0.01))
      (should (equal (nth 3 latex-to-svg-frontend--typing)
                     l2sf-tests--failure))
      (should (equal l2sf-tests--shown '(fake-image smart-above-below)))
      (delete-char -6)
      (insert "b")
      (let ((l2sf-tests--image 'typed-image))
        (latex-to-svg-frontend--request-while-typing))
      (should-not (nth 3 latex-to-svg-frontend--typing))
      (should (overlay-buffer ov))
      (should (equal l2sf-tests--shown '(typed-image smart-above-below))))))

(ert-deftest l2sf-editing-preview-border ()
  ;; The border has the foreground of the failure face after a failed
  ;; edit, while the failure mark is on, else the background of the
  ;; border face.
  (cl-letf (((symbol-function 'face-foreground)
             (lambda (face &rest _)
               (and (eq face
                        'latex-to-svg-frontend-editing-preview-failure-border)
                    "red")))
            ((symbol-function 'face-background)
             (lambda (face &rest _)
               (and (eq face 'latex-to-svg-frontend-editing-preview-border)
                    "gray"))))
    (should (equal (latex-to-svg-frontend--editing-preview-border nil nil)
                   "gray"))
    (should (equal (latex-to-svg-frontend--editing-preview-border
                    nil l2sf-tests--failure)
                   "red"))
    (let ((latex-to-svg-frontend-failure-mark nil))
      (should (equal (latex-to-svg-frontend--editing-preview-border
                      nil l2sf-tests--failure)
                     "gray")))))

(ert-deftest l2sf-typing-engine ()
  ;; While typing, an equation is typeset with its own engine and
  ;; fallback, or with `latex-to-svg-frontend-editing-preview-engine' and
  ;; no fallback.
  (l2sf-tests--editing-preview "$a$ after\n"
    (goto-char (1+ (point-min)))
    (latex-to-svg-frontend--handle-cursor)
    (insert "b")
    (dolist (case '((latex nil latex nil)
                    (ratex nil ratex latex)
                    (latex ratex ratex nil)
                    (ratex texres texres nil)))
      (pcase-let ((`(,own ,option ,engine ,fallback) case))
        (setq-local latex-to-svg-frontend-engine own)
        (setq-local latex-to-svg-frontend-editing-preview-engine option)
        (latex-to-svg-frontend--request-while-typing)
        (should (equal (list (plist-get l2sf-tests--last-args :engine)
                             (plist-get l2sf-tests--last-args :fallback))
                       (list engine fallback)))))
    ;; Setting the engine started the option watcher's timer.
    (when (timerp latex-to-svg-frontend--option-timer)
      (cancel-timer latex-to-svg-frontend--option-timer))
    (setq latex-to-svg-frontend--option-timer nil
          latex-to-svg-frontend--option-buffers nil
          latex-to-svg-frontend--option-defaults nil)))

(ert-deftest l2sf-typing-shows-new-math-once-typeset ()
  ;; Math typed new has no preview: the frame shows nothing until an
  ;; edit typesets, then the picture; a failure after keeps it with the
  ;; mark.  Leaving the math forgets it.
  (l2sf-tests--editing-preview "$a$ after\n"
    (goto-char (point-max))
    (insert "$\\frac{$")
    (backward-char)
    (latex-to-svg-frontend--handle-cursor)
    (l2sf-tests--with-failing "frac"
      (latex-to-svg-frontend--request-while-typing)
      (sit-for 0.01))
    (should (equal (car l2sf-tests--calls) '("$\\frac{$" . latex)))
    (should-not l2sf-tests--shown)
    (delete-char -6)
    (insert "c")
    (let ((l2sf-tests--image 'typed-image))
      (latex-to-svg-frontend--request-while-typing))
    (should (equal (car l2sf-tests--calls) '("$c$" . latex)))
    (should (equal l2sf-tests--shown '(typed-image smart-above-below)))
    (insert "\\frac{")
    (l2sf-tests--with-failing "frac"
      (latex-to-svg-frontend--request-while-typing)
      (sit-for 0.01))
    (should (equal l2sf-tests--shown '(typed-image smart-above-below)))
    (should (equal (nth 3 latex-to-svg-frontend--typing) l2sf-tests--failure))
    (goto-char (point-min))
    (latex-to-svg-frontend--handle-cursor)
    (should-not latex-to-svg-frontend--typing)))

(ert-deftest l2sf-typing-forgets-math-left-or-deleted ()
  ;; Text typed after the closing delimiter is outside the math, so the
  ;; frame hides; so does it when the math is deleted, or the buffer is
  ;; erased and refilled, as pdf-tools does with the buffer that edits an
  ;; annotation.
  (dolist (edit (list (lambda ()
                        (forward-char)
                        (insert " more prose"))
                      (lambda ()
                        (forward-char)
                        (delete-char -3))
                      (lambda ()
                        (erase-buffer)
                        (save-excursion (insert "Prose with no math.\n")))))
    (l2sf-tests--editing-preview "$a$ after\n"
      (goto-char (point-max))
      (insert "$c$")
      (backward-char)
      (latex-to-svg-frontend--handle-cursor)
      (let ((l2sf-tests--image 'typed-image))
        (latex-to-svg-frontend--request-while-typing))
      (should (equal l2sf-tests--shown '(typed-image smart-above-below)))
      (funcall edit)
      (latex-to-svg-frontend--handle-cursor)
      (should-not l2sf-tests--shown)
      (should-not latex-to-svg-frontend--typing))))

(ert-deftest l2sf-typing-shows-a-failed-equation-once-typeset ()
  ;; An equation that failed has no picture: editing it shows the frame
  ;; once an edit typesets.
  (l2sf-tests--editing-preview "Before $\\notacommand$ after\n"
    (latex-to-svg-frontend--set-unrendered-overlay
     8 22 "$\\notacommand$" nil 'latex nil l2sf-tests--failure)
    (goto-char 9)
    (latex-to-svg-frontend--handle-cursor)
    (should-not l2sf-tests--shown)
    (delete-region 9 21)
    (insert "x")
    (latex-to-svg-frontend--handle-cursor)
    (let ((l2sf-tests--image 'typed-image))
      (latex-to-svg-frontend--request-while-typing))
    (should (equal (car l2sf-tests--calls) '("$x$" . latex)))
    (should (equal l2sf-tests--shown '(typed-image smart-above-below)))))

(ert-deftest l2sf-typing-schedules-one-idle-timer ()
  ;; An edit starts one idle timer, none while the frame is off.
  (l2sf-tests--editing-preview "$a$ after\n"
    (unwind-protect
        (progn
          (latex-to-svg-frontend--schedule-typing)
          (let ((timer latex-to-svg-frontend--typing-timer))
            (should (timerp timer))
            (latex-to-svg-frontend--schedule-typing)
            (should (eq latex-to-svg-frontend--typing-timer timer)))
          (latex-to-svg-frontend--cancel-typing)
          (setq-local latex-to-svg-frontend-editing-preview nil)
          (latex-to-svg-frontend--schedule-typing)
          (should-not latex-to-svg-frontend--typing-timer))
      (latex-to-svg-frontend--cancel-typing))))

(ert-deftest l2sf-failed-numbered-equation-keeps-its-numbers ()
  ;; A failed `align' still takes its two numbers: the equation below it is
  ;; numbered 3, on a full reconcile and on the incremental path.
  (l2sf-tests--with-stub
    (l2sf-tests--with-failing "notacommand"
      (l2sf-tests--md
          (concat "\\begin{equation}\na\n\\end{equation}\n\n"
                  "\\begin{align}\n\\notacommand \\\\\nb\n\\end{align}\n\n"
                  "\\begin{equation}\nc\n\\end{equation}\n")
        (setq-local latex-to-svg-frontend-mode t)
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (sit-for 0.01)
        (let ((ovs (l2sf-tests--overlays)))
          (should (overlay-get (nth 1 ovs) 'latex-to-svg-frontend-failure))
          (should (equal (overlay-get (nth 1 ovs) 'latex-to-svg-frontend-enums)
                         '(2 . 3)))
          (should (= (latex-to-svg-frontend--counter-before
                      (overlay-start (nth 2 ovs)))
                     3)))
        ;; The first equation loses its number: the failed one takes 1..2,
        ;; and the last one 3.
        (goto-char (point-min))
        (search-forward "\\begin{equation}") (backward-char 1) (insert "*")
        (search-forward "\\end{equation}") (backward-char 1) (insert "*")
        (latex-to-svg-frontend--reconcile)
        (sit-for 0.01)
        (let ((ovs (l2sf-tests--overlays)))
          (should (equal (overlay-get (nth 1 ovs) 'latex-to-svg-frontend-enums)
                         '(1 . 2)))
          (should (string-prefix-p "\\setcounter{equation}{2}%"
                                   (overlay-get (nth 2 ovs)
                                                'latex-to-svg-frontend-value))))))))

(ert-deftest l2sf-cookie-unknown-value-warns ()
  ;; An unknown value warns, sends nothing to the backend, and does not fall
  ;; back to the default engine.
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\[% engine=katex\nx\\]\n"
      (let ((warnings nil))
        (cl-letf (((symbol-function 'display-warning)
                   (lambda (_type message &rest _) (push message warnings))))
          (latex-to-svg-frontend--render-region (point-min) (point-max)))
        (should-not l2sf-tests--calls)
        (should (= (length warnings) 1))
        (should (string-match-p "katex" (car warnings)))))))

(ert-deftest l2sf-cookie-skipped-equation-keeps-its-numbers ()
  ;; A skipped `align' is still numbered in the exported document: the
  ;; equation after it keeps its number, and a label inside it resolves.
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{align}% engine=skip\na \\label{a} \\\\\nb\n\\end{align}\n\n"
                "\\begin{equation}\nc\n\\end{equation}\n\n"
                "See $\\eqref{a}$.\n")
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((ovs (l2sf-tests--overlays)))
        (should (equal (overlay-get (nth 0 ovs) 'latex-to-svg-frontend-enums)
                       '(1 . 2)))
        (should (string-prefix-p "\\setcounter{equation}{2}%"
                                 (overlay-get (nth 1 ovs)
                                              'latex-to-svg-frontend-value)))
        (should (equal (overlay-get (nth 2 ovs) 'latex-to-svg-frontend-ref-display)
                       "(1)"))
        ;; The incremental path counts it too.
        (should (= (latex-to-svg-frontend--counter-before
                    (overlay-start (nth 1 ovs)))
                   2))
        (should (equal (gethash "a" (latex-to-svg-frontend--overlay-labels)) 1))))))

(ert-deftest l2sf-cookie-skipped-equation-renumbered ()
  ;; When an equation above a skipped one is removed, the skipped one takes
  ;; its new number range, so the counter after it stays right.
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\na\n\\end{equation}\n\n"
                "\\begin{equation}% engine=skip\nb\n\\end{equation}\n")
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (goto-char (point-min))
      (search-forward "\\begin{equation}") (backward-char 1) (insert "*")
      (search-forward "\\end{equation}") (backward-char 1) (insert "*")
      (latex-to-svg-frontend--reconcile)
      (should (equal (overlay-get (car (last (l2sf-tests--overlays)))
                                  'latex-to-svg-frontend-enums)
                     '(1 . 1))))))

(ert-deftest l2sf-cookie-overrides-option-for-numbering ()
  ;; The `\setcounter'-or-`\tag' choice follows the equation's engine: a
  ;; `latex' cookie under a global `ratex' gets `\setcounter', and the reverse
  ;; gets `\tag'.
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\begin{equation}% engine=latex\nx\n\\end{equation}\n"
      (let ((latex-to-svg-frontend-engine 'ratex))
        (latex-to-svg-frontend--render-region (point-min) (point-max)))
      (should (string-prefix-p "\\setcounter{equation}{0}%"
                               (car (l2sf-tests--values))))
      (should (eq (plist-get l2sf-tests--last-args :engine) 'latex))))
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\begin{equation}% engine=ratex\nx\n\\end{equation}\n"
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (should (equal (l2sf-tests--values)
                     '("\\begin{equation}\nx\n\\tag{1}\\end{equation}")))
      (should (eq (plist-get l2sf-tests--last-args :engine) 'ratex)))))

(ert-deftest l2sf-cookie-removed-then-rendered ()
  ;; Editing the cookie of a skipped equation away and leaving it renders it.
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\[% engine=skip\nx\\]\n\nafter\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (should-not l2sf-tests--calls)
      (goto-char (point-min))
      (search-forward "skip")
      (replace-match "latex")
      (goto-char (point-max))
      (latex-to-svg-frontend--heal-modified)
      (should (equal l2sf-tests--calls '(("\\[\nx\\]" . latex))))
      (should (eq (overlay-get (car (l2sf-tests--overlays)) 'display)
                  'fake-image)))))

(ert-deftest l2sf-debounced-pass-renders-pasted-math ()
  ;; Math that arrives with no preview (a paste, a yank, an undo) is rendered
  ;; by the debounced pass over the changed range, except the equation that
  ;; contains point, which may still be half typed.
  (l2sf-tests--with-stub
    (l2sf-tests--md "text\n\n"
      (setq-local latex-to-svg-frontend-mode t)
      (goto-char (point-max))
      (let ((beg (point)))
        (insert "$a$\n\n$b$\n")
        (latex-to-svg-frontend--mark-dirty beg (point)))
      (goto-char (point-min))
      (search-forward "$b")
      (latex-to-svg-frontend--debounced-pass (current-buffer))
      (should (equal (l2sf-tests--values) '("$a$")))
      (should-not latex-to-svg-frontend--dirty)
      ;; Once point is elsewhere, the next pass over the range renders $b$.
      (goto-char (point-min))
      (latex-to-svg-frontend--mark-dirty (point-min) (point-max))
      (latex-to-svg-frontend--debounced-pass (current-buffer))
      (should (equal (l2sf-tests--values) '("$a$" "$b$"))))))

(ert-deftest l2sf-debounced-pass-keeps-drawn-previews ()
  ;; A preview already on screen is not rendered again by the pass.
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (setq l2sf-tests--calls nil)
      (goto-char (point-max))
      (latex-to-svg-frontend--mark-dirty (point-min) (point-max))
      (latex-to-svg-frontend--debounced-pass (current-buffer))
      (should-not l2sf-tests--calls))))

;;;; Fallback engine and quiet failures

(ert-deftest l2sf-fallback-passed-for-ratex ()
  ;; With the fallback on (the default), a RaTeX equation is sent with
  ;; `:fallback latex'; a LaTeX one gets none, since LaTeX has nothing to
  ;; fall back to.  With the option off, neither gets one.
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\[x\\]\n"
      (let ((latex-to-svg-frontend-engine 'ratex))
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (should (eq (plist-get l2sf-tests--last-args :fallback) 'latex))
        (should (eq (overlay-get (car (l2sf-tests--overlays))
                                 'latex-to-svg-frontend-fallback)
                    'latex)))
      (let ((latex-to-svg-frontend-engine 'latex))
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (should-not (plist-get l2sf-tests--last-args :fallback)))
      (let ((latex-to-svg-frontend-engine 'ratex)
            (latex-to-svg-frontend-fallback nil))
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (should-not (plist-get l2sf-tests--last-args :fallback))))))

;;;; The texres engine

(ert-deftest l2sf-texres-numbers-like-latex ()
  ;; texres typesets with LaTeX: a numbered equation gets the `\setcounter'
  ;; prefix and keeps its `\label', as with `latex', and the overlay takes
  ;; its numbers from the compile metadata.
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\begin{equation}\\label{a}\nx\n\\end{equation}\n"
      (let ((latex-to-svg-frontend-engine 'texres))
        (latex-to-svg-frontend--render-region (point-min) (point-max)))
      (should (equal (l2sf-tests--values)
                     '("\\setcounter{equation}{0}%\n\\begin{equation}\\label{a}\nx\n\\end{equation}\\typeout{L2S=\\arabic{equation}}%\n")))
      (should (eq (plist-get l2sf-tests--last-args :engine) 'texres))
      (should (equal l2sf-tests--metadata-engines '(texres)))
      (should (eq (overlay-get (car (l2sf-tests--overlays))
                               'latex-to-svg-frontend-engine)
                  'texres)))))

(ert-deftest l2sf-texres-has-no-fallback ()
  ;; An equation texres rejects has a LaTeX error, so it is sent with no
  ;; `:fallback', and a recompile invalidates the texres entry only.
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\[x\\]\n"
      (let ((latex-to-svg-frontend-engine 'texres))
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (should (memq :fallback l2sf-tests--last-args))
        (should-not (plist-get l2sf-tests--last-args :fallback))
        (latex-to-svg-frontend-refresh nil '(4)))
      (should (equal l2sf-tests--invalidated-engines '(texres))))))

(ert-deftest l2sf-texres-help-echo ()
  ;; The tooltip names texres.
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\[x\\]\n"
      (let ((latex-to-svg-frontend-engine 'texres))
        (latex-to-svg-frontend--render-region (point-min) (point-max)))
      (should (equal (substitute-command-keys
                      (overlay-get (car (l2sf-tests--overlays)) 'help-echo))
                     "Typeset with texres: \\[x\\]")))))

(ert-deftest l2sf-quiet-passed ()
  ;; `:quiet' follows the option: nil by default, t when set, including in
  ;; a refresh.
  (l2sf-tests--with-stub
    (l2sf-tests--md "$x$\n"
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (should (memq :quiet l2sf-tests--last-args))
      (should-not (plist-get l2sf-tests--last-args :quiet))
      (setq-local latex-to-svg-frontend-quiet t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (should (eq (plist-get l2sf-tests--last-args :quiet) t))
      (setq l2sf-tests--last-args nil)
      (latex-to-svg-frontend-refresh)
      (should (eq (plist-get l2sf-tests--last-args :quiet) t)))))

(ert-deftest l2sf-redraw-uses-recorded-fallback ()
  ;; A redraw (theme, zoom) fetches the picture the overlay was rendered
  ;; with: the same engine and fallback, even after the option changed.
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\[x\\]\n"
      (let ((latex-to-svg-frontend-engine 'ratex))
        (latex-to-svg-frontend--render-region (point-min) (point-max)))
      (setq l2sf-tests--last-args nil)
      (let ((latex-to-svg-frontend-fallback nil))
        (latex-to-svg-frontend--refresh-buffer (current-buffer)))
      (should (eq (plist-get l2sf-tests--last-args :engine) 'ratex))
      (should (eq (plist-get l2sf-tests--last-args :fallback) 'latex)))))

(ert-deftest l2sf-help-echo-names-engine ()
  ;; The tooltip names the engine that typeset the picture; a fallback
  ;; picture says which engine could not.
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\[x\\]\n"
      (let ((latex-to-svg-frontend-engine 'ratex))
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (should (equal (substitute-command-keys
                        (overlay-get (car (l2sf-tests--overlays)) 'help-echo))
                       "Typeset with RaTeX: \\[x\\]"))
        (setq l2sf-tests--engine-used 'latex)
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (should (equal (substitute-command-keys
                        (overlay-get (car (l2sf-tests--overlays)) 'help-echo))
                       "Typeset with LaTeX (RaTeX could not parse it): \\[x\\]"))))))

(ert-deftest l2sf-regenerate-invalidates-fallback ()
  ;; Regenerate deletes the engine's entry (and with it the failure
  ;; record) and the fallback's, so both are compiled again.
  (l2sf-tests--with-stub
    (l2sf-tests--md "\\[x\\]\n"
      (let ((latex-to-svg-frontend-engine 'ratex))
        (latex-to-svg-frontend-refresh nil '(4)))
      (should (equal l2sf-tests--invalidated-engines '(latex ratex)))
      (setq l2sf-tests--invalidated-engines nil)
      (let ((latex-to-svg-frontend-engine 'ratex)
            (latex-to-svg-frontend-fallback nil))
        (latex-to-svg-frontend-refresh nil '(4)))
      (should (equal l2sf-tests--invalidated-engines '(ratex))))))

(ert-deftest l2sf-regenerate-invalidates-format-for-latex ()
  ;; Regenerate deletes the buffer's `.fmt' file once, so an edit to a file
  ;; its preamble loads reaches the recompiled equations; only when an
  ;; equation is typeset with LaTeX, as the engine or the fallback.
  (l2sf-tests--with-stub
    (l2sf-tests--md "$a$\n\n\\[x\\]\n"
      (latex-to-svg-frontend-refresh nil '(4))
      (should (= l2sf-tests--formats-invalidated 1))
      (let ((latex-to-svg-frontend-engine 'ratex))
        (latex-to-svg-frontend-refresh nil '(4)))
      (should (= l2sf-tests--formats-invalidated 2))
      (let ((latex-to-svg-frontend-engine 'ratex)
            (latex-to-svg-frontend-fallback nil))
        (latex-to-svg-frontend-refresh nil '(4)))
      (should (= l2sf-tests--formats-invalidated 2))
      ;; texres dumps a `.fmt' file of its own.
      (let ((latex-to-svg-frontend-engine 'texres))
        (latex-to-svg-frontend-refresh nil '(4)))
      (should (= l2sf-tests--formats-invalidated 3)))))

;;;; Inline / display rescale

(ert-deftest l2sf-classifies-display-vs-inline ()
  (should-not (latex-to-svg-frontend--display-p "$x$"))
  (should-not (latex-to-svg-frontend--display-p "\\(x\\)"))
  (should (latex-to-svg-frontend--display-p "\\[x\\]"))
  (should (latex-to-svg-frontend--display-p "$$x$$"))
  (should (latex-to-svg-frontend--display-p "\\begin{equation}x\\end{equation}")))

(ert-deftest l2sf-passes-inline-and-display-rescale ()
  (l2sf-tests--with-stub
    (let ((latex-to-svg-frontend-rescale-inline 1.0)
          (latex-to-svg-frontend-rescale-display 1.4)
          (latex-to-svg-frontend-number-equations nil))
      (l2sf-tests--md "inline $a$ end\n"
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (should (equal l2sf-tests--last-rescale 1.0)))
      (l2sf-tests--md "\\[b\\]\n"
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (should (equal l2sf-tests--last-rescale 1.4))))))

(ert-deftest l2sf-rescale-obsolete-aliases-track-the-new-names ()
  ;; The pre-0.18.0 names `-inline-rescale' / `-display-rescale' stay
  ;; usable as obsolete aliases of `-rescale-inline' / `-rescale-display',
  ;; and setting an old name still updates the previews through the
  ;; watcher on the new one.
  (dolist (pair '((latex-to-svg-frontend-inline-rescale
                   . latex-to-svg-frontend-rescale-inline)
                  (latex-to-svg-frontend-display-rescale
                   . latex-to-svg-frontend-rescale-display)))
    (should (eq (indirect-variable (car pair)) (cdr pair)))
    (should (get (car pair) 'byte-obsolete-variable)))
  (with-suppressed-warnings ((obsolete latex-to-svg-frontend-inline-rescale))
    (let ((latex-to-svg-frontend-inline-rescale 1.3))
      (should (equal latex-to-svg-frontend-rescale-inline 1.3)))
    (with-temp-buffer
      (unwind-protect
          (progn
            (setq-local latex-to-svg-frontend-inline-rescale 1.3)
            (should (memq (current-buffer)
                          latex-to-svg-frontend--option-buffers)))
        (when (timerp latex-to-svg-frontend--option-timer)
          (cancel-timer latex-to-svg-frontend--option-timer))
        (setq latex-to-svg-frontend--option-timer nil
              latex-to-svg-frontend--option-buffers nil
              latex-to-svg-frontend--option-defaults nil)))))

(ert-deftest l2sf-padding-obsolete-alias-tracks-the-new-name ()
  ;; The pre-0.16.0 name stays usable: it is an alias for the new one, so a
  ;; config that still sets it keeps working.  (That a value set *before* this
  ;; file loads survives depends on the alias preceding the defcustom in the
  ;; source -- `defvaralias' discards a value the obsolete name already holds.)
  (should (eq (indirect-variable 'latex-to-svg-frontend-background-padding)
              'latex-to-svg-frontend-padding))
  (should (get 'latex-to-svg-frontend-background-padding 'byte-obsolete-variable))
  (let ((latex-to-svg-frontend-background-padding '(0 0 0 6)))
    (should (equal latex-to-svg-frontend-padding '(0 0 0 6)))))

(defun l2sf-tests--center-spec (ov)
  "Return the `display' spec of OV's centering prefix, or nil."
  (when-let* ((pre (overlay-get ov 'before-string)))
    (get-text-property 0 'display pre)))

(ert-deftest l2sf-centers-display-math-only ()
  ;; Centering is a display-time indent on display math: a one-space
  ;; `before-string' whose stretch reaches the window center less half the
  ;; image.  Inline math belongs in the run of text and is never centered.
  (l2sf-tests--with-stub
    (let ((latex-to-svg-frontend-center-display-math t)
          (latex-to-svg-frontend-number-equations nil))
      (l2sf-tests--md "\\[a\\]\n\ntext \\(b\\) more\n"
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (let ((ovs (l2sf-tests--overlays)))
          (should (= (length ovs) 2))
          (dolist (ov ovs)
            (if (overlay-get ov 'latex-to-svg-frontend-display-math)
                (progn
                  (should (equal (overlay-get ov 'before-string) " "))
                  ;; The image itself appears in the spec -- that is what
                  ;; lets redisplay size the stretch without measuring it.
                  (should (equal (l2sf-tests--center-spec ov)
                                 `(space :align-to
                                         (- center (0.5 . ,l2sf-tests--image))))))
              (should-not (overlay-get ov 'before-string)))))))))

(ert-deftest l2sf-image-in-a-table-redraws-it ()
  ;; pretty-tables draws a row from what its cells display when jit-lock
  ;; reaches it, so an image shown in a drawn row (an overlay with the
  ;; property `pretty-tables') marks its text for jit-lock again, from the
  ;; start of the row: redisplay does not reach the text under a drawn
  ;; row.  Text outside a drawn row is left alone.
  (l2sf-tests--with-stub
    (let ((latex-to-svg-frontend-number-equations nil))
      (l2sf-tests--md "| a | $x$ |\n\nb $y$ c\n"
        (let ((row (make-overlay 1 (line-end-position))))
          (overlay-put row 'pretty-tables t)
          (put-text-property (point-min) (point-max) 'fontified t)
          (latex-to-svg-frontend--render-region (point-min) (point-max))
          (let ((ovs (l2sf-tests--overlays)))
            (should (= (length ovs) 2))
            (should-not (get-text-property (overlay-start row) 'fontified))
            (should-not (get-text-property (overlay-start (nth 0 ovs)) 'fontified))
            (should (get-text-property (overlay-start (nth 1 ovs)) 'fontified))))))))

(defun l2sf-tests--line-breaks (ov)
  "Return the text under OV's line-break overlays, with their positions.
Each element is (BEG END TEXT); every overlay must display a newline."
  (mapcar (lambda (o)
            (should (equal (overlay-get o 'display) "\n"))
            (list (overlay-start o) (overlay-end o)
                  (buffer-substring-no-properties
                   (overlay-start o) (overlay-end o))))
          (overlay-get ov 'latex-to-svg-frontend-line-breaks)))

(ert-deftest l2sf-inline-math-across-lines-breaks-at-next-space ()
  ;; A `display' property replaces the newline it covers, which would join
  ;; the two lines of a hard-wrapped paragraph.  The break goes where a
  ;; fill puts it: at the first spaces after the equation, shown as a
  ;; newline, so punctuation attached to the equation stays on its line.
  ;; Inline math on one line gets no break.
  (l2sf-tests--with-stub
    (let ((latex-to-svg-frontend-number-equations nil))
      (l2sf-tests--md "a $x=\\mathrm\n{Tr}$ predicts $y$ c \\(C_\n{qa}\\), the end\n"
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (let ((ovs (l2sf-tests--overlays)))
          (should (= (length ovs) 3))
          (dolist (ov ovs)
            (should (eq (overlay-get ov 'display) l2sf-tests--image)))
          (should (equal (mapcar #'caddr (l2sf-tests--line-breaks (nth 0 ovs)))
                         '(" ")))
          (should (= (car (car (l2sf-tests--line-breaks (nth 0 ovs))))
                     (overlay-end (nth 0 ovs))))
          (should-not (l2sf-tests--line-breaks (nth 1 ovs)))
          ;; `,' stays with the equation; the space after it breaks.
          (should (= (car (car (l2sf-tests--line-breaks (nth 2 ovs))))
                     (1+ (overlay-end (nth 2 ovs)))))
          ;; Revealed, the break overlays are deleted; shown again, they
          ;; come back.
          (latex-to-svg-frontend--open-overlay (nth 0 ovs))
          (should-not (overlay-get (nth 0 ovs) 'latex-to-svg-frontend-line-breaks))
          (should-not (seq-some (lambda (o) (overlay-get o 'display))
                                (overlays-in (overlay-end (nth 0 ovs))
                                             (1+ (overlay-end (nth 0 ovs))))))
          (latex-to-svg-frontend--close-overlay (nth 0 ovs))
          (should (l2sf-tests--line-breaks (nth 0 ovs)))
          ;; Clearing the previews deletes the break overlays too.
          (latex-to-svg-frontend--clear-region (point-min) (point-max))
          (should-not (seq-some (lambda (o) (overlay-get o 'display))
                                (overlays-in (point-min) (point-max)))))))))

(ert-deftest l2sf-inline-math-across-lines-at-end-of-line-no-break ()
  ;; With no space before the end of the line, nothing follows to break
  ;; from: the line's own newline ends it.
  (l2sf-tests--with-stub
    (let ((latex-to-svg-frontend-number-equations nil))
      (l2sf-tests--md "a \\(C_\n{qa}\\).\nnext\n"
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (should-not (l2sf-tests--line-breaks (car (l2sf-tests--overlays))))))))

(ert-deftest l2sf-display-math-with-text-around-breaks-at-spaces ()
  ;; Display math with text before or after it on its delimiters' lines
  ;; starts and ends a line: the spaces before it and the first spaces
  ;; after it show as newlines.  Punctuation after it stays on the image's
  ;; line.  Alone on its line, indented or with trailing spaces, it gets
  ;; no break.
  (l2sf-tests--with-stub
    (let ((latex-to-svg-frontend-number-equations nil)
          (latex-to-svg-frontend-center-display-math t))
      (l2sf-tests--md "we have  $$a=\nb$$; where a\n\n  \\[c\\]  \nd\n"
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (let ((ovs (l2sf-tests--overlays)))
          (should (= (length ovs) 2))
          (should (equal (mapcar #'caddr (l2sf-tests--line-breaks (nth 0 ovs)))
                         '("  " " ")))
          (should (= (cadr (car (l2sf-tests--line-breaks (nth 0 ovs))))
                     (overlay-start (nth 0 ovs))))
          (should (= (car (cadr (l2sf-tests--line-breaks (nth 0 ovs))))
                     (1+ (overlay-end (nth 0 ovs)))))
          ;; The centering prefix is unchanged: the break is not in it.
          (should (equal (overlay-get (nth 0 ovs) 'before-string) " "))
          (should-not (l2sf-tests--line-breaks (nth 1 ovs))))))))

(ert-deftest l2sf-centering-off-by-default ()
  ;; Off, nothing is indented -- previews start at the left margin as before.
  (l2sf-tests--with-stub
    (should-not latex-to-svg-frontend-center-display-math)
    (let ((latex-to-svg-frontend-number-equations nil))
      (l2sf-tests--md "\\[a\\]\n"
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (dolist (ov (l2sf-tests--overlays))
          (should-not (overlay-get ov 'before-string)))))))

(ert-deftest l2sf-centering-follows-reveal-and-refresh ()
  ;; The prefix embeds the image, so it must track every show/hide: revealed
  ;; source must not sit behind a leftover stretch, and a refresh (which
  ;; rebuilds the image) must rebuild the prefix with it.
  (l2sf-tests--with-stub
    (let ((latex-to-svg-frontend-center-display-math t)
          (latex-to-svg-frontend-number-equations nil))
      (l2sf-tests--md "\\[a\\]\n"
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (let ((ov (car (l2sf-tests--overlays))))
          (should (overlay-get ov 'before-string))
          ;; Revealed for editing: image and prefix both gone.
          (latex-to-svg-frontend--open-overlay ov)
          (should-not (overlay-get ov 'display))
          (should-not (overlay-get ov 'before-string))
          ;; Cursor leaves: both back.
          (latex-to-svg-frontend--close-overlay ov)
          (should (overlay-get ov 'display))
          (should (overlay-get ov 'before-string))
          ;; A refresh re-threads the prefix against the rebuilt image.
          (let ((l2sf-tests--image 'rebuilt-image))
            (latex-to-svg-frontend-refresh)
            (should (equal (l2sf-tests--center-spec ov)
                           '(space :align-to (- center (0.5 . rebuilt-image)))))))))))

(ert-deftest l2sf-every-option-is-safe-except-the-mode-hook ()
  ;; This package's options are all inert data -- booleans, numbers, colors,
  ;; environment names -- so a project can set them in `.dir-locals.el'
  ;; without a prompt.  The mode hook is the exception, and stays one: a
  ;; file-local hook is arbitrary code.  (What is executed and what LaTeX is
  ;; compiled belongs to the backend, which keeps those options unsafe.)
  (let (unsafe)
    (mapatoms
     (lambda (sym)
       (when (and (get sym 'custom-type)
                  (string-prefix-p "latex-to-svg-frontend-" (symbol-name sym))
                  (not (get sym 'safe-local-variable)))
         (push sym unsafe))))
    (should (equal unsafe '(latex-to-svg-frontend-mode-hook)))))

(ert-deftest l2sf-padding-safe-matches-the-backend ()
  ;; A file-local padding is hand-written Lisp, so the `:safe' predicate
  ;; accepts every shape the backend takes (1-4 numbers) and nothing else --
  ;; a value Customize cannot express must still not need a y/n prompt.
  (dolist (option '(latex-to-svg-frontend-padding-inline
                    latex-to-svg-frontend-padding-display
                    latex-to-svg-frontend-padding))
    (let ((safe (get option 'safe-local-variable)))
      (should safe)
      (dolist (ok (list nil 3 3.5 '(0 0 0 6) '(2 6) '(1 2 3)))
        (should (funcall safe ok)))
      (dolist (bad (list "3" '(1 2 3 4 5) '(1 "2") 'x))
        (should-not (funcall safe bad)))))
  ;; The colors it is threaded with are safe as data too.
  (dolist (v '(latex-to-svg-frontend-foreground-color
               latex-to-svg-frontend-background-color))
    (should (get v 'safe-local-variable))))

(ert-deftest l2sf-padding-by-kind ()
  ;; Inline and display math take their own padding, on the first render
  ;; and on a refresh.  A kind whose option is nil takes the obsolete
  ;; `latex-to-svg-frontend-padding', so an old config still pads both; an
  ;; explicit 0 does not fall back.  Setting the obsolete option warns
  ;; (see `l2sf-warns-about-obsolete-options'); it counts as warned here.
  (l2sf-tests--with-stub
    (let ((paddings nil)
          (latex-to-svg-frontend--obsolete-warned
           '(latex-to-svg-frontend-padding)))
      (cl-letf (((symbol-function 'latex-to-svg-backend)
                 (lambda (latex &rest args)
                   (l2sf-tests--check-colors args)
                   (push (cons latex (plist-get args :padding)) paddings)
                   l2sf-tests--image)))
        (l2sf-tests--md "$a$\n\n\\[b\\]\n"
          (setq-local latex-to-svg-frontend-number-equations nil)
          (with-suppressed-warnings ((obsolete latex-to-svg-frontend-padding))
            (dolist (case '((2 6 nil (("$a$" . 2) ("\\[b\\]" . 6)))
                            (nil nil (4 0 4 0) (("$a$" . (4 0 4 0))
                                                ("\\[b\\]" . (4 0 4 0))))
                            (0 nil 5 (("$a$" . 0) ("\\[b\\]" . 5)))))
              (setq-local latex-to-svg-frontend-padding-inline (nth 0 case)
                          latex-to-svg-frontend-padding-display (nth 1 case)
                          latex-to-svg-frontend-padding (nth 2 case))
              (setq paddings nil)
              (latex-to-svg-frontend--render-region (point-min) (point-max))
              (should (equal (reverse paddings) (nth 3 case)))
              (setq paddings nil)
              (latex-to-svg-frontend--refresh-buffer (current-buffer))
              (should (equal (reverse paddings) (nth 3 case))))))))))

(ert-deftest l2sf-padding-is-obsolete ()
  ;; The one option for both kinds is obsolete; the two per kind are
  ;; watched, like the other appearance options.
  (should (get 'latex-to-svg-frontend-padding 'byte-obsolete-variable))
  (dolist (option '(latex-to-svg-frontend-padding-inline
                    latex-to-svg-frontend-padding-display))
    (should (memq option latex-to-svg-frontend--watched-options))))

(ert-deftest l2sf-passes-color-background-padding ()
  ;; The three appearance defcustoms are threaded to the backend as
  ;; :color / :background / :padding (both on first render and on refresh),
  ;; the two colors resolved to `#rrggbb' strings.
  (l2sf-tests--with-stub
    (l2sf-tests--with-frame
      (let ((latex-to-svg-frontend-foreground-color "red")
            (latex-to-svg-frontend-background-color "gray97")
            (latex-to-svg-frontend-padding 6)
            (latex-to-svg-frontend-number-equations nil))
        (l2sf-tests--md "\\[b\\]\n"
          (latex-to-svg-frontend--render-region (point-min) (point-max))
          (should (equal (plist-get l2sf-tests--last-args :color) "#ff0000"))
          (should (equal (plist-get l2sf-tests--last-args :background) "#f7f7f7"))
          (should (equal (plist-get l2sf-tests--last-args :padding) 6))
          ;; Refresh re-threads them too.
          (setq l2sf-tests--last-args nil)
          (latex-to-svg-frontend-refresh)
          (should (equal (plist-get l2sf-tests--last-args :color) "#ff0000"))
          (should (equal (plist-get l2sf-tests--last-args :background) "#f7f7f7"))
          (should (equal (plist-get l2sf-tests--last-args :padding) 6)))))))

(ert-deftest l2sf-refresh-rescales-by-kind ()
  (l2sf-tests--with-stub
    (let ((latex-to-svg-frontend-rescale-inline 1.0)
          (latex-to-svg-frontend-rescale-display 1.4)
          (latex-to-svg-frontend-number-equations nil))
      (l2sf-tests--md "\\[b\\]\n"
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (let ((ov (car (l2sf-tests--overlays))))
          (should (overlay-get ov 'latex-to-svg-frontend-display-math))
          (setq l2sf-tests--last-rescale nil)
          (latex-to-svg-frontend-refresh)
          (should (equal l2sf-tests--last-rescale 1.4)))))))

;;;; \eqref / \ref

(ert-deftest l2sf-scan-harvests-labels ()
  (l2sf-tests--md
      (concat "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}\n\n"
              "\\begin{align}\ny&=1\\label{eq:b}\\\\\nz&=2\\label{eq:c}\n\\end{align}\n")
    (let ((labels (cdr (latex-to-svg-frontend--scan-numbering))))
      (should (= 1 (gethash "eq:a" labels)))
      (should (= 2 (gethash "eq:b" labels)))
      (should (= 3 (gethash "eq:c" labels))))))

(ert-deftest l2sf-nonumber-row-label-skipped ()
  (l2sf-tests--md
      (concat "\\begin{align}\n"
              "a&=1\\label{eq:x}\\\\\n"
              "b&=2\\nonumber\\label{eq:y}\\\\\n"
              "c&=3\\label{eq:z}\n"
              "\\end{align}\n")
    (let ((labels (cdr (latex-to-svg-frontend--scan-numbering))))
      (should (= 1 (gethash "eq:x" labels)))
      (should (null (gethash "eq:y" labels)))
      (should (= 2 (gethash "eq:z" labels))))))

(ert-deftest l2sf-reference-display-renders ()
  (let ((labels (make-hash-table :test 'equal)))
    (puthash "eq:a" 7 labels)
    (should (equal "(7)" (latex-to-svg-frontend--reference-display "\\eqref{eq:a}" labels)))
    (should (equal "7"   (latex-to-svg-frontend--reference-display "\\ref{eq:a}" labels)))
    (should (equal "(7)" (latex-to-svg-frontend--reference-display "$\\eqref{eq:a}$" labels)))
    (should (equal "(7)" (latex-to-svg-frontend--reference-display "\\(\\eqref{eq:a}\\)" labels)))
    (should (null (latex-to-svg-frontend--reference-display "\\eqref{eq:missing}" labels)))
    (should (null (latex-to-svg-frontend--reference-display "$x=1$" labels)))))

(ert-deftest l2sf-renders-eqref-as-text ()
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}\n\n"
                "As in \\eqref{eq:a}.\n")
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let* ((ovs (l2sf-tests--overlays))
             (ref (car (last ovs))))
        (should (equal (substring-no-properties (overlay-get ref 'display)) "(1)"))
        (should (null (overlay-get ref 'latex-to-svg-frontend-value)))
        (should (equal (overlay-get ref 'latex-to-svg-frontend-ref) "eq:a"))
        (should (eq (overlay-get ref 'keymap)
                    latex-to-svg-frontend--reference-keymap))))))

(ert-deftest l2sf-label-position-finds-defining-element ()
  (l2sf-tests--md
      (concat "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}\n\n"
              "\\begin{align}\ny&=1\\label{eq:b}\\\\\nz&=2\n\\end{align}\n")
    (should (= (latex-to-svg-frontend--label-position "eq:a") (point-min)))
    (let ((align-begin (save-excursion (goto-char (point-min))
                                       (search-forward "\\begin{align}")
                                       (match-beginning 0))))
      (should (= (latex-to-svg-frontend--label-position "eq:b") align-begin)))
    (should (null (latex-to-svg-frontend--label-position "eq:missing")))))

(ert-deftest l2sf-goto-reference-jumps-to-target ()
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "See \\eqref{eq:a}.\n\n"
                "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}\n")
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let* ((ref (seq-find (lambda (o) (overlay-get o 'latex-to-svg-frontend-ref))
                            (l2sf-tests--overlays)))
             (target (save-excursion (goto-char (point-min))
                                     (search-forward "\\begin{equation}")
                                     (match-beginning 0))))
        (goto-char (overlay-start ref))
        (latex-to-svg-frontend-goto-reference)
        (should (= (point) target))))))

(ert-deftest l2sf-goto-reference-asks-find-label-function ()
  ;; A label no equation in the buffer defines goes to
  ;; `latex-to-svg-frontend-find-label-function', with point on the
  ;; reference.  It answering nil, or no function, is an error; a label an
  ;; equation defines never reaches it.
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "See \\ref{sec:b} and \\eqref{eq:a}.\n\n"
                "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}\n")
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let* ((refs (seq-filter (lambda (o) (overlay-get o 'latex-to-svg-frontend-ref))
                               (l2sf-tests--overlays)))
             (asked nil)
             (answer t))
        (setq-local latex-to-svg-frontend-find-label-function
                    (lambda (label) (push (cons label (point)) asked) answer))
        (goto-char (overlay-start (car refs)))
        (latex-to-svg-frontend-goto-reference)
        (should (equal asked (list (cons "sec:b" (overlay-start (car refs))))))
        (setq answer nil)
        (goto-char (overlay-start (car refs)))
        (should-error (latex-to-svg-frontend-goto-reference) :type 'user-error)
        (setq asked nil)
        (goto-char (overlay-start (cadr refs)))
        (latex-to-svg-frontend-goto-reference)
        (should-not asked)
        (kill-local-variable 'latex-to-svg-frontend-find-label-function)
        (goto-char (overlay-start (car refs)))
        (should-error (latex-to-svg-frontend-goto-reference) :type 'user-error)))))

;; A jump into a folded section shows what Org's `ancestors' shows: the
;; heading and entry holding the equation, and the headings above them.
;; The sibling sections stay folded.  Markdown and LaTeX always show that;
;; Org shows what `org-fold-show-context-detail' says, `ancestors' by
;; default.

(declare-function org-fold-hide-subtree "org-fold")

(defun l2sf-tests--outline (star)
  "The test outline, with STAR as the heading character.
STAR nil means LaTeX's sectioning commands."
  (let ((h (lambda (n title)
             (if star
                 (concat (make-string n star) " " title "\n")
               (format "\\%ssection{%s}\n"
                       (apply #'concat (make-list (1- n) "sub")) title)))))
    (concat (funcall h 1 "Introduction") "\nSee \\eqref{eq:fit}.\n\n"
            (funcall h 1 "Results") "\nResults text.\n\n"
            (funcall h 2 "Data") "\nData text.\n\n"
            (funcall h 2 "Fits") "\nFits text.\n\n"
            (funcall h 3 "Model") "\n"
            "\\begin{equation}\\label{eq:fit}\nx\n\\end{equation}\n\n"
            (funcall h 3 "Residuals") "\nResiduals text.\n\n"
            (funcall h 1 "Discussion") "\nDiscussion text.\n")))

(defun l2sf-tests--jump-into-fold (fold)
  "Fold with FOLD at the heading \"Results\", jump to eq:fit, check what shows."
  (latex-to-svg-frontend--render-region (point-min) (point-max))
  (let ((at (lambda (s) (save-excursion (goto-char (point-min))
                                        (search-forward s)
                                        (match-beginning 0)))))
    (goto-char (funcall at "Results")) (funcall fold)
    (should (invisible-p (funcall at "\\begin{equation}")))
    (goto-char (overlay-start
                (seq-find (lambda (o) (overlay-get o 'latex-to-svg-frontend-ref))
                          (l2sf-tests--overlays))))
    (latex-to-svg-frontend-goto-reference)
    (should (= (point) (funcall at "\\begin{equation}")))
    (should-not (invisible-p (point)))
    (dolist (shown '("Results" "Fits" "Model" "Discussion"))
      (should-not (invisible-p (funcall at shown))))
    (dolist (hidden '("Results text" "Data" "Fits text" "Residuals"))
      (should (invisible-p (funcall at hidden))))))

(ert-deftest l2sf-org-jump-shows-ancestors ()
  (l2sf-tests--with-stub
    (with-temp-buffer
      (insert (l2sf-tests--outline ?*))
      (org-mode)
      (latex-to-svg-for-org-mode 1)
      (l2sf-tests--jump-into-fold #'org-fold-hide-subtree)
      (latex-to-svg-for-org-mode -1)
      (should-not (local-variable-p 'latex-to-svg-frontend-reveal-function)))))

(ert-deftest l2sf-latex-jump-shows-ancestors ()
  (l2sf-tests--with-stub
    (with-temp-buffer
      (insert (l2sf-tests--outline nil))
      (let ((latex-mode-hook nil)) (latex-mode))
      (outline-minor-mode 1)
      (latex-to-svg-for-latex-mode 1)
      (l2sf-tests--jump-into-fold #'outline-hide-subtree)
      (latex-to-svg-for-latex-mode -1)
      (should-not (local-variable-p 'latex-to-svg-frontend-reveal-function)))))

(ert-deftest l2sf-latex-jump-to-label-shows-ancestors ()
  ;; A `\ref' to a section's label goes through the adaptor's
  ;; `find-label-function', which reveals the same way.
  (l2sf-tests--with-stub
    (with-temp-buffer
      (insert "\\section{Intro}\nSee \\ref{sec:model}.\n\n"
              "\\section{Results}\nResults text.\n\n"
              "\\subsection{Model}\\label{sec:model}\nModel text.\n")
      (let ((latex-mode-hook nil)) (latex-mode))
      (outline-minor-mode 1)
      (latex-to-svg-for-latex-mode 1)
      (goto-char (point-min))
      (search-forward "\\section{Results}")
      (outline-hide-subtree)
      (goto-char (overlay-start
                  (seq-find (lambda (o) (overlay-get o 'latex-to-svg-frontend-ref))
                            (l2sf-tests--overlays))))
      (latex-to-svg-frontend-goto-reference)
      (should (looking-at-p (regexp-quote "\\label{sec:model}")))
      (should-not (invisible-p (point)))
      (should (invisible-p (save-excursion (goto-char (point-min))
                                           (search-forward "Results text")
                                           (match-beginning 0))))
      (latex-to-svg-for-latex-mode -1))))

(ert-deftest l2sf-markdown-jump-shows-ancestors ()
  (l2sf-tests--with-stub
    (l2sf-tests--md (l2sf-tests--outline ?#)
      (setq major-mode 'markdown-mode)
      (setq-local outline-regexp "#+ ")
      (latex-to-svg-for-markdown-mode 1)
      (l2sf-tests--jump-into-fold #'outline-hide-subtree)
      ;; Before the first heading nothing can be folded: no error.
      (goto-char (point-min))
      (insert "Preamble.\n\n")
      (goto-char (point-min))
      (funcall latex-to-svg-frontend-reveal-function)
      (latex-to-svg-for-markdown-mode -1)
      (should-not (local-variable-p 'latex-to-svg-frontend-reveal-function)))))

(ert-deftest l2sf-eqref-follows-renumber ()
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\na\n\\end{equation}\n\n"
                "\\begin{equation}\\label{eq:b}\nb\n\\end{equation}\n\n"
                "See \\eqref{eq:b}.\n")
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (should (equal "(2)"
                     (substring-no-properties
                      (overlay-get (car (last (l2sf-tests--overlays))) 'display))))
      (goto-char (point-min))
      (search-forward "\\begin{equation}") (backward-char 1) (insert "*")
      (search-forward "\\end{equation}") (backward-char 1) (insert "*")
      (latex-to-svg-frontend--reconcile)
      (should (equal "(1)"
                     (substring-no-properties
                      (overlay-get (car (last (l2sf-tests--overlays))) 'display)))))))

(ert-deftest l2sf-reference-dangles-when-target-deleted ()
  ;; Deleting the equation that defines a label makes every reference to it
  ;; visibly broken: `(1)' -> `(??)' after a reconcile.
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}\n\n"
                "See \\eqref{eq:a}.\n")
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (should (equal "(1)"
                     (substring-no-properties
                      (overlay-get (car (last (l2sf-tests--overlays))) 'display))))
      ;; Delete the whole equation that defines eq:a.
      (goto-char (point-min))
      (search-forward "\\begin{equation}")
      (let ((b (match-beginning 0)))
        (search-forward "\\end{equation}")
        (delete-region b (point)))
      (latex-to-svg-frontend--reconcile)
      (let ((ref (seq-find (lambda (o) (overlay-get o 'latex-to-svg-frontend-ref))
                           (l2sf-tests--overlays))))
        (should ref)
        (should (equal "(??)" (substring-no-properties (overlay-get ref 'display))))
        (should (null (overlay-get ref 'latex-to-svg-frontend-ref-num)))))))

(ert-deftest l2sf-reference-resolves-when-target-added ()
  ;; A reference to a not-yet-defined label renders as `(??)', then resolves to
  ;; a number once the labelled equation is added and reconciled.
  (l2sf-tests--with-stub
    (l2sf-tests--md "See \\eqref{eq:a}.\n"
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((ref (seq-find (lambda (o) (overlay-get o 'latex-to-svg-frontend-ref))
                           (l2sf-tests--overlays))))
        (should ref)
        (should (equal "(??)" (substring-no-properties (overlay-get ref 'display)))))
      ;; Add the labelled equation above, then reconcile.
      (goto-char (point-min))
      (insert "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}\n\n")
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (latex-to-svg-frontend--reconcile)
      (let ((ref (seq-find (lambda (o) (overlay-get o 'latex-to-svg-frontend-ref))
                           (l2sf-tests--overlays))))
        (should (equal "(1)" (substring-no-properties (overlay-get ref 'display))))
        (should (= 1 (overlay-get ref 'latex-to-svg-frontend-ref-num)))))))

(ert-deftest l2sf-reference-follows-label-edit ()
  ;; Renaming an equation's \label re-points references: one to the OLD label
  ;; goes `(??)', one to the NEW label resolves.  This falls out of the full
  ;; re-resolve in `--reconcile-references' (no per-overlay label state).
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}\n\n"
                "See \\eqref{eq:a} and \\eqref{eq:c}.\n")
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (latex-to-svg-frontend--reconcile)
      (cl-flet ((ref (label)
                  (seq-find (lambda (o)
                              (equal (overlay-get o 'latex-to-svg-frontend-ref) label))
                            (latex-to-svg-frontend--overlays-in (point-min) (point-max))))
                (disp (o) (substring-no-properties (overlay-get o 'display))))
        (should (equal "(1)"  (disp (ref "eq:a"))))
        (should (equal "(??)" (disp (ref "eq:c"))))
        ;; Rename the equation's label eq:a -> eq:c.
        (goto-char (point-min))
        (search-forward "\\label{eq:a}")
        (replace-match "\\label{eq:c}" nil t)
        (latex-to-svg-frontend--reconcile)
        (should (equal "(??)" (disp (ref "eq:a"))))    ; old target gone
        (should (equal "(1)"  (disp (ref "eq:c"))))))))  ; new target resolves

(defun l2sf-tests--ref-displays ()
  "Return the display text of each reference overlay, in buffer order."
  (delq nil (mapcar (lambda (o)
                      (and (overlay-get o 'latex-to-svg-frontend-ref)
                           (substring-no-properties (overlay-get o 'display))))
                    (l2sf-tests--overlays))))

(ert-deftest l2sf-labels-function-resolves-references ()
  ;; With `latex-to-svg-frontend-labels-function' set, references resolve
  ;; against its table, whose numbers are strings: `\ref' -> "2.1",
  ;; `\eqref' -> "(2.1)", a missing label -> "??".  It replaces the
  ;; buffer's own equation labels: eq:a, defined in the buffer but not in
  ;; the table, dangles.
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}\n\n"
                "See \\ref{sec:b}, \\eqref{sec:b}, \\ref{sec:none}, \\eqref{eq:a}.\n")
      (let ((table (make-hash-table :test 'equal)))
        (puthash "sec:b" "2.1" table)
        (setq-local latex-to-svg-frontend-labels-function (lambda () table))
        (latex-to-svg-frontend--render-region (point-min) (point-max))
        (should (equal (l2sf-tests--ref-displays)
                       '("2.1" "(2.1)" "??" "(??)")))))))

(ert-deftest l2sf-labels-function-follows-its-table ()
  ;; A reconcile re-resolves the references against the table the function
  ;; returns now, also with numbering off, which without the function
  ;; draws no reference at all.
  (dolist (numbering '(t nil))
    (l2sf-tests--with-stub
      (l2sf-tests--md "See \\ref{sec:b}.\n"
        (let ((table (make-hash-table :test 'equal)))
          (puthash "sec:b" "2.1" table)
          (setq-local latex-to-svg-frontend-mode t)
          (setq-local latex-to-svg-frontend-number-equations numbering)
          (setq-local latex-to-svg-frontend-labels-function (lambda () table))
          (latex-to-svg-frontend--render-region (point-min) (point-max))
          (should (equal (l2sf-tests--ref-displays) '("2.1")))
          (puthash "sec:b" "3.4" table)
          (latex-to-svg-frontend--reconcile)
          (should (equal (l2sf-tests--ref-displays) '("3.4")))
          (remhash "sec:b" table)
          (latex-to-svg-frontend--reconcile-from (point-min))
          (should (equal (l2sf-tests--ref-displays) '("??"))))))))

(ert-deftest l2sf-reference-reveals-under-cursor ()
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}\n\n"
                "As in \\eqref{eq:a}.\n")
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((ref (seq-find (lambda (o) (overlay-get o 'latex-to-svg-frontend-ref))
                           (l2sf-tests--overlays))))
        (goto-char (1+ (overlay-start ref)))
        (latex-to-svg-frontend--handle-cursor)
        (should (null (overlay-get ref 'display)))
        (goto-char (point-min))
        (latex-to-svg-frontend--handle-cursor)
        (should (equal "(1)" (substring-no-properties (overlay-get ref 'display))))))))

(ert-deftest l2sf-reference-keymap-follows-link ()
  ;; References are clickable the Emacs way: mouse-2 jumps, and the span is
  ;; declared a link via `follow-link' so a short mouse-1 click is translated
  ;; to mouse-2 (a long one falls through and reveals the source instead).
  (should (eq #'latex-to-svg-frontend-goto-reference
              (lookup-key latex-to-svg-frontend--reference-keymap [mouse-2])))
  (should (null (lookup-key latex-to-svg-frontend--reference-keymap [mouse-1])))
  (should (eq 'mouse-face
              (lookup-key latex-to-svg-frontend--reference-keymap
                          [follow-link])))
  (should (eq #'latex-to-svg-frontend-goto-reference
              (lookup-key latex-to-svg-frontend--reference-keymap
                          (kbd "C-c C-o")))))

(ert-deftest l2sf-reference-ret-is-opt-in ()
  ;; RET must stay `newline' by default (the buffer is editable, and the
  ;; keymap is already active with point at the reference's first character),
  ;; mirroring `org-return-follows-link'.
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}\n\n"
                "  \\eqref{eq:a}  \n")
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let* ((ref (seq-find (lambda (o) (overlay-get o 'latex-to-svg-frontend-ref))
                            (l2sf-tests--overlays)))
             (beg (overlay-start ref)))
        (let ((latex-to-svg-frontend-return-follows-reference nil))
          (should-not (eq #'latex-to-svg-frontend-goto-reference
                          (key-binding (kbd "RET") nil nil beg))))
        (let ((latex-to-svg-frontend-return-follows-reference t))
          (should (eq #'latex-to-svg-frontend-goto-reference
                      (key-binding (kbd "RET") nil nil beg))))
        ;; C-c C-o follows either way, and neither binding leaks outside.
        (should (eq #'latex-to-svg-frontend-goto-reference
                    (key-binding (kbd "C-c C-o") nil nil beg)))
        (should-not (eq #'latex-to-svg-frontend-goto-reference
                        (key-binding (kbd "C-c C-o") nil nil (1- beg))))))))

(ert-deftest l2sf-reference-overlay-is-a-link ()
  ;; `follow-link' => `mouse-face' only works if the overlay carries a
  ;; `mouse-face' property, and the help-echo must start with "mouse-2" for
  ;; `mouse-fixup-help-message' to adapt it to the user's setting.
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}\n\n"
                "As in \\eqref{eq:a}.\n")
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((ref (seq-find (lambda (o) (overlay-get o 'latex-to-svg-frontend-ref))
                           (l2sf-tests--overlays))))
        (should (overlay-get ref 'mouse-face))
        (should (eq latex-to-svg-frontend--reference-keymap
                    (overlay-get ref 'keymap)))
        (should (string-prefix-p "mouse-2" (overlay-get ref 'help-echo)))))))

(ert-deftest l2sf-reference-mouse-entry-does-not-reveal ()
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}\n\n"
                "As in \\eqref{eq:a}.\n")
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((ref (seq-find (lambda (o) (overlay-get o 'latex-to-svg-frontend-ref))
                           (l2sf-tests--overlays))))
        ;; Mouse entry keeps the number shown.  Revealing on the button press
        ;; would reflow the line and make Emacs report the release as
        ;; `drag-mouse-1' (keyboard.c requires the buffer position under the
        ;; pointer to be unchanged), which would defeat `follow-link'.
        (goto-char (1+ (overlay-start ref)))
        (let ((last-command-event 'mouse-1))
          (latex-to-svg-frontend--handle-cursor))
        (should (equal "(1)" (substring-no-properties (overlay-get ref 'display))))
        ;; Keyboard entry still reveals.
        (goto-char (point-min))
        (let ((last-command-event 'right)) (latex-to-svg-frontend--handle-cursor))
        (goto-char (1+ (overlay-start ref)))
        (let ((last-command-event 'right)) (latex-to-svg-frontend--handle-cursor))
        (should (null (overlay-get ref 'display)))))))

(ert-deftest l2sf-plain-ref-reveals-under-cursor ()
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}\n\n"
                "See \\ref{eq:a}.\n")
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((ref (seq-find (lambda (o) (overlay-get o 'latex-to-svg-frontend-ref))
                           (l2sf-tests--overlays))))
        (should (equal "1" (substring-no-properties (overlay-get ref 'display))))
        (goto-char (1+ (overlay-start ref)))
        (latex-to-svg-frontend--handle-cursor)
        (should (null (overlay-get ref 'display)))
        (goto-char (point-min))
        (latex-to-svg-frontend--handle-cursor)
        (should (equal "1" (substring-no-properties (overlay-get ref 'display))))))))

(ert-deftest l2sf-reference-rerenders-after-label-edit ()
  (l2sf-tests--with-stub
    (l2sf-tests--md
        (concat "\\begin{equation}\\label{eq:a}\nx\n\\end{equation}\n\n"
                "\\begin{equation}\\label{eq:b}\ny\n\\end{equation}\n\n"
                "As in \\eqref{eq:a}.\n")
      (setq-local latex-to-svg-frontend-mode t)
      (latex-to-svg-frontend--render-region (point-min) (point-max))
      (let ((ref (seq-find (lambda (o) (overlay-get o 'latex-to-svg-frontend-ref))
                           (l2sf-tests--overlays))))
        (goto-char (1+ (overlay-start ref)))
        (latex-to-svg-frontend--handle-cursor)
        (save-excursion
          (goto-char (overlay-start ref))
          (search-forward "eq:a")
          (replace-match "eq:b"))
        (goto-char (point-min))
        (latex-to-svg-frontend--handle-cursor))
      (let ((ref (seq-find (lambda (o) (overlay-get o 'latex-to-svg-frontend-ref))
                           (l2sf-tests--overlays))))
        (should (equal (overlay-get ref 'latex-to-svg-frontend-ref) "eq:b"))
        (should (equal "(2)" (substring-no-properties (overlay-get ref 'display))))))))

(ert-deftest l2sf-warns-about-obsolete-options ()
  ;; Setting an obsolete option non-nil warns once per session, with what
  ;; `make-obsolete-variable' recorded; nil, and a `let', do not warn.
  (let ((latex-to-svg-frontend--obsolete-warned nil)
        (padding (default-value 'latex-to-svg-frontend-padding))
        warnings)
    (cl-letf (((symbol-function 'display-warning)
               (lambda (_type message &rest _)
                 (push message warnings))))
      (unwind-protect
          (progn
            (set-default 'latex-to-svg-frontend-padding nil)
            (cl-progv '(latex-to-svg-frontend-padding) '(2)
              nil)
            (should-not warnings)
            (set-default 'latex-to-svg-frontend-padding 2)
            (set-default 'latex-to-svg-frontend-padding 3)
            (should (equal
                     warnings
                     '("`latex-to-svg-frontend-padding' is obsolete since \
0.18.0; set `latex-to-svg-frontend-padding-inline' and \
`latex-to-svg-frontend-padding-display'."))))
        (set-default 'latex-to-svg-frontend-padding padding)))))

;;; --- Release hygiene ------------------------------------------------------

(defconst l2sf-tests--repo-root
  (expand-file-name ".." (file-name-directory
                          (or load-file-name buffer-file-name)))
  "Directory holding the three packages and `CHANGELOG.md'.")

(defun l2sf-tests--header-version (file)
  "Return the `Version:' header of FILE, relative to the repository root."
  (with-temp-buffer
    (insert-file-contents (expand-file-name file l2sf-tests--repo-root))
    (lm-header "version")))

(defun l2sf-tests--changelog-latest ()
  "Return the newest dated version in `CHANGELOG.md', as a string."
  (with-temp-buffer
    (insert-file-contents (expand-file-name "CHANGELOG.md" l2sf-tests--repo-root))
    (goto-char (point-min))
    (and (re-search-forward "^## \\[\\([0-9.]+\\)\\] - " nil t)
         (match-string 1))))

(ert-deftest l2sf-package-versions-agree ()
  ;; Drift guard: the repository ships six packages on one version stream,
  ;; so their `Version:' headers are bumped together.
  (let ((versions (mapcar #'l2sf-tests--header-version
                          '("latex-to-svg-frontend.el"
                            "latex-to-svg-for-org.el"
                            "latex-to-svg-for-markdown.el"
                            "latex-to-svg-for-latex.el"
                            "latex-to-svg-for-gnus.el"
                            "latex-to-svg-for-elfeed.el"))))
    (should (seq-every-p #'stringp versions))
    (should (equal (seq-uniq versions) (list (car versions))))))

(ert-deftest l2sf-version-constants-match-the-headers ()
  ;; Drift guard: each package's version constant is its `Version:'
  ;; header, and `--backend-version' the backend's floor in
  ;; `Package-Requires'.
  (dolist (package '(latex-to-svg-frontend
                     latex-to-svg-for-org latex-to-svg-for-markdown
                     latex-to-svg-for-latex latex-to-svg-for-gnus
                     latex-to-svg-for-elfeed))
    (require package)
    (should (equal (symbol-value (intern (format "%s-version" package)))
                   (l2sf-tests--header-version (format "%s.el" package)))))
  (let ((requires (with-temp-buffer
                    (insert-file-contents
                     (expand-file-name "latex-to-svg-frontend.el"
                                       l2sf-tests--repo-root))
                    (car (read-from-string
                          (lm-header "package-requires"))))))
    (should (equal latex-to-svg-frontend--backend-version
                   (cadr (assq 'latex-to-svg-backend requires))))))

(ert-deftest l2sf-check-backend-version ()
  "`latex-to-svg-frontend--check-backend-version' signals an error when
the loaded backend is older than the floor or has no version."
  (let ((latex-to-svg-frontend-version "0.24.0")
        (latex-to-svg-frontend--backend-version "0.16.1"))
    (let ((latex-to-svg-backend-version "0.16.1"))
      (latex-to-svg-frontend--check-backend-version))
    (let ((latex-to-svg-backend-version "0.17.0"))
      (latex-to-svg-frontend--check-backend-version))
    (let ((latex-to-svg-backend-version "0.16.0"))
      (should (string-match-p
               "\\`latex-to-svg-frontend 0\\.24\\.0 needs \
latex-to-svg-backend 0\\.16\\.1 or newer, but Emacs loaded version \
0\\.16\\.0 from .+\\.  Update latex-to-svg-backend to 0\\.16\\.1 or \
newer, then restart Emacs\\'"
               (cadr (should-error
                      (latex-to-svg-frontend--check-backend-version))))))
    (let ((latex-to-svg-backend-version nil))
      (should (string-match-p
               "loaded a version older than 0\\.16\\.1 from "
               (cadr (should-error
                      (latex-to-svg-frontend--check-backend-version))))))))

(ert-deftest l2sf-check-version ()
  "`latex-to-svg-frontend-check-version' signals an error when the
loaded front-end is older than the package requires."
  (let ((latex-to-svg-frontend-version "0.24.0"))
    (latex-to-svg-frontend-check-version
     :package 'latex-to-svg-for-org :version "0.24.0" :requires "0.24.0")
    (latex-to-svg-frontend-check-version
     :package 'latex-to-svg-for-org :version "0.23.0" :requires "0.23.0")
    (should (string-match-p
             "\\`latex-to-svg-for-org 0\\.25\\.0 needs \
latex-to-svg-frontend 0\\.25\\.0 or newer, but Emacs loaded version \
0\\.24\\.0 from .+\\.  Update latex-to-svg-frontend to 0\\.25\\.0 or \
newer, then restart Emacs\\'"
             (cadr (should-error
                    (latex-to-svg-frontend-check-version
                     :package 'latex-to-svg-for-org
                     :version "0.25.0" :requires "0.25.0")))))))

(ert-deftest l2sf-adaptors-load-over-an-older-frontend ()
  ;; MELPA builds each package on its own schedule, so for a few hours
  ;; after a release an adaptor can be newer than the front-end.
  (let ((latex-to-svg-frontend-version "0.1.0"))
    (dolist (file '("latex-to-svg-for-org.el"
                    "latex-to-svg-for-markdown.el"
                    "latex-to-svg-for-latex.el"
                    "latex-to-svg-for-gnus.el"
                    "latex-to-svg-for-elfeed.el"))
      (load (expand-file-name file l2sf-tests--repo-root) nil t))))

(ert-deftest l2sf-adaptors-require-the-frontend-of-their-release ()
  ;; Drift guard: each adaptor requires the frontend at the version of its
  ;; own release, so upgrading an adaptor alone also upgrades the frontend.
  ;; A user who installed only an adaptor never upgrades the frontend by
  ;; hand, and every fix is in the frontend.
  (let ((version (l2sf-tests--header-version "latex-to-svg-frontend.el")))
    (dolist (file '("latex-to-svg-for-org.el"
                    "latex-to-svg-for-markdown.el"
                    "latex-to-svg-for-latex.el"
                    "latex-to-svg-for-gnus.el"
                    "latex-to-svg-for-elfeed.el"))
      (let ((requires (with-temp-buffer
                        (insert-file-contents
                         (expand-file-name file l2sf-tests--repo-root))
                        (car (read-from-string
                              (lm-header "package-requires"))))))
        (should (equal (cadr (assq 'latex-to-svg-frontend requires))
                       version))))))

(ert-deftest l2sf-changelog-not-behind-package-version ()
  ;; Drift guard: a released section never claims a version the sources have
  ;; not reached.  Between releases the headers may run ahead of the newest
  ;; dated section, with the entries under `[Unreleased]'.
  (let ((header (l2sf-tests--header-version "latex-to-svg-frontend.el"))
        (changelog (l2sf-tests--changelog-latest)))
    (should (stringp changelog))
    (should (version<= changelog header))))

(provide 'latex-to-svg-frontend-tests)

;;; latex-to-svg-frontend-tests.el ends here
