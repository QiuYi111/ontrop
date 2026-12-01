(import ./harness :as t)
(import ../src/ontrop/util :as u)
(import ../src/ontrop/session :as session)

(def ROOT (os/cwd))

(defn run-cli [args &opt stdin-text]
  (def p (os/spawn (array/concat @["janet" "src/main.janet"] args)
                   :p {:in :pipe :out :pipe :err :out}))
  (when (and stdin-text (p :in))
    (ev/write (p :in) stdin-text)
    (ev/close (p :in)))
  (def out @"")
  (while true
    (def chunk (ev/read (p :out) 65536))
    (if (nil? chunk) (break) (buffer/push-string out chunk)))
  (def code (os/proc-wait p))
  {:out (string out) :code code})

(t/test "version and help"
  (fn []
    (def v (run-cli @["--version"]))
    (t/eq 0 (v :code))
    (t/ok (string/find "ontrop 0.3.8" (v :out)))
    (def h (run-cli @["--help"]))
    (t/eq 0 (h :code))
    (t/ok (string/find "usage: ontrop" (h :out)))
    (t/ok (string/find "subcommands" (h :out)))))

(t/test "config reports path and key state"
  (fn []
    (def p (string "/tmp/ontrop-config-" (os/time) ".janet"))
    (def r (run-cli @["--config" p "config"]))
    (t/eq 0 (r :code))
    (t/ok (string/find "config:" (r :out)))
    (t/ok (string/find "provider: openai" (r :out)))
    (t/ok (string/find "api-key:  not set" (r :out)))))

(t/test "setup writes a 0600 config from stdin"
  (fn []
    (def p (string "/tmp/ontrop-setup-" (os/time) ".janet"))
    (def r (run-cli @["--config" p "setup"] "5\n\n\n"))
    (t/eq 0 (r :code))
    (t/ok (string/find "saved" (r :out)))
    (def cfg (string (u/read-file p)))
    (t/ok (string/find ":model \"qwen2.5-coder\"" cfg))
    (t/eq "rw-------" (os/stat p :permissions))
    (os/execute ["/bin/rm" "-f" p] :p)))

(t/test "setup supports a custom Anthropic-compatible endpoint"
  (fn []
    (def p (string "/tmp/ontrop-anth-" (os/time) ".janet"))
    (def r (run-cli @["--config" p "setup"]
                    "7\nmy-model\nhttps://anthropic.example/v1\nsk-dummy\n\n"))
    (t/eq 0 (r :code))
    (def cfg (string (u/read-file p)))
    (t/ok (string/find ":provider :anthropic" cfg))
    (t/ok (string/find ":effort :high" cfg))
    (t/ok (string/find "https://anthropic.example/v1" cfg))
    (os/execute ["/bin/rm" "-f" p] :p)))

(t/test "--resume continues the latest session"
  (fn []
    (def d (string "/tmp/ontrop-cli-resume-" (os/time)))
    (u/ensure-dir d)
    (os/setenv "ONTROP_SESSION_DIR" d)
    (def r1 (run-cli @["--provider" "mock" "--script" "examples/mock-hello.janet"
                       "--no-color"] "first-turn\n/quit\n"))
    (t/eq 0 (r1 :code))
    (def r2 (run-cli @["--resume" "--provider" "mock" "--script" "examples/mock-hello.janet"
                       "--no-color"] "/tree\n/quit\n"))
    (t/eq 0 (r2 :code))
    (t/ok (string/find "first-turn" (r2 :out)))
    (os/setenv "ONTROP_SESSION_DIR" nil)
    (os/execute ["/bin/rm" "-rf" d] :p)))

(t/test "--no-evolve hides mutation but keeps introspection"
  (fn []
    (def r (run-cli @["--no-evolve" "--provider" "mock" "--script" "examples/mock-hello.janet"
                      "--no-color"] "/plugins\n/help\n/quit\n"))
    (t/eq 0 (r :code))
    (t/not-ok (string/find "evolution  v1" (r :out)))
    (t/ok (string/find "core" (r :out)))
    (t/ok (string/find "commands" (r :out)))))

(t/test "! output is appended to the shared session"
  (fn []
    (def d (string "/tmp/ontrop-shell-" (os/time)))
    (u/ensure-dir d)
    (os/setenv "ONTROP_SESSION_DIR" d)
    (def r (run-cli @["--provider" "mock" "--script" "examples/mock-hello.janet"
                      "--no-color"] "!echo shared-marker\n/quit\n"))
    (t/eq 0 (r :code))
    (def f (first (filter |(string/has-suffix? ".janetl" $) (os/dir d))))
    (def text (string (u/read-file (string d "/" f))))
    (t/ok (string/find "shared-marker" text))
    (t/ok (string/find "[shell]" text))
    (os/setenv "ONTROP_SESSION_DIR" nil)
    (os/execute ["/bin/rm" "-rf" d] :p)))

