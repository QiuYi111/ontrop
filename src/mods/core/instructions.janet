# mods/core/instructions.janet -- layered AGENTS.md / CLAUDE.md discovery & @include expansion.

(import ../../kernel/util :as u)
(import ../../kernel/paths :as paths)
(import ../../kernel/core :as core)

(setdyn :ontrop/ns "instructions")

(def max-depth 3)
(def per-file-cap 16000)
(def total-cap 32000)

(defn- parent-dir [p]
  (def trimmed (if (and (> (length p) 1) (string/has-suffix? "/" p))
                 (string/slice p 0 (dec (length p)))
                 p))
  (var idx nil)
  (for i 0 (length trimmed)
    (when (= (in trimmed i) 0x2f) (set idx i)))
  (cond
    (nil? idx) "."
    (= idx 0) "/"
    (string/slice trimmed 0 idx)))

(defn- dir-chain [cwd]
  (def chain @[])
  (var cur cwd)
  (var root-idx nil)
  (var steps 0)
  (while (and cur (not (empty? cur)) (< steps 64))
    (array/push chain cur)
    (when (os/stat (string cur "/.git") :mode)
      (set root-idx (dec (length chain)))
      (break))
    (def p (parent-dir cur))
    (when (or (= p cur) (= p ".")) (break))
    (set cur p)
    (++ steps))
  (if root-idx
    (reverse (slice chain 0 (inc root-idx)))
    @[cwd]))

(defn- resolve-include [base-dir raw]
  (def expanded (u/expand-home raw))
  (if (string/has-prefix? "/" expanded)
    expanded
    (string base-dir "/" expanded)))

(defn- expand-file [path seen depth]
  (when (> depth max-depth) (break nil))
  (when (get seen path) (break nil))
  (when (not= :file (os/stat path :mode)) (break nil))
  (def txt (u/read-file path))
  (when (or (nil? txt) (empty? (string/trim txt))) (break nil))
  (put seen path true)
  (def base (parent-dir path))
  (def out @[])
  (each line (u/lines txt)
    (def t (string/trim line))
    (if (and (string/has-prefix? "@" t)
             (> (length t) 1)
             (nil? (string/find " " t))
             (nil? (string/find "\t" t)))
      (do
        (def target (resolve-include base (string/slice t 1)))
        (if-let [inc-txt (expand-file target seen (inc depth))]
          (array/push out (string "<!-- @include " target " -->\n" inc-txt))
          (array/push out line)))
      (array/push out line)))
  (u/truncate (string/join out "\n") per-file-cap (string path " truncated")))

(core/defun discover
  "Ordered list of candidate instruction files (lowest -> highest priority)."
  [ctx]
  (def out @[])
  (def seen @{})
  (defn add! [p scope]
    (when (and p (not (empty? p)))
      (def ap (u/expand-home p))
      (when (and (not (get seen ap)) (= :file (os/stat ap :mode)))
        (put seen ap true)
        (array/push out {:path ap :scope scope}))))

  (unless (dyn :ontrop/no-user-instructions)
    (add! (string (u/home) "/.agents/AGENTS.md") :user-agents)
    (add! (or (dyn :ontrop/instructions-file) (paths/instructions-file)) :user-ontrop))

  (each d (dir-chain (os/cwd))
    (def agents (string d "/AGENTS.md"))
    (def claude (string d "/CLAUDE.md"))
    (if (= :file (os/stat agents :mode))
      (add! agents :project)
      (add! claude :project)))

  (each p (or (u/get-in ctx [:config :instruction-files]) @[])
    (add! p :config))
  out)

(defn sources [ctx] (discover ctx))

(core/defun select
  "Filter or reorder discovered instruction candidates (advice-able)."
  [ctx candidates]
  (if-let [allowed (u/get-in ctx [:config :instruction-scopes])]
    (filter (fn [c] (some |(= $ (c :scope)) allowed)) candidates)
    candidates))

(core/defun load-instructions [ctx]
  (def items @[])
  (def seen @{})
  (def cap (or (u/get-in ctx [:config :instructions-budget]) total-cap))
  (var total 0)
  (each s (select ctx (discover ctx))
    (when (< total cap)
      (when-let [body (expand-file (s :path) seen 0)]
        (def rem (- cap total))
        (def clipped (if (> (length body) rem)
                       (u/truncate body rem "instructions budget reached")
                       body))
        (+= total (length clipped))
        (array/push items (merge s {:content clipped :chars (length clipped)})))))
  items)

(core/defun render [ctx]
  (def items (load-instructions ctx))
  (when (not (empty? items))
    (def blocks
      (map |(string "## " ($ :path) "\n" ($ :content)) items))
    (string "Project instructions\n\n" (string/join blocks "\n\n"))))

(defn init! [ctx]
  (core/reg/add! ctx :prompt/sections
                 {:name :instructions
                  :order 25
                  :layer :static
                  :fn (fn [c] (render c))}
                 :instructions)
  (core/reg/add! ctx :commands
                 {:name "rules"
                  :group "context"
                  :summary "列出已加载的 AGENTS.md 规则文件"
                  :run (fn [c _args]
                         (def items (load-instructions c))
                         (if (empty? items)
                           "no instruction files loaded"
                           (string/join
                            (map |(string "  [" ($ :scope) "] " ($ :path) " (" ($ :chars) " chars)")
                                 items)
                            "\n")))}
                 "rules")
  nil)
