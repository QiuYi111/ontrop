# mods/core/skills.janet -- Agent Skills (SKILL.md + optional hybrid mod.janet/plugin.janet).
#
# Progressive disclosure: system prompt injects only skill names + descriptions;
# full SKILL.md bodies, companion file paths, and optional mod.janet are loaded
# on demand into `(core/scope :skill/<name> ...)` and cleaned up on unload.

(import ../../kernel/util :as u)
(import ../../kernel/paths :as paths)
(import ../../kernel/core :as core)
(import ../../kernel/sources :as sources)
(import ../../kernel/env :as env)

(setdyn :ontrop/ns "skills")

(defn- strip-quotes [s]
  (def t (string/trim s))
  (if (and (>= (length t) 2)
           (or (and (string/has-prefix? "\"" t) (string/has-suffix? "\"" t))
               (and (string/has-prefix? "'" t) (string/has-suffix? "'" t))))
    (string/slice t 1 (dec (length t)))
    t))

(defn parse-skill-md
  "Parse optional leading YAML frontmatter (`---` ... `---`) and markdown body."
  [text]
  (def lines (u/lines (or text "")))
  (if (and (> (length lines) 2) (= "---" (string/trim (lines 0))))
    (do
      (var end-idx nil)
      (for i 1 (length lines)
        (when (= "---" (string/trim (lines i)))
          (set end-idx i)
          (break)))
      (if (nil? end-idx)
        {:meta @{} :body (string text)}
        (do
          (def meta @{})
          (var last-key nil)
          (for i 1 end-idx
            (def raw (lines i))
            (def trimmed (string/trim raw))
            (cond
              (or (empty? trimmed) (string/has-prefix? "#" trimmed))
              nil

              (and last-key (or (string/has-prefix? "  " raw) (string/has-prefix? "\t" raw)))
              (do
                (def prev (or (get meta last-key) ""))
                (put meta last-key (if (empty? prev) trimmed (string prev " " trimmed))))

              (when-let [colon (string/find ":" trimmed)]
                (def k (string/trim (string/slice trimmed 0 colon)))
                (def v (strip-quotes (string/slice trimmed (inc colon))))
                (put meta k (if (or (= v "|") (= v ">")) "" v))
                (set last-key k))))
          {:meta meta
           :body (string/trim (string/join (slice lines (inc end-idx)) "\n"))})))
    {:meta @{} :body (string text)}))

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

(defn- put-skill!
  "Store skill entry while preserving :builtin status across overrides."
  [by-name entry]
  (def prev (get by-name (entry :name)))
  (when (and prev (prev :builtin) (nil? (entry :builtin)))
    (put entry :builtin true))
  (put by-name (entry :name) entry))

(defn- scan-fs-dir [root scope by-name]
  (def ar (u/expand-home root))
  (when (= :directory (os/stat ar :mode))
    (each entry (sort (os/dir ar))
      (def sdir (string ar "/" entry))
      (def smd (string sdir "/SKILL.md"))
      (when (and (= :directory (os/stat sdir :mode))
                 (= :file (os/stat smd :mode)))
        (when-let [txt (u/read-file smd)]
          (def parsed (parse-skill-md txt))
          (def meta (parsed :meta))
          (def name (or (let [n (meta "name")] (when (and n (not (empty? n))) n)) entry))
          (def desc (or (meta "description") ""))
          (def pspec (or (meta "mod") (meta "plugin")))
          (def mod-path
            (cond
              (and pspec (not (empty? pspec)))
              (let [ep (u/expand-home pspec)]
                (let [rp (if (string/has-prefix? "/" ep) ep (string sdir "/" ep))]
                  (when (= :file (os/stat rp :mode)) rp)))
              (= :file (os/stat (string sdir "/mod.janet") :mode)) (string sdir "/mod.janet")
              (= :file (os/stat (string sdir "/plugin.janet") :mode)) (string sdir "/plugin.janet")
              nil))
          (put-skill! by-name
                      @{:name name
                        :description desc
                        :scope scope
                        :source :fs
                        :path smd
                        :dir sdir
                        :mod-path mod-path}))))))

(defn- scan-embedded [by-name]
  (def r (protect (sources/list-assets "skills/")))
  (when (r 0)
    (each rel (r 1)
      (when (string/has-suffix? "/SKILL.md" rel)
        (def parts (string/split "/" rel))
        (def dir-name (if (>= (length parts) 2) (parts 1) "skill"))
        (def txt (sources/read rel))
        (def parsed (parse-skill-md txt))
        (def meta (parsed :meta))
        (def name (or (let [n (meta "name")] (when (and n (not (empty? n))) n)) dir-name))
        (put-skill! by-name
                    @{:name name
                      :description (or (meta "description") "")
                      :scope :builtin
                      :builtin true
                      :source :embedded
                      :asset-path rel
                      :path (string "src/" rel)
                      :dir nil
                      :mod-path nil})))))

