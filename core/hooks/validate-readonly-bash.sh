#!/bin/bash
# Ship readonly agent allow-list bash hook
# For ship-reviewer and ship-lookout subagents.
# Only allows read-only commands. Default is DENY.
#
# Design: deny-list runs first (clear error messages for common mistakes),
# then allow-list catches everything else. Default is DENY.
#
# PATTERN ANCHORING (SHIP-HOOK-PATTERN-ANCHORING): the command is split into
# segments QUOTE-AWARELY — so a reviewer's `grep -E "(activate|send_test)" f`
# is ONE grep segment, not a fragment starting at `send_test)"` that fails the
# allow-list. Deny patterns are anchored to the segment's INVOKED command when
# that command is a known data-arg binary (`grep "git push" README` passes);
# wrapper/interpreter/substitution segments keep the ORIGINAL raw substring scan.
# The allow-list is unchanged and still default-DENY.
#
# W2 (max-scrutiny review fixes): backslash-newline continuations are collapsed
# BEFORE scanning (B2); $'…' quoting forces the raw scan (N2); zero segments
# fail CLOSED (N3). No bare-interpreter whole-scan is needed here: interpreters
# are not on this allow-list, so `… | bash` already dies on default-deny
# (proven by tests).
#
# W3 (re-gate follow-ups): gh api segments now carry the mate hook's N1
# mutation deny (mutating -X/--method + implicit-POST field/body flags — this
# hook allow-lists gh api, so the deny must live here too); and a BOUNDED
# test-runner allowance (see ro_test_runner_allowed) lets reviewers execute
# repo test scripts instead of verifying by reading only.
#
# W6 (SHIP-RO-FENCE, the first change that NARROWS this hook): `env` and `xargs`
# leave the allow-list; a bare `&` separates segments; a shared fence denies
# substitution, zsh executors, comments, heredocs, file redirects and the write/exec
# flags of read tools. See the SHIP-RO-FENCE block.
# Still NOT read-only: `git checkout`/`switch` change the working tree, `git branch
# <name>` / `git tag <name>` create refs, `git fetch` updates remote-tracking refs, and
# `pr-buddy` is allowed whole. Narrow them if your reviewers do not need them.

# jq DEPENDENCY GUARD (fail CLOSED): every gate below parses the PreToolUse stdin
# with jq. Without jq the parse yields empty, the agent-type/command checks no-op,
# and the hook exits 0 — SILENT ZERO ENFORCEMENT. Refuse to run instead: exit 2
# (fail CLOSED) with a loud message. shipkit_init.py's preflight asserts jq is on
# PATH at install, so a correctly-installed ship never reaches this.
if ! command -v jq >/dev/null 2>&1; then
  echo "Blocked: ${0##*/} requires jq, which is not on PATH. Install jq (brew install jq / apt-get install jq / winget install jqlang.jq) — failing CLOSED to avoid silent zero enforcement of the Ship hooks." >&2
  exit 2
fi

INPUT=$(cat)
COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty')

if [ -z "$COMMAND" ]; then
  exit 0
fi

# ============================================================ SHIP-MATCH-LIB v2
# Shared segment-matching helpers. DUPLICATED into every validate-*-bash.sh hook —
# hooks must stay SELF-CONTAINED single files (installs invoke them in-place as
# `bash <abs-path>`; a missing sourced sibling would error the hook, and a non-2
# hook error FAILS OPEN). If you change this block, change it in ALL hooks
# (grep for SHIP-MATCH-LIB). bash-3.2 + POSIX-awk compatible (macOS + Git-Bash).

# Collapse backslash-newline line continuations BEFORE any scanning (W2 fix B2):
# the shell rejoins `git push origin \`⏎`main` into ONE command, so the scanner
# must too — a plain newline split let the halves dodge every pattern. REMOVAL
# (not a space) mirrors shell semantics, so mid-word smuggles (`git pu\`⏎`sh`)
# rejoin as well. Only an ODD run of backslashes continues a line; an escaped
# backslash before a newline stays a real boundary. Quote-blind on purpose:
# inside single quotes this only MERGES data into one segment (never splits),
# which can only ADD matches on the deny side — fail-closed direction.
ship_collapse_continuations() {
  printf '%s\n' "$1" | perl -0777 -pe 's/(?<!\\)((?:\\\\)*)\\\n/$1/g'
}

# Quote-aware split: one segment per line, splitting on UNQUOTED && || | ; & and
# newlines. A newline INSIDE quotes is data, so it stays in its segment (as a space).
# ANSI-C $'…' is modelled (\' does not close it). Exit 3 when this parser KNOWS it
# cannot follow the shell; the caller must then fail closed (the read-only hooks
# refuse; crew and Mate fall back to ship_naive_split PLUS a whole-command raw scan):
# unbalanced quotes, an unquoted `#` starting a word (a comment: a quote char inside it
# desyncs the parse), an unquoted `<<` heredoc (its body is literal text), `${`, `$(`,
# `$[` or a backtick INSIDE double quotes (the shell nests quotes there), an unquoted
# backtick (the shell ignores quotes up to the closing one), or `((`/`$((`/`$[` (zsh
# lexes math with quote chars literal). `<<<` is a here-string and is fine.
# CONTRACT: exit 0 does NOT prove agreement. A desync that crosses a line end hides the
# following lines inside one segment, so a caller relying on per-segment checks MUST also
# scan the newline-joined command whenever ship_lines_joined says a quote stayed open at
# a line end (crew and Mate do; the read-only hooks refuse the constructs instead).
ship_split_segments() {
  printf '%s\n' "$1" | awk -v sq="'" '
    BEGIN { q = ""; bad = 0 }
    {
      line = $0
      if (NR > 1) printf "%s", (q != "" ? " " : "\n")
      i = 1; n = length(line); lp = " "; pr = 0
      while (i <= n) {
        c = substr(line, i, 1)
        if (q != "") {
          if ((q == "\"" || q == "ansi") && c == "\\") { printf "%s", substr(line, i, 2); i += 2; continue }
          if (q == "\"" && (c == "`" || (c == "$" && index("{([", substr(line, i + 1, 1))))) bad = 1
          if (c == q || (q == "ansi" && c == sq)) q = ""
          printf "%s", c; i++; continue
        }
        # bash reads two dollars before a single quote as $$ (the PID) then a PLAIN quote,
        # and three as $$ then ANSI-C. Rather than count the run, an ANSI-C opener right
        # after another dollar is unsplittable. (No single-quote chars in this comment.)
        if (c == "$" && substr(line, i + 1, 1) == sq) { if (lp == "$") bad = 1; q = "ansi"; printf "%s", substr(line, i, 2); i += 2; lp = "x"; pr = 0; continue }
        if (c == sq || c == "\"") { q = c; printf "%s", c; i++; lp = "x"; pr = 0; continue }
        # An escaped char is a literal word char: never an operator, and never a
        # redirect that would exempt a following `&` (`echo \>& cmd` runs cmd).
        if (c == "\\") { printf "%s", substr(line, i, 2); i += 2; lp = "x"; pr = 0; continue }
        if (c == "#" && index(" \t;|&()<>", lp)) bad = 1
        if (c == "<" && substr(line, i + 1, 1) == "<" && lp != "<" && substr(line, i + 2, 1) != "<") bad = 1
        if (c == "`" || (c == "(" && substr(line, i + 1, 1) == "(") || (c == "$" && substr(line, i + 1, 1) == "[")) bad = 1
        if (substr(line, i, 2) == "&&" || substr(line, i, 2) == "||") { printf "\n"; i += 2; lp = " "; pr = 0; continue }
        if (c == "|" || c == ";") { printf "\n"; i++; lp = " "; pr = 0; continue }
        # A bare `&` separates commands too (`a & b` runs both). Not a separator in an
        # fd duplication (`2>&1`, `>&2`, `<&3`: right after an UNESCAPED > or <) or a
        # redirect-both (`&>f`: next char >). Must follow the `&&` test above.
        if (c == "&") {
          if (substr(line, i + 1, 1) == ">" || pr) { printf "%s", c; i++; lp = c; pr = 0; continue }
          printf "\n"; i++; lp = " "; pr = 0; continue
        }
        pr = (c == "<" || c == ">"); lp = c
        printf "%s", c; i++
      }
    }
    END { printf "\n"; if (q != "" || bad) exit 3 }
  '
}

