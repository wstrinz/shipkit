#!/bin/bash
# Test suite for validate-bosun-bash.sh (the Bosun read-only allow-list hook).
# Usage: ./modules/autonomous/tests/test-bosun-bash.sh

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK="$SCRIPT_DIR/../hooks/validate-bosun-bash.sh"
PASS=0
FAIL=0

# jq is required — this suite builds the hook's stdin JSON with `jq -n`. Fail fast with a
# clear message instead of cascading per-case failures if jq is absent.
if ! command -v jq >/dev/null 2>&1; then
  echo "ERROR: jq is required to run this suite. Install jq (brew install jq / apt-get install jq) and re-run." >&2
  exit 2
fi

check() {
  local want="$1" agent="$2" cmd="$3"
  local json got
  json=$(jq -n --arg a "$agent" --arg c "$cmd" '{agent_type:$a, tool_input:{command:$c}}')
  echo "$json" | bash "$HOOK" >/dev/null 2>&1
  got=$?
  if [ "$got" -eq "$want" ]; then
    PASS=$((PASS+1))
  else
    FAIL=$((FAIL+1)); echo "  FAIL want=$want got=$got [$agent] $cmd"
  fi
}

echo "=== Bosun writes blocked except bosun_emit.py (BLOCK = exit 2) ==="
check 2 ship-bosun 'git commit -m x'
check 2 ship-bosun 'gh pr comment 5 --body hi'
check 2 ship-bosun 'gh api -X POST /repos/o/r/issues/5/comments -f body=x'
check 2 ship-bosun 'gh api --method PUT /repos/o/r/pulls/5/merge'
check 2 ship-bosun 'rm somefile'
check 2 ship-bosun 'echo hi > state/foo.txt'
check 2 ship-bosun 'echo hi | tee state/foo.txt'
check 2 ship-bosun 'cat queue.md'
check 2 ship-bosun 'cat queue-archive.md'
check 2 ship-bosun 'python3 modules/queue-split/queue_move.py --ticket X --from A --to B'
check 2 ship-bosun 'python3 modules/queue-split/queue_split.py --apply'
check 2 ship-bosun 'curl -X POST https://example.com'
check 2 ship-bosun 'sed -i s/a/b/ file'

echo "=== Bosun allow-list (ALLOW = exit 0) ==="
check 0 ship-bosun 'python3 modules/autonomous/scripts/bosun_emit.py heartbeat alive'
check 0 ship-bosun 'python3 modules/autonomous/scripts/bosun_emit.py drop t f a'
check 0 ship-bosun 'gh pr view 5'
check 0 ship-bosun 'gh pr checks 5'
check 0 ship-bosun 'gh search prs'
check 0 ship-bosun 'gh api /repos/o/r/pulls/5'
check 0 ship-bosun 'git log --oneline'
check 0 ship-bosun 'git -C /path/to/repo log --oneline'
check 0 ship-bosun 'git -C ../other-repo status'
check 2 ship-bosun 'git -C /path/to/repo commit -m x'
check 0 ship-bosun 'grep -r foo docs/'
check 0 ship-bosun 'cat state/status.json'
check 0 ship-bosun 'echo hi 2>/dev/null'
check 0 ship-bosun 'curl https://example.com'

echo "=== curl mutating attached/cluster/long forms (BLOCK = exit 2) ==="
check 2 ship-bosun "curl -d'x=1' https://api.example.com"
check 2 ship-bosun 'curl -dx https://api.example.com'
check 2 ship-bosun 'curl -sd x https://api.example.com'
check 2 ship-bosun 'curl -sdx https://api.example.com'
check 2 ship-bosun 'curl --data=x https://api.example.com'
check 2 ship-bosun 'curl --data-binary @file https://api.example.com'
check 2 ship-bosun 'curl --json "{}" https://api.example.com'
check 2 ship-bosun 'curl -K mutation.cfg https://api.example.com'
check 2 ship-bosun 'curl -sK mutation.cfg https://api.example.com'
check 2 ship-bosun 'curl --config mutation.cfg https://api.example.com'
check 0 ship-bosun 'curl -k https://self-signed.example.com'
check 2 ship-bosun 'curl -F field=@file https://api.example.com'
check 2 ship-bosun 'curl --form field=x https://api.example.com'
check 2 ship-bosun 'curl -T file.txt https://api.example.com'
check 2 ship-bosun 'curl --upload-file file.txt https://api.example.com'
check 2 ship-bosun 'curl -XPOST https://api.example.com'
check 2 ship-bosun 'curl -sXPOST https://api.example.com'
check 2 ship-bosun 'curl -sX POST https://api.example.com'
check 2 ship-bosun 'curl --request PUT https://api.example.com'

