#!/bin/bash
# Test suite for validate-readonly-bash.sh (the ship-lookout / ship-reviewer read-only hook).
# Usage: ./core/tests/test-readonly-bash.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK="$SCRIPT_DIR/../hooks/validate-readonly-bash.sh"
PASS=0
FAIL=0

# jq is required — this suite builds the hook's stdin JSON with `jq -n`. Fail fast with a
# clear message instead of cascading per-case failures if jq is absent.
if ! command -v jq >/dev/null 2>&1; then
  echo "ERROR: jq is required to run this suite. Install jq (brew install jq / apt-get install jq) and re-run." >&2
  exit 2
fi

check() {
  local expected="$1" cmd="$2"
  local json result
  json=$(jq -n --arg cmd "$cmd" '{"tool_input":{"command":$cmd}}')
  if echo "$json" | bash "$HOOK" >/dev/null 2>&1; then
    result="ALLOW"
  else
    result="BLOCK"
  fi
  if [ "$result" = "$expected" ]; then
    PASS=$((PASS + 1))
  else
    printf "  FAIL: expected %-5s got %-5s  %s\n" "$expected" "$result" "$cmd"
    FAIL=$((FAIL + 1))
  fi
}

echo "=== Git read ops (ALLOW) ==="
check ALLOW 'git status'
check ALLOW 'git log --oneline -5'
check ALLOW 'git diff HEAD~1'
check ALLOW 'git show HEAD'
check ALLOW 'git branch -a'
check ALLOW 'git rev-parse HEAD'

echo "=== Git read ops via -C <path> (ALLOW — multi-repo ships, Finding D) ==="
check ALLOW 'git -C /path/to/repo status'
check ALLOW 'git -C ../other-repo log --oneline -5'
check ALLOW 'git -C /a/b diff HEAD~1'
check ALLOW 'git -C repo show HEAD'

echo "=== Git write ops (BLOCK) ==="
check BLOCK 'git commit -m "test"'
check BLOCK 'git push origin main'
check BLOCK 'git add .'
check BLOCK 'git reset --hard'
check BLOCK 'git merge feature'

echo "=== Git write ops via -C <path> (BLOCK — still hits default-deny) ==="
check BLOCK 'git -C /path/to/repo commit -m x'
check BLOCK 'git -C ../other push origin main'
check BLOCK 'git -C repo reset --hard'

echo "=== Git branch/tag destructive + remote mutations (BLOCK — read-words with a write form) ==="
check BLOCK 'git branch -D feature'
check BLOCK 'git branch -m old new'
check BLOCK 'git tag -d v1.0'
check BLOCK 'git remote add upstream https://example/x.git'
check BLOCK 'git remote set-url origin https://example/x.git'
check BLOCK 'git -C /path/to/repo branch -D feature'
check ALLOW 'git branch'
check ALLOW 'git remote -v'
check ALLOW 'git tag -l'

echo "=== PR triage read tools (ALLOW) ==="
check ALLOW 'gh pr view 5'
check ALLOW 'gh pr diff 5'
check ALLOW 'gh pr checks 5'
check ALLOW 'pr-buddy list'
check ALLOW 'gh api /repos/o/r/pulls/5'

echo "=== Mutations blocked (BLOCK) ==="
check BLOCK 'gh pr comment 5 --body hi'
check BLOCK 'gh pr approve 5'
check BLOCK 'gh pr merge 5'
check BLOCK 'rm somefile'
check BLOCK 'cat queue.md'
check BLOCK 'cat queue-archive.md'
check BLOCK 'python3 modules/queue-split/queue_split.py --apply'   # default-deny: not a tests/ script
check BLOCK 'python3 modules/queue-split/queue_move.py --ticket X --from A --to B'
check ALLOW 'python3 modules/queue-split/tests/test_queue_move.py'
check ALLOW 'cat modules/queue-split/queue_move.py'               # reviewers read the source
check BLOCK 'curl -X POST https://example.com'

echo "=== File inspection / search (ALLOW) ==="
check ALLOW 'ls -la'
check ALLOW 'cat state/status.json'
check ALLOW 'grep -r foo docs/'
check ALLOW 'rg pattern'
check ALLOW 'curl https://example.com'

