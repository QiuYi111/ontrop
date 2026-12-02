# evolve-picker.janet -- live advice! on picker/render-lines.

(import ../src/main :as app)
(import ../src/kernel/core :as core)
(import ../src/mods/repl/picker :as picker)

(def sess-dir (string "/tmp/ontrop-demo-picker-sess-" (os/time)))
(setdyn :ontrop/session-dir sess-dir)

(def ctx (app/make-runtime {:profile :repl :overrides @{:provider :mock} :safe true}))
(def pk (picker/make-picker @[{:label "alpha" :summary "first"} {:label "beta" :summary "second"}]
                            (fn [_] nil) "Pick"))

(core/scope :demo/picker
  (core/advice! 'picker/render-lines
                (fn [orig c p w]
                  (array/concat @["[CUSTOM HEADER]"] (orig c p w)))))

(print "with advice! -> " (first (picker/render-lines ctx pk 60)))
(core/dispose! :demo/picker)
(print "after dispose! -> " (first (picker/render-lines ctx pk 60)))
(protect (os/execute ["/bin/rm" "-rf" sess-dir] :p))
