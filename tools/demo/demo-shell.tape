# tools/demo/demo-shell.tape -- Live AI Eshell (`ontrop --shell`) demo
Output docs/demo-shell.gif

Set Shell "zsh"
Set FontSize 16
Set Width 1040
Set Height 620
Set Padding 20
Set WindowBar Colorful
Set Theme "Catppuccin Mocha"
Set TypingSpeed 35ms

Hide
Type "export HOME=/tmp/ontrop-shell-demo ONTROP_MODS_DIR=/tmp/ontrop-shell-demo/mods ONTROP_SESSION_DIR=/tmp/ontrop-shell-demo/sessions ONTROP_NO_SETUP=1 PS1='$ '"
Enter
Type "cd /tmp/ontrop-shell-demo/api && git checkout -- . && clear"
Enter
Type `ontrop() { /opt/homebrew/bin/ontrop "$@" --effort low --no-setup --safe; }`
Enter
Type "clear"
Enter
Sleep 400ms
Show

# 1. Start AI Eshell mode
Type "ontrop --shell"
Enter
Wait+Line@15s /ontrop sh api/
Sleep 1.2s

# 2. Bare shell commands (zero ! prefix) + stateful cd
Type "ls"
Enter
Sleep 300ms
Wait+Line@10s /ontrop sh api/
Sleep 700ms

Type "cd src"
Enter
Sleep 300ms
Type "ls"
Enter
Sleep 300ms
Wait+Line@10s /ontrop sh src/
Sleep 700ms

Type "cd .."
Enter
Sleep 300ms

# 3. Failing test as bare shell command
Type "python3 -m unittest"
Enter
Sleep 500ms
Wait+Line@15s /ontrop sh api/
Sleep 1.5s

# 4. Seamless natural language (AI reads shared shell output directly)
Type "刚才为啥挂了？修好并重跑测试"
Enter
Sleep 2s
Wait+Line@90s /deepseek-v4\.1-flash · [1-9]/
Sleep 1.8s

# 5. Inspect the fix with bare git diff
Type "git diff"
Enter
Sleep 1.8s

# 6. `# word` forces AI chat even when starting with a real command (`ls`)
Type "# ls 一句话解释为什么刚才输 ls 不用加叹号？"
Enter
Sleep 2.5s
Wait+Line@90s /deepseek-v4\.1-flash/
Sleep 3s
