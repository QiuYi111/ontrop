
(import ../../kernel/util :as u)
(import ../../kernel/core :as core)

(defn- out [s]
  (file/write stdout s)
  (file/flush stdout))

(defn- err-write [s]
  (file/write stderr s)
  (file/flush stderr))

(defn init! [ctx]
  (core/handle ctx :ui/delta
               (fn [payload _next _ctx]
                 (def text (payload :text))
                 (when (and text (not (empty? text)))
                   (out text))))

  (core/handle ctx :ui/thinking
               (fn [_payload _next _ctx] nil))

  (core/handle ctx :ui/status
               (fn [_payload _next _ctx] nil))

  (core/handle ctx :ui/end-stream
               (fn [_payload _next _ctx]
                 (out "\n")))

  (core/handle ctx :ui/info
               (fn [payload _next _ctx]
                 (err-write (string (or (payload :message) (payload :msg) "") "\n"))))

  (core/handle ctx :ui/warn
               (fn [payload _next _ctx]
                 (err-write (string "warning: " (or (payload :message) (payload :msg) "") "\n"))))

  (core/handle ctx :ui/error
               (fn [payload _next _ctx]
                 (err-write (string "error: " (or (payload :message) (payload :msg) "") "\n"))))

  (core/handle ctx :ui/tool-start
               (fn [payload _next _ctx]
                 (err-write (string "→ " (or (payload :name) "?") "\n"))))

  (core/handle ctx :ui/tool-end
               (fn [payload _next _ctx]
                 (def result (or (payload :result) @{}))
                 (def text (string (or (result :content) "")))
                 (err-write (string "  " (u/one-line text 200) "\n"))))

  (core/handle ctx :app/start
               (fn [payload next ctx]
                 (def o (payload :opts))
                 (if (and (= :print (o :mode)) (o :prompt))
                   (do
                     (def r (protect (core/dispatch ctx :agent/turn {:input (o :prompt)})))
                     (core/dispatch ctx :ui/end-stream {})
                     (if (r 0)
                       0
                       (do (err-write (string "error: " (r 1) "\n"))
                           (os/exit 1))))
                   (next payload))))
  nil)