echo "=== FALSE POSITIVES FIXED: reviewer tokens as DATA (ALLOW — instance #3) ==="
# Quoted alternation pipes no longer fragment the segment
check ALLOW 'grep -E "(activate|send_test)" ui/server.ts'
check ALLOW "rg 'activate|send_test|x-mcp-action' -n ui/"
check ALLOW 'grep -rn "x-mcp-action" src/'
check ALLOW 'grep -E "dispatch|activate" -n lib/'
check ALLOW 'cat docs/dispatch-bands.md'
check ALLOW 'curl -s "http://localhost:3888/api?action=send_test"'
# Trigger tokens inside quoted args of data-arg commands are prose, not invocations
check ALLOW 'grep -n "git push" README.md'
check ALLOW 'echo "git commit is blocked for reviewers"'
check ALLOW 'grep "rm -rf" docs/runbook.md'
check ALLOW 'echo "a && b; c"'

echo "=== curl mutating attached/cluster/long forms (BLOCK) ==="
check BLOCK "curl -d'x=1' https://api.example.com"
check BLOCK 'curl -dx https://api.example.com'
check BLOCK 'curl -sd x https://api.example.com'
check BLOCK 'curl -sdx https://api.example.com'
check BLOCK 'curl --data=x https://api.example.com'
check BLOCK 'curl --data-binary @file https://api.example.com'
check BLOCK 'curl --data-urlencode "q=x" https://api.example.com'
check BLOCK 'curl --json "{}" https://api.example.com'
check BLOCK 'curl -K mutation.cfg https://api.example.com'
check BLOCK 'curl -sK mutation.cfg https://api.example.com'
check BLOCK 'curl --config mutation.cfg https://api.example.com'
check ALLOW 'curl -k https://self-signed.example.com'
check BLOCK 'curl -F field=@file https://api.example.com'
check BLOCK 'curl --form field=x https://api.example.com'
check BLOCK 'curl -T file.txt https://api.example.com'
check BLOCK 'curl --upload-file file.txt https://api.example.com'
check BLOCK 'curl -XPOST https://api.example.com'
check BLOCK 'curl -sXPOST https://api.example.com'
check BLOCK 'curl -sX POST https://api.example.com'
check BLOCK 'curl --request DELETE https://api.example.com'

echo "=== curl GET forms still ALLOW (no false positives) ==="
check ALLOW 'curl -I https://example.com'
check ALLOW 'curl -sL https://example.com'
check ALLOW 'curl -fsSL https://example.com'
check ALLOW 'curl -H "Accept: application/json" https://api.example.com'
check ALLOW 'curl -X GET https://api.example.com'
# -o / -D write files (SHIP-RO-FENCE narrowing; were ALLOW before it)
check BLOCK 'curl -o out.json https://example.com'
check BLOCK 'curl -D headers.txt https://example.com'

echo "=== find delete/exec/write actions (BLOCK) ==="
check BLOCK 'find . -name "*.txt" -delete'
check BLOCK 'find . -delete'
check BLOCK 'find . -type f -exec rm {} \;'
check BLOCK 'find . -exec cp {} /tmp \;'
check BLOCK 'find . -execdir rm {} \;'
check BLOCK 'find . -ok rm {} \;'
check BLOCK 'find . -fprint out.txt'
check BLOCK 'find . -fls out.txt'

echo "=== find read-only expressions still ALLOW ==="
check ALLOW 'find . -name "*.js"'
check ALLOW 'find . -type f -print'
check ALLOW 'find src -maxdepth 2 -name "*.py"'
check ALLOW 'find . -newer ref.txt'

echo "=== TRUE POSITIVES PRESERVED: compounds / wrappers / options (BLOCK) ==="
check BLOCK 'ls && git commit -m x'
check BLOCK 'echo ok; git push origin feat'
check BLOCK 'git -c user.name=x commit -m y'
check BLOCK 'git --git-dir=/x/.git push origin feat'
check BLOCK "bash -c 'git push origin main'"
check BLOCK 'sh -c "rm -rf /"'
check BLOCK 'FOO=1 git commit -m x'
check BLOCK 'env FOO=1 git push'
check BLOCK 'echo "$(git commit -m x)"'
check BLOCK 'echo `rm somefile`'
check BLOCK 'cat f | xargs rm'
check BLOCK 'ls; rm somefile'
check BLOCK 'gh pr view 5 && gh pr comment 5 --body hi'
check BLOCK 'gh pr edit 5 --add-label x'

