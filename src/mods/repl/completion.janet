# mods/repl/completion.janet -- extensible completion (:repl/completers).

(import ../../kernel/core :as core)

(defn- list-files-rec [dir rel out limit]
  (when (>= (length out) limit) (break out))
  (def r (protect (os/dir dir)))
  (unless (r 0) (break out))
  (each name (sort (r 1))
    (when (>= (length out) limit) (break))
    (unless (or (= name ".git") (= name ".build") (= name "build") (= name "node_modules"))
      (def full (string dir "/" name))
      (def rp (if (empty? rel) name (string rel "/" name)))
      (def st (os/stat full :mode))
      (cond
        (= st :directory) (list-files-rec full rp out limit)
        (= st :file) (array/push out rp))))
  out)

(defn- cached-files [cs]
  (def now (os/time))
  (def cwd (os/cwd))
  (when (or (nil? (cs :files))
            (not= cwd (cs :cwd))
            (> (- now (or (cs :at) 0)) 10))
    (put cs :files (list-files-rec cwd "" @[] 400))
    (put cs :at now)
    (put cs :cwd cwd))
  (cs :files))

(defn- token-at [before]
  (var start (length before))
  (while (and (> start 0)
              (let [b (in before (dec start))]
                (not (or (= b 32) (= b 9)))))
    (-- start))
  (string/slice before start))

(defn complete-for [ctx buf cur]
  (def before (if (number? cur) (string/slice buf 0 (min cur (length buf))) (string buf)))
  (def token (if (string? cur) cur (token-at before)))
  (def out @[])
  (each comp (sort-by |($ :order) (core/reg/list ctx :repl/completers))
    (when-let [hits ((comp :fn) ctx before token)]
      (array/concat out hits)))
  out)

(defn init! [ctx]
  (def cs @{:files nil :at 0 :cwd nil})
  (put (ctx :state) :repl/completion-state cs)
  (core/on-dispose! (fn [] (put (ctx :state) :repl/completion-state nil)))

  (core/reg/add! ctx :repl/completers
                 {:name :slash :order 10
                  :fn (fn [c before token]
                        (when (and (> (length before) 0)
                                   (= (in before 0) 0x2f)
                                   (= token before))
                          (def prefix (string/slice token 1))
                          (def out @[])
                          (each cmd (sort-by |($ :name) (core/reg/list c :commands))
                            (when (and (not (cmd :alias-of))
                                       (string/has-prefix? prefix (cmd :name)))
                              (array/push out {:label (string "/" (cmd :name))
                                               :insert (string "/" (cmd :name) " ")
                                               :summary (or (cmd :summary) "")})))
                          (slice out 0 (min 5 (length out)))))}
                 :slash)
  (core/reg/add! ctx :repl/completers
                 {:name :files :order 20
                  :fn (fn [c before token]
                        (when (and (> (length token) 0) (= (in token 0) 0x40))
                          (def prefix (string/slice token 1))
                          (def hits (filter |(string/has-prefix? prefix $) (cached-files cs)))
                          (map (fn [p] {:label (string "@" p)
                                        :insert (string "@" p " ")
                                        :summary ""})
                               (slice hits 0 (min 8 (length hits))))))}
                 :files)
  nil)
