# Deterministic tool-use script for the mock provider.
# Each pair is: one assistant turn with tool calls, then one final answer.
@[{:content ""
   :tool-calls @[{:id "c1" :name "read" :arguments @{:path "sample.txt"}}
                 {:id "c2" :name "bash" :arguments @{:command "wc -l sample.txt"}}]
   :usage {:in 40 :out 20}}
  {:content "sample.txt has 3 lines: alpha, beta, gamma."
   :usage {:in 80 :out 18}}

  {:content ""
   :tool-calls @[{:id "c3" :name "read" :arguments @{:path "sample.txt"}}
                 {:id "c4" :name "bash" :arguments @{:command "wc -l sample.txt"}}]
   :usage {:in 40 :out 20}}
  {:content "sample.txt has 3 lines: alpha, beta, gamma."
   :usage {:in 80 :out 18}}

  {:content ""
   :tool-calls @[{:id "c5" :name "read" :arguments @{:path "sample.txt"}}
                 {:id "c6" :name "bash" :arguments @{:command "wc -l sample.txt"}}]
   :usage {:in 40 :out 20}}
  {:content "sample.txt has 3 lines: alpha, beta, gamma."
   :usage {:in 80 :out 18}}]