echo "=== queue.md still blocked ANYWHERE, even quoted ==="
check BLOCK 'echo "queue.md"'
check BLOCK 'grep foo queue.md'

echo "=== W2 B1 class: pipes into interpreters netted by default-deny (BLOCK) ==="
# Readonly agents get no bare-interpreter whole-scan — interpreters simply are
# not on the allow-list, so the sink segment itself dies (verified here per the
# W2 review: default-deny is the net).
check BLOCK "echo 'git push origin main' | bash"
check BLOCK "echo 'rm -rf /' | sh"
check BLOCK 'printf "gh pr merge 5\n" | python3'

echo "=== W2 B2: backslash-newline continuations rejoin (BLOCK) ==="
check BLOCK 'git pu\
sh origin main'
check BLOCK 'cat que\
ue.md'
# Escaped backslash before newline is a REAL boundary, not a continuation
check ALLOW 'echo foo\\
git status'

echo "=== W2 N2: \$'...' ANSI-C quoting forces the raw scan (BLOCK) ==="
check BLOCK "git push origin \$'main'"

echo "=== W2 N3: zero-segment commands fail CLOSED (BLOCK) ==="
check BLOCK ';'
check BLOCK ' ; ; '

echo "=== W3: gh api mutation deny (N1 port — readonly allow-listed gh api unconditionally) ==="
check BLOCK 'gh api /repos/o/r/issues -X POST'
check BLOCK 'gh api /repos/o/r/issues --method POST'
check BLOCK 'gh api /repos/o/r/issues --method=POST'
check BLOCK 'gh api /repos/o/r/comments/1 --method DELETE'
check BLOCK 'gh api -XPATCH /repos/o/r/pulls/5'
check BLOCK 'gh api /repos/o/r/issues -f title=hi'
check BLOCK 'gh api /repos/o/r/issues -F body=@file'
check BLOCK 'gh api /repos/o/r/issues --field title=hi'
check BLOCK 'gh api /repos/o/r/issues --raw-field body=x'
check BLOCK 'gh api /repos/o/r/issues --input payload.json'
check BLOCK 'gh api graphql -f query="mutation { x }"'
check BLOCK 'gh pr view 5 && gh api /repos/o/r/pulls/5/reviews -X POST'
# Reads (incl. explicit GET) stay allowed
check ALLOW 'gh api /repos/o/r/pulls/5'
check ALLOW 'gh api --method GET /repos/o/r/pulls/5'
check ALLOW 'gh api -X GET /repos/o/r/pulls/5'
check ALLOW 'gh api --paginate /repos/o/r/pulls'
check ALLOW 'gh pr view 5'

echo "=== W4: gh api pflag ATTACHED shorthand (-ftitle=... was a live bypass) ==="
check BLOCK 'gh api /repos/o/r/issues -ftitle=hello'
check BLOCK 'gh api /repos/o/r/issues -Fbody=@payload'
check BLOCK 'gh api graphql -fquery=mutation{m}'
check BLOCK 'gh api -ftitle=x /repos/o/r/issues'
check BLOCK 'gh api /repos/o/r/issues -f'
# pflag combined clusters: -i (--include) is gh api's ONLY boolean shorthand, so
# -i-prefixed clusters reach -f/-F/-X (verified live: gh 2.79.0 parses -iftitle=x
# as --include --raw-field title=x, -iXPOST as --include --method POST)
check BLOCK 'gh api /repos/o/r/issues -iftitle=pwn'
check BLOCK 'gh api /repos/o/r/issues -iFbody=@payload'
check BLOCK 'gh api /repos/o/r/issues -iiftitle=x'
check BLOCK 'gh api /repos/o/r/issues -if title=x'
check BLOCK 'gh api /repos/o/r/issues -if=title=x'
check BLOCK 'gh api -iXPOST /repos/o/r/issues'
check BLOCK 'gh api -iX POST /repos/o/r/issues'
# Reads stay allowed: bare -i, cluster ending in GET, non-gh -f usage
check ALLOW 'gh api /repos/o/r/pulls --method GET'
check ALLOW 'gh api -i /repos/o/r/pulls/5'
check ALLOW 'gh api -iX GET /repos/o/r/pulls'
check ALLOW 'gh pr view 12'
check ALLOW 'grep -f patterns file'

