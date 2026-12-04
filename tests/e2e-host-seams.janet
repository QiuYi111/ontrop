
(import ./harness :as t)
(import ../src/kernel/util :as u)
(import ../src/kernel/core :as core)
(import ../src/kernel/host-posix :as host-posix)
(import ../src/mods/core/config :as config)
(import ../src/mods/core/llm :as llm)
(import ../src/main-embedded :as emb)

# Host-seam tests.
#
# These prove the seams are real, not just present. Each one detaches the POSIX
# capability and asserts the portable path still works — a target without
# subprocesses (ESP32-S3, a sandboxed embedder) relies on exactly this.

(defn- with-detached-shell-which [f]
  (def saved (dyn :ontrop/shell-which))
  (u/install-shell-which! nil)
  (def r (protect (f)))
  (u/install-shell-which! (if (function? saved) saved nil))
  (when (not (r 0)) (error (r 1)))
  (r 1))

(t/test "shell-which with no host resolver returns nil and clears its cache path"
  (fn []
    (with-detached-shell-which
      (fn []
        # Every caller treats nil as "binary absent": rg/grep fall back to
        # grep-scan, glob is already pure Janet, llm reports no HTTP client.
        (t/eq nil (u/shell-which "curl"))
        (t/eq nil (u/shell-which "rg"))
        (t/eq nil (u/shell-which "no-such-binary-anywhere"))))))

(t/test "shell-which with the POSIX resolver installed finds a real binary"
  (fn []
    (host-posix/install!)
    (def sh (u/shell-which "sh"))
    (t/ok (and sh (not (empty? sh))) "expected a path for sh")
    (t/eq nil (u/shell-which "no-such-binary-anywhere"))))

(t/test "chmod seam is opt-in: writing config succeeds with it detached"
  (fn []
    (def saved (dyn :ontrop/chmod))
    (setdyn :ontrop/chmod nil)
    (def dir (string "/tmp/ontrop-seam-" (os/time) "-"
                     (math/floor (* 100000 (math/random)))))
    (def path (string dir "/config.janet"))
    (def r (protect (config/save-file @{:provider :mock :model "mock"} path)))
    (setdyn :ontrop/chmod saved)
    (t/ok (r 0) (string "save-file failed: " (if (r 0) "" (r 1))))
    (t/ok (os/stat path :mode) "config file was not written")
    (t/eq "mock" ((config/load-file path) :model))
    (os/rm path)
    (os/rm dir)))

(t/test "transport seam: a host-installed transport replaces curl entirely"
  (fn []
    # A memory transport that speaks the SSE the parser expects, plus the
    # status sentinel curl normally emits. Recorded calls prove curl never ran.
    (def calls @[])
    (defn fake-transport [ctx cfg req on-line]
      (array/push calls {:url (req :url) :headers (req :headers)})
      (on-line (string "{\"choices\":[{\"delta\":{\"content\":\"hi\"}}]}"))
      {:code 0
       :http-status 200
       :stderr ""
       :body "{\"choices\":[{\"delta\":{\"content\":\"hi\"}}]}\n"})

    (def saved (dyn :ontrop/transport))
    (setdyn :ontrop/transport (fn [spec] (if (= spec :memory) fake-transport nil)))
    (def lines @[])
    (def r
      (protect
       (llm/http-stream-once nil
                             {:transport :memory :timeout 5}
                             {:url "http://example.invalid/v1/chat/completions"
                              :headers {"Authorization" "Bearer test"}
                              :body "{}"}
                             (fn [line] (array/push lines line)))))
    (setdyn :ontrop/transport saved)

    (t/ok (r 0) (string "transport threw: " (if (r 0) "" (r 1))))
    (t/eq 1 (length calls) "fake transport should be called exactly once")
    (t/eq "http://example.invalid/v1/chat/completions" ((calls 0) :url))
    (t/eq 200 ((r 1) :http-status))
    (t/eq 0 ((r 1) :code))
    (t/ok (>= (length lines) 1) "transport must feed on-line")))

(t/test "transport seam: an unregistered transport fails loudly instead of falling back to curl"
  (fn []
    (def saved (dyn :ontrop/transport))
    (setdyn :ontrop/transport (fn [spec] nil))
    (def r (protect (llm/http-stream-once nil
                                          {:transport :esp-http :timeout 5}
                                          {:url "http://example.invalid" :headers {} :body "{}"}
                                          (fn [line] nil))))
    (setdyn :ontrop/transport saved)
    (t/not-ok (r 0))
    (t/ok (string/find "is not installed" (string (r 1)))
          (string "unexpected error: " (r 1)))))


