# v2 of the wordcount mod: adds a "shout" tool on top of wordcount.
# Saving to the same mod name backs up v1 in ~/.ontrop/mods/.history/.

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