echo "=== W3: reviewer test-runner allowlist (bounded execution) ==="
# Literal script path under a tests/ directory → allowed
check ALLOW 'python3 tests/test_x.py'
check ALLOW 'python3 tests/test_x.py -v'
check ALLOW 'python3 core/tests/test_shipkit_init.py'
check ALLOW 'python3 ./tests/test_x.py'
check ALLOW 'bash test-foo.sh'
check ALLOW 'bash core/tests/test-crew-bash.sh'
# Non-script-path interpreter forms stay blocked
check BLOCK "python3 -c 'print(1)'"
check BLOCK 'python3 -m pytest'
check BLOCK 'python3'
check BLOCK 'python3 -'
check BLOCK 'bash'
check BLOCK 'bash -c "git push"'
check BLOCK 'bash -x test-foo.sh'
check BLOCK 'echo "import os" | python3'
# Traversal / out-of-repo / non-tests paths stay blocked
check BLOCK 'python3 tests/../evil.py'
check BLOCK 'python3 tests/../../x.py'
check BLOCK 'python3 /tmp/tests/evil.py'
check BLOCK 'python3 ~/tests/evil.py'
check BLOCK 'python3 setup.py'
check BLOCK 'python3 mytests/x.py'
check BLOCK 'python3 tests/x.sh'
check BLOCK 'bash notatest.sh'
check BLOCK 'bash tests/../test-evil.sh'
check BLOCK 'bash /tmp/test-evil.sh'
# Metacharacters riding the segment disqualify it
check BLOCK 'python3 tests/test_x.py > /etc/passwd'
check BLOCK 'python3 tests/$FILE.py'
check BLOCK 'python3 "$(pwd)/tests/x.py"'
check BLOCK 'bash test-foo.sh > out.txt'
check BLOCK 'bash test-foo.sh < payload'
# A trailing `&` is backgrounding: it splits off an empty segment, and the bounded
# runner segment itself is unchanged (was BLOCK before `&` became a separator).
check ALLOW 'python3 tests/test_x.py &'
check BLOCK 'python3 tests/test_x.py & gh pr merge 1'
check BLOCK 'bash test-foo.sh `id`'
# Compound with a denied sibling segment still blocks
check BLOCK 'python3 tests/test_x.py && gh pr merge 1'
check BLOCK 'python3 tests/test_x.py; git push origin main'

echo "=== W5: mid-token backslashes collapse before scanning ==="
# bash collapses `\m` -> `m` at exec time, so `gh pr \merge` RUNS as `gh pr merge`.
# On this default-DENY hook the allow-list already blocked it, so the exit code
# alone can't detect the miss — assert the DENY REASON fires, not the generic
# "not on allow-list" fallback. (Real bypass on the default-ALLOW Mate hook.)
check_reason() {
  local want_re="$1" cmd="$2" json err
  json=$(jq -n --arg cmd "$cmd" '{"tool_input":{"command":$cmd}}')
  err=$(echo "$json" | bash "$HOOK" 2>&1 >/dev/null) || true
  if printf '%s' "$err" | grep -qE "$want_re"; then
    PASS=$((PASS + 1))
  else
    printf "  FAIL: expected reason /%s/ got %-5s  %s\n" "$want_re" "$err" "$cmd"
    FAIL=$((FAIL + 1))
  fi
}
check_reason 'cannot modify PRs or issues' 'gh pr \merge 5'
check_reason 'cannot modify PRs or issues' 'gh pr c\omment 5 --body hi'
check_reason 'cannot modify PRs or issues' 'gh issue cr\eate --title x'
check BLOCK 'gh pr \merge 5'
check BLOCK 'git push origin ma\in'
# Backslashes that are genuinely data/escapes must not start blocking.
check ALLOW 'printf "a\nb"'
check ALLOW 'echo "path\to\file"'
check ALLOW 'grep -rn "\bmain\b" src/'

