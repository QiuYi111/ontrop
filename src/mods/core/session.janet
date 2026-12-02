# plugins/core/session.janet -- append-only S-expression event log & session tree.

(import ../../kernel/util :as u)
(import ../../kernel/paths :as paths)
(import ../../kernel/core :as core)

(def default-dir (paths/sessions))

(defn session-dir []
  (or (dyn :ontrop/session-dir)
      (os/getenv "ONTROP_SESSION_DIR")
      default-dir))

(defn make-session [&opt opts]
  (def opts (or opts @{}))
  @{:id (or (opts :id) (u/uid "s_"))
    :file (opts :file)
    :events @[]
    :by-id @{}
    :head nil
    :created (os/time)
    :meta (or (opts :meta) @{})
    :dirty false})

(defn- write-line [sess ev]
  (when-let [path (sess :file)]
    (u/append-file path (string (string/format "%j" ev) "\n"))))

(defn append
  "Append an event. Returns stored event."
  [sess ev]
  (def id (inc (length (sess :events))))
  (def stored (merge {:id id :parent (sess :head) :ts (os/time)} ev))
  (array/push (sess :events) stored)
  (put (sess :by-id) id stored)
  (put sess :head id)
  (write-line sess stored)
  stored)

(defn append! [sess type fields]
  (append sess (merge {:type type} (or fields @{}))))

(defn get-event [sess id]
  (get (sess :by-id) id))

(defn head [sess]
  (get-event sess (sess :head)))

(defn- chain [sess id]
  (def out @[])
  (var cur (if id (get-event sess id) (head sess)))
  (def seen @{})
  (while (and cur (not (get seen (cur :id))))
    (put seen (cur :id) true)
    (case (cur :type)
      :fork (set cur (get-event sess (cur :from)))
      :restore (set cur (get-event sess (cur :from)))
      (do
        (array/push out cur)
        (set cur (get-event sess (cur :parent)))))
    (when (> (length out) 100000) (break)))
  (reverse out))

(defn history [sess &opt id]
  (chain sess id))

(defn meta-value [sess key]
  (var v nil)
  (each ev (sess :events)
    (when (and (= :meta (ev :type)) (= key (ev :key)))
      (set v (ev :value))))
  v)

(defn derive-title [text]
  (def t (string/trim (u/one-line (string text) 48)))
  (if (empty? t) "untitled" t))

(defn title [sess]
  (or (meta-value sess :title)
      (do
        (def first-user (some |(when (= :user ($ :type)) $) (sess :events)))
        (when first-user (derive-title (or (first-user :content) ""))))))

(defn set-title! [sess title]
  (append! sess :meta {:key :title :value (string title)})
  (string title))

(defn messages
  "Build provider-neutral message list for the head branch."
  [sess &opt id]
  (def evs (chain sess id))
  (var compact nil)
  (each ev evs
    (when (= :compaction (ev :type))
      (set compact ev)))
  (def cutoff (if compact (or (compact :covers) 0) 0))
  (def out @[])
  (when compact
    (array/push out {:role :system
                     :content (string "[Earlier conversation summarized]\n"
                                      (compact :summary))}))
  (each ev evs
    (when (> (ev :id) cutoff)
      (case (ev :type)
        :user (array/push out {:role :user :content (or (ev :content) "")})
        :assistant (array/push out {:role :assistant
                                    :content (or (ev :content) "")
                                    :thinking (ev :thinking)
                                    :thinking-signature (ev :thinking-signature)
                                    :reasoning-content (ev :reasoning-content)
                                    :tool-calls (ev :tool-calls)
                                    :usage (ev :usage)
                                    :model (ev :model)})
        :tool (array/push out {:role :tool
                               :call-id (ev :call-id)
                               :name (ev :name)
                               :content (or (ev :content) "")
                               :is-error (ev :is-error)})
        nil)))
  out)

(defn transcript [sess &opt id]
  (def buf (buffer/new 1024))
  (each m (messages sess id)
    (buffer/push-string buf (string "[" (string (m :role)) "]\n"))
    (when (m :content) (buffer/push-string buf (string (m :content) "\n")))
    (each tc (or (m :tool-calls) @[])
      (buffer/push-string buf (string "  -> " (tc :name) " "
                                      (string/format "%j" (tc :arguments)) "\n"))))
  (string buf))

(defn fork [sess &opt id tag]
  (def from (or id (sess :head)))
  (unless (get-event sess from) (error (string "no such event " from)))
  (append! sess :fork {:from from :label tag}))

(defn rewind [sess id &opt note]
  (unless (get-event sess id) (error (string "no such event " id)))
  (append! sess :restore {:from id :note note}))

(defn tree [sess]
  (def active @{})
  (each ev (chain sess (sess :head)) (put active (ev :id) true))
  (def buf (buffer/new 512))
  (defn fmt-ev [ev]
    (case (ev :type)
      :user (string "user: " (u/one-line (or (ev :content) "") 60))
      :assistant (if (ev :tool-calls)
                   (string "assistant -> "
                           (string/join (map |($ :name) (ev :tool-calls)) ","))
                   (string "assistant: " (u/one-line (or (ev :content) "") 60)))
      :tool (string "tool " (ev :name) " " (if (ev :is-error) "ERR" "ok"))
      :compaction (string "compaction (" (length (or (ev :summary) "")) " chars)")
      :fork (string "fork <- " (ev :from) (if (ev :label) (string " " (ev :label)) ""))
      :restore (string "rewind <- " (ev :from) (if (ev :note) (string " · " (ev :note)) ""))
      :evolution (string "evolution " (ev :verdict) " " (ev :plugin))
      :meta (string "meta " (ev :key) "=" (u/one-line (string (ev :value)) 30))
      (string (ev :type))))
  (each ev (sess :events)
    (def mark (if (get active (ev :id)) " *" ""))
    (buffer/push-string buf (string/format "%3d %s%s\n" (ev :id) (fmt-ev ev) mark)))
  (string buf))