# Legacy naive split (quote-blind) — the fail-closed fallback. Same separators,
# including the bare `&` with the same two redirect exemptions (an ESCAPED < or >
# does not exempt it).
ship_naive_split() {
  printf '%s\n' "$1" | perl -pe 's/\s*(?:\&\&|\|\||\||;|(?:(?<![<>])|(?<=\\[<>]))\&(?!>))\s*/\n/g'
}

# Did a quote stay open across a line end (exit 0 = yes)? The SAME quote model as
# ship_split_segments, where a yes means lines were joined into one segment.
ship_lines_joined() {
  printf '%s\n' "$1" | awk -v sq="'" '
    BEGIN { q = ""; j = 0 }
    {
      if (NR > 1 && q != "") j = 1
      line = $0; n = length(line); i = 1
      while (i <= n) {
        c = substr(line, i, 1)
        if (q != "") {
          if ((q == "\"" || q == "ansi") && c == "\\") { i += 2; continue }
          if (c == q || (q == "ansi" && c == sq)) q = ""
          i++; continue
        }
        if (c == "$" && substr(line, i + 1, 1) == sq) { q = "ansi"; i += 2; continue }
        if (c == sq || c == "\"") { q = c; i++; continue }
        if (c == "\\") { i += 2; continue }
        i++
      }
    }
    END { exit (j ? 0 : 1) }'
}

# First whitespace-delimited word of a segment.
ship_first_word() {
  printf '%s\n' "$1" | awk '{print $1; exit}'
}

# Command word of a segment AFTER skipping `env`, VAR=… assignments, and leading
# flags — so `env -i bash` / `FOO=1 python3` read as bash / python3. Used by the
# bare-interpreter detector; over-detection only ADDS a raw scan (fail-closed).
ship_seg_cmd_word() {
  printf '%s\n' "$1" | awk '{
    for (i = 1; i <= NF; i++) {
      if ($i == "env" || index($i, "=") > 0 || $i ~ /^-/) continue
      print $i; exit
    }
  }'
}

# W2 fix B1: does this segment invoke a BARE interpreter (one that executes its
# STDIN)? `bash -c cmd` carries its payload IN-segment (raw-scanned there); a
# bare `… | bash` executes whatever the OTHER segments produce — so the caller
# must ALSO raw-scan the FULL original command (the producing segments are the
# payload). `-c` must be its own word to disarm detection: missing a real -c
# only adds an over-blocky whole-command scan, never skips one (fail-closed).
ship_seg_bare_interpreter() {
  local seg="$1" w
  w=$(ship_seg_cmd_word "$seg")
  case "$w" in
    sh|bash|zsh|dash|ksh|python*|ruby|perl|node|deno|bun) ;;
    *) return 1 ;;
  esac
  case " $seg " in *" -c "*) return 1 ;; esac
  return 0
}