(core/defun discover
  "Return sorted array of discovered skills (higher-precedence sources override same name)."
  [ctx]
  (def by-name @{})
  (scan-embedded by-name)

  (unless (dyn :ontrop/no-user-skills)
    (scan-fs-dir (string (u/home) "/.agents/skills") :user-agents by-name)
    (scan-fs-dir (or (dyn :ontrop/skills-dir) (paths/skills)) :user-ontrop by-name))

  (each d (dir-chain (os/cwd))
    (scan-fs-dir (string d "/.agents/skills") :project-agents by-name)
    (scan-fs-dir (string d "/.ontrop/skills") :project-ontrop by-name))

  (each d (or (u/get-in ctx [:config :skill-dirs]) @[])
    (scan-fs-dir d :config by-name))

  (each spec (core/reg/list ctx :skills)
    (when-let [n (spec :name)]
      (def sname (string n))
      (put-skill! by-name
                  (merge @{:scope :registry :source :registry :description ""}
                         spec
                         {:name sname}))))

  (sort-by |($ :name) (values by-name)))

(defn find-skill [ctx name]
  (def target (string name))
  (some |(when (= ($ :name) target) $) (discover ctx)))

(defn- walk-companion [dir rel out]
  (when (= :directory (os/stat dir :mode))
    (each entry (sort (os/dir dir))
      (def full (string dir "/" entry))
      (def r (if (empty? rel) entry (string rel "/" entry)))
      (def mode (os/stat full :mode))
      (cond
        (= :directory mode) (walk-companion full r out)
        (= :file mode) (array/push out full))))
  out)

(defn- companion-files [sdir]
  (def out @[])
  (when sdir
    (each sub ["scripts" "references" "resources" "examples"]
      (walk-companion (string sdir "/" sub) sub out)))
  out)

(defn- mounted-map [ctx]
  (def st (or (ctx :state) @{}))
  (or (st :skills/mounted)
      (let [m @{}] (put st :skills/mounted m) m)))

(defn- skill-scope [name]
  (keyword (string "skill/" name)))

(core/defun deactivate!
  "Dispose any companion scope mounted by skill `name`."
  [ctx name]
  (def sname (string name))
  (def m (mounted-map ctx))
  (if-let [sk (get m sname)]
    (do
      (core/dispose! sk)
      (put m sname nil)
      {:unloaded true :name sname :scope sk})
    {:unloaded false :name sname}))

(defn- skill-body [s]
  (cond
    (= :embedded (s :source)) ((parse-skill-md (sources/read (s :asset-path))) :body)
    (= :fs (s :source)) ((parse-skill-md (u/read-file (s :path))) :body)
    (or (s :body) "")))