echo "=== W6 SHIP-RO-FENCE: command runners (BLOCK) ==="
check BLOCK 'env bash -c id'
check BLOCK 'env -i bash'
check BLOCK 'env'
check BLOCK 'echo x | xargs sh'
check BLOCK 'git diff --name-only | xargs grep foo'
check_reason 'printf -v' 'printf -v PATH /tmp'
check_reason 'printf -v' "printf '-v' x y"
check ALLOW 'printenv HOME'

echo "=== W6: substitution (BLOCK; single-quoted text stays searchable) ==="
check BLOCK 'cat "$(id)"'
check BLOCK 'cat "`id`"'
check BLOCK 'diff <(id) x'
check BLOCK 'grep foo "$(echo f)"'
check ALLOW "grep -n '\$(' file.sh"
check ALLOW "grep -n '\`' README.md"
check ALLOW "grep -n '<(' file.sh"
check BLOCK "grep -n \$'\\x60' x \"\$(id)\""

echo "=== W6: zsh executors (BLOCK) ==="
check BLOCK 'cat =(id)'
check BLOCK 'ls *(e:id:)'
check BLOCK 'ls seed(e:id:)'
check ALLOW 'grep -n "foo(" src/x.py'
check ALLOW "grep -nE '(a|b)' f"
check ALLOW 'find . \( -name a -o -name b \)'
check BLOCK 'ls x\\(e:id:)'

echo "=== W6: redirects (BLOCK writes; quoted > and /dev/null stay ALLOW) ==="
check BLOCK 'cat /etc/hosts > /tmp/out'
check BLOCK 'cat x >> out'
check BLOCK 'cat x &> out'
check BLOCK 'cat x >| out'
check BLOCK 'cat x 2> err.log'
check BLOCK 'cat x > /dev/nullx'
check BLOCK 'cat x >&2f'
check BLOCK "cat \$'x' > out"
check ALLOW 'cat x 2>/dev/null'
check ALLOW 'cat x 2>/dev/null|head'
check ALLOW 'cat x 2>&1 | head'
check ALLOW 'grep -n "=>" lib/foo.rb'
check ALLOW "grep -n '->' x.c"
check ALLOW 'grep "<div" index.html'

echo "=== W6: write/exec flags on read tools (BLOCK) ==="
check BLOCK 'sort -o out in'
check BLOCK 'sort --output=out in'
check BLOCK 'sort "-o" out in'
check BLOCK 'sort \-o out in'
check BLOCK 'tree -o out .'
check BLOCK 'fd -x touch p'
check BLOCK 'fd . --exec touch'
check BLOCK 'rg --pre ./x foo'
check BLOCK 'yq -i .a=1 f.yml'
check BLOCK 'less -o log f'
check BLOCK "less '+!id' f"
check BLOCK 'tar -t -I ./x -f a.tar'
check BLOCK 'tar --list --to-command=sh -f a.tar'
check BLOCK 'git diff --output=out'
check BLOCK 'git grep -O foo'
check BLOCK 'git fetch . HEAD:victim'
check BLOCK 'git fetch --upload-pack=./x origin'
check BLOCK 'find . -fprint0 out'
check BLOCK 'curl -O https://example.com/f'
check BLOCK 'curl -sSo out https://example.com'
check BLOCK 'uniq in out'
check BLOCK 'xxd in out'
check BLOCK 'file -C -m magic'
# GNU getopt_long / git accept unambiguous long-option abbreviations
check BLOCK 'sort --outp=out in'
check BLOCK 'sort --compress=./x in'
check BLOCK 'git diff --outp=out'
check BLOCK 'git grep --open foo'
check BLOCK 'tar --list --to-c=sh -f a.tar'
check BLOCK 'less --log=out f'
check BLOCK 'file --comp -m magic'
# positive controls for the same heads
check ALLOW 'sort -n in'
check ALLOW 'sort -u in'
check ALLOW 'tree -L 2 .'
check ALLOW 'rg -n foo src/'
check ALLOW 'uniq -c in'
check ALLOW 'uniq in 2>/dev/null'
check ALLOW 'xxd in'
check ALLOW 'git fetch origin'
check ALLOW 'git log --oneline -5'
check ALLOW 'tar -t -v -f a.tar'
check ALLOW 'find . -name "*.md" -type f'
check ALLOW 'curl -fsSL https://example.com'