(t/test "XDG_CONFIG_HOME / XDG_DATA_HOME are respected"
  (fn []
    (def root (string "/tmp/ontrop-xdg-" (os/time)))
    (os/setenv "XDG_CONFIG_HOME" (string root "/config"))
    (os/setenv "XDG_DATA_HOME" (string root "/data"))
    (def r (run-cli @["config"]))
    (t/eq 0 (r :code))
    (t/ok (string/find (string root "/config/ontrop/config.janet") (r :out)))
    (os/setenv "XDG_CONFIG_HOME" nil)
    (os/setenv "XDG_DATA_HOME" nil)
    (os/execute ["/bin/rm" "-rf" root] :p)))

(t/test "unknown flag exits 2"
  (fn []
    (def r (run-cli @["--nope"]))
    (t/eq 2 (r :code))
    (t/ok (string/find "unknown option" (r :out)))))

(t/test "print mode streams a mock response"
  (fn []
    (def r (run-cli @["--provider" "mock" "--no-color"
                      "--script" "examples/mock-hello.janet"
                      "-p" "hello"]))
    (t/eq 0 (r :code))
    (t/ok (string/find "running fully offline" (r :out)))
    (t/ok (string/find "session:" (r :out)))))

(t/test "print mode runs tools against a workspace"
  (fn []
    (def ws (string "/tmp/ontrop-cli-" (os/time)))
    (u/ensure-dir ws)
    (u/write-file (string ws "/sample.txt") "alpha\nbeta\ngamma\n")
    (def r (run-cli @["--provider" "mock" "--no-color" "--cwd" ws
                      "--script" "examples/mock-tools.janet"
                      "-p" "summarize"]))
    (t/eq 0 (r :code))
    (t/ok (string/find "sample.txt has 3 lines" (r :out)))
    (t/ok (string/find "→" (r :out)) "tool call shown")))

(t/test "json mode answers ping, prompt and shutdown"
  (fn []
    (def input (string/join
                @["{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}"
                  "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"prompt\",\"params\":{\"prompt\":\"hi\"}}"
                  "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"shutdown\"}"]
                "\n"))
    (def r (run-cli @["--provider" "mock" "--script" "examples/mock-hello.janet"
                      "--json"] (string input "\n")))
    (t/eq 0 (r :code))
    (t/ok (string/find "\"pong\":true" (r :out)))
    (t/ok (string/find "\"ready\":true" (r :out)))
    (t/ok (string/find "text-delta" (r :out)))
    (t/ok (string/find "\"bye\":true" (r :out)))))

(t/test "repl accepts commands from stdin"
  (fn []
    (def input "/help\n/tools\n, (+ 20 22)\n/quit\n")
    (def r (run-cli @["--provider" "mock" "--no-color"
                      "--script" "examples/mock-hello.janet"] input))
    (t/eq 0 (r :code))
    (t/ok (string/find "执行态时间旅行" (r :out)))
    (t/ok (string/find "grep" (r :out)))
    (t/ok (string/find "=> 42" (r :out)))))

(t/test "repl renders tool calls and folded output"
  (fn []
    (def ws (string "/tmp/ontrop-cli-tools-" (os/time)))
    (u/ensure-dir ws)
    (u/write-file (string ws "/sample.txt") "alpha\nbeta\ngamma\n")
    (def r (run-cli @["--provider" "mock" "--no-color" "--cwd" ws
                      "--script" "examples/mock-tools.janet"]
                    "summarize\n/quit\n"))
    (t/eq 0 (r :code))
    (t/ok (string/find "✓ read" (r :out)))
    (t/ok (string/find "sample.txt" (r :out)))
    (t/ok (string/find "✓ bash" (r :out)))
    (t/ok (string/find "lines" (r :out)))
    (t/ok (string/find "sample.txt has 3 lines" (r :out)))
    (t/ok (string/find "steps" (r :out)))))

(t/test "sandbox-exec evaluates a file"
  (fn []
    (def path (string "/tmp/ontrop-cli-sandbox-" (os/time) ".janet"))
    (u/write-file path "(+ 20 22)")
    (def r (run-cli @["sandbox-exec" path]))
    (t/eq 0 (r :code))
    (t/ok (string/find "\"ok\":true" (r :out)))
    (t/ok (string/find "\"value\":\"42\"" (r :out)))))

(t/test "tree subcommand renders a session"
  (fn []
    (def path (string "/tmp/ontrop-cli-tree-" (os/time) ".janetl"))
    (def sess (session/make-session {:file path}))
    (session/append! sess :user {:content "hello tree"})
    (session/append! sess :assistant {:content "hi"})
    (def r (run-cli @["tree" path]))
    (t/eq 0 (r :code))
    (t/ok (string/find "hello tree" (r :out)))
    (t/ok (string/find "tokens in/out:" (r :out)))))

(t/run "cli")