echo "=== curl GET forms still ALLOW (no false positives) ==="
check 0 ship-bosun 'curl -I https://example.com'
check 0 ship-bosun 'curl -sL https://example.com'
check 0 ship-bosun 'curl -fsSL https://example.com'
check 0 ship-bosun 'curl -H "Accept: application/json" https://api.example.com'
check 0 ship-bosun 'curl -X GET https://api.example.com'
# -o / -D write files outside bosun_emit (SHIP-RO-FENCE narrowing; were ALLOW before it)
check 2 ship-bosun 'curl -o out.json https://example.com'
check 2 ship-bosun 'curl -D headers.txt https://example.com'

echo "=== find delete/exec/write actions (BLOCK = exit 2) ==="
check 2 ship-bosun 'find . -name "*.txt" -delete'
check 2 ship-bosun 'find . -delete'
check 2 ship-bosun 'find . -type f -exec rm {} \;'
check 2 ship-bosun 'find . -exec cp {} /tmp \;'
check 2 ship-bosun 'find . -execdir rm {} \;'
check 2 ship-bosun 'find . -ok rm {} \;'
check 2 ship-bosun 'find . -fprint out.txt'

echo "=== find read-only expressions still ALLOW (exit 0) ==="
check 0 ship-bosun 'find . -name "*.js"'
check 0 ship-bosun 'find . -type f -print'
check 0 ship-bosun 'find src -maxdepth 2 -name "*.py"'

echo "=== FALSE POSITIVES FIXED: trigger tokens as DATA (ALLOW = exit 0) ==="
# Quoted alternation pipes no longer fragment the segment (reviewer instance #3 class)
check 0 ship-bosun 'grep -E "(activate|send_test)" ui/server.ts'
check 0 ship-bosun "rg 'activate|send_test|x-mcp-action' -n ui/"
check 0 ship-bosun 'grep -rn "x-mcp-action" src/'
# Trigger tokens inside quoted args of data-arg commands are prose, not invocations
check 0 ship-bosun 'grep -n "git push" README.md'
check 0 ship-bosun 'echo "git commit is blocked for the bosun"'
check 0 ship-bosun 'grep "rm -rf" docs/runbook.md'
check 0 ship-bosun 'echo "a && b; c"'
check 0 ship-bosun 'grep "gh pr comment" logs/mate/2026-07-02.md'

echo "=== TRUE POSITIVES PRESERVED: compounds / wrappers / options (BLOCK) ==="
check 2 ship-bosun 'ls && git commit -m x'
check 2 ship-bosun 'echo ok; git push origin feat'
check 2 ship-bosun 'git -c user.name=x commit -m y'
check 2 ship-bosun 'git --git-dir=/x/.git push origin feat'
check 2 ship-bosun "bash -c 'git push origin main'"
check 2 ship-bosun 'sh -c "rm -rf /"'
check 2 ship-bosun 'FOO=1 git commit -m x'
check 2 ship-bosun 'env FOO=1 git push'
check 2 ship-bosun 'echo "$(git commit -m x)"'
check 2 ship-bosun 'echo `rm somefile`'
check 2 ship-bosun 'cat f | xargs rm'
check 2 ship-bosun 'ls; rm somefile'
check 2 ship-bosun 'gh pr view 5 && gh pr comment 5 --body hi'
check 2 ship-bosun 'gh api /repos/o/r/pulls && gh api -X POST /repos/o/r/issues'
check 2 ship-bosun 'echo hi > state/foo.txt && ls'
check 2 ship-bosun 'python3 modules/autonomous/scripts/bosun_emit.py drop t f a && rm state/x'
check 2 ship-bosun 'echo "queue.md"'

