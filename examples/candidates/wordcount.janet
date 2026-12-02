# Candidate mod: adds a wordcount tool.
# Load live with: ontrop evolve examples/candidates/wordcount.janet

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
