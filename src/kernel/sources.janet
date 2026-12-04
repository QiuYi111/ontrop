
(import ./util :as u)
(import ./core :as core)
(import ./embedded_assets :as assets)

(var *tree-cache* nil)

(defn- inflate-fn []
  (let [b (get root-env 'ontrop/inflate)]
    (when b
      (cond
        (function? b) b
        (cfunction? b) b
        (and (table? b) (b :value)) (b :value)
        nil))))

(defn- embedded-tree []
  (unless *tree-cache*
    (when-let [inf (inflate-fn)]
      (def raw (inf assets/compressed assets/raw-size))
      (def m @{})
      (each [rel off len] assets/manifest
        (put m rel (string/slice raw off (+ off len))))
      (set *tree-cache* m)))
  *tree-cache*)

(defn- dev-root []
  (or (dyn :ontrop/source-dir)
      (when (os/stat "src/main.janet" :mode) "src")))

(defn- walk-assets [root rel out exts]
  (def full (if (empty? rel) root (string root "/" rel)))
  (each name (sort (os/dir full))
    (def r (if (empty? rel) name (string rel "/" name)))
    (def st (os/stat (string root "/" r) :mode))
    (cond
      (= :directory st) (walk-assets root r out exts)
      (and (not= r "kernel/embedded_assets.janet")
           (some |(string/has-suffix? $ r) exts))
      (array/push out r)))
  out)

(defn- clean [path]
  (def p (string path))
  (when (or (string/find ".." p) (string/has-prefix? "/" p))
    (error (string "invalid source path: " p)))
  (if (string/has-prefix? "src/" p) (string/slice p 4) p))

(defn list-files
  "Relative paths under src/, sorted."
  []
  (if-let [tree (embedded-tree)]
    (sort (filter |(string/has-suffix? ".janet" $) (keys tree)))
    (do
      (def root (dev-root))
      (unless root (error "ontrop source tree not available"))
      (walk-assets root "" @[] @[".janet"]))))

(defn list-assets
  "Relative asset paths (.janet and .md) under src/, sorted and optionally filtered by prefix."
  [&opt prefix]
  (def all
    (if-let [tree (embedded-tree)]
      (sort (keys tree))
      (do
        (def root (dev-root))
        (unless root (error "ontrop source tree not available"))
        (walk-assets root "" @[] @[".janet" ".md"]))))
  (if (and prefix (not (empty? prefix)))
    (filter |(string/has-prefix? prefix $) all)
    all))

(defn- suggest-paths [rel]
  (def base (last (string/split "/" rel)))
  (def all (list-assets))
  (def hits
    (filter (fn [p]
              (or (string/has-suffix? rel p)
                  (and base (not (empty? base)) (= base (last (string/split "/" p))))))
            all))
  (slice hits 0 (min 5 (length hits))))

(defn- not-found-msg [rel]
  (def hints (suggest-paths rel))
  (if (empty? hints)
    (string "no such source file: " rel "; call (sources) to list all files")
    (string "no such source file: " rel "; did you mean: " (string/join hints ", "))))

(defn read
  "Read a source file. Accepts src/kernel/x.janet or kernel/x.janet."
  [path]
  (def rel (clean path))
  (if-let [tree (embedded-tree)]
    (or (get tree rel)
        (error (not-found-msg rel)))
    (do
      (def root (dev-root))
      (unless root (error "ontrop source tree not available"))
      (def full (string root "/" rel))
      # The source tree is a build-time artifact, not host storage. Read it with
      # plain `slurp` so an injected `(dyn :ontrop/fs)` (an MCU's LittleFS, an
      # in-memory test tree) cannot shadow it. The walkers above already use
      # `os/dir`/`os/stat` for the same reason; this keeps the pair consistent.
      (def text (if (os/stat full :mode) (string (slurp full)) nil))
      (unless text (error (not-found-msg rel)))
      (string text))))

(defn find
  "Find definitions/lines matching a symbol or substring."
  [needle &opt limit]
  (def n (or limit 20))
  (def out @[])
  (each rel (list-files)
    (when (< (length out) n)
      (def text (read rel))
      (var line 0)
      (each l (u/lines text)
        (++ line)
        (when (and (< (length out) n) (string/find needle l))
          (array/push out (string rel ":" line ": " (u/one-line l 160)))))))
  (if (empty? out)
    (string "no source matches for " needle)
    (string/join out "\n")))

(defn read-many
  "Concatenate multiple embedded/local source files with clear path headers."
  [paths]
  (def chunks
    (map (fn [p]
           (def rel (clean p))
           (string ";; === " rel " ===\n" (read rel)))
         paths))
  (string/join chunks "\n\n"))

(defn bundle-paths
  "Return topologically ordered source paths for a named bundle:
  kernel | core | repl | frontends | providers | all."
  [name]
  (def k (string name))
  (def all (list-files))
  (case k
    "kernel" (filter |(string/has-prefix? "kernel/" $) all)
    "core" (filter |(string/has-prefix? "mods/core/" $) all)
    "repl" (filter |(string/has-prefix? "mods/repl/" $) all)
    "frontends" (filter |(string/has-prefix? "mods/frontends/" $) all)
    "providers" (filter |(string/has-prefix? "mods/providers/" $) all)
    "all" (do
            (def ordered @[])
            (each p ["main.janet"] (when (some |(= p $) all) (array/push ordered p)))
            (each prefix ["kernel/" "mods/core/" "mods/providers/" "mods/repl/" "mods/frontends/"]
              (each f all
                (when (string/has-prefix? prefix f) (array/push ordered f))))
            (each f all
              (unless (some |(= f $) ordered) (array/push ordered f)))
            ordered)
    (error (string "unknown source bundle: " k " (use kernel, core, repl, frontends, providers, or all)"))))

(defn read-bundle
  "Concatenate all files in a named source bundle."
  [name]
  (read-many (bundle-paths name)))

(def registered-modules @{})

(defn register-module!
  "Register a pre-loaded module export table under `key` (e.g. \"kernel/core\")."
  [key exports]
  (eachp [k v] exports
    (unless (and (table? v) (or (has-key? v :value) (has-key? v :macro)))
      (put exports k @{:value v})))
  (put registered-modules key exports)
  exports)

(defn- resolve-rel [base-file raw]
  (def parts (string/split "/" base-file))
  (def stack (if (> (length parts) 1) (array ;(slice parts 0 (dec (length parts)))) @[]))
  (each seg (string/split "/" raw)
    (cond
      (or (empty? seg) (= seg ".")) nil
      (= seg "..") (when (> (length stack) 0) (array/pop stack))
      (array/push stack seg)))
  (string/join stack "/"))

(defn- normalize-mod-path [path]
  (var p (string path))
  (def cf (dyn :current-file))
  (if (and cf
           (or (string/has-prefix? "mods/" cf) (string/has-prefix? "kernel/" cf))
           (or (string/has-prefix? "./" p) (string/has-prefix? "../" p)))
    (set p (resolve-rel cf p))
    (while (or (string/has-prefix? "../" p) (string/has-prefix? "./" p))
      (set p (if (string/has-prefix? "../" p) (string/slice p 3) (string/slice p 2)))))
  (set p (string/replace-all "//" "/" p))
  (when (string/has-prefix? "src/" p) (set p (string/slice p 4)))
  (when (string/has-suffix? ".janet" p) (set p (string/slice p 0 (- (length p) 6))))
  p)

(defn- resolve-ontrop-path [path]
  (def p (normalize-mod-path path))
  (cond
    (get registered-modules p) p
    (and (or (string/has-prefix? "kernel/" p) (string/has-prefix? "mods/" p))
         (first (protect (read (string p ".janet")))))
    p
    nil))

(defn- bootstrap-module?
  "True when `rel` is already resident as a native module.

  The bootstrap set is exactly what `main.janet` imports before calling
  `install-module-loader!`: `util`, `core`, `sources` and the bundled assets.
  Those must stay native -- `core` carries the dispatch machinery that every
  live definition calls into, and the loader itself lives in `sources`.

  Every other module, including the rest of `kernel/` (`snapshot`, `effects`,
  `env`, `mods`, `paths`, `json`), is loaded live. Detecting it from the module
  cache rather than from a hard-coded list keeps this correct if the boot order
  changes."
  [rel]
  (not (nil? (get module/cache (string "src/" rel)))))

(defn- ontrop-loader [path &]
  (def m (get registered-modules path))

  (def cached (or (get module/cache path)
                  (get module/cache (string "src/" path ".janet"))))
  (if m
    m
    (if cached
      cached
      (do
      (def rel (string path ".janet"))
      (def src (read rel))
      (def e (make-env))
      (def native? (bootstrap-module? rel))
      (put e :current-file rel)

      (put e 'ontrop-reserve-fn! @{:value core/reserve-fn!})
      (put e 'ontrop-bind-fn! @{:value core/bind-fn!})
      (put e 'ontrop-set-fn-name! @{:value core/set-fn-name!})
      (when-let [cur-env (fiber/getenv (fiber/current))]
        (eachp [k v] cur-env
          (when (and (keyword? k) (not (has-key? e k)))
            (put e k v))))
      (put module/cache path e)
      (def lf-opts (if native? {:live false} {:ns (core/ns-for rel)}))
      (with-dyns [:current-file rel :ontrop/ns (lf-opts :ns)]
        (each form (parse-all src)
          (def f (compile (core/live-form form lf-opts) e))
          (unless (function? f)
            (error (string "compile error in " rel ": "
                           (if (and (table? f) (f :error)) (f :error) f))))
          (def fib (fiber/new f :pi))
          (fiber/setenv fib e)
          (def res (resume fib))
          (when (= :error (fiber/status fib)) (error res))))
      e))))

(defn install-module-loader!
  "Register the :ontrop loader in Janet's native module/loaders + module/paths.

  The resolver is prepended, not appended: Janet walks `module/paths` in order
  and the built-in `.:all:.janet -> source` entry would otherwise win for every
  relative import, so module sources would be compiled by the plain source
  loader and never get their top-level `defn`s rewritten into live ones.

  Also publishes the three expansion helpers in `root-env` so a rewritten
  `(defn ...)` resolves regardless of whether the module imports `core`."
  []
  (unless (get module/loaders :ontrop)
    (put module/loaders :ontrop ontrop-loader)
    (array/insert module/paths 0 [(fn [p] (resolve-ontrop-path p)) :ontrop])
    nil)
  true)
