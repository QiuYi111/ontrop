# jpm project: `jpm build` produces a single self-contained `ontrop` binary
# (Janet image + modules embedded), `jpm test` runs the suite.
(declare-project
  :name "ontrop"
  :description "A minimal self-evolving agent in Janet: micro-Cordis effects, native codemode sandbox, execution-state time travel, evidence-first evolution."
  :version "0.3.2"
  :license "MIT")

(declare-executable
  :name "ontrop"
  :entry "src/main.janet"
  :cflags @["-Os"]
  :lflags @["-Wl,-dead_strip"]
  :install true)

(task "assets" "Embed web/index.html into src/ontrop/web_assets.janet"
  (shell "janet tools/embed.janet"))

(task "test" "Run the test suite"
  (shell "janet tests/run.janet"))

(task "demo" "Run the offline demos"
  (shell "janet examples/time-travel.janet")
  (shell "janet examples/self-evolve.janet"))