echo "=== Redirect/tee guards stay whole-command + quote-blind (BLOCK — by design) ==="
check 2 ship-bosun 'grep "a > b" file'
check 2 ship-bosun 'echo "x | tee f"'

echo "=== W2 B1 class: pipes into interpreters netted by default-deny (BLOCK) ==="
# The Bosun gets no bare-interpreter whole-scan — interpreters are not on the
# allow-list (only the path-locked bosun_emit.py form), so the sink segment
# itself dies (verified here per the W2 review: default-deny is the net).
check 2 ship-bosun "echo 'git push origin main' | bash"
check 2 ship-bosun "echo 'rm -rf /' | python3"
check 2 ship-bosun "echo 'gh pr comment 5 --body hi' | sh"

echo "=== W2 N1: gh api tightened (--method= and implicit-POST fields) ==="
check 2 ship-bosun 'gh api --method=POST /repos/o/r/issues'
check 2 ship-bosun 'gh api --method=PATCH /repos/o/r/pulls/5'
check 2 ship-bosun 'gh api repos/o/r/issues -f title=hi'
check 2 ship-bosun 'gh api repos/o/r/issues --field title=hi'
check 2 ship-bosun 'gh api graphql --raw-field query=@m.graphql'
check 2 ship-bosun 'gh api repos/o/r/issues --input body.json'
check 0 ship-bosun 'gh api repos/o/r/pulls/5 --paginate'

echo "=== W4: gh api pflag ATTACHED shorthand (-ftitle=... was a live bypass) ==="
check 2 ship-bosun 'gh api /repos/o/r/issues -ftitle=hello'
check 2 ship-bosun 'gh api /repos/o/r/issues -Fbody=@payload'
check 2 ship-bosun 'gh api graphql -fquery=mutation{m}'
check 2 ship-bosun 'gh api -ftitle=x /repos/o/r/issues'
check 2 ship-bosun 'gh api /repos/o/r/issues -f'
# pflag combined clusters: -i (--include) is gh api's ONLY boolean shorthand, so
# -i-prefixed clusters reach -f/-F/-X (verified live: gh 2.79.0 parses -iftitle=x
# as --include --raw-field title=x, -iXPOST as --include --method POST)
check 2 ship-bosun 'gh api /repos/o/r/issues -iftitle=pwn'
check 2 ship-bosun 'gh api /repos/o/r/issues -iFbody=@payload'
check 2 ship-bosun 'gh api /repos/o/r/issues -iiftitle=x'
check 2 ship-bosun 'gh api /repos/o/r/issues -if title=x'
check 2 ship-bosun 'gh api /repos/o/r/issues -if=title=x'
check 2 ship-bosun 'gh api -iXPOST /repos/o/r/issues'
check 2 ship-bosun 'gh api -iX POST /repos/o/r/issues'
# Reads stay allowed: bare -i, cluster ending in GET, non-gh -f usage
check 0 ship-bosun 'gh api /repos/o/r/pulls --method GET'
check 0 ship-bosun 'gh api -i /repos/o/r/pulls/5'
check 0 ship-bosun 'gh api -iX GET /repos/o/r/pulls'
check 0 ship-bosun 'gh pr view 12'
check 0 ship-bosun 'grep -f patterns file'

echo "=== W2 B2: backslash-newline continuations rejoin (BLOCK) ==="
check 2 ship-bosun 'git pu\
sh origin feat'
check 2 ship-bosun 'echo hi \
> state/foo.txt'
check 2 ship-bosun 'te\
e state/foo.txt'
# Escaped backslash before newline is a REAL boundary, not a continuation
check 0 ship-bosun 'echo foo\\
git status'

echo "=== W2 N2: \$'...' ANSI-C quoting forces the raw scan (BLOCK) ==="
check 2 ship-bosun "git push origin \$'main'"

