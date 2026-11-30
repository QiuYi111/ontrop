# v2 of the wordcount plugin: same name, adds a "shout" tool on top.
# Evolving the same :name creates a lineage chain (parent = v1 hash).
@{:name :wordcount
  :version 2
  :description "wordcount + shout"
  :setup
  (fn [ctx]
    (add-tool
     ctx
     {:name "wordcount"
      :description "Count words and characters in a string."
      :parameters {:type "object"
                   :properties {:text {:type "string"}}
                   :required @["text"]}
      :fn (fn [args ctx]
            (def text (or (args :text) ""))
            (def words (filter |(not (empty? $)) (string/split " " text)))
            (string "words: " (length words) " chars: " (length text)))})
    (add-tool
     ctx
     {:name "shout"
      :description "Uppercase a string."
      :parameters {:type "object"
                   :properties {:text {:type "string"}}
                   :required @["text"]}
      :fn (fn [args ctx] (string/upper (or (args :text) "")))})
    nil)}
