
(import ./harness :as t)
(import ../src/main :as app)
(import ../src/kernel/core :as core)
(import ../src/kernel/util :as u)
(import ../src/mods/core/context :as context)
(import ../src/mods/core/skills :as skills)
(import ../src/mods/core/session :as session)

(defn- run-bin [cmd &opt stdin-text]
  (def p (os/spawn ["/bin/sh" "-c" cmd] :p {:in :pipe :out :pipe :err :out}))
  (when stdin-text (ev/write (p :in) stdin-text))
  (ev/close (p :in))
  (def out @"")
  (while true
    (def chunk (ev/read (p :out) 65536))
    (if (nil? chunk) (break) (buffer/push-string out chunk)))
  (def code (os/proc-wait p))
  {:code code :out (string out)})

(t/test "AGENTS.md hierarchy, @include expansion, cycle guard, minimal prompt, & clean dispose!"
  (fn []
    (def tmp (string "/tmp/ontrop-inst-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (def repo (string tmp "/repo"))
    (def sub (string repo "/packages/app"))
    (def sess-dir (string tmp "/sessions"))
    (u/ensure-dir (string repo "/.git"))
    (u/ensure-dir sub)
    (u/ensure-dir (string repo "/docs"))
    (u/ensure-dir sess-dir)

    (u/write-file (string tmp "/global-agents.md") "GLOBAL_RULE_MARKER\n")
    (u/write-file (string repo "/docs/a.md") "DOC_A_MARKER\n@b.md\n")
    (u/write-file (string repo "/docs/b.md") "DOC_B_MARKER\n@a.md\n")
    (u/write-file (string repo "/AGENTS.md") "ROOT_RULE_MARKER\n@docs/a.md\n@missing/does-not-exist.md\n")
    (u/write-file (string sub "/AGENTS.md") "SUBDIR_RULE_MARKER\n")

    (setdyn :ontrop/no-user-instructions true)
    (setdyn :ontrop/session-dir sess-dir)
    (def old-cwd (os/cwd))
    (os/cd sub)
    (def res
      (protect
       (do
         (def ctx (app/make-runtime {:profile :headless
                                     :overrides @{:provider :mock
                                                  :instruction-files @[(string tmp "/global-agents.md")]}
                                     :safe true}))
         (def sys (context/system-prompt ctx))
         (t/ok (string/find "ROOT_RULE_MARKER" sys))
         (t/ok (string/find "SUBDIR_RULE_MARKER" sys))
         (t/ok (string/find "GLOBAL_RULE_MARKER" sys))
         (t/ok (string/find "DOC_A_MARKER" sys))
         (t/ok (string/find "DOC_B_MARKER" sys))
         (t/ok (string/find "@missing/does-not-exist.md" sys))
         (t/ok (< (string/find "ROOT_RULE_MARKER" sys)
                  (string/find "SUBDIR_RULE_MARKER" sys)))

         (t/not-ok (string/find "Janet notes" sys))
         (t/not-ok (string/find "Workflow" sys))

         (core/dispose! :core/instructions)
         (def sys2 (context/system-prompt ctx))
         (t/not-ok (string/find "ROOT_RULE_MARKER" sys2)))))
    (os/cd old-cwd)
    (setdyn :ontrop/no-user-instructions nil)
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))
    (unless (res 0) (error (res 1)))))