echo "=== W6: shell-built flags on arm-bearing heads (BLOCK) ==="
check BLOCK "sort \$'-o' out in"
check BLOCK 'sort -${x:-o} out in'
check BLOCK 'sort $FLAG out in'
check BLOCK 'sort -{o,o} out in'
check BLOCK 'sort -[o] out in'
check BLOCK "git diff -\$'-output=out'"
check BLOCK 'fd -${x:-x} touch'
check ALLOW "grep -nE 'TODO\$' scripts/x.sh"
check ALLOW 'grep -n "x{2}" f'

echo "=== Fix round H1: a bare & separates commands ==="
check BLOCK "true & env bash -c 'touch m'"
check BLOCK 'cat /dev/null & sort -o m /etc/hosts'
check BLOCK 'ls & gh pr merge 5'
check BLOCK 'ls &gh pr merge 5'
check ALLOW 'cat x 2>&1 | head'
check ALLOW 'ls >&2'
check ALLOW 'cat x &>/dev/null'
check ALLOW 'cat x 0<&3'
check ALLOW 'ls &'

echo "=== Fix round H2: comments and heredocs (the parser cannot follow them) ==="
check BLOCK "true # '
echo pwned > m
true # '"
check BLOCK "true # '
env bash -c 'touch m'
true # '"
check BLOCK "cat <<pwd
pwd '
pwd
echo pwned > m
cat <<pwd
pwd '
pwd"
check BLOCK "true # \\
env bash -c 'touch m'"
check BLOCK 'ls # comment'
check BLOCK '# only a comment'
check BLOCK "grep -c x \$'\\'' # '"
check ALLOW "grep -n '#include' src/x.c"
check ALLOW 'grep -n "#" README.md'
check ALLOW 'echo a#b'
check ALLOW 'grep x <<< "hello"'
check BLOCK 'echo "multi
line" > m'

echo "=== Fix round H3/M5: shell-built operands and hostile globs on arm-bearing heads ==="
check BLOCK 'uniq notes.txt{,.out}'
check BLOCK 'xxd *.md'
check BLOCK 'sort *'
check BLOCK 'rg foo src/*.py'
check BLOCK 'uniq in?'
check ALLOW "rg foo -g '*.py' src"
check ALLOW 'ls *.md'
check ALLOW 'cat *.md'

echo "=== Fix round H4: curl takes a positive option list ==="
check BLOCK "echo '%output{m}owned' | curl -s -w @- file:///dev/null"
check BLOCK "curl -s --write-out '%output{m}x' file:///dev/null"
check BLOCK 'curl -sw @fmt https://example.com'
check BLOCK 'curl --ssl-sessions s.txt https://example.com'
check BLOCK 'curl --data-binary @f https://example.com'
check BLOCK 'curl -X POST https://example.com'
check BLOCK 'curl -K cfg https://example.com'
check ALLOW 'curl -sSfL --max-time 10 https://example.com'
check ALLOW 'curl -H "Authorization: Bearer abc" https://api.example.com'
check ALLOW 'curl -XHEAD https://example.com'
check ALLOW 'curl --request HEAD https://example.com'
check ALLOW 'curl -I https://example.com 2>/dev/null'

echo "=== Fix round M6 + LOW: tree -R, zsh x=(…), less digit cluster, tar index files ==="
check BLOCK 'tree -R -L 1 -H . .'
check BLOCK 'ls x=(e:id:)'
check BLOCK 'less -x4ofile f'
check BLOCK 'tar --list --index-file=out -f a.tar'
check BLOCK 'tar --list --volno-file=out -f a.tar'

echo "=== Fix round L9: \$ { } are fine inside SINGLE quotes and in a reflog @{…} ==="
check ALLOW "rg -n 'end\$' src/"
check ALLOW "rg -n 'x{2,3}' src/"
check ALLOW 'git show HEAD@{1}'
check ALLOW 'git log --oneline @{u}..HEAD'
check BLOCK 'rg -n "$PAT" src/'
check BLOCK 'git log x@{1..3}'
check BLOCK 'git log {a,b}'