# Is this segment "transparent" (safe for ANCHORED deny checks)? Requires:
#   - first word in the hook's space-padded SAFE_ARGV list (data-arg binaries), and
#   - no command substitution ($( or backtick) anywhere in the segment, and
#   - no $'…' ANSI-C quoting (W2 fix N2: the quote-char stripper removes only
#     bare '/" characters, so $'main' would face an anchored check as $main and
#     dodge the boundary-anchored ref match — force the RAW scan instead), and
#   - no ${…} or $[…]: a quoted word nested inside them ("${x:-"a'b"}") is a quote
#     level the splitter does not model, so the segment may hold several commands.
# Everything else (wrappers, interpreters, env-prefixes, unknown commands) gets the
# RAW substring scan — i.e. the original, stricter behavior.
ship_seg_transparent() {
  local seg="$1" safe="$2" w
  case "$seg" in *'$('*|*'`'*|*\$\'*|*'${'*|*'$['*) return 1 ;; esac
  w=$(ship_first_word "$seg")
  [ -z "$w" ] && return 1
  case "$safe" in *" $w "*) return 0 ;; esac
  return 1
}

# Strip quote CHARACTERS and BACKSLASHES (not content) — deny-side only. Removing
# either can only ADD deny matches, never hide an invocation — with ONE exception:
# a NEGATED condition inverts that. validate-mate-bash.sh's `gh pr create` gate
# requires --draft to be PRESENT, so `gh pr create --title x \--draft` now matches
# (correctly — bash runs it as --draft) where it previously did not, turning a block
# into an allow. Semantically right, but the invariant above is not absolute.
# BACKSLASHES ARE LOAD-BEARING HERE (reported from a v2 fork, 2026-08): bash collapses
# `\m` to `m` at exec time, so `gh pr \merge` RUNS as `gh pr merge` while an anchored
# scan of the literal text matches nothing. The scan must see what bash will execute.
ship_strip_quote_chars() {
  printf '%s\n' "$1" | tr -d "'\"" | tr -d '\\'
}
# ========================================================== end SHIP-MATCH-LIB

# ============================================================ SHIP-RO-FENCE v3
# Shared VERBATIM by core/hooks/validate-readonly-bash.sh and
# modules/autonomous/hooks/validate-bosun-bash.sh (test-readonly-bash.sh asserts the
# two copies match). It closes the ways a "read-only" lane could still RUN a program
# or WRITE a file through an allow-listed command:
#   - `env` and `xargs` are not on either allow-list (both run any command);
#   - command/process substitution: $(…), backticks, <(…);
#   - expansions that can run code: ${…} (zsh ${~…} re-globs; bash arithmetic
#     subscripts expand twice), $[…], $~, any backtick (even escaped), a parameter
#     subscript $name[…] and a printf operand holding `[` or `=` (zsh evaluates both);
#   - zsh executors: =(…) process substitution and glob qualifiers (*(e:cmd:));
#   - syntax this parser cannot follow: an unquoted `#` comment, `<<` heredocs, and an
#     escaped shell operator (\< \> \&) next to a real one;
#   - output redirection (each hook picks the view it scans, see ship_ro_redirect_denied);
#   - write/exec FLAGS on read tools (sort -o, fd -x, rg --pre, …); curl and tar get a
#     positive option list instead;
#   - arguments the shell builds after this hook has read them ($'-o', ${x:--o},
#     -{o,o}, zsh (a|b) alternation, and globs that expand to hostile file names such
#     as `--output=x`).
# Option and operand parsers work on shell WORDS (ship_ro_words), never on text with
# the quotes stripped: '' is still a word and a quoted '>' is not a redirect.
# macOS runs agent Bash under zsh, so zsh-only syntax is live surface here.

# Blank quoted regions to X, offsets kept. Mode "all" blanks single- AND double-quoted
# contents; mode "single" blanks single-quoted contents only, because $(…) and
# backticks still run inside double quotes. A backslash escape (always a literal)
# becomes XX and counts as a plain word char for the checks below, except in mode "esc"
# (single quotes blanked, escapes and double-quoted text kept as typed). Exit codes:
#   3  the view cannot be trusted: unbalanced quotes, a quote spanning a newline, or an
#      unquoted $'…' (ANSI-C quoting, where \' does not close the string);
#   4  an unquoted `#` starting a word (a comment: the shell stops reading the line,
#      this parser would not, so a quote char inside the comment desyncs every check);
#   5  an unquoted `<<` heredoc (its body is literal text that looks like commands);
#   6  an unquoted escaped operator char (\< \> \&): literal to the shell, but it sits
#      beside real operators and has fooled every adjacency rule here.
# On any non-zero exit the callers scan the RAW command, which only ever denies more.
ship_blank_quoted() {
  printf '%s\n' "$2" | awk -v sq="'" -v mode="$1" '
    BEGIN { q = ""; bad = 0; cmt = 0; hd = 0; eop = 0 }
    {
      line = $0
      if (NR > 1) { printf "\n"; if (q != "") bad = 1 }
      i = 1; n = length(line); lp = " "
      while (i <= n) {
        c = substr(line, i, 1)
        if (q == sq) { if (c == sq) q = ""; printf "X"; i++; continue }
        if (q == "\"") {
          if (c == "\\") { if (mode == "esc") printf "%s", substr(line, i, 2); else printf "XX"; i += 2; continue }
          if (c == "\"") { q = "" }
          if (mode == "all") printf "X"; else printf "%s", c
          i++; continue
        }
        if (c == "#" && index(" \t;|&()<>", lp)) { cmt = 1 }
        if (c == "<" && substr(line, i + 1, 1) == "<" && lp != "<" && substr(line, i + 2, 1) != "<") { hd = 1 }
        if (c == "$" && substr(line, i + 1, 1) == sq) { bad = 1 }
        if (c == sq) { q = sq; printf "X"; i++; lp = "x"; continue }
        if (c == "\"") { q = c; if (mode == "all") printf "X"; else printf "%s", c; i++; lp = "x"; continue }
        if (c == "\\") {
          if (index("<>&", substr(line, i + 1, 1))) eop = 1
          if (mode == "esc") printf "%s", substr(line, i, 2); else printf "XX"
          i += 2; lp = "x"; continue
        }
        printf "%s", c; i++; lp = c
      }
    }
    END { printf "\n"; if (cmt) exit 4; if (hd) exit 5; if (eop) exit 6; if (q != "" || bad) exit 3 }
  '
}

# One shell word per output line, quotes removed, prefixed U (no quoting or escaping
# anywhere in the word) or Q (some). Splits on unquoted blanks only; call it on a
# single segment. Empty quoted words ('' or "") are kept as a bare "Q".
ship_ro_words() {
  printf '%s\n' "$1" | awk -v sq="'" '
    NR == 1 {
      line = $0; n = length(line); w = ""; inw = 0; qd = 0; q = ""
      for (i = 1; i <= n; i++) {
        c = substr(line, i, 1)
        if (q == sq) { if (c == sq) q = ""; else w = w c; continue }
        if (q == "\"") {
          if (c == "\\" && index("$`\"\\", substr(line, i + 1, 1))) { i++; w = w substr(line, i, 1); continue }
          if (c == "\"") q = ""; else w = w c
          continue
        }
        if (c == sq || c == "\"") { q = c; inw = 1; qd = 1; continue }
        if (c == "\\") { i++; w = w substr(line, i, 1); inw = 1; qd = 1; continue }
        if (c == " " || c == "\t") { if (inw) print (qd ? "Q" : "U") w; w = ""; inw = 0; qd = 0; continue }
        w = w c; inw = 1
      }
      if (inw) print (qd ? "Q" : "U") w
    }'
}

ship_fence_view() {
  local out
  if out=$(ship_blank_quoted "$1" "$2"); then printf '%s\n' "$out"; else printf '%s\n' "$2"; fi
}

# Whole-command executor fence. Prints the reason and returns 1 when denied.
ship_ro_fence() {
  local live unq rc esc
  ship_blank_quoted all "$1" >/dev/null; rc=$?
  if [ "$rc" -eq 3 ]; then
    # Untrusted quote view: look for a comment, heredoc or escaped operator in the
    # raw text instead.
    printf '%s\n' "$1" | grep -qE '(^|[[:space:];|&()<>])#' && rc=4
    printf '%s\n' "$1" | grep -qE '(^|[^<])<<($|[^<])' && rc=5
    printf '%s\n' "$1" | grep -qE '\\[<>&]' && rc=6
  fi
  if [ "$rc" -eq 6 ]; then
    echo "Blocked: read-only lanes cannot use an escaped shell operator (\\<, \\>, \\&): it is literal to the shell but sits beside real operators this hook has to read. Quote it ('>') instead." >&2
    return 1
  fi
  if [ "$rc" -eq 4 ]; then
    echo "Blocked: read-only lanes cannot use an unquoted '#' comment: the shell stops reading there and this hook would not. Quote it ('#x') to pass a literal #." >&2
    return 1
  fi
  if [ "$rc" -eq 5 ]; then
    echo "Blocked: read-only lanes cannot use a << heredoc: its body is literal text this hook cannot tell from commands. Use a here-string (<<<) or read a file." >&2
    return 1
  fi
  live=$(ship_fence_view single "$1")
  if printf '%s\n' "$live" | grep -qE '\$\(|`|<\('; then
    echo "Blocked: read-only lanes cannot use command or process substitution (\$(…), backticks, <(…)): each runs a command, even inside double quotes. Inside single quotes they are plain text: grep -n '\$(' file." >&2
    return 1
  fi
  # Expansions that run code without a visible $( or bare backtick: zsh's ${~…} / $~
  # re-tokenise a value (a quoted glob qualifier then runs), and bash expands arithmetic
  # subscripts twice, so even an ESCAPED backtick in ${x:a[…]} or $[…] runs. Checked on
  # the "esc" view, where only single-quoted text is blanked.
  esc=$(ship_fence_view esc "$1")
  if printf '%s\n' "$esc" | grep -qE '`|\$\[|\$\{|\$~'; then
    echo "Blocked: read-only lanes cannot use \${…}, \$[…], \$~ or any backtick (escaped or not) outside single quotes: each can run code when the shell expands it. Write \$VAR, not \${VAR}." >&2
    return 1
  fi
  # zsh evaluates a parameter subscript ($name[…], $#name[…], $@[…]) as if double-quoted,
  # so a SINGLE-quoted $(…) inside it still runs. Refuse any parameter followed by `[`.
  # Names: any run of ASCII letters, digits, `_` or non-ASCII bytes (zsh reads `$00` as
  # `$0`, and with MULTIBYTE accepts non-ASCII letters in names), matched byte-wise.
  if printf '%s\n' "$esc" | LC_ALL=C grep -qE '\$[#+^=~]*(([A-Za-z0-9_]|[^ -~])+|[@*?!#$-])\['; then
    echo "Blocked: read-only lanes cannot subscript a parameter (\$name[…]): zsh evaluates the subscript, even a single-quoted \$(…) inside it." >&2
    return 1
  fi
  unq=$(ship_fence_view all "$1")
  if printf '%s\n' "$unq" | grep -qE '(^|[[:space:]]|[|;&(])=\('; then
    echo "Blocked: read-only lanes cannot use zsh process substitution =(…): it runs the command." >&2
    return 1
  fi
  if printf '%s\n' "$unq" | grep -qE '[^[:space:]$(|;&]\('; then
    echo "Blocked: read-only lanes cannot use a word-attached '(': under zsh it is a glob qualifier (*(e:cmd:) runs cmd). Quote it to search for a literal paren." >&2
    return 1
  fi
  return 0
}

# Does VIEW ($1) still redirect output to a file once the /dev/null and fd-merge
# forms are stripped? The terminator class keeps `> /dev/nullx` and `>&2f` (a file
# named 2f) from stripping clean. Bare `<` (input) is not a write and stays allowed.
ship_ro_redirect_denied() {
  local san
  san=$(printf '%s\n' "$1" | sed -E 's#[0-9]?>>?[[:space:]]*/dev/null([[:space:]]|[;|&]|$)#\1#g; s#[0-9]?>&[0-9]([[:space:]]|[;|&]|$)#\1#g')
  printf '%s\n' "$san" | grep -qE '>'
}

# Redirect words that may survive into a segment once ship_ro_redirect_denied has run:
# an UNQUOTED word that is exactly `N>` / `N>>` / `<` (the next word is its target),
# or exactly `N>/dev/null`, `N>&M`, `&>/dev/null` or `N<file`. Any other unquoted word
# holding < or > is not modelled, so the parsers below refuse it. Prints "skip1",
# "skip0" or "bad"; empty for an ordinary word.
SHIP_RO_REDIR_AWK='
  function redir(k, t) {
    if (k != "U" || t !~ /[<>]/) return ""
    if (t ~ /^[0-9]*(>>?|<)$/) return "skip1"
    if (t ~ /^[0-9]*>>?\/dev\/null$/ || t ~ /^[0-9]*>&[0-9]$/ || t ~ /^&>>?\/dev\/null$/ || t ~ /^[0-9]*<[^<>]+$/) return "skip0"
    return "bad"
  }'

# Operand count for uniq/xxd, whose SECOND operand is an output file. $2 lists the
# options that take a separate argument (space-padded). Prints 99 for a word it cannot
# classify, which the caller reads as "too many".
ship_ro_operand_count() {
  ship_ro_words "$1" | awk -v takes="$2" "$SHIP_RO_REDIR_AWK"'
    NR == 1 { next }
    {
      k = substr($0, 1, 1); t = substr($0, 2); r = redir(k, t)
      if (r == "bad") { n = 99; exit }
      if (r == "skip1") { skip = 1; next }
      if (r == "skip0") next
      if (skip) { skip = 0; next }
      if (!dd && t == "--") { dd = 1; next }
      if (!dd && t ~ /^-./) { if (index(takes, " " t " ")) skip = 1; next }
      n++
    }
    END { print n + 0 }'
}

# 0 when every option in the segment is on a POSITIVE list. $2 long flags, $3 long
# options that take a value, $4 short flags, $5 short options that take a value; $6
# lists options (" -X --request ") whose value must be one of $7 (" GET HEAD ").
# Words come from ship_ro_words. Non-option words (URLs, file names) are free.
ship_ro_opts_ok() {
  ship_ro_words "$1" | awk -v lb="$2" -v lv="$3" -v sb="$4" -v sv="$5" -v rv="$6" -v ra="$7" "$SHIP_RO_REDIR_AWK"'
    function fail() { bad = 1; exit }
    NR == 1 { next }
    {
      k = substr($0, 1, 1); t = substr($0, 2); r = redir(k, t)
      if (r == "bad" || (r != "" && need)) fail()
      if (r == "skip1") { tgt = 1; next }
      if (r == "skip0") next
      if (tgt) { tgt = 0; next }
      if (need) { need = 0; if (restr && !index(ra, " " t " ")) fail(); restr = 0; next }
      if (dd || t !~ /^-./) next
      if (t == "--") { dd = 1; next }
      if (t ~ /^--/) {
        name = t; eq = index(t, "=")
        if (eq) name = substr(t, 1, eq - 1)
        if (!eq && index(lb, " " name " ")) next
        if (index(lv, " " name " ")) {
          r = index(rv, " " name " ")
          if (eq) { if (r && !index(ra, " " substr(t, eq + 1) " ")) fail(); next }
          need = 1; restr = r; next
        }
        fail()
      }
      for (j = 2; j <= length(t); j++) {
        c = substr(t, j, 1)
        if (index(sb, c)) continue
        if (index(sv, c)) {
          r = index(rv, " -" c " ")
          if (j == length(t)) { need = 1; restr = r }
          else if (r && !index(ra, " " substr(t, j + 1) " ")) fail()
          break
        }
        fail()
      }
    }
    END { exit bad }'
}

SHIP_RO_CURL_LB=" --silent --show-error --fail --fail-with-body --location --head --include --verbose --insecure --globoff --compressed --no-progress-meter --http1.0 --http1.1 --http2 --ipv4 --ipv6 --no-buffer "
SHIP_RO_CURL_LV=" --header --user-agent --referer --max-time --connect-timeout --max-redirs --retry --retry-delay --retry-max-time --user --oauth2-bearer --range --url --limit-rate --request "

# Heads with a write or exec arm. Their arguments must be LITERAL, because the shell
# can build a flag or a second operand after this hook has read the text
# (`sort $'-o' f`, `fd -${x:-x} cmd`, `uniq f{,.out}`, `sort *` beside a file named
# `--output=x`, zsh `sort (-|x)-output=f`): no $, { or } outside single quotes (a
# reflog `@{name}` is fine), and no unquoted glob character or paren at all. gh and
# pr-buddy are here too: their write denies read the text, so `-X ${m:-DELETE}` or
# `-X $'DELETE'` must not reach them.
SHIP_RO_ARM_HEADS=" sort tree fd rg ag yq less more tar curl find git file printf uniq xxd gh pr-buddy "

# Per-segment deny. Prints the reason and returns 0 when the segment must be refused.
ship_ro_segment_denied() {
  local seg="$1" w scan unq sv
  w=$(ship_first_word "$seg")
  case "$SHIP_RO_ARM_HEADS" in
    *" $w "*)
      sv=$(ship_fence_view single "$seg" | sed -E 's#@\{[A-Za-z0-9_/-]*\}##g')
      case "$sv" in
        *'$'*|*'{'*|*'}'*)
          echo "Blocked: '$w' has a flag that writes a file or runs a program, so its arguments must be literal here: no \$, { or } outside single quotes. Single-quote a regex ('end\$', 'x{2}')." >&2
          return 0 ;;
      esac
      unq=$(ship_fence_view all "$seg")
      if printf '%s\n' "$unq" | grep -qE '[][*?()]'; then
        echo "Blocked: '$w' cannot take an unquoted glob or paren: a file name such as '--output=x' would become a flag. Quote the pattern or name the files." >&2
        return 0
      fi
      ;;
  esac
  scan=$(printf '%s\n%s\n' "$seg" "$(ship_strip_quote_chars "$seg")")
  case "$w" in
    # Long options are matched by PREFIX: GNU getopt_long (sort, tar, less, file, ag) and
    # git accept any unambiguous abbreviation, so `sort --outp=f` is `--output=f`.
    sort)  printf '%s\n' "$scan" | grep -qE '(^|[[:space:]])(-[a-zA-Z]*o|--o|--co)' && w="sort -o / --compress-program" ;;
    tree)  printf '%s\n' "$scan" | grep -qE '(^|[[:space:]])(-[a-zA-Z]*[oR]|--o)' && w="tree -o / -R" ;;
    # --in covers --inplace, --in-place and the abbreviations argparse accepts (`--in-p`).
    yq)    printf '%s\n' "$scan" | grep -qE '(^|[[:space:]])(-[a-zA-Z]*[is]|--in|--split-exp)' && w="yq -i / -s" ;;
    fd)    printf '%s\n' "$scan" | grep -qE '(^|[[:space:]])(-[a-zA-Z]*[xX]|--exec)' && w="fd -x / -X" ;;
    rg)    printf '%s\n' "$scan" | grep -qE '(^|[[:space:]])(--pre|--hostname-bin)' && w="rg --pre / --hostname-bin" ;;
    ag)    printf '%s\n' "$scan" | grep -qE '(^|[[:space:]])--pag' && w="ag --pager" ;;
    less|more) printf '%s\n' "$scan" | grep -qE '(^|[[:space:]])(-[a-zA-Z0-9]*[oO]|--log|--LOG|\+)' && w="less/more -o, -O or +cmd" ;;
    # tar: a positive list. GNU tar and bsdtar accept long-option abbreviations
    # (`--us=CMD` is --use-compress-program), so a deny list cannot keep up.
    tar)   ship_ro_opts_ok "$seg" " --list --verbose " " --file " "tvzjJ" "f" "" "" || w="tar option outside the read-only list (--list --file --verbose, -t -v -f -z -j -J)" ;;
    file)  printf '%s\n' "$scan" | grep -qE '(^|[[:space:]])(-[a-zA-Z]*C|--co)' && w="file -C" ;;
    # zsh printf math-evaluates numeric operands, subscripts included, so an operand
    # holding `[` (after quote removal) can run a quoted $(…), and one holding `=`
    # assigns a variable in the running shell.
    printf)
      if printf '%s\n' "$scan" | grep -qE '[[:space:]]-[[:alnum:]]*v'; then
        w="printf -v (assigns a shell variable)"
      elif ship_ro_words "$seg" | awk 'NR > 2 && (index($0, "[") || index($0, "=")) { f = 1 } END { exit !f }'; then
        w="printf operand containing [ or = (zsh math-evaluates it)"
      fi
      ;;
    find)  printf '%s\n' "$scan" | grep -qE '(^|[[:space:]])-(delete|exec|execdir|ok|okdir|fprint|fprint0|fprintf|fls)([[:space:]]|$)' && w="find -delete / -exec / -ok / -fprint" ;;
    curl)  ship_ro_opts_ok "$seg" "$SHIP_RO_CURL_LB" "$SHIP_RO_CURL_LV" "sSfLIivkg46N" "HAemurX" " -X --request " " GET HEAD " || w="curl option outside the read-only list (writes: -o -O -D -c -w --ssl-sessions …)" ;;
    git)
      # Neither hook allow-lists `git grep`; -O / --op stay denied in case a local
      # allow-list adds it (the deny runs first).
      if printf '%s\n' "$scan" | grep -qE '(^|[[:space:]])(-[a-zA-Z]*O|--out|--op)'; then
        w="git --output / -O"
      elif printf '%s\n' "$scan" | grep -qE '^[[:space:]]*git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?[[:space:]]+fetch([[:space:]]|$)' \
        && printf '%s\n' "$scan" | grep -qE ':|[[:space:]](--up|--exec|-[A-Za-z0-9]*u)'; then
        w="git fetch with a refspec/URL, --upload-pack or --exec"
      fi
      ;;
    uniq)  [ "$(ship_ro_operand_count "$seg" " -f -s -w ")" -ge 2 ] && w="uniq OUTPUT operand" ;;
    xxd)   [ "$(ship_ro_operand_count "$seg" " -c -g -l -o -s -seek -n ")" -ge 2 ] && w="xxd OUTFILE operand" ;;
  esac
  case "$w" in
    *" "*) echo "Blocked: read-only lanes cannot use the write/exec surface of a read tool: $w." >&2; return 0 ;;
  esac
  return 1
}
# ========================================================== end SHIP-RO-FENCE