(t/test "Skill discovery precedence & progressive disclosure (index only in system prompt)"
  (fn []
    (def tmp (string "/tmp/ontrop-skill-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (def repo (string tmp "/repo"))
    (def sess-dir (string tmp "/sessions"))
    (u/ensure-dir (string repo "/.git"))
    (u/ensure-dir (string repo "/.agents/skills/demo-skill"))
    (u/ensure-dir (string repo "/.ontrop/skills/demo-skill"))
    (u/ensure-dir sess-dir)

    (u/write-file (string repo "/.agents/skills/demo-skill/SKILL.md")
                  "---\nname: demo-skill\ndescription: low priority agents skill\n---\nSECRET_AGENTS_BODY\n")
    (u/write-file (string repo "/.ontrop/skills/demo-skill/SKILL.md")
                  "---\nname: demo-skill\ndescription: high priority ontrop skill\n---\nSECRET_ONTROP_BODY\n")

    (setdyn :ontrop/no-user-skills true)
    (setdyn :ontrop/session-dir sess-dir)
    (def old-cwd (os/cwd))
    (setdyn :ontrop/source-dir (string old-cwd "/src"))
    (os/cd repo)
    (def res
      (protect
       (do
         (def ctx (app/make-runtime {:profile :headless :overrides @{:provider :mock} :safe true}))
         (def found (skills/find-skill ctx "demo-skill"))
         (t/ok found)
         (t/eq "high priority ontrop skill" (found :description))
         (t/ok (skills/find-skill ctx "ontrop-evolve"))

         (def sys (context/system-prompt ctx))
         (t/ok (string/find "demo-skill" sys))
         (t/ok (string/find "high priority ontrop skill" sys))
         (t/ok (string/find "Live Self-Evolution" sys))
         (t/not-ok (string/find "SECRET_ONTROP_BODY" sys))
         (t/not-ok (string/find "SECRET_AGENTS_BODY" sys)))))
    (os/cd old-cwd)
    (setdyn :ontrop/source-dir nil)
    (setdyn :ontrop/no-user-skills nil)
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))
    (unless (res 0) (error (res 1)))))

(t/test "Hybrid skill (SKILL.md + plain Janet mod.janet + scripts/) loads into scope and cleans up"
  (fn []
    (def tmp (string "/tmp/ontrop-hybrid-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (def repo (string tmp "/repo"))
    (def sdir (string repo "/.ontrop/skills/greeter"))
    (def sess-dir (string tmp "/sessions"))
    (u/ensure-dir (string repo "/.git"))
    (u/ensure-dir (string sdir "/scripts"))
    (u/ensure-dir sess-dir)

    (u/write-file (string sdir "/scripts/helper.sh") "#!/bin/sh\necho hi\n")
    (u/write-file (string sdir "/SKILL.md")
                  "---\nname: greeter\ndescription: Hybrid greeting skill\n---\nUse `skill_greet` tool.\n")
    (u/write-file (string sdir "/mod.janet")
                  "(add-tool! ctx {:name \"skill_greet\" :description \"greet\" :parameters {:type \"object\" :properties @{}} :fn (fn [a _] (string \"hello:\" (or (a :who) \"world\")))})")

    (setdyn :ontrop/no-user-skills true)
    (setdyn :ontrop/session-dir sess-dir)
    (def old-cwd (os/cwd))
    (setdyn :ontrop/source-dir (string old-cwd "/src"))
    (os/cd repo)
    (def res
      (protect
       (do
         (def ctx (app/make-runtime {:profile :headless :overrides @{:provider :mock} :safe true}))
         (def skill-tool (core/reg/get ctx :tools "skill"))
         (t/ok skill-tool)
         (t/eq nil (core/reg/get ctx :tools "skill_greet"))

         (def out ((skill-tool :fn) {:name "greeter"} ctx))
         (t/ok (string/find "Hybrid mod loaded in scope :skill/greeter" out))
         (t/ok (string/find "helper.sh" out))
         (t/ok (string/find "Use `skill_greet` tool." out))
         (t/ok (core/reg/get ctx :tools "skill_greet"))

         (def eval-tool (core/reg/get ctx :tools "eval"))
         (def ev-out ((eval-tool :fn) {:code "(skill_greet {:who \"ontrop\"})"} ctx))
         (t/ok (string/find "hello:ontrop" ev-out))

         ((skill-tool :fn) {:action "unload" :name "greeter"} ctx)
         (t/eq nil (core/reg/get ctx :tools "skill_greet"))

         ((skill-tool :fn) {:name "greeter"} ctx)
         (t/ok (core/reg/get ctx :tools "skill_greet"))
         (core/dispose! :core/skills)
         (t/eq nil (core/reg/get ctx :tools "skill_greet")))))
    (os/cd old-cwd)
    (setdyn :ontrop/source-dir nil)
    (setdyn :ontrop/no-user-skills nil)
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))
    (unless (res 0) (error (res 1)))))

