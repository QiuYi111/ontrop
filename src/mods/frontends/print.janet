# mods/frontends/print.janet -- `-p` one-shot streaming frontend via :ui/* effects.

(import ../../kernel/util :as u)
(import ../../kernel/core :as core)

(defn- p [style s]
  (if (dyn :ontrop/color) (u/paint style s) (string s)))

(defn- out [s]
  (file/write stdout s)
  (file/flush stdout))

(defn- err-write [s]
  (file/write stderr s)
  (file/flush stderr))

(defn- end-stream! [st]
  (when (st :streaming)
    (put st :streaming false)
    (out "\n")))

(defn init! [ctx]
  (def st @{:streaming false :status-line ""})
  (put (ctx :state) :print/state st)
  (core/on-dispose! (fn [] (put (ctx :state) :print/state nil)))

  (core/handle ctx :ui/delta
               (fn [payload _next _ctx]
                 (def text (payload :text))
                 (when (and text (not (empty? text)))
                   (put st :streaming true)
                   (out text))))

  (core/handle ctx :ui/status
               (fn [payload _next _ctx]
                 (when (not (or (payload :status) (payload :text)))
                   (when (not (empty? (st :status-line)))
                     (err-write "\r\x1b[K")
                     (put st :status-line "")))))

  (core/handle ctx :ui/end-stream
               (fn [_payload _next _ctx]
                 (end-stream! st)))

  (core/handle ctx :ui/tool-start
               (fn [payload _next _ctx]
                 (end-stream! st)
                 (err-write (string (p :cyan "→ ") (p :bold (string (payload :name))) " "
                                    (p :dim (u/one-line (string/format "%j" (or (payload :arguments) (payload :args))) 200)) "\n"))))

  (core/handle ctx :ui/tool-end
               (fn [payload _next _ctx]
                 (def result (or (payload :result) @{}))
                 (def text (string (or (result :content) "")))
                 (def head (u/one-line (string/slice text 0 (min 300 (length text))) 300))
                 (err-write (string "  " (p (if (result :is-error) :red :dim) head) "\n"))))

  (core/handle ctx :ui/info
               (fn [payload _next _ctx]
                 (err-write (string (p :dim (string "  " (or (payload :message) (payload :msg) ""))) "\n"))))

  (core/handle ctx :ui/warn
               (fn [payload _next _ctx]
                 (err-write (string (p :yellow "! ") (or (payload :message) (payload :msg) "") "\n"))))

  (core/handle ctx :ui/error
               (fn [payload _next _ctx]
                 (err-write (string (p :red "error: ") (or (payload :message) (payload :msg) "") "\n"))))

  (core/handle ctx :app/start
               (fn [payload next ctx]
                 (def o (payload :opts))
                 (if (and (= :print (o :mode)) (o :prompt))
                   (do
                     (setdyn :ontrop/color (if (nil? (u/get-in ctx [:config :color]))
                                             false
                                             (u/get-in ctx [:config :color])))
                     (def r (protect (core/dispatch ctx :agent/turn {:input (o :prompt)})))
                     (core/dispatch ctx :ui/end-stream {})
                     (if (r 0)
                       (do
                         (err-write (string (u/paint :dim "session: ")
                                            (or (u/get-in ctx [:session :file]) "") "\n"))
                         0)
                       (do
                         (err-write (string "error: " (r 1) "\n"))
                         (os/exit 1))))
                   (next payload))))
  nil)