# Rejoin backslash-newline continuations FIRST (W2 fix B2) — every check below,
# including the whole-command guards, must see the command the shell will run.
COMMAND=$(ship_collapse_continuations "$COMMAND")

# ============================================================
# WHOLE-COMMAND DENY (bright-line tokens blocked ANYWHERE, even quoted)
# ============================================================

# queue.md / queue-archive.md (readonly agents shouldn't touch them)
if echo "$COMMAND" | grep -qE 'queue(-archive)?\.md'; then
  echo "Blocked: Readonly agents cannot touch queue.md or queue-archive.md — Mate owns the queue." >&2
  exit 2
fi

# Executors and file writes (SHIP-RO-FENCE). The redirect scan uses the quote-blanked
# view so a reviewer's `grep -n "=>" f` is not a write; $'…' or unbalanced quotes fall
# back to the raw command.
ship_ro_fence "$COMMAND" || exit 2
if ship_ro_redirect_denied "$(ship_fence_view all "$COMMAND")"; then
  echo "Blocked: Readonly agents cannot redirect output to files. Print to stdout instead; report findings in your message." >&2
  exit 2
fi

# Data-arg binaries: their arguments are data, not commands — anchored deny checks
# apply. Deliberately EXCLUDES executors/wrappers (find/xargs/tar and every
# interpreter) — those stay raw-scanned.
RO_SAFE_ARGV=" pr-buddy gh git ls pwd wc file which type stat du df tree realpath basename dirname cat head tail less more grep rg ag fd locate sort uniq tr cut jq yq column echo printf true false cd ps printenv id whoami hostname uname date diff curl xxd hexdump od strings "

