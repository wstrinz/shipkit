#!/bin/bash
# Test suite for validate-crew-bash.sh
# Usage: ./core/tests/test-crew-bash.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK="$SCRIPT_DIR/../hooks/validate-crew-bash.sh"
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
  local json
  json=$(jq -n --arg cmd "$cmd" '{"tool_input":{"command":$cmd}}')
  local result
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
check ALLOW 'git diff HEAD~1'
check ALLOW 'git log --oneline -5'
check ALLOW 'git show HEAD'
check ALLOW 'git branch -a'
check ALLOW 'git checkout -b test-branch'
check ALLOW 'git fetch origin'
check ALLOW 'git stash list'
check ALLOW 'git rev-parse HEAD'

echo "=== Git read ops via -C <path> (ALLOW — multi-repo ships) ==="
check ALLOW 'git -C /path/to/repo status'
check ALLOW 'git -C ../other-repo log --oneline -5'
check ALLOW 'git -C /a/b diff HEAD~1'
check ALLOW 'git -C repo show HEAD'

echo "=== Git write ops via -C <path> (BLOCK — still hits default-deny) ==="
check BLOCK 'git -C /path/to/repo commit -m x'
check BLOCK 'git -C ../other push origin main'
check BLOCK 'git -C repo reset --hard'

echo "=== Git write ops (BLOCK) ==="
check BLOCK 'git commit -m "test"'
check BLOCK 'git push origin main'
check BLOCK 'git add .'
check BLOCK 'git add -A'
check BLOCK 'git reset --hard'
check BLOCK 'git revert HEAD'
check BLOCK 'git merge feature'
check BLOCK 'git rebase main'
check BLOCK 'git cherry-pick abc123'
check BLOCK 'git clean -fd'

echo "=== Git branch/tag destructive + remote mutations (BLOCK — read-words with a write form) ==="
check BLOCK 'git branch -D feature'
check BLOCK 'git branch -d feature'
check BLOCK 'git branch -m old new'
check BLOCK 'git branch -f main HEAD~1'
check BLOCK 'git tag -d v1.0'
check BLOCK 'git remote add upstream https://example/x.git'
check BLOCK 'git remote set-url origin https://example/x.git'
check BLOCK 'git remote remove origin'
check BLOCK 'git -C /path/to/repo branch -D feature'
check BLOCK 'git -C ../other remote add evil https://example/x.git'
# The read/list forms of the same subcommands stay ALLOWED:
check ALLOW 'git branch'
check ALLOW 'git branch -l'
check ALLOW 'git branch --list'
check ALLOW 'git remote'
check ALLOW 'git remote -v'
check ALLOW 'git tag -l'

echo "=== Dev tools (ALLOW) ==="
check ALLOW 'npm test'
check ALLOW 'npm run build'
check ALLOW 'npx jest'
check ALLOW 'make build'
check ALLOW 'rake spec'
check ALLOW 'bundle exec rspec'
check ALLOW 'yarn test'

echo "=== File ops (ALLOW) ==="
check ALLOW 'cat foo.txt'
check ALLOW 'ls -la'
check ALLOW 'head -20 file.txt'
check ALLOW 'find . -name "*.js"'
check ALLOW 'grep -r "pattern" src/'
check ALLOW 'mkdir -p test/dir'
check ALLOW 'rm foo.txt'
check ALLOW 'cp src/a.js src/b.js'
check ALLOW 'mv old.js new.js'

echo "=== Destructive rm (BLOCK) ==="
check BLOCK 'rm -rf /'
check BLOCK 'rm -rf src/'
check BLOCK 'rm -r foo'
check BLOCK 'rm -fr bar'
check BLOCK 'rm --recursive dir'

echo "=== queue.md / queue-archive.md (BLOCK) ==="
check BLOCK 'cat queue.md'
check BLOCK 'echo "test" > queue.md'
check BLOCK 'cat queue-archive.md'
check BLOCK 'echo "test" >> queue-archive.md'

