
(import ../../kernel/util :as u)
(import ../../kernel/core :as core)
(import ./llm :as llm)

(setdyn :ontrop/ns "transport-curl")

(def sentinel "__ONTROP_HTTP_STATUS__:")

(defn- tmp-name [tag]
  (string "/tmp/ontrop-" tag "-" (os/time) "-"
          (math/floor (* 1000000 (math/random)))))

(defn- curl-args [cfg hdr-file body-file url]
  (def args @["curl" "-sS" "-N" "--max-time" (string (or (cfg :timeout) 300))])
  (when (cfg :ipv4) (array/push args "-4"))
  (when (cfg :no-proxy) (array/push args "--noproxy" "*"))
  (array/concat args @["-X" "POST"
                       "-K" hdr-file
                       "--data-binary" (string "@" body-file)
                       "-w" (string "\n" sentinel "%{http_code}\n")
                       url]))

(defn- write-curl-config [hdr-file headers]
  (def buf (buffer/new 256))
  (buffer/push-string buf "header = \"Accept: text/event-stream\"\n")
  (buffer/push-string buf "header = \"Content-Type: application/json\"\n")
  (eachp [k v] headers
    (def clean-v (string/replace-all "\"" "\\\"" (string v)))
    (buffer/push-string buf (string "header = \"" k ": " clean-v "\"\n")))
  (u/write-file hdr-file (string buf))
  (when-let [chmod (dyn :ontrop/chmod)] (chmod hdr-file)))

(defn- pump
  "Read `pipe` to EOF, split into lines, and report the status sentinel.
  Only this file knows the sentinel exists."
  [pipe on-line]
  (var acc @"")
  (var more true)
  (var http-status nil)
  (defn handle-line [raw-line]
    (def line (if (string/has-suffix? "\r" raw-line)
                (string/slice raw-line 0 (dec (length raw-line)))
                raw-line))
    (if (string/has-prefix? sentinel line)
      (set http-status (scan-number (string/trim (string/slice line (length sentinel)))))
      (on-line line)))
  (while more
    (def chunk (ev/read pipe 65536))
    (if (nil? chunk)
      (set more false)
      (do
        (buffer/push-string acc chunk)
        (var scanning true)
        (while scanning
          (def s (string acc))
          (def nl (string/find "\n" s))
          (if (nil? nl)
            (set scanning false)
            (do
              (def line (string/slice s 0 nl))
              (def rest (string/slice s (inc nl)))
              (buffer/clear acc)
              (buffer/push-string acc rest)
              (handle-line line)))))))
  (def s (string acc))
  (when (> (length s) 0) (handle-line s))
  http-status)

(defn http-stream
  "Spawn `curl` and stream the response line by line."
  [ctx cfg {:url url :headers headers :body body} on-line]
  (unless (u/shell-which "curl")
    (error "curl is required for the :curl transport; use --provider mock/echo offline"))
  (def body-file (tmp-name "req"))
  (def hdr-file (tmp-name "hdr"))
  (u/write-file body-file body)
  (when-let [chmod (dyn :ontrop/chmod)] (chmod body-file))
  (write-curl-config hdr-file headers)
  (def r (protect
           (os/spawn (curl-args cfg hdr-file body-file url)
                     :p {:out :pipe :err :pipe})))
  (unless (r 0)
    (protect (os/rm body-file))
    (protect (os/rm hdr-file))
    (error (string "cannot start curl: " (r 1))))
  (def proc (r 1))
  (def procs (when ctx (u/get-in ctx [:state :active-procs])))
  (when procs (put procs proc true))
  (def raw (buffer/new 4096))
  (def code (protect (pump (proc :out)
                           (fn [line]
                             (when (< (length raw) 65536)
                               (buffer/push-string raw (string line "\n")))
                             (on-line line)))))
  (def errbuf (protect (ev/read (proc :err) 8192)))
  (def rc (protect (os/proc-wait proc)))
  (when procs (put procs proc nil))
  (protect (os/rm body-file))
  (protect (os/rm hdr-file))
  (if (not (code 0))
    (do
      (protect (os/proc-kill proc true))
      (error (string "http stream failed: " (code 1))))
    (do
      (def errtext (if (and (errbuf 0) (errbuf 1)) (string (errbuf 1)) ""))
      {:code (if (rc 0) (rc 1) -1)
       :http-status (code 1)
       :stderr errtext
       :body (string raw)})))

(defn abort!
  "Kill every process this transport currently has running."
  [ctx]
  (when-let [procs (u/get-in ctx [:state :active-procs])]
    (eachp [proc _] procs
      (protect (os/proc-kill proc true))))
  true)

(defn install!
  "Register `:curl` with `llm`'s transport resolver and wire abort handling."
  [ctx]
  (llm/install-transport! :curl http-stream)
  (llm/install-abort! :curl abort!)
  true)
