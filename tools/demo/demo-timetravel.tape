# tools/demo/demo-timetravel.tape -- Second GIF: Mind (Fiber) + World (git write-tree) branching
Output docs/demo-timetravel.gif

Set Shell "zsh"
Set FontSize 16
Set Width 980
Set Height 480
Set Padding 20
Set WindowBar Colorful
Set Theme "Catppuccin Mocha"
Set TypingSpeed 40ms

Hide
Type "export PS1='$ '"
Enter
Type "clear"
Enter
Sleep 300ms
Show

Type ".build/janet-1.43.1/build/janet examples/time-travel.janet"
Enter
Sleep 2.8s

Type ".build/janet-1.43.1/build/janet examples/world-time-travel.janet"
Enter
Sleep 3.2s