(core/defun activate!
  "Load a skill's SKILL.md body, list companion files, and load optional hybrid mod.janet."
  [ctx name]
  (def s (find-skill ctx name))
  (unless s (error (string "unknown skill: " name)))
  (def body (skill-body s))
  (def files (companion-files (s :dir)))

  (var mod-note nil)
  (def msrc
    (cond
      (s :mod-source) (s :mod-source)
      (s :mod-path) (u/read-file (s :mod-path))
      nil))
  (when msrc
    (def sk (skill-scope (s :name)))
    (core/dispose! sk)
    (def res
      (protect
       (core/scope sk
         (env/eval-source msrc {:extra {'ctx ctx}}))))
    (if (res 0)
      (do
        (put (mounted-map ctx) (s :name) sk)
        (set mod-note (string "Hybrid mod loaded in scope :" sk)))
      (set mod-note (string "Hybrid mod warning: " (res 1)))))

  (def out @[""])
  (array/push out (string "# Skill: " (s :name) " (" (s :scope) ")"))
  (when (s :path) (array/push out (string "Source: " (s :path))))
  (when (s :dir) (array/push out (string "Directory: " (s :dir))))
  (when mod-note (array/push out mod-note))
  (when (not (empty? files))
    (array/push out "Companion files:")
    (each f files (array/push out (string "- " f))))
  (array/push out "")
  (array/push out body)
  (string/join (slice out 1) "\n"))

(defn- latest-user-query [ctx]
  (def evs (or (u/get-in ctx [:session :events]) @[]))
  (var q "")
  (var i (dec (length evs)))
  (while (>= i 0)
    (def ev (evs i))
    (when (= :user (ev :type))
      (set q (string (or (ev :content) "")))
      (break))
    (-- i))
  q)

(defn- query-terms [q]
  (def terms @{})
  (def low (string/ascii-lower (or q "")))
  (def buf @"")
  (each b low
    (if (or (and (>= b 0x61) (<= b 0x7a))
            (and (>= b 0x30) (<= b 0x39))
            (= b 0x2d) (= b 0x5f))
      (buffer/push-byte buf b)
      (when (> (length buf) 0)
        (when (>= (length buf) 2) (put terms (string buf) true))
        (buffer/clear buf))))
  (when (>= (length buf) 2) (put terms (string buf) true))
  # Also extract CJK unigrams and bigrams for Chinese queries
  (def cjk @[])
  (var i 0)
  (def n (length low))
  (while (< i n)
    (def b (in low i))
    (if (and (>= b 0xe0) (< b 0xf0) (< (+ i 2) n))
      (do
        (def cp (bor (blshift (band b 0x0f) 12)
                     (blshift (band (in low (+ i 1)) 0x3f) 6)
                     (band (in low (+ i 2)) 0x3f)))
        (when (and (>= cp 0x4e00) (<= cp 0x9fff))
          (def ch (string/slice low i (+ i 3)))
          (put terms ch true)
          (array/push cjk ch))
        (+= i 3))
      (++ i)))
  (for k 0 (dec (length cjk))
    (put terms (string (cjk k) (cjk (inc k))) true))
  (keys terms))

(defn- local-scope? [sc]
  (or (= sc :project-ontrop) (= sc :project-agents)
      (= sc :user-ontrop) (= sc :registry) (= sc :config)))

(core/defun score
  "Score a skill against `query` for recommendation/search (advice-able)."
  [ctx s query]
  (def active (mounted-map ctx))
  (def name-l (string/ascii-lower (or (s :name) "")))
  (def desc-l (string/ascii-lower (or (s :description) "")))
  (var sc 0)
  (when (get active (s :name)) (+= sc 20))
  (case (s :scope)
    :project-ontrop (+= sc 2)
    :project-agents (+= sc 2)
    :registry (+= sc 2)
    :config (+= sc 2)
    :user-ontrop (+= sc 1)
    nil)
  (each t (query-terms query)
    (cond
      (= t name-l) (+= sc 10)
      (string/find t name-l) (+= sc 6)
      nil)
    (when (string/find t desc-l) (+= sc 2)))
  sc)

(core/defun select
  "Select external skills for the system prompt (advice-able)."
  [ctx items &opt opts]
  (def limit (or (and opts (opts :limit))
                 (u/get-in ctx [:config :skills-limit])
                 8))
  (def total (length items))
  (if (<= total limit)
    {:shown items :total total :omitted 0}
    (do
      (def active (mounted-map ctx))
      (def query (string/trim (or (and opts (opts :query)) (latest-user-query ctx))))
      (def scored
        (map (fn [s]
               {:skill s
                :active (not (nil? (get active (s :name))))
                :local (local-scope? (s :scope))
                :score (if (empty? query) 0 (score ctx s query))})
             items))
      (def picked @[])
      (def picked-names @{})
      (defn pick! [s]
        (unless (get picked-names (s :name))
          (put picked-names (s :name) true)
          (array/push picked s)))
      (each x scored (when (x :active) (pick! (x :skill))))
      (var matched-any false)
      (when (not (empty? query))
        (def matched
          (sort-by (fn [x] (- (x :score)))
                   (filter (fn [x]
                             (and (not (x :active))
                                  (> (x :score) (case ((x :skill) :scope)
                                                  :project-ontrop 2 :project-agents 2
                                                  :registry 2 :config 2 :user-ontrop 1 0))))
                           scored)))
        (each x matched
          (when (< (length picked) limit)
            (pick! (x :skill))
            (set matched-any true))))
      (unless matched-any
        (each x scored
          (when (and (< (length picked) limit) (x :local))
            (pick! (x :skill)))))
      {:shown picked :total total :omitted (- total (length picked))})))

(defn- format-skill-line [s active]
  (def tags
    (string (if (or (s :mod-path) (s :mod-source)) " [+mod]" "")
            (if (get active (s :name)) " [active]" "")))
  (string "- " (s :name) tags ": " (u/one-line (s :description) 160)))

(core/defun render-builtin
  "Render static built-in ontrop skills (bodies inlined into cached prefix)."
  [ctx]
  (def builtins (filter |($ :builtin) (discover ctx)))
  (when (not (empty? builtins))
    (def parts (map |(string/trim (skill-body $)) builtins))
    (string/join (filter |(not (empty? $)) parts) "\n\n")))

(core/defun render-external
  "Render dynamic recommended external skills index."
  [ctx]
  (def ext (filter |(not ($ :builtin)) (discover ctx)))
  (when (not (empty? ext))
    (def active (mounted-map ctx))
    (def sel (select ctx ext))
    (def shown (sel :shown))
    (def total (sel :total))
    (def omitted (sel :omitted))
    (if (empty? shown)
      (string "External skills: " total " installed — call `skill` with `{action: \"search\", query: \"...\"}` or `{action: \"list\"}`.")
      (do
        (def lines @["External skills (recommended; call `skill` with `{name}` to load):"])
        (each s shown (array/push lines (format-skill-line s active)))
        (when (> omitted 0)
          (array/push lines
                      (string "... and " omitted " more installed (" total
                              " total) — call `skill` with `{action: \"search\", query: \"...\"}` or `{action: \"list\"}`.")))
        (string/join lines "\n")))))

(defn- format-list [ctx &opt query]
  (def all (discover ctx))
  (def items
    (if (and query (not (empty? (string/trim query))))
      (let [q (string/ascii-lower (string/trim query))]
        (slice
         (map |($ :skill)
              (sort-by |(- ($ :sc))
                       (filter |(> ($ :sc) 0)
                               (map (fn [s]
                                      (def base (score ctx s query))
                                      (def bonus (if (or (string/find q (string/ascii-lower (s :name)))
                                                         (string/find q (string/ascii-lower (or (s :description) ""))))
                                                   1 0))
                                      {:skill s :sc (+ base bonus)})
                                    all))))
         0 15))
      all))
  (def active (mounted-map ctx))
  (if (empty? items)
    (if (and query (not (empty? query)))
      (string "no skills matching: " query)
      "no skills discovered")
    (string/join
     (map (fn [s]
            (def tag (string (if (or (s :mod-path) (s :mod-source)) " [+mod]" "")
                             (if (get active (s :name)) " [active]" "")))
            (string "  " (s :name) " (" (s :scope) ")" tag "  " (u/one-line (s :description) 80)))
          items)
     "\n")))

(defn init! [ctx]
  (put (ctx :state) :skills/mounted @{})
  (core/on-dispose!
   (fn []
     (when-let [m (u/get-in ctx [:state :skills/mounted])]
       (each sk (values m) (core/dispose! sk))
       (put (ctx :state) :skills/mounted nil))))

  (core/reg/add! ctx :prompt/sections
                 {:name :builtin-skills :order 15 :layer :static
                  :fn (fn [c] (render-builtin c))}
                 :builtin-skills)
  (core/reg/add! ctx :prompt/sections
                 {:name :external-skills :order 40 :layer :dynamic
                  :fn (fn [c] (render-external c))}
                 :external-skills)

  (core/reg/add! ctx :tools
                 {:name "skill"
                  :description "List, search, activate, or unload an Agent Skill (SKILL.md + optional companion mod)."
                  :parameters {:type "object"
                               :properties {:name {:type "string" :description "Skill name"}
                                            :query {:type "string" :description "Keyword query for action=search"}
                                            :action {:type "string" :description "activate (default) | search | list | unload"}}
                               :required @[]}
                  :fn (fn [args c]
                        (def action (or (args :action)
                                        (if (args :query) "search"
                                            (if (args :name) "activate" "list"))))
                        (case action
                          "list" (format-list c)
                          "search" (format-list c (or (args :query) (args :name) ""))
                          "unload" (do
                                     (unless (args :name) (error "skill unload requires :name"))
                                     (string/format "%j" (deactivate! c (args :name))))
                          "activate" (do
                                       (unless (args :name) (error "skill activate requires :name"))
                                       (activate! c (args :name)))
                          (error (string "unknown skill action: " action))))}
                 "skill")

  (core/reg/add! ctx :commands
                 {:name "skills" :group "context" :summary "列出或搜索已发现的 skills"
                  :usage "/skills [query]"
                  :run (fn [c args] (format-list c (string/join args " ")))}
                 "skills")

  (core/reg/add! ctx :commands
                 {:name "skill" :group "context" :summary "激活或卸载 skill"
                  :usage "/skill <name> | /skill unload <name>"
                  :run (fn [c args]
                         (cond
                           (empty? args) (format-list c)
                           (and (= "unload" (first args)) (get args 1))
                           (string/format "%j" (deactivate! c (get args 1)))
                           (activate! c (first args))))}
                 "skill")

  (core/reg/add! ctx :repl/completers
                 {:name :skills :order 15
                  :fn (fn [c before token]
                        (when (string/has-prefix? "/skill " before)
                          (def prefix (if (= token before) "" token))
                          (def hits (filter |(string/has-prefix? prefix ($ :name)) (discover c)))
                          (map (fn [s]
                                 {:label (s :name)
                                  :insert (string (s :name) " ")
                                  :summary (u/one-line (s :description) 48)})
                               (slice hits 0 (min 8 (length hits))))))}
                 :skills)
  nil)