(defn save-session [sess &opt path]
  (def path (or path (sess :file) (string (session-dir) "/" (sess :id) ".janetl")))
  (u/ensure-dir (string (session-dir)))
  (def buf (buffer/new 4096))
  (each ev (sess :events)
    (buffer/push-string buf (string (string/format "%j" ev) "\n")))
  (spit path (string buf))
  (put sess :file path)
  path)

(defn load-session [path]
  (def text (u/read-file path))
  (unless text (error (string "no such session file " path)))
  (def name (last (string/split "/" path)))
  (def sid
    (if (string/has-suffix? ".janetl" name)
      (string/slice name 0 (- (length name) 7))
      (u/uid "s_")))
  (def sess (make-session {:file path :id sid}))
  (each line (u/lines text)
    (unless (empty? (u/one-line line))
      (def r (protect (parse line)))
      (when (r 0)
        (def ev (r 1))
        (when (or (table? ev) (struct? ev))
          (def id (ev :id))
          (array/push (sess :events) ev)
          (when id (put (sess :by-id) id ev))
          (when id (put sess :head id))))))
  sess)

(defn list-sessions [&opt dir]
  (def d (or dir (session-dir)))
  (def out @[])
  (when (os/stat d :mode)
    (each name (os/dir d)
      (when (string/has-suffix? ".janetl" name)
        (array/push out {:name name
                         :path (string d "/" name)
                         :mtime (or (os/stat (string d "/" name) :modified) 0)}))))
  (sort out (fn [a b]
              (def ma (a :mtime))
              (def mb (b :mtime))
              (if (= ma mb) (> (a :name) (b :name)) (> ma mb)))))

(defn latest-session []
  (def ss (list-sessions))
  (if (empty? ss) nil ((first ss) :path)))

(defn resolve-session [spec]
  (def p (and spec (not= spec "latest") (u/expand-home (string spec))))
  (cond
    (and p (os/stat p :mode)) p
    (or (nil? spec) (= spec "latest")) (latest-session)
    :else
    (do
      (def name (if (string/has-suffix? ".janetl" (string spec))
                  (string spec) (string spec ".janetl")))
      (def hit (some (fn [s]
                       (when (or (= (s :name) name)
                                 (string/has-prefix? (string spec) (s :name)))
                         s))
                     (list-sessions)))
      (if hit
        (hit :path)
        (do
          (def by-title
            (some (fn [s]
                    (def r (protect (load-session (s :path))))
                    (when (r 0)
                      (def t (or (title (r 1)) ""))
                      (when (or (= (string spec) t)
                                (string/has-prefix? (string spec) t))
                        s)))
                  (list-sessions)))
          (if by-title (by-title :path) nil))))))

(defn summary [path]
  (def s (load-session path))
  (def first-user (some |(when (= :user ($ :type)) $) (s :events)))
  {:id (s :id)
   :title (or (title s) (derive-title (or (and first-user (first-user :content)) "")))
   :events (length (s :events))
   :turns (length (filter |(and (= :assistant ($ :type)) (not (empty? (or ($ :content) ""))))
                          (s :events)))
   :preview (u/one-line (or (and first-user (first-user :content)) "") 56)
   :mtime (or (os/stat path :modified) 0)})

(defn usage-totals [sess]
  (def t @{:in 0 :out 0 :turns 0})
  (each ev (sess :events)
    (when (and (= :assistant (ev :type)) (ev :usage))
      (set (t :in) (+ (t :in) (or ((ev :usage) :in) 0)))
      (set (t :out) (+ (t :out) (or ((ev :usage) :out) 0)))
      (set (t :turns) (inc (t :turns)))))
  t)

(defn tool-calls [sess &opt id]
  (def out @[])
  (each ev (chain sess id)
    (when (= :tool (ev :type)) (array/push out ev)))
  out)

(defn branch! [sess &opt tag]
  (def dir (session-dir))
  (u/ensure-dir dir)
  (def path (string dir "/" (sess :id) (or tag (string "-b" (math/floor (os/time)))) ".janetl"))
  (put sess :file path)
  (save-session sess path)
  path)

(defn default-session-file [cfg]
  (def dir (or (cfg :session-dir) (session-dir)))
  (u/ensure-dir dir)
  (string dir "/" (u/uid "s_") ".janetl"))

(defn init! [ctx]
  (core/handle ctx :session/append
               (fn [payload next ctx]
                 (def sess (ctx :session))
                 (def type (payload :type))
                 (def body @{})
                 (eachp [k v] payload
                   (unless (= k :type) (put body k v)))
                 (def ev (append! sess type body))
                 (when (core/handled? ctx :ui/event)
                   (core/dispatch ctx :ui/event {:event ev}))
                 ev))
  (core/handle ctx :session/branch
               (fn [payload next ctx]
                 (branch! (ctx :session) (payload :tag))))
  nil)
