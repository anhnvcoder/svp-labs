#!/usr/bin/env bash
# Static check of the aws commands a learner runs below each directory given (file:line of each miss, exit 1 on one):
# in a shell code block of a .md, profile (AWS_PROFILE= or --profile), --region, --no-cli-pager; in scripts/*.sh but
# *-test.sh, --region, --profile unless the header says "# Runs on: instance", and export AWS_PAGER="".
# Design notes: docs/terraform-commands.md#lệnh-aws-trong-readme

# Usage: scripts/aws-cmd-check.sh <dir> ... (relative to the repository root; . is every directory but drills/)
set -euo pipefail

[ $# -gt 0 ] || {
  echo "usage: $(basename "$0") <dir> ..." >&2
  exit 2
}
cd "$(dirname "$0")/.."

# check md|sh FILE: md reads the fenced blocks with no info string or a shell one, sh the whole file. A call is the text
# from "aws " to the next aws call of the same joined line; the AWS_PROFILE= that counts is an environment assignment
# right before it, so an export earlier in the block does not.
check() {
  awk -v mode="$1" '
    function report(line, what, cmd) {
      sub(/[ \t]+$/, "", cmd)
      if (length(cmd) > 100) cmd = substr(cmd, 1, 100) "..."
      printf "%s:%d: aws without %s: %s\n", FILENAME, line, what, cmd
      bad = 1
    }
    function scan(text, line,    s, n, i, pos, rest, off, args, prefix, miss) {
      if (text ~ /^[ \t]*#/) return
      s = " " text
      n = 0; off = 0; rest = s
      while (match(rest, /[ \t;|&(`]aws[ \t]/)) {
        pos[++n] = off + RSTART + 1
        off += RSTART + 4
        rest = substr(s, off + 1)
      }
      for (i = 1; i <= n; i++) {
        args = (i < n) ? substr(s, pos[i], pos[i + 1] - pos[i]) : substr(s, pos[i])
        if (args ~ /^aws[ \t]+--version([ \t]|$)/) continue
        if (!first) first = line
        prefix = substr(s, 1, pos[i] - 1)
        miss = ""
        if (need_profile && args !~ /--profile([ \t=]|$)/ &&
            prefix !~ /AWS_PROFILE=[^ \t]*[ \t]+([A-Za-z_][A-Za-z0-9_]*=[^ \t]*[ \t]+)*$/) miss = miss ", profile"
        if (args !~ /--region([ \t=]|$)/) miss = miss ", --region"
        if (mode == "md" && args !~ /--no-cli-pager([ \t]|$)/) miss = miss ", --no-cli-pager"
        if (miss != "") report(line, substr(miss, 3), args)
      }
    }
    BEGIN { need_profile = 1; header = (mode == "sh") }
    mode == "sh" && header {
      if ($0 ~ /^# Runs on: instance[ \t]*$/) need_profile = 0
      else if ($0 !~ /^[ \t]*(#|$)/) header = 0
    }
    mode == "sh" && /^export AWS_PAGER=""[ \t]*$/ { pager = 1 }
    mode == "md" && match($0, /^[ \t]*(```+|~~~+)/) {
      m = substr($0, 1, RLENGTH); sub(/^[ \t]*/, "", m); info = substr($0, RLENGTH + 1)
      if (fence == "") {
        fence = m; sub(/^[ \t]*/, "", info); sub(/[ \t].*$/, "", info)
        shell = (info == "" || info ~ /^(sh|bash|shell|zsh|console)$/)
        next
      }
      if (substr(m, 1, 1) == substr(fence, 1, 1) && length(m) >= length(fence) && info ~ /^[ \t]*$/) {
        fence = ""; joined = ""; next
      }
    }
    mode == "md" && (fence == "" || !shell) { next }
    {
      text = $0
      if (joined == "") start = FNR
      if (text ~ /\\[ \t]*$/) { sub(/\\[ \t]*$/, " ", text); joined = joined text; next }
      scan(joined text, start)
      joined = ""
    }
    END {
      if (mode == "sh" && first && !pager) {
        printf "%s:%d: aws called without export AWS_PAGER=\"\" in the script\n", FILENAME, first
        bad = 1
      }
      exit bad
    }
  ' "$2"
}

for d in "$@"; do
  d=${d%/}
  case $d in /* | .. | ../* | */.. | */../*)
    echo "$d is outside the repository; give a path relative to it" >&2
    exit 2
    ;;
  esac
  [ -d "$d" ] || {
    echo "$d is not a directory" >&2
    exit 2
  }
done

# drills/ holds copies of other repositories, checked where they come from; scripts/ holds the tools of this
# repository, not of a lab; hidden directories hold no lab file (.session/, .plugin-cache/, .terraform/).
rc=0
n=0
for d in "$@"; do
  while IFS= read -r f; do
    n=$((n + 1))
    case $f in
      *.md) check md "$f" || rc=1 ;;
      *-test.sh) n=$((n - 1)) ;;
      *) check sh "$f" || rc=1 ;;
    esac
  done < <(find "${d%/}" -path ./drills -prune -o -path ./scripts -prune -o -name '.?*' -type d -prune -o -type f \
    \( -name '*.md' -o -path '*/scripts/*.sh' \) -print | sed 's|^\./||' | sort)
done
echo "aws-cmd-check: $n files" >&2
exit $rc