# Deny checks for OPAQUE segments — the ORIGINAL substring patterns (unchanged).
ro_check_raw() {
  local seg="$1"
  if echo "$seg" | grep -qiE '\bgit\s+(commit|push|add|reset|revert|merge|rebase|cherry-pick|clean|stash\s+(drop|pop|clear))\b'; then
    echo "Blocked: Readonly agents cannot run git write operations." >&2
    exit 2
  fi
  if echo "$seg" | grep -qiE '\bgit\s+(branch|tag)\b[^|&;]*(\s-[a-zA-Z]*[dDmMf]|\s--(delete|move|force|edit-description))'; then
    echo "Blocked: Readonly agents cannot delete/rename/force branches or tags." >&2
    exit 2
  fi
  if echo "$seg" | grep -qiE '\bgit\s+remote\s+(set-url|set-branches|set-head|add|remove|rm|rename|prune)\b'; then
    echo "Blocked: Readonly agents cannot modify git remotes." >&2
    exit 2
  fi
  if echo "$seg" | grep -qE '\brm\b'; then
    echo "Blocked: Readonly agents cannot delete files." >&2
    exit 2
  fi
  # find actions that delete/execute/write bypass the no-delete/no-write bright
  # line (find is allow-listed but is a wrapper): -delete removes files with no
  # `rm`; -exec/-execdir/-ok/-okdir run arbitrary commands; -fprint/-fprintf/-fls
  # write to a named file. `-exec rm` was already caught by \brm\b — -delete and
  # non-rm exec/write targets were not.
  if echo "$seg" | grep -qE '(^|[[:space:]])find\b' && echo "$seg" | grep -qE '(^|[[:space:]])-(delete|exec|execdir|ok|okdir|fprint|fprintf|fls)\b'; then
    echo "Blocked: Readonly agents cannot use find -delete/-exec/-execdir/-ok/-fprint (deletes/executes/writes files)." >&2
    exit 2
  fi
  if echo "$seg" | grep -qiE '\bgh\s+(pr|issue)\s+(create|comment|approve|merge|close|review|edit|reopen)\b'; then
    echo "Blocked: Readonly agents cannot modify PRs or issues." >&2
    exit 2
  fi
  # W3: gh api mutation deny (N1 port from the mate hook — this hook allow-lists
  # gh api, so the mutating -X/--method forms AND the implicit-POST field/body
  # flags must be denied here; reads take no fields).
  # W4: short -f/-F denied with ANY trailing char (pflag ATTACHED shorthand:
  # -ftitle=hi == -f title=hi bypassed the delimiter-requiring regex), and -i*
  # cluster prefixes (-iftitle=x, -iXPOST): -i/--include is gh api's ONLY boolean
  # shorthand; every other shorthand consumes the cluster remainder as its value.
  # Long forms keep their delimiter (pflag has no long-flag abbreviation, and
  # --fieldish-style names must not over-block).
  if echo "$seg" | grep -qiE '\bgh\s+api\b'; then
    if echo "$seg" | grep -qiE '\s(-i*X|--method)[[:space:]=]*(POST|PUT|DELETE|PATCH)\b'; then
      echo "Blocked: Readonly agents cannot make mutating gh api calls." >&2
      exit 2
    fi
    if echo "$seg" | grep -qE '(^|[[:space:]])((--field|--raw-field|--input)([[:space:]=]|$)|-i*[fF])'; then
      echo "Blocked: Readonly agents cannot pass gh api field/body flags (implicit POST — reads take no fields)." >&2
      exit 2
    fi
  fi
}

