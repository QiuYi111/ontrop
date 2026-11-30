# Two responses: the model asks for tools, then answers using their results.
@[{:content ""
   :tool-calls @[{:id "c1" :name "read" :arguments @{:path "sample.txt"}}
                 {:id "c2" :name "bash" :arguments @{:command "wc -l sample.txt"}}]
   :usage {:in 40 :out 20}}
  {:content "sample.txt has 3 lines: alpha, beta, gamma."
   :usage {:in 80 :out 18}}]
