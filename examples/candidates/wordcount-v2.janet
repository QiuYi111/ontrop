
(add-tool!
 ctx
 {:name "wordcount"
  :description "Count words and characters in a string."
  :parameters {:type "object"
               :properties {:text {:type "string"}}
               :required @["text"]}
  :fn (fn [args _ctx]
        (def text (or (args :text) ""))
        (def words (filter |(not (empty? $)) (string/split " " text)))
        (string "words: " (length words) " chars: " (length text)))})

(add-tool!
 ctx
 {:name "shout"
  :description "Uppercase a string."
  :parameters {:type "object"
               :properties {:text {:type "string"}}
               :required @["text"]}
  :fn (fn [args _ctx] (string/upper (or (args :text) "")))})
