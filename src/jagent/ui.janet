# ui.janet -- three front ends over the same event stream: a streaming REPL,
# a line-oriented print mode, and newline-delimited JSON for editors/RPC.
#
# The UI is just a table of callbacks stored in the harness (:ui). Plugins call
# it through the core handlers; the loop never touches it.

(import ./util :as u)
(import ./json :as json)

(defn- out [s]
  (file/write stdout s)
  (file/flush stdout))

(defn- err-write [s]
  (file/write stderr s)
  (file/flush stderr))

(defn make [&opt opts]
  (def opts (or opts @{}))
  (def mode (or (opts :mode) :repl))
  (def emit-fn (opts :emit))
  (def json-mode? (or (= mode :json) (not (nil? emit-fn))))
  (def quiet? (= mode :print))
  (def color? (if (nil? (opts :color)) (not quiet?) (opts :color)))
  (setdyn :jagent/color color?)
  (def st @{:streaming false :status-line "" :turns 0 :streamed @""})
  (defn p [style s]
    (if color? (u/paint style s) (string s)))
  (defn j [obj]
    (def rec (merge {:ts (os/time)} obj))
    (if emit-fn
      (emit-fn rec)
      (out (string (json/encode rec) "\n"))))
  (defn log [level msg]
    (cond
      json-mode? (j {:type "log" :level (string level) :message (string msg)})
      (or (= level :warn) (= level :error)) (err-write (string (p :yellow "! ") msg "\n"))
      (not quiet?) (err-write (string (p :dim "· ") msg "\n"))))
  (defn delta [text]
    (when (and text (not (empty? text)))
      (put st :streamed (string (st :streamed) text))
      (if json-mode?
        (j {:type "text-delta" :text text})
        (do (put st :streaming true) (out text)))))
  (defn status [text]
    (cond
      (and text json-mode?) (j {:type "status" :status (string text)})
      (not text)
      (when (not (empty? (st :status-line)))
        (err-write "\r\x1b[K")
        (put st :status-line ""))
      quiet? nil
      (do
        (err-write (string "\r" (p :dim (string "  " text "   "))))
        (put st :status-line (string text)))))
  (defn streaming? [] (st :streaming))
  (defn end-stream []
    (when (st :streaming)
      (put st :streaming false)
      (unless json-mode? (out "\n"))))
  (defn tool-start [name args]
    (if json-mode?
      (j {:type "tool-call" :name name :arguments args})
      (do
        (end-stream)
        (err-write (string (p :cyan "→ ") (p :bold (string name)) " "
                           (p :dim (u/one-line (string/format "%j" args) 200)) "\n")))))
  (defn tool-end [name result]
    (def text (string (or (result :content) "")))
    (if json-mode?
      (j {:type "tool-result" :name name :is-error (result :is-error)
          :content (u/one-line text 4000)})
      (do
        (def head (u/one-line (string/slice text 0 (min 300 (length text))) 300))
        (err-write (string "  " (p (if (result :is-error) :red :dim) head) "\n")))))
  (defn event [ev]
    (cond
      json-mode? (j {:type "event"
                     :event @{:id (ev :id) :kind (ev :type) :role (ev :role)
                              :name (ev :name) :is-error (ev :is-error)}})
      (= :assistant (ev :type)) nil
      nil))
  (defn info [msg]
    (if json-mode? (j {:type "info" :message (string msg)})
        (err-write (string (p :dim (string "  " msg)) "\n"))))
  (defn error* [msg]
    (if json-mode? (j {:type "error" :message (string msg)})
        (err-write (string (p :red "error: ") msg "\n"))))
  (defn banner [text]
    (unless (or quiet? json-mode?)
      (out (string "\n" (p :bold text) "\n")))
    nil)
  (defn reset-stream [] (put st :streamed @""))
  @{:mode mode
    :json? json-mode?
    :quiet? quiet?
    :color? color?
    :log log
    :delta delta
    :status status
    :end-stream end-stream
    :streaming? streaming?
    :tool-start tool-start
    :tool-end tool-end
    :event event
    :info info
    :error error*
    :banner banner
    :state st})

(defn null-ui []
  @{:mode :null :json? false :quiet? true :color? false
    :log (fn [& _] nil) :delta (fn [& _] nil) :status (fn [& _] nil)
    :end-stream (fn [] nil) :streaming? (fn [] false)
    :tool-start (fn [& _] nil) :tool-end (fn [& _] nil)
    :event (fn [& _] nil) :info (fn [& _] nil) :error (fn [& _] nil)
    :banner (fn [& _] nil) :state @{}})