(t/test "evolve tool iterates a standalone user mod and never forks built-ins"
  (fn []
    (def tmp (string "/tmp/ontrop-evolve-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (def mods-dir (string tmp "/mods"))
    (def sess-dir (string tmp "/sessions"))
    (u/ensure-dir mods-dir)
    (u/ensure-dir sess-dir)
    (setdyn :ontrop/mods-dir mods-dir)
    (setdyn :ontrop/session-dir sess-dir)

    (def ctx (app/make-runtime {:profile :repl :overrides @{:provider :mock} :safe true}))
    (def ev-tool (core/reg/get ctx :tools "evolve"))

    # `:target` is gone from the schema and treated as an unknown argument.
    (t/eq nil (u/get-in ev-tool [:parameters :properties :target]))
    (t/eq nil (find |(= "target" (string $))
                    (keys (u/get-in ev-tool [:parameters :properties]))))

    # A stale :target must fail loudly, not fall back to creating a new mod.
    (def target-res
      (protect ((ev-tool :fn) {:target "mods/repl/prompt-line.janet"
                               :old "a" :new "b"}
                ctx)))
    (t/eq false (target-res 0) "evolve with :target must raise")
    (t/ok (string/find "no longer accepts :target" (string (target-res 1)))
          (string (target-res 1)))
    (t/eq 0 (length (filter |(string/has-prefix? "patch-" $)
                             (os/dir mods-dir))))

    (def bad-out
      ((ev-tool :fn) {:name "greeter"
                      :source "(defn greet [who] (string \"hi \" who))"
                      :test "false"}
       ctx))
    (t/ok (string/find "\"ok\":false" bad-out))
    (t/eq nil (os/stat (string mods-dir "/greeter.janet") :mode))

    (def good-out
      ((ev-tool :fn) {:name "greeter"
                      :source "(defn greet [who] (string \"hi \" who))"
                      :test "(= \"hi bob\" (greet \"bob\"))"}
       ctx))
    (t/ok (string/find "\"ok\":true" good-out))
    (t/ok (= :file (os/stat (string mods-dir "/greeter.janet") :mode)))

    # In-place patch of that user mod still works without :target.
    (def patch-out
      ((ev-tool :fn) {:name "greeter"
                      :old "(string \"hi \" who)"
                      :new "(string \"yo \" who)"
                      :test "(= \"yo bob\" (greet \"bob\"))"}
       ctx))
    (t/ok (string/find "\"ok\":true" patch-out))
    (t/ok (string/find "yo " (u/read-file (string mods-dir "/greeter.janet"))))

    (core/dispose! :mod/greeter)
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/test "standalone binary in isolated /tmp lists and activates embedded ontrop-evolve skill"
  (fn []
    (def tmp (string "/tmp/ontrop-skill-bin-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (u/ensure-dir (string tmp "/mods"))
    (u/ensure-dir (string tmp "/sessions"))
    (os/execute ["/bin/cp" "build/ontrop" (string tmp "/ontrop")] :p)

    (def r (run-bin (string "cd " (u/sh-quote tmp)
                            " && env -i HOME=" (u/sh-quote tmp)
                            " PATH=/usr/bin:/bin"
                            " ONTROP_SESSION_DIR=" (u/sh-quote (string tmp "/sessions"))
                            " ONTROP_MODS_DIR=" (u/sh-quote (string tmp "/mods"))
                            " ./ontrop --provider mock --no-color --no-setup")
                    "/skills\n/skill ontrop-evolve\n/quit\n"))
    (t/eq 0 (r :code))
    (t/ok (string/find "ontrop-evolve (builtin)" (r :out)))
    (t/ok (string/find "Live Self-Evolution" (r :out)))
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/test "Option C: cache-aware static/dynamic layout, keyword skill recommendation, advice! on skills/select & instructions/select, skill search, & source pagination"
  (fn []
    (def tmp (string "/tmp/ontrop-optc-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (def repo (string tmp "/repo"))
    (def sroot (string tmp "/ext-skills"))
    (def sess-dir (string tmp "/sessions"))
    (u/ensure-dir (string repo "/.git"))
    (u/ensure-dir sess-dir)
    (u/write-file (string repo "/AGENTS.md") "REPO_LOCAL_RULE\n")
    (u/write-file (string tmp "/global.md") "GLOBAL_EXTRA_RULE\n")

    (for i 0 14
      (def d (string sroot "/skill-" i))
      (u/ensure-dir d)
      (u/write-file (string d "/SKILL.md")
                    (string "---\nname: skill-" i "\ndescription: generic helper " i "\n---\nbody\n")))
    (u/ensure-dir (string sroot "/k8s-deploy"))
    (u/write-file (string sroot "/k8s-deploy/SKILL.md")
                  "---\nname: k8s-deploy\ndescription: Deploy and debug kubernetes pods and helm charts\n---\nK8S_BODY\n")

    (setdyn :ontrop/no-user-instructions true)
    (setdyn :ontrop/no-user-skills true)
    (setdyn :ontrop/session-dir sess-dir)
    (def old-cwd (os/cwd))
    (setdyn :ontrop/source-dir (string old-cwd "/src"))
    (os/cd repo)
    (def res
      (protect
       (do
         (def ctx (app/make-runtime {:profile :headless
                                     :overrides @{:provider :mock
                                                  :skill-dirs @[sroot]
                                                  :instruction-files @[(string tmp "/global.md")]}
                                     :safe true}))

         (def comp1 (context/compile-sections ctx))
         (def sys1 (comp1 :text))
         (t/ok (string/find ":live/eval" (comp1 :static-text)))
         (t/ok (string/find "add-command!" (comp1 :static-text)))
         (t/ok (string/find "scope" (comp1 :static-text)))
         (t/not-ok (string/find "K8S_BODY" sys1))
         (t/ok (< (string/find "add-command!" sys1) (string/find "REPO_LOCAL_RULE" sys1)))
         (t/ok (< (string/find "REPO_LOCAL_RULE" sys1) (string/find "Environment" sys1)))
         (def date-line (some |(when (string/has-prefix? "- date: " $) $) (u/lines sys1)))
         (t/ok date-line)
         (t/not-ok (string/find "T" date-line))
         (t/ok (string/find "more installed (15 total)" sys1))

         (session/append! (ctx :session) :user {:content "please deploy kubernetes pods"})
         (def comp2 (context/compile-sections ctx))
         (t/eq (comp1 :static-text) (comp2 :static-text))
         (t/ok (string/find "k8s-deploy" (comp2 :dynamic-text)))
         (t/not-ok (string/find "skill-13" (comp2 :dynamic-text)))

         (def skill-tool ((core/reg/get ctx :tools "skill") :fn))
         (def sres (skill-tool {:action "search" :query "kubernetes"} ctx))
         (t/ok (string/find "k8s-deploy" sres))

         (core/scope :mod/pin-skill
           (core/advice! 'skills/select
                         (fn [_orig _c items &opt _opts]
                           (def hit (filter |(= "skill-7" ($ :name)) items))
                           {:shown hit :total (length items) :omitted (dec (length items))})))
         (t/ok (string/find "skill-7" (context/system-prompt ctx)))
         (core/dispose! :mod/pin-skill)
         (t/not-ok (string/find "skill-7" (context/system-prompt ctx)))

         (t/ok (string/find "GLOBAL_EXTRA_RULE" (context/system-prompt ctx)))
         (core/scope :mod/no-global-inst
           (core/advice! 'instructions/select
                         (fn [orig c cands]
                           (filter |(not= :config ($ :scope)) (orig c cands)))))
         (t/not-ok (string/find "GLOBAL_EXTRA_RULE" (context/system-prompt ctx)))
         (t/ok (string/find "REPO_LOCAL_RULE" (context/system-prompt ctx)))
         (core/dispose! :mod/no-global-inst)
         (t/ok (string/find "GLOBAL_EXTRA_RULE" (context/system-prompt ctx)))

         (def src-tool ((core/reg/get ctx :tools "source") :fn))
         (def slice-out (src-tool {:path "mods/core/tools.janet" :offset 1 :limit 5} ctx))
         (t/ok (string/find "lines 1-5 of" slice-out))
         (t/ok (< (length slice-out) 600))
         (def bun-repl (src-tool {:bundle "repl"} ctx))
         (t/ok (string/find ";; === mods/repl/commands.janet ===" bun-repl))
         (t/ok (string/find ";; === mods/repl/live.janet ===" bun-repl))
         (def many-out (src-tool {:paths @["kernel/core.janet" "kernel/effects.janet"]} ctx))
         (t/ok (string/find ";; === kernel/core.janet ===" many-out))
         (t/ok (string/find ";; === kernel/effects.janet ===" many-out))
         (put (ctx :config) :prompt-source-bundles @["kernel"])
         (t/ok (string/find "Embedded ontrop source bundles" ((context/compile-sections ctx) :static-text)))
         (put (ctx :config) :prompt-source-bundles nil))))
    (os/cd old-cwd)
    (setdyn :ontrop/source-dir nil)
    (setdyn :ontrop/no-user-skills nil)
    (setdyn :ontrop/no-user-instructions nil)
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))
    (unless (res 0) (error (res 1)))))

(t/test "overriding a built-in skill on disk preserves :builtin inlined prompt status"
  (fn []
    (def tmp (string "/tmp/ontrop-builtin-override-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (def repo (string tmp "/repo"))
    (def sess-dir (string tmp "/sessions"))
    (u/ensure-dir (string repo "/.git"))
    (u/ensure-dir (string repo "/.ontrop/skills/ontrop-evolve"))
    (u/ensure-dir sess-dir)

    (u/write-file (string repo "/.ontrop/skills/ontrop-evolve/SKILL.md")
                  "---\nname: ontrop-evolve\ndescription: Custom live evolve guide\n---\nCUSTOM_BUILTIN_OVERRIDE_MARKER\n")

    (setdyn :ontrop/no-user-skills true)
    (setdyn :ontrop/no-user-instructions true)
    (setdyn :ontrop/session-dir sess-dir)
    (def old-cwd (os/cwd))
    (setdyn :ontrop/source-dir (string old-cwd "/src"))
    (os/cd repo)
    (def res
      (protect
       (do
         (def ctx (app/make-runtime {:profile :headless :overrides @{:provider :mock} :safe true}))
         (def found (skills/find-skill ctx "ontrop-evolve"))
         (t/ok found)
         (t/eq :project-ontrop (found :scope))
         (t/ok (found :builtin))
         (def sys (context/system-prompt ctx))
         (t/ok (string/find "CUSTOM_BUILTIN_OVERRIDE_MARKER" sys))
         (t/not-ok (string/find "- ontrop-evolve:" (or (skills/render-external ctx) ""))))))
    (os/cd old-cwd)
    (setdyn :ontrop/source-dir nil)
    (setdyn :ontrop/no-user-skills nil)
    (setdyn :ontrop/no-user-instructions nil)
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))
    (unless (res 0) (error (res 1)))))

(t/run "e2e-instructions-skills")