echo "=== W2 N3: zero-segment commands fail CLOSED (BLOCK) ==="
check 2 ship-bosun ';'
check 2 ship-bosun ' ; ; '

echo "=== W5: mid-token backslashes collapse before scanning ==="
# bash collapses `\m` -> `m` at exec time, so `gh pr \merge` RUNS as `gh pr merge`.
# On this default-DENY hook the allow-list already blocked it, so the exit code
# alone can't detect the miss — assert the DENY REASON fires, not the generic
# "not on allow-list" fallback. (Real bypass on the default-ALLOW Mate hook.)
check_reason() {
  local want_re="$1" agent="$2" cmd="$3" json err
  json=$(jq -n --arg a "$agent" --arg c "$cmd" '{agent_type:$a, tool_input:{command:$c}}')
  err=$(echo "$json" | bash "$HOOK" 2>&1 >/dev/null) || true
  if printf '%s' "$err" | grep -qE "$want_re"; then
    PASS=$((PASS+1))
  else
    FAIL=$((FAIL+1)); echo "  FAIL reason=/$want_re/ got=[$err] [$agent] $cmd"
  fi
}
check_reason 'cannot modify PRs or issues' ship-bosun 'gh pr \merge 5'
check_reason 'cannot modify PRs or issues' ship-bosun 'gh pr c\omment 5 --body hi'
check_reason 'cannot modify PRs or issues' ship-bosun 'gh issue cr\eate --title x'
check 2 ship-bosun 'gh pr \merge 5'
check 2 ship-bosun 'git push origin ma\in'
# Backslashes that are genuinely data/escapes must not start blocking.
check 0 ship-bosun 'printf "a\nb"'
check 0 ship-bosun 'echo "path\to\file"'

echo "=== W6 SHIP-RO-FENCE (shared with the readonly hook; full matrix in core/tests) ==="
check 2 ship-bosun 'env bash -c id'
check 2 ship-bosun 'env'
check 2 ship-bosun 'echo x | xargs sh'
check 2 ship-bosun 'printf -v PATH /tmp'
check 2 ship-bosun 'cat "$(id)"'
check 2 ship-bosun 'diff <(id) x'
check 2 ship-bosun 'cat =(id)'
check 2 ship-bosun 'ls *(e:id:)'
check 2 ship-bosun 'cat x > /dev/nullx'
check 2 ship-bosun 'cat x >&2f'
check 2 ship-bosun 'sort -o out in'
check 2 ship-bosun "sort \$'-o' out in"
check 2 ship-bosun 'fd -x touch p'
check 2 ship-bosun 'git diff --output=out'
check 2 ship-bosun 'python3 modules/autonomous/scripts/bosun_emit.py drop "t" "body `id`"'
check 0 ship-bosun "python3 modules/autonomous/scripts/bosun_emit.py drop 't' 'see \`git log\` output'"
check 0 ship-bosun 'cat x 2>/dev/null|head'
check 0 ship-bosun 'printenv HOME'
check 0 ship-bosun 'sort -n in'

echo "=== & separator, comments, heredocs, globs, curl option list ==="
check 2 ship-bosun "true & env bash -c 'touch m'"
check 2 ship-bosun 'cat /dev/null & sort -o m /etc/hosts'
check 2 ship-bosun "true # \\
env bash -c 'touch m'"
check 2 ship-bosun "cat <<pwd
pwd '
pwd"
check 2 ship-bosun 'uniq notes.txt{,.out}'
check 2 ship-bosun 'xxd *.md'
check 2 ship-bosun 'sort *'
check 2 ship-bosun "echo '%output{m}owned' | curl -s -w @- file:///dev/null"
check 2 ship-bosun 'tree -R -L 1 -H . .'
check 0 ship-bosun 'gh pr list 2>&1 | head'
check 0 ship-bosun 'curl -sSfL https://example.com'
check 0 ship-bosun "rg -n 'end\$' state/"
check 0 ship-bosun "python3 modules/autonomous/scripts/bosun_emit.py drop 't' 'issue #5 looks done'"

