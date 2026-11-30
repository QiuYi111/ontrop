# Candidate plugin: adds a wordcount tool.
@{:name :wordcount
  :version 1
  :description "adds a wordcount tool"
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
    nil)}
