# The README's demo: a real run on a sample Go repo, replayed faster.
# Regenerate: cd docs/demo && vhs demo.tape   (needs vhs; plan.log and build.log are the captured runs)
Output demo.gif
Set Shell bash
Set FontSize 15
Set Width 1300
Set Height 760
Set Padding 18
Set TypingSpeed 45ms
Set Theme "Dracula"

Hide
Type "export PS1='$ '; clear" Enter
Type `replay() { awk -F'\t' -v k=$2 'NF<2 {next} NR>1 && $1>p {system("sleep " ($1-p)/k)} {p=$1; sub(/^[0-9]+\t/,""); print}' $1; }` Enter
Type `ticket-to-pr() { case "$*" in *--approve*) replay build.log 60 ;; *) replay plan.log 20 ;; esac; }` Enter
Type "clear" Enter
Show

Type "# a real run on a sample Go repo, replayed faster" Sleep 1s Enter
Type "ticket-to-pr T-910" Sleep 400ms Enter
Sleep 9s
Type "clear" Enter
Type "# you read the plan, then:" Sleep 600ms Enter
Type "ticket-to-pr --approve T-910" Sleep 400ms Enter
Sleep 14s
