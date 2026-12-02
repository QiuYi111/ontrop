# kernel/mods.janet -- human-readable live mods (~/.ontrop/mods/*.janet & init.janet).
#
# Each mod file is plain Janet executed inside `(core/scope :mod/<name> ...)`.
# Reloading disposes the previous scope atomically; --safe skips boot loading.

(import ./util :as u)
(import ./paths :as paths)
(import ./core :as core)
(import ./env :as env)
(import ./sources :as sources)

(defn mods-dir []
  (or (dyn :ontrop/mods-dir)
      (os/getenv "ONTROP_MODS_DIR")
      (paths/mods-dir)))

(defn init-file []
  (or (dyn :ontrop/init-file)
      (os/getenv "ONTROP_INIT_FILE")
      (paths/init-file)))

(defn history-dir []
  (string (mods-dir) "/.history"))

(defn- normalize-name [name]
  (def s (string name))
  (if (string/has-prefix? "mod/" s) (string/slice s 4) s))

(defn mod-path [name]
  (string (mods-dir) "/" (normalize-name name) ".janet"))

(defn scope-key [name]
  (keyword (string "mod/" (normalize-name name))))

(defn load-mod!
  "Load (or atomically reload) a mod file into its named scope."
  [ctx name &opt path current-file]
  (def mname (normalize-name name))
  (def p (or path (mod-path mname)))
  (def src (u/read-file p))
  (unless src (error (string "no such mod: " p)))
  (def sk (scope-key mname))
  (core/dispose! sk)
  (core/scope sk
    (env/eval-source src {:current-file current-file
                          :extra {'ctx ctx
                                  'mods/load! (fn [n &opt fp] (load-mod! ctx n fp))}}))
  {:name mname :scope sk :path p})

(defn unload-mod!
  "Dispose a mod's live scope without deleting its file."
  [name]
  (def sk (scope-key name))
  (core/dispose! sk)
  {:unloaded (normalize-name name) :scope sk})

(defn disable-mod!
  "Dispose a mod's live scope and rename its file to `.disabled`."
  [name]
  (def mname (normalize-name name))
  (unload-mod! mname)
  (def p (mod-path mname))
  (def dp
    (when (= :file (os/stat p :mode))
      (def target (string p ".disabled"))
      (os/rename p target)
      target))
  (if dp
    {:disabled mname :path dp}
    {:disabled mname}))

(defn- backup-mod! [mname &opt new-src]
  (def p (mod-path mname))
  (when (= :file (os/stat p :mode))
    (def existing (u/read-file p))
    (when (or (nil? new-src) (not= existing new-src))
      (def hdir (history-dir))
      (u/ensure-dir hdir)
      (def bpath (string hdir "/" mname "-" (os/time) "-" (math/floor (* 10000 (math/random))) ".janet"))
      (u/write-file bpath existing)
      bpath)))

(defn save-mod!
  "Optionally trial-run `src` (with `:test`), back up previous version, write to
  `~/.ontrop/mods/<name>.janet`, and hot-load into live scope."
  [ctx name src &opt opts]
  (def opts (or opts @{}))
  (def mname (normalize-name name))
  (when-let [test-src (opts :test)]
    (def trial-scope :trial/mod)
    (core/dispose! trial-scope)
    (def tr
      (protect
       (core/scope trial-scope
         (env/eval-source src {:current-file (opts :current-file) :extra {'ctx ctx}})
         (def passed (env/eval-source test-src {:extra {'ctx ctx}}))
         (unless passed (error "trial :test returned falsy")))))
    (core/dispose! trial-scope)
    (unless (tr 0)
      (break @{:ok false :name mname :error (string (tr 1))})))

  (def backup (backup-mod! mname src))
  (u/ensure-dir (mods-dir))
  (def p (mod-path mname))
  (u/write-file p src)
  (def lr (protect (load-mod! ctx mname p (opts :current-file))))
  (if (lr 0)
    @{:ok true :name mname :path p :backup backup :scope (scope-key mname)}
    (do
      (if backup
        (do (u/write-file p (u/read-file backup)) (protect (load-mod! ctx mname p)))
        (protect (os/rm p)))
      @{:ok false :name mname :error (string (lr 1))})))

(defn rollback-mod!
  "Restore the latest backup of `name` from `.history/` and hot-load it (or disable if none)."
  [ctx name]
  (def mname (normalize-name name))
  (def hdir (history-dir))
  (def prefix (string mname "-"))
  (def backups
    (if (= :directory (os/stat hdir :mode))
      (sort (filter |(and (string/has-prefix? prefix $) (string/has-suffix? ".janet" $))
                    (os/dir hdir)))
      @[]))
  (if (empty? backups)
    (do
      (disable-mod! mname)
      {:rolled-back mname :restored nil :disabled true})
    (do
      (def latest (string hdir "/" (last backups)))
      (def prev-src (u/read-file latest))
      (u/write-file (mod-path mname) prev-src)
      (protect (os/rm latest))
      (load-mod! ctx mname)
      {:rolled-back mname :restored latest})))

(defn list-mods []
  (def d (mods-dir))
  (def out @[])
  (when (= :directory (os/stat d :mode))
    (each entry (sort (os/dir d))
      (when (and (string/has-suffix? ".janet" entry)
                 (not (string/has-prefix? "." entry)))
        (def mname (string/slice entry 0 (- (length entry) 6)))
        (def p (string d "/" entry))
        (array/push out {:name mname
                         :path p
                         :active (not (nil? (get core/scopes (scope-key mname))))
                         :size (u/file-size p)}))))
  out)

(defn boot-load!
  "Load `~/.ontrop/init.janet` and all `~/.ontrop/mods/*.janet` unless `:safe` is truthy."
  [ctx &opt opts]
  (sources/install-module-loader!)
  (unless (and opts (opts :safe))
    (def inf (init-file))
    (when (= :file (os/stat inf :mode))
      (def r (protect
              (core/scope :user/init
                (env/eval-source (u/read-file inf) {:extra {'ctx ctx}}))))
      (unless (r 0)
        (file/write stderr (string "ontrop: init.janet failed (" (r 1) "); skipped\n"))
        (file/flush stderr)))
    (each m (list-mods)
      (def r (protect (load-mod! ctx (m :name) (m :path))))
      (unless (r 0)
        (file/write stderr (string "ontrop: mod " (m :name) " failed (" (r 1) "); skipped\n"))
        (file/flush stderr))))
  ctx)