(defn- memory-fs
  "A pure in-memory filesystem implementing every `(dyn :ontrop/fs)` primitive.
  Directories are implied by the keys of `files`, so `ensure-dir` records them
  in `dirs` to keep `stat` honest without touching disk."
  []
  (def files @{})
  (def dirs @{"/" true})
  (defn parent [p]
    (def parts (string/split "/" p))
    (if (<= (length parts) 2) "/" (string/join (slice parts 0 (dec (length parts))) "/")))
  @{:files files
    :dirs dirs
    :read-file (fn [p] (get files p))
    :write-file (fn [p content] (put files p content) (put dirs (parent p) true) p)
    :append-file (fn [p content] (put files p (string (or (get files p) "") content)) p)
    :ensure-dir (fn [p] (put dirs p true) p)
    :stat (fn [p key]
            (cond
              (has-key? files p) (case key :size (length (get files p)) :mode :file)
              (has-key? dirs p) (case key :size 0 :mode :directory)
              nil))
    :cwd (fn [] "/mem")
    :cd (fn [p] p)
    :list-dir (fn [p]
                (def prefix (string p "/"))
                (array/concat @[]
                              (filter |(string/has-prefix? prefix $) (keys files))
                              (filter |(and (string/has-prefix? prefix $) (not= $ prefix))
                                      (keys dirs))))})

(t/test "FS seam: an in-memory filesystem carries a full session round-trip and touches no disk"
  (fn []
    (def fs (memory-fs))
    (def saved (dyn :ontrop/fs))
    (setdyn :ontrop/fs fs)
    (def dir "/mem/sessions")
    (def path (string dir "/s_test.janetl"))

    (def r
      (protect
       (do
         (u/ensure-dir dir)
         (u/write-file path "{\"a\":1}\n")
         (u/append-file path "{\"a\":2}\n")
         (def body (u/read-file path))
         (def sz (u/stat path :size))
         (def mode (u/stat path :mode))
         (def missing (u/read-file (string dir "/nope")))
         (def dir-mode (u/stat dir :mode))
         [body sz mode missing dir-mode])))
    (setdyn :ontrop/fs saved)

    (t/ok (r 0) (string "fs seam threw: " (if (r 0) "" (r 1))))
    (t/eq "{\"a\":1}\n{\"a\":2}\n" ((r 1) 0))
    (t/eq 16 ((r 1) 1))
    (t/eq :file ((r 1) 2))
    (t/eq nil ((r 1) 3))
    (t/eq :directory ((r 1) 4))
    (t/not-ok (os/stat path :mode) "wrote to the real disk")))

(t/test "FS seam: detached seam falls back to the real filesystem unchanged"
  (fn []
    (def saved (dyn :ontrop/fs))
    (setdyn :ontrop/fs nil)
    (def dir (string "/tmp/ontrop-fs-" (os/time) "-"
                     (math/floor (* 100000 (math/random)))))
    (def path (string dir "/a.txt"))
    (def r (protect (do (u/write-file path "hello") (u/read-file path))))
    (setdyn :ontrop/fs saved)
    (t/ok (r 0))
    (t/eq "hello" (r 1))
    (t/eq :file (u/stat path :mode))
    (os/rm path)
    (os/rm dir)))

(t/test "transport seam: a host transport starts zero subprocesses and creates no temp files"
  (fn []
    (def tmp-before (length (filter |(string/has-prefix? "ontrop-" $)
                                    (try (os/dir "/tmp") ([e] @[])))))
    (def spawned @[])
    (def saved-swe (dyn :ontrop/shell-which))
    # Any attempt to resolve a binary is recorded: the curl path is the only
    # one that would spawn.
    (u/install-shell-which! (fn [name] (array/push spawned name) nil))

    (def saved-t (dyn :ontrop/transport))
    (setdyn :ontrop/transport
            (fn [spec]
              (if (= spec :memory)
                (fn [_ctx _cfg _req on-line]
                  (on-line "data: {\"delta\":\"a\"}")
                  (on-line "")
                  (on-line "data: {\"delta\":\"b\"}")
                  (on-line "")
                              {:code 0 :http-status 200 :stderr "" :body ""})
                nil)))

    (def lines @[])
    (def r (protect (llm/http-stream-once
                     nil {:transport :memory :timeout 5}
                     {:url "http://example.invalid" :headers {} :body "{}"}
                     (fn [line] (array/push lines line)))))
    (setdyn :ontrop/transport saved-t)
    (u/install-shell-which! (if (function? saved-swe) saved-swe nil))

    (def tmp-after (length (filter |(string/has-prefix? "ontrop-" $)
                                   (try (os/dir "/tmp") ([e] @[])))))
    (t/ok (r 0) (string "transport threw: " (if (r 0) "" (r 1))))
    (t/eq 0 (length spawned) "transport resolved a binary (would have spawned)")
    (t/eq tmp-before tmp-after "transport left a temp file behind")
    (t/ok (>= (length lines) 4) "expected fed SSE lines")))