# Deny checks for TRANSPARENT segments — op anchored to the invoked command.
# $1 = segment with quote CHARS stripped.
ro_check_anchored() {
  local nq="$1"
  if echo "$nq" | grep -qiE '^[[:space:]]*git([[:space:]]+-[^[:space:]]+([[:space:]]+[^-][^[:space:]]*)?)*[[:space:]]+(commit|push|add|reset|revert|merge|rebase|cherry-pick|clean|stash[[:space:]]+(drop|pop|clear))\b'; then
    echo "Blocked: Readonly agents cannot run git write operations." >&2
    exit 2
  fi
  # git branch/tag delete/rename/force + remote mutations — the read-allow lists branch/remote/
  # tag as read (list) subcommands, so their destructive forms are denied here or they reach the
  # allow. Selector-skip mirrors the git-write check above.
  if echo "$nq" | grep -qiE '^[[:space:]]*git([[:space:]]+-[^[:space:]]+([[:space:]]+[^-][^[:space:]]*)?)*[[:space:]]+(branch|tag)\b[^|&;]*([[:space:]]-[a-zA-Z]*[dDmMf]|[[:space:]]--(delete|move|force|edit-description))'; then
    echo "Blocked: Readonly agents cannot delete/rename/force branches or tags." >&2
    exit 2
  fi
  if echo "$nq" | grep -qiE '^[[:space:]]*git([[:space:]]+-[^[:space:]]+([[:space:]]+[^-][^[:space:]]*)?)*[[:space:]]+remote[[:space:]]+(set-url|set-branches|set-head|add|remove|rm|rename|prune)\b'; then
    echo "Blocked: Readonly agents cannot modify git remotes." >&2
    exit 2
  fi
  if echo "$nq" | grep -qiE '^[[:space:]]*rm\b'; then
    echo "Blocked: Readonly agents cannot delete files." >&2
    exit 2
  fi
  # find delete/exec/write actions — see ro_check_raw. (find is not transparent
  # today so it lands in the raw path; this keeps raw/anchored symmetric and
  # fail-closed if find is ever added to RO_SAFE_ARGV.)
  if echo "$nq" | grep -qE '(^|[[:space:]])find\b' && echo "$nq" | grep -qE '(^|[[:space:]])-(delete|exec|execdir|ok|okdir|fprint|fprintf|fls)\b'; then
    echo "Blocked: Readonly agents cannot use find -delete/-exec/-execdir/-ok/-fprint (deletes/executes/writes files)." >&2
    exit 2
  fi
  if echo "$nq" | grep -qiE '^[[:space:]]*gh[[:space:]]+(pr|issue)[[:space:]]+(create|comment|approve|merge|close|review|edit|reopen)\b'; then
    echo "Blocked: Readonly agents cannot modify PRs or issues." >&2
    exit 2
  fi
  # W3: gh api mutation deny (N1 port); W4: attached/clustered shorthands — see ro_check_raw.
  if echo "$nq" | grep -qiE '^[[:space:]]*gh[[:space:]]+api\b'; then
    if echo "$nq" | grep -qiE '\s(-i*X|--method)[[:space:]=]*(POST|PUT|DELETE|PATCH)\b'; then
      echo "Blocked: Readonly agents cannot make mutating gh api calls." >&2
      exit 2
    fi
    if echo "$nq" | grep -qE '(^|[[:space:]])((--field|--raw-field|--input)([[:space:]=]|$)|-i*[fF])'; then
      echo "Blocked: Readonly agents cannot pass gh api field/body flags (implicit POST — reads take no fields)." >&2
      exit 2
    fi
  fi
}