echo "=== queue tools write the queue without naming it (BLOCK) ==="
check BLOCK 'python3 modules/queue-split/queue_move.py --ticket X --from Ready --to Done'
check BLOCK 'python3 modules/queue-split/queue_split.py --apply'
check BLOCK './modules/queue-split/queue_split.py --apply'
check BLOCK 'queue_split.py --apply'
check BLOCK 'cd modules/queue-split && python3 queue_move.py --ticket X --from A --to B'
check ALLOW 'python3 modules/queue-split/tests/test_queue_move.py'

echo "=== gh ops (BLOCK — not on allow-list) ==="
check BLOCK 'gh pr list'
check BLOCK 'gh pr view 123'
check BLOCK 'gh issue list'
check BLOCK 'gh pr create --title "test"'
check BLOCK 'gh pr comment 123 --body "test"'
check BLOCK 'gh pr merge 123'
check BLOCK 'gh issue create --title "test"'
check BLOCK 'gh issue close 123'

echo "=== curl ==="
check ALLOW 'curl https://example.com'
check ALLOW 'curl -s https://api.example.com/data'
check BLOCK 'curl -X POST https://api.example.com/data'
check BLOCK 'curl -X DELETE https://api.example.com/resource'
check BLOCK 'curl --data "foo=bar" https://api.example.com'

echo "=== curl mutating attached/cluster/long forms (BLOCK) ==="
check BLOCK "curl -d'x=1' https://api.example.com"
check BLOCK 'curl -dx https://api.example.com'
check BLOCK 'curl -sd x https://api.example.com'
check BLOCK 'curl -sdx https://api.example.com'
check BLOCK 'curl --data=x https://api.example.com'
check BLOCK 'curl --data-binary @file https://api.example.com'
check BLOCK 'curl --data-raw "x" https://api.example.com'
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
check BLOCK 'curl --request PUT https://api.example.com'

echo "=== curl GET forms still ALLOW (no false positives) ==="
check ALLOW 'curl -I https://example.com'
check ALLOW 'curl -sL https://example.com'
check ALLOW 'curl -fsSL https://example.com'
check ALLOW 'curl -o out.json https://example.com'
check ALLOW 'curl -H "Accept: application/json" https://api.example.com'
check ALLOW 'curl -u user:pass https://api.example.com'
check ALLOW 'curl -X GET https://api.example.com'
check ALLOW 'curl -D headers.txt https://example.com'

echo "=== Pipes and chains (ALLOW) ==="
check ALLOW 'git log --oneline | head -5'
check ALLOW 'cat file.txt | grep pattern | wc -l'
check ALLOW 'ls -la && echo "done"'

echo "=== Pipes and chains (BLOCK) ==="
check BLOCK 'echo "test" && git push'
check BLOCK 'npm test && git commit -m "pass"'

echo "=== FALSE POSITIVES FIXED: trigger tokens as DATA (ALLOW) ==="
# Tokens inside quoted args of data-arg commands are prose/paths, not invocations.
check ALLOW 'grep -rn "git push" docs/'
check ALLOW 'grep -r "git commit -m" src/'
check ALLOW 'echo "git push is handled by the Mate"'
check ALLOW 'echo "rm -rf is blocked for crew"'
check ALLOW 'cat notes/git-push-runbook.md'
# Quoted alternation pipes no longer fragment the segment (reviewer instance #3 class)
check ALLOW 'grep -E "(activate|send_test)" ui/server.ts'
check ALLOW "rg 'activate|send_test|x-mcp-action' -n src/"
check ALLOW 'grep -E "a|b" file.txt | wc -l'
# Quoted separators stay one segment
check ALLOW 'echo "a && b; c"'
check ALLOW 'grep "foo; git push bar" README.md'

