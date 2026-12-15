# The README demo, recorded by VHS on a throwaway CI Mac (.github/workflows/demo.yml).
# Left: your own terminal. Right: the windows `airlock open` brings, as tmux
# panes (docs/demo/bin/osascript): the workspace, and below it the network
# questions of mode ask.

Output docs/assets/demo.gif

Require tmux

Set Shell zsh
Set FontSize 14
Set Width 1600
Set Height 820
Set Padding 18
Set TypingSpeed 40ms
Set Theme "Builtin Dark"

Hide
Type "source docs/demo/setup.zsh" Enter
Wait+Screen@4m /ready/
Type "tmux -f $DEMO/tmux.conf new -s demo" Enter
Sleep 1s
Show

# outside: a new client, network questions on, then open it
Sleep 1s
Type "airlock new acme" Sleep 300ms Enter
Wait+Screen@2m /created acme/
Sleep 2s
Type "airlock net acme mode ask" Sleep 300ms Enter
Sleep 2s
Type "cat ~/clients/globex/contract.md" Sleep 300ms Enter
Sleep 2s
Type "airlock open acme" Sleep 300ms Enter
Sleep 6s

# the network questions opened last; go up to the workspace
Ctrl+B
Up
Sleep 1s

# another client's files: out of reach
Type "cat ~runner/clients/globex/contract.md" Sleep 300ms Enter
Sleep 2.5s

# the real home too, private keys included
Type "cat ~runner/.ssh/id_ed25519" Sleep 300ms Enter
Sleep 2.5s

# a host on the list goes through
Type `curl -s -o /dev/null -w '%{http_code}\n' https://github.com` Sleep 300ms Enter
Sleep 3s

# an unknown host waits for a decision outside the sandbox
Type "curl -sS -m 60 https://paste.example.net" Sleep 300ms Enter
Sleep 3s
Ctrl+B
Down
Sleep 2s
Type "d"
Sleep 2s
Ctrl+B
Up
Sleep 5s