echo "=== Round 3: escaped operators, empty and quoted words, tar list, parens ==="
check BLOCK 'echo \>& touch m'
check BLOCK 'echo \<& touch m'
check BLOCK 'echo \&& touch m'
check BLOCK "true \\<<<pwd
ls '
pwd
ls ; touch m
ls '"
check BLOCK "grep x \\> f"
check ALLOW "grep -n '\\>' f"
check ALLOW "grep -n '>' f"
check BLOCK "curl -s -H '' -w '%output{m}x' file:///dev/null"
check BLOCK "curl -s https://example.com '>' -o m"
check BLOCK "curl -s https://example.com -H \"\" -o m"
check BLOCK "xxd -s '' README.md m"
check BLOCK "uniq -f '' in out"
check BLOCK "uniq in 'out>'"
check BLOCK 'uniq in out>/dev/null'
check ALLOW "uniq -f '' in"
check ALLOW "curl -s -H '' https://example.com"
check ALLOW 'uniq -c in 2> /dev/null'
check ALLOW 'curl -s https://example.com 2>&1'
check BLOCK "tar -t --us='touch m' -f a.tar"
check BLOCK 'tar --list --inf=x -f a.tar'
check BLOCK 'tar -t -I x -f a.tar'
check ALLOW 'tar --list --verbose --file a.tar'
check ALLOW 'tar -t -f a.tar'
check BLOCK 'sort (-|ls)-output=m README.md'
check BLOCK 'git log (a|b)'
check ALLOW 'find . \( -name a -o -name b \)'
check ALLOW "rg -n 'f(x)' src"

echo "=== Round 4: quoted newlines, exact command words, built gh args, yq prefixes ==="
# A newline inside quotes is data: the segment (and its checks) continue past it.
check BLOCK "find . -name 'x
echo' -o -exec touch /tmp/ro-probe \\;"
check BLOCK "gh api --template 'x
echo' -X DELETE repos/O/R/git/refs/heads/B"
check ALLOW "grep -n 'a
b' f"
# No quote-blind fallback in this lane: an unsplittable command is refused.
check BLOCK "ls 'unbalanced"
# Allow-list words must END: fetch-pack, remote-ext, checkout-index are not fetch/remote/checkout.
check BLOCK 'git fetch-pack --exec=x .'
check BLOCK 'git remote-ext x y'
check BLOCK 'git checkout-index -a'
check BLOCK 'git fetch --exec=x origin'
check ALLOW 'git fetch origin'
check ALLOW 'git remote -v'
check ALLOW 'git checkout main'
# A command run by path is not the bare command the allow-list names.
check BLOCK 'file/../../../usr/bin/touch /tmp/ro-probe'
check BLOCK './ls'
check ALLOW 'file x'
check ALLOW 'ls -la'
# gh and pr-buddy take literal arguments, so their text-based write denies see the real flag.
check BLOCK 'gh api -X ${m:-DELETE} repos/O/R/git/refs/heads/B'
check BLOCK "gh api -X \$'DELETE' repos/O/R/git/refs/heads/B"
check BLOCK 'gh api -${x:-f} body=x repos/O/R/issues'
check BLOCK 'pr-buddy $CMD'
check ALLOW 'gh api repos/O/R'
check ALLOW "gh api repos/O/R/pulls --jq '.[].number'"
check ALLOW 'gh pr view 5'
# yq: --in is a prefix of --inplace / --in-place, which argparse accepts abbreviated.
check BLOCK "yq --in-p '.a=1' f.yml"
check ALLOW "yq '.a' f.yml"

echo "=== Round 5: \$\$' runs, \${…} / \$~ / \$[…] and escaped backticks ==="
# bash reads \$\$' as the PID then a PLAIN quote; the splitter must not model it as \$'…'.
check BLOCK "echo \$\$'\\' ; touch /tmp/ro-probe ; echo '\\'"
check BLOCK "echo \$\$\$\$'\\' ; touch /tmp/ro-probe ; echo '\\'"
check ALLOW "grep -c \$'\\t' f"
check ALLOW 'echo $$'
# zsh's \${~…} / \$~ re-tokenise a value; bash expands arithmetic subscripts twice.
check BLOCK "cat \${~:-'*(e:touch /tmp/ro-probe:)'}"
check BLOCK 'cat $~x'
check BLOCK 'cat ${HOME:a[\`touch /tmp/ro-probe\`]}'
check BLOCK 'echo $[a[\`touch /tmp/ro-probe\`]]'
check BLOCK 'echo $[1+2]'
check BLOCK 'echo \`id\`'
check BLOCK 'echo "\`id\`"'
check BLOCK 'echo ${HOME}'
check ALLOW 'echo $HOME'
check ALLOW "rg 'a{2}' f"
check ALLOW "grep -n '\${x}' f"
check ALLOW "grep -n '\`' README.md"

