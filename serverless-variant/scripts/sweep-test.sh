#!/usr/bin/env bash
# Self-test of sweep.sh with a fake aws first on PATH that refuses a call without profile anhnv-stg and region
# ap-southeast-1: a clean account, a leftover, an unreadable list, a missing or wrong account. No network, no account.
# Usage: bash scripts/sweep-test.sh
# shellcheck disable=SC2016 # bash -c '...' expands its own arguments, not this shell
set -euo pipefail

src=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
bin=${work}/bin answers=${work}/answers
mkdir -p "${bin}" "${answers}"
log=${work}/calls.log
failures=0

unset SVP_AWS_STG_ACCOUNT_ID AWS_PAGER AWS_PROFILE AWS_REGION AWS_DEFAULT_REGION \
  AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
export FAKE_LOG=${log} FAKE_DIR=${work}

# The fake aws answers $answers/<service>_<command>, else lists nothing; an answer that reads FAIL exits 255 as the
# CLI does when the session has expired.
cat >"${bin}/aws" <<'EOF'
#!/usr/bin/env bash
echo "aws $*" >>"${FAKE_LOG}"
[[ "$1 $2 $3 $4" == "--profile anhnv-stg --region ap-southeast-1" ]] ||
  { echo "fake aws: not --profile anhnv-stg --region ap-southeast-1 first: $*" >&2; exit 97; }
file=${FAKE_DIR}/answers/$5_$6
[[ -e "${file}" ]] || exit 0
[[ "$(cat "${file}")" != FAIL ]] || { echo "Error when retrieving token from sso: Token has expired" >&2; exit 255; }
cat "${file}"
EOF
chmod +x "${bin}/aws"
export PATH=${bin}:${PATH}
[[ "$(command -v aws)" == "${bin}/aws" ]] || { echo "FAIL  the fake aws is not first on PATH" >&2; exit 1; }

pass() { printf 'ok    %s\n' "$1"; }
bad() {
  printf 'FAIL  %s\n' "$1" >&2
  failures=$((failures + 1))
}
expect() {
  local name=$1
  shift
  if "$@"; then pass "${name}"; else bad "${name}"; fi
}
sweep() {
  rc=0
  : >"${log}"
  SVP_AWS_STG_ACCOUNT_ID=${account-000000000000} bash "${src}/sweep.sh" >"${work}/out" 2>"${work}/err" || rc=$?
}
reset() {
  rm -f "${answers}"/*
  echo 000000000000 >"${answers}/sts_get-caller-identity"
  echo None >"${answers}/dynamodb_list-tables"
}

# --- a clean account --------------------------------------------------------------------------------------------------
reset
sweep
expect "a clean account ends 0" [ "${rc}" = 0 ]
expect "and says nothing is left" grep -qx 'sweep: nothing left' "${work}/out"
expect "every list reads none, None included" bash -c '! grep -Ev "^none  " "$1" | grep -v "^sweep: "' _ "${work}/out"
expect "the tag list and the IAM roles are read" bash -c \
  'grep -qx "none  resources tagged Lab=serverless-variant" "$1" &&
  grep -qx "none  IAM roles" "$1"' _ "${work}/out"
expect "the fake aws refused no call" [ ! -s "${work}/err" ]
expect "every call names the profile and the region" bash -c \
  '! grep -v "^aws --profile anhnv-stg --region ap-southeast-1 " "$1"' _ "${log}"
expect "the account is checked before any list" bash -c 'head -n 1 "$1" | grep -q " sts get-caller-identity "' \
  _ "${log}"

# --- a leftover -------------------------------------------------------------------------------------------------------
reset
printf 'svp-lab-sls-counter\n' >"${answers}/lambda_list-functions"
sweep
expect "a leftover ends 1" [ "${rc}" = 1 ]
expect "and is listed under its title" bash -c \
  'grep -A 1 "^LEFT  Lambda functions$" "$1" | grep -qx svp-lab-sls-counter' \
  _ "${work}/out"
expect "and nothing is said to be clean" bash -c '! grep -q "nothing left" "$1"' _ "${work}/out"

# --- a list that cannot be read ---------------------------------------------------------------------------------------
reset
echo FAIL >"${answers}/stepfunctions_list-state-machines"
sweep
expect "a failed list ends 1" [ "${rc}" = 1 ]
expect "and is marked ERROR, not none" bash -c 'grep -qx "ERROR state machines" "$1" &&
  ! grep -q "^none  state machines" "$1"' _ "${work}/out"
expect "and nothing is said to be clean" bash -c '! grep -q "nothing left" "$1"' _ "${work}/out"
expect "the error says why" grep -q 'lists marked ERROR were not read' "${work}/err"
expect "the other lists still run" grep -qx 'none  IAM roles' "${work}/out"

# --- an expired session, a missing or wrong account -------------------------------------------------------------------
reset
echo FAIL >"${answers}/sts_get-caller-identity"
sweep
expect "an expired session fails before any list" \
  bash -c '[ "$1" = 1 ] && [ ! -s "$2" ] && [ "$(wc -l <"$3")" -eq 1 ]' \
  _ "${rc}" "${work}/out" "${log}"
reset
account='' sweep
expect "no account variable: fails without an aws call" bash -c '[ "$1" = 1 ] && [ ! -s "$2" ]' _ "${rc}" "${log}"
echo 444444444444 >"${answers}/sts_get-caller-identity"
sweep
expect "another account: fails before any list" bash -c '[ "$1" = 1 ] && grep -q "signs in to 444444444444" "$2" &&
  [ "$(wc -l <"$3")" -eq 1 ]' _ "${rc}" "${work}/err" "${log}"

if [[ "${failures}" -gt 0 ]]; then
  echo "FAIL  ${failures} check(s) failed" >&2
  exit 1
fi
echo "ok    every check passed"