# ============================================================
# ALLOW-LIST
# ============================================================
# Every segment must match at least one allowed pattern.

# W3: bounded reviewer test-runner allowance. Test files are repo content a
# reviewer already trusts-to-read; this trades a BOUNDED execution surface for
# review quality (reviewers previously verified by reading only). Bounds, all
# fail-closed:
#   - no quotes/expansions/redirections/globs/escapes anywhere in the segment
#     (separators are already handled by segmentation; redirects are NOT — so
#     they're rejected here);
#   - the word after the interpreter must be a LITERAL relative script path
#     (never a flag → -c / -m / bare-stdin forms can't qualify; an interpreter
#     given a script arg does not execute its stdin, so pipes into these stay
#     inert);
#   - no `..` components, no absolute/home paths;
#   - python3 only for *.py under a tests/ directory; bash only for scripts
#     whose basename matches test-*.sh.
ro_test_runner_allowed() {
  local seg="$1" w script path base
  case "$seg" in
    *'$'*|*'`'*|*'>'*|*'<'*|*'&'*|*'\'*|*"'"*|*'"'*|*'('*|*')'*|*'{'*|*'}'*|*'~'*|*'*'*|*'?'*|*'['*) return 1 ;;
  esac
  w=$(printf '%s\n' "$seg" | awk '{print $1; exit}')
  script=$(printf '%s\n' "$seg" | awk '{print $2; exit}')
  [ -z "$script" ] && return 1
  case "$script" in -*|/*) return 1 ;; esac
  # Normalize: strip leading ./ repeats, then reject any .. component.
  path="$script"
  while [ "${path#./}" != "$path" ]; do path="${path#./}"; done
  case "/$path/" in */../*) return 1 ;; esac
  case "$w" in
    python3)
      case "$path" in tests/*.py|*/tests/*.py) return 0 ;; esac
      ;;
    bash)
      # No directory constraint in this lane (deliberate: basename-only per spec;
      # script content is trusted-repo class either way).
      base="${path##*/}"
      case "$base" in test-*.sh) return 0 ;; esac
      ;;
  esac
  return 1
}