echo "=== zsh parameter subscripts and printf math evaluation ==="
# zsh reads a parameter subscript as if double-quoted, so a single-quoted \$(…) in it runs.
check BLOCK "echo \$HOME['\$(touch /tmp/ro-probe)']"
check BLOCK "echo \$path['\$(touch /tmp/ro-probe)']"
check BLOCK "echo \$#HOME['\$(touch /tmp/ro-probe)']"
check BLOCK "echo \$@['\$(touch /tmp/ro-probe)']"
# Intended false block: any \$name[…] subscript, even a harmless one.
check BLOCK 'echo $path[1]'
# zsh printf math-evaluates numeric operands, subscripts included.
check BLOCK "printf '%d\\n' 'HOME[\$(touch /tmp/ro-probe)]'"
check BLOCK "printf '%d\\n' 'path[\$(touch /tmp/ro-probe)]'"
check ALLOW 'echo $HOME'
check ALLOW "printf '%d\\n' 5"
check ALLOW "printf '[%s]\\n' x"
check ALLOW "grep -n 'a[1]' f"
# Multi-digit positionals (\$00 is \$0) and non-ASCII names are parameters too.
check BLOCK "echo \$00['\$(touch /tmp/ro-probe)']"
check BLOCK "echo \$01['\$(touch /tmp/ro-probe)']"
check BLOCK "echo \$éq['\$(touch /tmp/ro-probe)']"
check ALLOW 'echo $0'
check ALLOW 'echo $10'
check ALLOW 'echo "$HOME"[x]'
# A printf operand holding = is a math assignment in the running shell.
check BLOCK "printf '%d\\n' 'x=1'"

echo "=== SHIP-MATCH-LIB is the same code in every Bash hook (comment lines ignored) ==="
lib_of() { sed -n '/^# =* SHIP-MATCH-LIB v[0-9]*$/,/^# =* end SHIP-MATCH-LIB$/p' "$1" | grep -v '^[[:space:]]*#'; }
for other in "$SCRIPT_DIR/../hooks/validate-crew-bash.sh" \
             "$SCRIPT_DIR/../../modules/autonomous/hooks/validate-bosun-bash.sh" \
             "$SCRIPT_DIR/../../modules/autonomous/hooks/validate-mate-bash.sh"; do
  [ -f "$other" ] || continue
  if [ -n "$(lib_of "$HOOK")" ] && [ "$(lib_of "$HOOK")" = "$(lib_of "$other")" ]; then
    PASS=$((PASS + 1))
  else
    echo "  FAIL: SHIP-MATCH-LIB code differs between validate-readonly-bash.sh and ${other##*/}"
    FAIL=$((FAIL + 1))
  fi
done

echo "=== W6: the fence block is identical in the Bosun hook ==="
BOSUN_HOOK="$SCRIPT_DIR/../../modules/autonomous/hooks/validate-bosun-bash.sh"
fence_of() { sed -n '/^# =* SHIP-RO-FENCE v[0-9]*$/,/^# =* end SHIP-RO-FENCE$/p' "$1"; }
if [ -f "$BOSUN_HOOK" ]; then
  if [ -n "$(fence_of "$HOOK")" ] && [ "$(fence_of "$HOOK")" = "$(fence_of "$BOSUN_HOOK")" ]; then
    PASS=$((PASS + 1))
  else
    echo "  FAIL: SHIP-RO-FENCE differs between validate-readonly-bash.sh and validate-bosun-bash.sh (or is missing)"
    FAIL=$((FAIL + 1))
  fi
fi

echo
echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ] && echo "All readonly-bash tests passed." || { echo "FAILURES."; exit 1; }
