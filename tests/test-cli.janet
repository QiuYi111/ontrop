(import ./harness :as t)
(import ../src/jagent/util :as u)
(import ../src/jagent/session :as session)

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
    (t/ok (string/find "jagent 0.1.0" (v :out)))
    (def h (run-cli @["--help"]))
    (t/eq 0 (h :code))
    (t/ok (string/find "usage: jagent" (h :out)))
    (t/ok (string/find "subcommands" (h :out)))))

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
    (def ws (string "/tmp/jagent-cli-" (os/time)))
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
    (def input "/help\n/tools\n/quit\n")
    (def r (run-cli @["--provider" "mock" "--no-color"
                      "--script" "examples/mock-hello.janet"] input))
    (t/eq 0 (r :code))
    (t/ok (string/find "commands:" (r :out)))
    (t/ok (string/find "read" (r :out)))
    (t/ok (string/find "bye" (r :out)))))

(t/test "sandbox-exec evaluates a file"
  (fn []
    (def path (string "/tmp/jagent-cli-sandbox-" (os/time) ".janet"))
    (u/write-file path "(+ 20 22)")
    (def r (run-cli @["sandbox-exec" path]))
    (t/eq 0 (r :code))
    (t/ok (string/find "\"ok\":true" (r :out)))
    (t/ok (string/find "\"value\":\"42\"" (r :out)))))

(t/test "tree subcommand renders a session"
  (fn []
    (def path (string "/tmp/jagent-cli-tree-" (os/time) ".janetl"))
    (def sess (session/make-session {:file path}))
    (session/append! sess :user {:content "hello tree"})
    (session/append! sess :assistant {:content "hi"})
    (def r (run-cli @["tree" path]))
    (t/eq 0 (r :code))
    (t/ok (string/find "hello tree" (r :out)))
    (t/ok (string/find "tokens in/out:" (r :out)))))

(t/run "cli")