echo "=== TRUE POSITIVES PRESERVED: wrappers / env-prefix / substitution (BLOCK) ==="
check BLOCK "bash -c 'git push origin main'"
check BLOCK 'sh -c "git commit -m x"'
check BLOCK 'FOO=1 git push'
check BLOCK 'env FOO=1 git push origin feat'
check BLOCK 'echo ok; git push'
check BLOCK 'true && git -C /repo commit -m y'
check BLOCK 'xargs git push'
check BLOCK 'echo "$(git push)"'
check BLOCK 'echo `git commit -m x`'
check BLOCK 'git log | xargs rm -rf'
check BLOCK 'find . -name "*.txt" | xargs rm -r'

echo "=== TRUE POSITIVES PRESERVED: git writes behind options (BLOCK) ==="
check BLOCK 'git -C ../other-repo push origin feat'
check BLOCK 'git -c user.name=x commit -m y'
check BLOCK 'git --git-dir=/x/.git push origin feat'
check BLOCK 'git stash drop'
check BLOCK 'git stash pop'

echo "=== Recursive rm tightened (BLOCK — separated flags now caught) ==="
check BLOCK 'rm -v -r somedir'
check BLOCK 'rm -f -R somedir'
check BLOCK 'ls && rm -rf dir'
check ALLOW 'rm -f file.txt'
check ALLOW 'rm river.txt'

echo "=== queue.md still blocked ANYWHERE, even quoted ==="
check BLOCK 'echo "queue.md"'
check BLOCK 'grep foo queue.md'

echo "=== Edge cases: multiline / heredoc / unbalanced quotes / || chains ==="
# Multiline command — each line is a segment
check BLOCK 'git status
git push origin feat'
check ALLOW 'git status
git log --oneline'
# Heredoc-smuggled op still blocks (body lines are scanned; fail-closed)
check BLOCK 'bash <<EOF
git push origin main
EOF'
# Unbalanced quote → naive-split fallback → over-block (fail-closed)
check BLOCK 'echo "unclosed && git push'
# || chains split too
check BLOCK 'grep -q x file || git push'
check ALLOW 'grep -q x file || echo missing'
# Quoted separators + a REAL op after still block
check BLOCK 'echo "a;b" && git add .'

echo "=== W2 B1: pipe-into-interpreter stdin smuggles (BLOCK) ==="
# The payload rides as DATA in the producing segment; a bare interpreter
# segment triggers a raw deny scan of the WHOLE command.
check BLOCK "echo 'git push origin main' | sh"
check BLOCK "echo 'git commit -m x' | bash"
check BLOCK 'printf "rm -rf /tmp/x\n" | python3'
check BLOCK "echo 'git push origin main' | env bash"
check BLOCK "echo 'gh pr merge 5' | zsh"
# Interpreters stay usable when nothing hot rides the pipe
check ALLOW 'bash scripts/run_tests.sh'
check ALLOW 'echo hello | bash format.sh'
check ALLOW "bash -c 'ls -la'"
check ALLOW 'python3 test_scripts/check.py'
check ALLOW 'python3 modules/queue-split/tests/test_queue_split.py'  # module path is not the archive file

echo "=== W2 B2: backslash-newline continuations rejoin (BLOCK) ==="
check BLOCK 'git pu\
sh origin main'
check BLOCK 'rm -r\
f /tmp/x'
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

echo "=== A bare & separates commands (BLOCK the second; redirect forms stay ALLOW) ==="
check BLOCK 'ls & git push origin feat'
check BLOCK 'ls & rm -rf build'
check BLOCK 'ls &git commit -m x'
check ALLOW 'ls 2>&1 | head'
check ALLOW 'ls >&2'
check ALLOW 'ls &>/dev/null'
check ALLOW 'ls &'
# An ESCAPED redirect char does not make the next & part of a redirect.
check BLOCK 'echo \>& git push origin feat'
check BLOCK 'echo \<& git push origin feat'
# Fallback splitter (an unbalanced quote forces ship_naive_split): same & rules.
check BLOCK "ls & git push origin feat '"
check BLOCK "echo \\>& git push origin feat '"
check ALLOW "ls 2>&1 | head \"x"