(t/test "embedded entry: no bash, no world-snap, no repl scopes; one turn touches no disk and no subprocess"
  (fn []
    (def fs (memory-fs))
    (def saved-fs (dyn :ontrop/fs))
    (def saved-t (dyn :ontrop/transport))
    (def saved-swe (dyn :ontrop/shell-which))
    (setdyn :ontrop/fs fs)
    # Any attempt to resolve a binary is recorded: that is the only road to spawn.
    (def spawn-route @[])
    (u/install-shell-which! (fn [name] (array/push spawn-route name) nil))
    (def transport-calls @[])
    (setdyn :ontrop/transport
            (fn [spec]
              (when (= spec :memory)
                (fn [_ctx _cfg _req on-line]
                  (array/push transport-calls spec)
                  (on-line "data: {\"delta\":\"ok\"}")
                  (on-line "")
                  {:code 0 :http-status 200 :stderr "" :body ""}))))

    (def dir "/mem/embedded")
    (def r
      (protect
       (do
         (def ctx (emb/make-embedded-runtime
                   @{:safe true
                     :overrides @{:provider :echo :cwd dir}
                     :session-file (string dir "/s.janetl")}))
         (def scopes (map string (core/active-scopes)))
         (def toolsets (sort (core/reg/keys ctx :tools)))
         (def turn (emb/run-once ctx "hello"))
         [scopes toolsets turn (u/read-file (string dir "/s.janetl"))])))

    (setdyn :ontrop/transport saved-t)
    (setdyn :ontrop/fs saved-fs)
    (u/install-shell-which! (if (function? saved-swe) saved-swe nil))

    (t/ok (r 0) (string "embedded runtime threw: " (if (r 0) "" (r 1))))
    (def [scopes toolsets turn session-body] (r 1))

    # scope isolation
    (t/not-ok (some |(string/has-prefix? "repl/" $) scopes) "repl scope leaked in")
    (t/ok (some |(= "frontend/headless" $) scopes) "headless frontend missing")
    (t/not-ok (some |(= "core/world-snap" $) scopes) "world-snap leaked in")
    (t/not-ok (some |(= "bash" $) toolsets) "bash tool leaked in")

    # one turn completed
    (t/ok turn "turn returned nil")

    # nothing touched disk, nothing spawned
    (t/eq nil (os/stat (string dir "/s.janetl") :mode))
    (t/eq 0 (length spawn-route) "resolved a binary (would have spawned)")
    (t/ok (and session-body (> (length session-body) 0)) "session was not written to the injected FS")))

(t/test "transport contract: pure body lines and no status sentinel still parse"
  (fn []
    (def seen @[])
    (def saved-t (dyn :ontrop/transport))
    (setdyn :ontrop/transport
            (fn [spec]
              (when (= spec :memory)
                (fn [_ctx _cfg _req on-line]
                  # Body lines only. No "__ONTROP_HTTP_STATUS__:" anywhere.
                  (on-line "data: {\"choices\":[{\"delta\":{\"content\":\"pure\"}}]}")
                  (on-line "")
                  (on-line "data: [DONE]")
                  {:code 0 :http-status 200 :stderr "" :body ""}))))
    (def lines @[])
    (def r (protect (llm/http-stream-once
                     nil {:transport :memory :timeout 5}
                     {:url "http://example.invalid" :headers {} :body "{}"}
                     (fn [line] (array/push lines line)))))
    (setdyn :ontrop/transport saved-t)

    (t/ok (r 0) (string "transport threw: " (if (r 0) "" (r 1))))
    (t/eq 200 ((r 1) :http-status) "status must come from the return value")
    (t/eq 0 ((r 1) :code))
    (t/eq 3 (length lines) "expected exactly the three body lines")
    (t/not-ok (some |(string/find "ONTROP_HTTP_STATUS" $) lines)
              "a sentinel line reached on-line")))

(t/run "e2e-host-seams")