check_allowed() {
  local cmd="$1"
  # Trim leading/trailing whitespace
  cmd=$(echo "$cmd" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  [ -z "$cmd" ] && return 0

  # Write/exec surfaces of read tools, BEFORE any matcher can return 0 (SHIP-RO-FENCE).
  ship_ro_segment_denied "$cmd" && return 1

  # Every matcher below names a bare command word, which must END there: a path such
  # as `file/../../bin/x` would otherwise pass as `file`. Commands run by path are not
  # on this list.
  case "$(ship_first_word "$cmd")" in */*) return 1 ;; esac

  # --- PR triage tools ---
  echo "$cmd" | grep -qE '^\s*pr-buddy([[:space:]]|$)' && return 0
  echo "$cmd" | grep -qiE '^\s*gh\s+pr\s+(view|diff|checks|list|status)([[:space:]]|$)' && return 0
  echo "$cmd" | grep -qiE '^\s*gh\s+api([[:space:]]|$)' && return 0

  # --- Git read operations (allow an optional `-C <path>` for multi-repo ships; the
  #     read-op list is UNCHANGED — writes behind -C still hit default-deny) ---
  echo "$cmd" | grep -qE '^\s*git\s+(-C\s+[^ ;|&]+\s+)?(status|diff|log|branch|show|fetch|checkout|switch|rev-parse|remote|ls-files|blame|shortlog|describe|stash\s+list|tag(\s+-l)?)([[:space:]]|$)' && return 0

  # --- File/directory inspection ---
  echo "$cmd" | grep -qE '^\s*(ls|pwd|wc|file|which|type|stat|du|df|tree|realpath|basename|dirname)([[:space:]]|$)' && return 0

  # --- File reading ---
  echo "$cmd" | grep -qE '^\s*(cat|head|tail|less|more)([[:space:]]|$)' && return 0

  # --- Searching ---
  echo "$cmd" | grep -qE '^\s*(find|grep|rg|ag|fd|locate)([[:space:]]|$)' && return 0

  # --- Text processing (read-only — no sed/awk/tee which can write) ---
  # No `xargs`: it runs any command (`xargs sh`). Use grep -r or rg.
  echo "$cmd" | grep -qE '^\s*(sort|uniq|tr|cut|jq|yq|column)([[:space:]]|$)' && return 0

  # --- Output ---
  echo "$cmd" | grep -qE '^\s*(echo|printf|true|false)([[:space:]]|$)' && return 0

  # --- Navigation ---
  echo "$cmd" | grep -qE '^\s*cd([[:space:]]|$)' && return 0

  # --- Process/environment inspection ---
  # No `env`: `env CMD` runs CMD. `printenv` covers the read use.
  echo "$cmd" | grep -qE '^\s*(ps|printenv|id|whoami|hostname|uname|date)([[:space:]]|$)' && return 0

  # --- Diff/compare ---
  echo "$cmd" | grep -qE '^\s*diff([[:space:]]|$)' && return 0

  # --- curl (GET only — deny-list above doesn't catch this, so check here) ---
  # A mutating body/form/upload can be implied WITHOUT any -X POST. Mirrors the
  # W4 gh-api pflag fix (attached/cluster shorthands): the old `-d\s|--data\b|-X`
  # regex missed the attached form (-d'x'/-dx), clustered forms (-sd x/-sdx),
  # --json, --data-binary/-raw/-urlencode (long \b already covers -data-*), and
  # -F/--form / -T/--upload-file, and -K/--config (a config file can carry
  # 'data = ...' lines -> full mutating bypass; gate finding 2026-07-11).
  # Case-SENSITIVE on the shorthands: curl short flags are case-sensitive, so
  # [dFTK] must NOT match -f(fail)/-D(dump)/-t/-k(insecure).
  #   short data/form/upload/config (attached|separate|clustered):  -[flags]*[dFTK]
  #   short/cluster method + mutating verb (attached|separate): -[flags]*X ...verb
  #   long forms: --data\b (covers --data-*), --form\b, --upload-file, --json,
  #               --request + mutating verb.
  if echo "$cmd" | grep -qE '^\s*curl([[:space:]]|$)'; then
    if echo "$cmd" | grep -qE '(^|[[:space:]])-[a-zA-Z0-9#]*[dFTK]|(^|[[:space:]])-[a-zA-Z0-9#]*X[[:space:]=]*(POST|PUT|DELETE|PATCH)|--data\b|--form\b|--upload-file\b|--json\b|--config\b|--request[[:space:]=]*(POST|PUT|DELETE|PATCH)'; then
      echo "Blocked: Readonly agents cannot make mutating HTTP requests." >&2
      return 1
    fi
    return 0
  fi

  # --- Hex/binary inspection ---
  echo "$cmd" | grep -qE '^\s*(xxd|hexdump|od|strings)([[:space:]]|$)' && return 0

  # --- Archive inspection (read-only) ---
  echo "$cmd" | grep -qE '^\s*(tar\s+(-t|--list)|unzip\s+-l|zipinfo)([[:space:]]|$)' && return 0

  # --- Reviewer test runners (W3, bounded — see ro_test_runner_allowed) ---
  ro_test_runner_allowed "$cmd" && return 0

  # Not on allow-list
  return 1
}

# ============================================================
# MAIN: quote-aware split → per-segment deny (anchored for transparent
# segments, raw for everything else) → per-segment allow-list.
# ============================================================
# No naive fallback in a read-only lane: its quote-blind fragments can start with a
# quote remnant (`echo'`) that passes the allow-list while the real command rides along.
if ! SEGMENTS=$(ship_split_segments "$COMMAND"); then
  echo "Blocked: this hook cannot split the command reliably (unbalanced quotes, a comment or a heredoc). Simplify it." >&2
  exit 2
fi
# W2 fix N3: zero segments from BOTH splitters → fail CLOSED, not open.
if [ -z "$(printf '%s' "$SEGMENTS" | tr -d '[:space:]')" ]; then
  SEGMENTS=$(ship_naive_split "$COMMAND")
fi
if [ -z "$(printf '%s' "$SEGMENTS" | tr -d '[:space:]')" ]; then
  echo "Blocked: command produced no scannable segments (fail closed)." >&2
  exit 2
fi

while IFS= read -r segment; do
  segment=$(echo "$segment" | sed 's/^[[:space:]]*//')
  [ -z "$segment" ] && continue
  if ship_seg_transparent "$segment" "$RO_SAFE_ARGV"; then
    ro_check_anchored "$(ship_strip_quote_chars "$segment")"
  else
    ro_check_raw "$segment"
  fi
  if ! check_allowed "$segment"; then
    echo "Blocked: Command not on readonly allow-list: $(echo "$segment" | head -c 120)" >&2
    echo "Allowed: pr-buddy, gh pr view/diff/checks, git read ops, file inspection, searching, text processing" >&2
    exit 2
  fi
done <<EOF_SEGMENTS
$SEGMENTS
EOF_SEGMENTS

exit 0
