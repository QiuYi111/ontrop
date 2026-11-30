# plugins/commands.janet -- registers the built-in slash commands as reversible
# plugin resources. Removing this plugin removes /tree, /reload, /ctx, ...
(import ../ontrop/commands :as commands)

(def plugin
  {:name :commands
   :version 1
   :deps @[:core]
   :description "slash command registry (built-in commands)"
   :setup (fn [ctx]
            (commands/register-builtins! ctx)
            nil)})
