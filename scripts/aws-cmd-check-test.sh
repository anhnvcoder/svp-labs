#!/usr/bin/env bash
# Self-test of scripts/aws-cmd-check.sh on a tree of its own: one lab with a README and scripts that hold one sample of
# each kind of aws command, good and bad. No aws command runs; no network.
# Usage: bash scripts/aws-cmd-check-test.sh

# The samples hold literal $VAR and backticks for the checked files, not for this shell.
# shellcheck disable=SC2016
set -euo pipefail

src=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/scripts" "$work/lab/scripts" "$work/lab/docs" "$work/drills/copy/scripts"
cp "$src/aws-cmd-check.sh" "$work/scripts/"
failures=0

pass() { printf 'ok    %s\n' "$1"; }
bad() {
  printf 'FAIL  %s\n' "$1" >&2
  failures=$((failures + 1))
}
# run DIR...: the check on DIR, output in $out, exit code in $rc.
run() {
  rc=0
  out=$(bash "$work/scripts/aws-cmd-check.sh" "$@" 2>&1) || rc=$?
}
# has NAME PATTERN: the output holds a line matching PATTERN (grep -E).
has() {
  if grep -qE "$2" <<<"$out"; then pass "$1"; else bad "$1: no line like '$2' in: $out"; fi
}
hasnt() {
  if grep -qE "$2" <<<"$out"; then bad "$1: unexpected line like '$2' in: $out"; else pass "$1"; fi
}
# code NAME RC: the last run exited RC.
code() {
  if [ "$rc" = "$2" ]; then pass "$1"; else bad "$1: exit $rc: $out"; fi
}

# Markdown: line 4 env profile, 5 --profile, 6-7 joined line, 8 two calls in one line, 10 after an export that does not
# count, 11 no --region, 12 no --no-cli-pager, 13 --version, 14 a comment, 18 inside a json block, 21 inline in prose.
cat >"$work/lab/README.md" <<'EOF'
# Lab

```sh
AWS_PROFILE=anhnv-stg aws --no-cli-pager sts get-caller-identity --region ap-southeast-1
aws --no-cli-pager s3 ls --profile anhnv-stg --region ap-southeast-1
AWS_PROFILE=anhnv-stg aws --no-cli-pager ec2 describe-vpcs \
  --region ap-southeast-1 --query 'Vpcs[].VpcId'
A=$(AWS_PROFILE=p aws --no-cli-pager s3 ls --region r) && AWS_PROFILE=p X=1 aws --no-cli-pager s3 ls --region r
export AWS_PROFILE=anhnv-stg
aws --no-cli-pager sqs list-queues --region ap-southeast-1
AWS_PROFILE=anhnv-stg aws --no-cli-pager lambda list-functions
AWS_PROFILE=anhnv-stg aws lambda list-layers --region ap-southeast-1
aws --version
# aws s3 ls is the old way
```

```json
{"Command": "aws s3 ls"}
```

Prose may name `aws s3 ls` inline.
EOF

# A script run from the learner's machine through a wrapper of any name: the wrapper and a direct call are good,
# line 10 lacks --profile, line 11-12 a joined call lacks --region; a "/aws/" path is no call.
cat >"$work/lab/scripts/machine.sh" <<'EOF'
#!/usr/bin/env bash
# Runs on: the learner's machine.
set -euo pipefail
export AWS_PAGER=""

call() { aws --profile "$p" --region "$r" "$@"; }
call logs describe-log-groups --log-group-name-prefix /aws/lambda/x
aws --profile "$p" --region "$r" sts get-caller-identity
out=$(aws --profile "$p" --region "$r" s3 ls) || true
aws --region "$r" s3 ls
aws --profile "$p" ec2 describe-vpcs \
  --query 'Vpcs[].VpcId'
EOF

# A script that runs on an instance: no profile asked for, --region still is (line 8).
cat >"$work/lab/scripts/instance.sh" <<'EOF'
#!/usr/bin/env bash
# Reads a secret on the instance.
# Runs on: instance

set -euo pipefail
export AWS_PAGER=""
aws secretsmanager get-secret-value --secret-id x --region "$r"
aws ssm get-parameter --name x
EOF

# Calls aws without the pager export (line 4); the test of a script and drills/ are not checked.
cat >"$work/lab/scripts/nopager.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

aws --profile "$p" --region "$r" s3 ls
EOF
printf '#!/usr/bin/env bash\naws s3 ls\n' >"$work/lab/scripts/machine-test.sh"
printf '#!/usr/bin/env bash\naws s3 ls\n' >"$work/drills/copy/scripts/copy.sh"
cat >"$work/lab/docs/page.md" <<'EOF'
# Docs

```sh
AWS_PROFILE=anhnv-stg aws --no-cli-pager s3 ls --region ap-southeast-1
```
EOF

run lab
code "a miss exits 1" 1
hasnt "AWS_PROFILE= before aws" '^lab/README.md:4:'
hasnt "--profile" '^lab/README.md:5:'
hasnt "joined line read as one command" '^lab/README.md:(6|7):'
hasnt "two calls in one line, each with its profile" '^lab/README.md:8:'
has "an earlier export is no profile" '^lab/README.md:10: aws without profile: aws --no-cli-pager sqs'
has "no --region in Markdown" '^lab/README.md:11: aws without --region: aws --no-cli-pager lambda list-functions'
has "no --no-cli-pager in Markdown" '^lab/README.md:12: aws without --no-cli-pager: aws lambda list-layers'
hasnt "aws --version" '^lab/README.md:13:'
hasnt "shell comment" '^lab/README.md:14:'
hasnt "json block" '^lab/README.md:18:'
hasnt "inline code in prose" '^lab/README.md:21:'
hasnt "a page of docs/ with a good command" '^lab/docs/page.md'
hasnt "wrapper and direct calls with profile and region" '^lab/scripts/machine.sh:(6|7|8|9):'
has "script call without --profile" '^lab/scripts/machine.sh:10: aws without profile: aws --region'
has "joined script call without --region" '^lab/scripts/machine.sh:11: aws without --region: aws --profile "\$p" ec2'
hasnt "instance script needs no profile" '^lab/scripts/instance.sh:7:'
has "instance script without --region" '^lab/scripts/instance.sh:8: aws without --region: aws ssm get-parameter'
has "script without the pager export" '^lab/scripts/nopager.sh:4: aws called without export AWS_PAGER'
hasnt "a pager export is enough" 'machine.sh.*AWS_PAGER|instance.sh.*AWS_PAGER'
hasnt "a *-test.sh is not checked" 'machine-test.sh'

run .
hasnt "drills/ is not checked" 'drills/'
has "the whole tree finds the lab" '^lab/README.md:10:'

rm "$work/lab/README.md" "$work/lab/scripts/machine.sh" "$work/lab/scripts/instance.sh" "$work/lab/scripts/nopager.sh"
run lab
code "a clean lab exits 0" 0

run missing
code "a missing directory exits 2" 2
run ../lab
code "a directory outside the repository exits 2" 2

[ "$failures" -eq 0 ] || {
  echo "FAIL  $failures check(s) of aws-cmd-check.sh" >&2
  exit 1
}
echo "ok    aws-cmd-check.sh"