echo "=== Comments, heredocs, multi-line quotes: fall back to the fail-closed split ==="
check BLOCK "true # '
ls ; git push origin feat
true # '"
check BLOCK "cat <<x
ls '
x
ls ; git push origin feat
ls '"
check ALLOW 'ls # trailing note'
# A newline inside quotes stays in its segment; on the fallback path (forced here by a
# comment) the whole command is also raw-scanned, so a split quote cannot hide a write.
check BLOCK "gh pr view 5 --json 'x
echo' -q . && gh pr comment 5 --body hi # note"
check BLOCK "ls 'x
echo' && git push origin feat"
check ALLOW "git log --format='%h
%s' -3"
# \$\$' is the PID then a plain quote: never parsed as an ANSI-C string.
check BLOCK "echo \$\$'\\' ; git push origin feat ; echo '\\'"
check BLOCK "echo \$\$\$\$'\\' ; git push origin feat ; echo '\\'"
check ALLOW 'echo $$'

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
check ALLOW 'find . -name "*.md" -exec grep -l x {} \;'
check ALLOW 'printf "a\nb"'
check ALLOW 'echo "path\to\file"'
check ALLOW 'grep -rn "\bmain\b" src/'

# A nested "…" holding a ' inside "${x:-…}" is a quote level the splitter does not model: it
# joined the next line into the echo segment, which then got anchored checks only.
D1Q="echo \"\${x:-\"a'b\"}\""
check BLOCK "$D1Q
git push origin feat
$D1Q"
check BLOCK "$D1Q
git commit -m x
$D1Q"
check BLOCK "$D1Q
gh pr merge 5
$D1Q"
check BLOCK "echo \"\$[1]\${x:-\"a'b\"}\"
git push origin feat
$D1Q"
check ALLOW 'echo "${x:-y}"
ls -la'
check ALLOW 'echo "${HOME}/x" && git status'
# After that line an escaped quote let the splitter re-sync LATER, so the payload landed in
# a segment with no ${ in it. ${, $(, $[ or a backtick inside double quotes is now unsplittable.
d2() { printf '%s\n%s\n%s\n%s\n%s' "$1" "echo x'" "ls '" "$2" "echo \\'"; }
D2B="echo \"\${x:-\"a'b\"}\""; D2S="echo \"\$(echo \"a'b\")\""; D2T="echo \"\`echo \"a'b\"\`\""
check BLOCK "$(d2 "$D2B" "git push origin feat")"
check BLOCK "$(d2 "$D2S" "git push origin feat")"
check BLOCK "$(d2 "$D2T" "git push origin feat")"
check BLOCK "$(d2 "$D2B" "gh pr comment 5 --body hi")"
check ALLOW 'echo "today is $(date)"'
check ALLOW 'echo "$HOME/x"'
# An unquoted backtick (all shells) or zsh math `$((…##'))` hides a quote from the shell but
# not from the splitter. Those are unsplittable now, and whenever an open quote joins lines
# the whole command is raw-scanned too (the joined-text floor).
D10B="echo \`echo \\\\'\`"; D11M="echo \$((1+##'))"
check BLOCK "$(d2 "$D10B" "git push origin feat")"
check BLOCK "$(d2 "$D10B" "gh pr comment 5 --body hi")"
check BLOCK "$(d2 "$D11M" "git push origin feat")"
check BLOCK "grep -n 'a
x' README.md ; echo 'b
git push origin feat
c'"
check ALLOW 'echo $((1+2))'
check ALLOW 'ls -la
git status'
check ALLOW "grep -n 'a
b' README.md"

echo ""
echo "---"
echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ] && echo "All tests passed." || exit 1
