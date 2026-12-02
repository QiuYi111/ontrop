# Janet project metadata for ontrop.
(declare-project
  :name "ontrop"
  :description "Emacs for AI Agents: sub-1 MB live Janet Lisp image with scope/dispose! and Fiber time-travel."
  :version "0.6.1"
  :license "MIT")

(task "assets" "Pack src/ into src/kernel/embedded_assets.janet"
  (shell "python3 tools/embed.py"))

(task "build" "Build single-file ontrop binary"
  (shell "sh tools/build.sh"))

(task "test" "Run the E2E test suite"
  (shell ".build/janet-1.43.1/build/janet tests/run.janet"))

(task "demo" "Run offline demos"
  (shell ".build/janet-1.43.1/build/janet examples/effects-demo.janet")
  (shell ".build/janet-1.43.1/build/janet examples/time-travel.janet")
  (shell ".build/janet-1.43.1/build/janet examples/world-time-travel.janet")
  (shell ".build/janet-1.43.1/build/janet examples/self-evolve.janet"))