echo "=== zsh parameter subscripts and printf math evaluation ==="
check 2 ship-bosun "echo \$HOME['\$(touch /tmp/ro-probe)']"
check 2 ship-bosun "printf '%d\\n' 'HOME[\$(touch /tmp/ro-probe)]'"
check 2 ship-bosun "echo \$#HOME['\$(touch /tmp/ro-probe)']"
check 0 ship-bosun 'echo $HOME'
check 0 ship-bosun "printf '%d\\n' 5"
check 2 ship-bosun "echo \$00['\$(touch /tmp/ro-probe)']"
check 2 ship-bosun "echo \$éq['\$(touch /tmp/ro-probe)']"
check 2 ship-bosun "printf '%d\\n' 'x=1'"
check 0 ship-bosun 'echo $0'
check 0 ship-bosun 'echo "$HOME"[x]'

echo "=== Round 5: \$\$' runs, \${…} / \$~ / \$[…] / escaped backticks, cd before the helper ==="
check 2 ship-bosun "echo \$\$'\\' ; touch /tmp/ro-probe ; echo '\\'"
check 2 ship-bosun "cat \${~:-'*(e:touch /tmp/ro-probe:)'}"
check 2 ship-bosun 'cat ${HOME:a[\`touch /tmp/ro-probe\`]}'
check 2 ship-bosun 'echo $[a[\`touch /tmp/ro-probe\`]]'
check 2 ship-bosun 'cd /tmp && python3 modules/autonomous/scripts/bosun_emit.py heartbeat x'
check 0 ship-bosun 'echo $HOME'
check 0 ship-bosun "rg 'a{2}' state/"

echo "=== Round 4: bosun_emit lane is python3 + the exact helper path, nothing else ==="
check 2 ship-bosun "python3 -c\"open('/tmp/ro-probe','w');'scripts/bosun_emit.py'\""
check 2 ship-bosun 'python3 -m modules/autonomous/scripts/bosun_emit.py heartbeat x'
check 2 ship-bosun 'python3 /tmp/x/scripts/bosun_emit.py heartbeat x'
check 2 ship-bosun 'python3 modules/autonomous/scripts/bosun_emit.py.bak heartbeat x'
check 0 ship-bosun "python3 modules/autonomous/scripts/bosun_emit.py heartbeat 'tick ok'"
check 0 ship-bosun 'python modules/autonomous/scripts/bosun_emit.py cursor {}'
check 2 ship-bosun "find . -name 'x
echo' -o -exec touch /tmp/ro-probe \\;"
check 2 ship-bosun 'git fetch-pack --exec=x .'
check 2 ship-bosun 'file/../../../usr/bin/touch /tmp/ro-probe'
check 2 ship-bosun 'gh api -X ${m:-DELETE} repos/O/R/git/refs/heads/B'
check 0 ship-bosun 'gh api repos/O/R'
check 0 ship-bosun 'git fetch origin'

echo "=== Escaped operators, empty/quoted words, tar list, parens ==="
check 2 ship-bosun 'echo \>& touch m'
check 2 ship-bosun 'echo \<& touch m'
check 2 ship-bosun "true \\<<<pwd
ls '
pwd
ls ; touch m
ls '"
check 2 ship-bosun "curl -s -H '' -w '%output{m}x' file:///dev/null"
check 2 ship-bosun "xxd -s '' README.md m"
check 2 ship-bosun "uniq -f '' in out"
check 2 ship-bosun "tar -t --us='touch m' -f a.tar"
check 2 ship-bosun 'sort (-|ls)-output=m README.md'
check 2 ship-bosun "ls & gh pr merge 5 '"
check 0 ship-bosun "uniq -f '' in"
check 0 ship-bosun "curl -s -H 'Accept: application/json' https://api.example.com"

echo "=== Non-Bosun agents pass through (ALLOW) ==="
check 0 ship-mate 'git commit -m x'
check 0 ''        'rm somefile'

echo
echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ] && echo "All bosun-bash tests passed." || { echo "FAILURES."; exit 1; }
