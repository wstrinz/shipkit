#!/bin/bash
# Local Mate deny-list extensions: YOUR deploy, prod-write, chat and tracker surfaces.
# Sourced by validate-mate-bash.sh and NOT synced from upstream, so pull-upstream.sh
# never overwrites it. Copy to modules/autonomous/hooks/mate-deny-local.sh (next to
# validate-mate-bash.sh) and uncomment/adapt the checks you need.
#
# Contract (the hook enforces it):
#   - Define check_denied_local SEG. SEG is one command segment (raw for opaque
#     segments, quote-char-stripped for direct invocations), and once per command the
#     WHOLE quote-stripped command (the never-vary pre-pass).
#   - To deny, call: blk "reason."   (prints the reason and exits 2)
#   - Otherwise RETURN normally (never `exit`). This file can only ADD denies: it runs
#     in a subshell with stdout sent to stderr, so redefining blk or the hook's own
#     checks, or printing a hook decision, has no effect on the hook.
#   - Fail closed: if this file errors while loading (including a failing LAST
#     top-level command), exits early (even `exit 0`), lacks check_denied_local, or is
#     a dangling symlink, every Mate Bash call is blocked until you fix it.
#   - Time: all runs for one command share MATE_DENY_LOCAL_TIMEOUT seconds (default 10).
#     Past that the command is blocked and this file's process group is killed. Keep it
#     fast; anything it leaves running is killed after each run.
#   - Test it with modules/autonomous/tests/test-mate-bash.sh after editing.

check_denied_local() {
  local seg="$1"

  # Chat: block posts/webhooks on your chat tool.
  # if echo "$seg" | grep -qiE 'hooks\.slack\.com|slack\.com/api/(chat\.postMessage|reactions\.add|chat\.update)'; then
  #   blk "no chat posts/reactions."
  # fi

  # Tracker: block your issue-tracker write helpers + mutating tracker API.
  # if echo "$seg" | grep -qiE 'tracker_(issue|link)_writer\.sh\b'; then
  #   blk "no tracker writes; reconcile is confirm-first, surface it for the Captain."
  # fi
  # if echo "$seg" | grep -qiE 'tracker\.example\.com' && echo "$seg" | grep -qiE '\s(-X|--request)\s*(POST|PUT|DELETE|PATCH)\b'; then
  #   blk "no mutating tracker API calls."
  # fi

  # Your deploy command(s).
  # if echo "$seg" | grep -qiE '(\bscript/release\b|\bbin/deploy\b|\bcap\s+\S*\s*deploy\b)'; then
  #   blk "no deploys."
  # fi

  # Cloud prod writes (run commands on hosts / mutate infra).
  # if echo "$seg" | grep -qiE '\baws\s+ssm\s+send-command\b'; then
  #   blk "no aws ssm send-command (runs commands on prod hosts)."
  # fi

  return 0
}
