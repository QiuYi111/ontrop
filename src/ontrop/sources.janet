# sources.janet -- the installed ontrop source tree, readable from the harness.
#
# Release tarballs, the Homebrew formula and the npm package ship src/ next to
# the binary. This module finds that tree and gives the model/` ,expr` a cheap
# way to read the real code instead of guessing during self-evolution.

(import ./util :as u)
(import ./paths :as paths)

(defn- file? [p] (os/stat p :mode))

(defn- existing [p]
  (when (and p (file? (string p "/ontrop/harness.janet"))) p))

(defn- executable-dir []
  (def exe (protect (dyn :executable)))
  (when (and exe (string? exe))
    (def real (protect (os/realpath exe)))
    (def path (if (and real (string? real)) real exe))
    (def i (string/find "/" (string/reverse path)))
    (when i (string/slice path 0 (- (length path) i 1)))))

(defn candidates []
  (def out @[])
  (when-let [e (os/getenv "ONTROP_SOURCE_DIR")] (array/push out e))
  (when-let [d (dyn :ontrop/source-dir)] (array/push out d))
  (when-let [d (executable-dir)]
    (array/push out (string d "/src"))
    (array/push out (string d "/../src"))
    (array/push out (string d "/../share/ontrop/src")))
  (array/push out (string (os/cwd) "/src"))
  (each pdir (string/split ":" (or (os/getenv "PATH") ""))
    (when (os/stat (string pdir "/ontrop") :mode)
      (def real (protect (os/realpath (string pdir "/ontrop"))))
      (when (and real (string? real))
        (array/push out (string real "/../share/ontrop/src"))
        (array/push out (string real "/../../share/ontrop/src")))))
  (when-let [p (os/getenv "HOMEBREW_PREFIX")]
    (array/push out (string p "/share/ontrop/src")))
  (array/push out "/opt/homebrew/share/ontrop/src")
  (array/push out "/usr/local/share/ontrop/src")
  (array/push out (string paths/data-home "/src"))
  (array/push out (string u/home "/.local/share/ontrop/src"))
  out)

(defn dir
  "The first candidate that looks like an ontrop src/ tree, or nil."
  []
  (some existing (candidates)))

(defn- clean [path]
  (def p (string path))
  (when (or (string/find ".." p) (string/has-prefix? "/" p))
    (error (string "invalid source path: " p)))
  (if (string/has-prefix? "src/" p) (string/slice p 4) p))

(defn list-files
  "Relative paths under src/, sorted."
  []
  (def root (dir))
  (unless root (error "ontrop source tree not installed; set ONTROP_SOURCE_DIR"))
  (def out @[])
  (var walk nil)
  (set walk
       (fn [rel]
         (each name (sort (os/dir (string root "/" rel)))
           (def r (if (empty? rel) name (string rel "/" name)))
           (def st (os/stat (string root "/" r) :mode))
           (cond
             (= :directory st) (walk r)
             (string/has-suffix? ".janet" r) (array/push out r)))))
  (walk "")
  out)

(defn read
  "Read a source file. Accepts src/ontrop/x.janet or ontrop/x.janet."
  [path]
  (def root (dir))
  (unless root (error "ontrop source tree not installed; set ONTROP_SOURCE_DIR"))
  (def rel (clean path))
  (def full (string root "/" rel))
  (def text (u/read-file full))
  (unless text (error (string "no such source file: " rel)))
  (string text))

(defn find
  "Find definitions/lines matching a symbol or substring."
  [needle &opt limit]
  (def root (dir))
  (unless root (error "ontrop source tree not installed; set ONTROP_SOURCE_DIR"))
  (def n (or limit 20))
  (def out @[])
  (each rel (list-files)
    (when (< (length out) n)
      (def text (u/read-file (string root "/" rel)))
      (when text
        (var line 0)
        (each l (u/lines text)
          (++ line)
          (when (and (< (length out) n) (string/find needle l))
            (array/push out (string rel ":" line ": " (u/one-line l 160))))))))
  (if (empty? out)
    (string "no source matches for " needle)
    (string/join out "\n")))
