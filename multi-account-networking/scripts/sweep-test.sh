#!/usr/bin/env bash
# Self-test of sweep.sh with a fake aws first on PATH: no network, no account. Covers a clean set of accounts, a
# leftover in svp-network and in a spoke account, an organization switch left on, a list that cannot be read (an
# expired session), a missing account variable and a profile that signs in to the wrong account.
# Usage: bash scripts/sweep-test.sh
# shellcheck disable=SC2016 # bash -c '...' expands its own arguments, not this shell
set -euo pipefail

src=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
bin=$work/bin answers=$work/answers
mkdir -p "$bin" "$answers"
log=$work/calls.log
failures=0

unset SVP_AWS_MGMT_ACCOUNT_ID SVP_AWS_NETWORK_ACCOUNT_ID SVP_AWS_STG_ACCOUNT_ID SVP_AWS_PRD_ACCOUNT_ID AWS_PAGER \
  AWS_PROFILE AWS_REGION AWS_DEFAULT_REGION AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
export FAKE_LOG=$log FAKE_DIR=$work

# The fake aws answers $answers/<profile>_<region>_<service>_<command>, else $answers/<profile>_<service>_<command>,
# else $answers/<service>_<command>, else lists nothing; an answer that reads FAIL exits 255 as the CLI does when the
# session has expired.
cat >"$bin/aws" <<'EOF'
#!/usr/bin/env bash
echo "aws $*" >>"$FAKE_LOG"
[ "$1" = --profile ] && case $2 in anhnv-sso | anhnv-network | anhnv-stg | anhnv-prd) true ;; *) false ;; esac ||
  { echo "fake aws: --profile $2 is not a profile of the lab" >&2; exit 97; }
[ "$3" = --region ] && case $4 in ap-southeast-1 | us-east-1) true ;; *) false ;; esac ||
  { echo "fake aws: --region $4 is not one of the two Regions" >&2; exit 97; }
file=$FAKE_DIR/answers/$2_$4_$5_$6
[ -e "$file" ] || file=$FAKE_DIR/answers/$2_$5_$6
[ -e "$file" ] || file=$FAKE_DIR/answers/$5_$6
[ -e "$file" ] || exit 0
[ "$(cat "$file")" != FAIL ] || { echo "Error when retrieving token from sso: Token has expired" >&2; exit 255; }
cat "$file"
EOF
chmod +x "$bin/aws"
export PATH=$bin:$PATH

pass() { printf 'ok    %s\n' "$1"; }
bad() {
  printf 'FAIL  %s\n' "$1" >&2
  failures=$((failures + 1))
}
expect() {
  local name=$1
  shift
  if "$@"; then pass "$name"; else bad "$name"; fi
}
sweep() {
  rc=0
  : >"$log"
  SVP_AWS_MGMT_ACCOUNT_ID=000000000000 SVP_AWS_NETWORK_ACCOUNT_ID=${network-555555555555} \
    SVP_AWS_STG_ACCOUNT_ID=111111111111 SVP_AWS_PRD_ACCOUNT_ID=444444444444 \
    bash "$src/sweep.sh" >"$work/out" 2>"$work/err" || rc=$?
}
reset() {
  rm -f "$answers"/*
  echo 000000000000 >"$answers/anhnv-sso_sts_get-caller-identity"
  echo 555555555555 >"$answers/anhnv-network_sts_get-caller-identity"
  echo 111111111111 >"$answers/anhnv-stg_sts_get-caller-identity"
  echo 444444444444 >"$answers/anhnv-prd_sts_get-caller-identity"
  echo None >"$answers/ec2_describe-addresses"
}

# --- a clean set of accounts ------------------------------------------------------------------------------------------
reset
sweep
expect "clean accounts end 0" [ "$rc" = 0 ]
expect "and say nothing is left" grep -qx 'sweep: nothing left' "$work/out"
expect "every list reads none, None included" bash -c '! grep -Ev "^none  " "$1" | grep -v "^sweep: "' _ "$work/out"
expect "the fake aws refused no call" [ ! -s "$work/err" ]
expect "the four accounts are checked before any list" bash -c 'head -n 4 "$1" | grep -c " sts get-caller-identity " |
  grep -qx 4' _ "$log"
expect "tags are read in both Regions of each account" bash -c 'for p in anhnv-network anhnv-stg anhnv-prd anhnv-sso; do
  for r in ap-southeast-1 us-east-1; do
    grep -qx "none  $p $r: resources tagged Lab=multi-account-networking" "$1" || exit 1
  done; done' _ "$work/out"
expect "the hub kinds of svp-network are read" bash -c 'for k in "NAT gateways" "transit gateways" "VPN connections" \
  "Resolver endpoints" "Route 53 Profiles" "hosted zones"; do
  grep -qx "none  anhnv-network: $k" "$1" || exit 1; done' _ "$work/out"

# --- leftovers in svp-network and in a spoke account ------------------------------------------------------------------
reset
printf 'nat-0123456789abcdef0\n' >"$answers/anhnv-network_ec2_describe-nat-gateways"
printf 'vpce-0123456789abcdef0\n' >"$answers/anhnv-stg_ec2_describe-vpc-endpoints"
sweep
expect "leftovers end 1" [ "$rc" = 1 ]
expect "the NAT gateway is listed under svp-network" bash -c 'grep -A 1 "^LEFT  anhnv-network: NAT gateways$" "$1" |
  grep -qx nat-0123456789abcdef0' _ "$work/out"
expect "the endpoint is listed under stg only" bash -c 'grep -A 1 "^LEFT  anhnv-stg: VPC endpoints$" "$1" |
  grep -qx vpce-0123456789abcdef0 && grep -qx "none  anhnv-prd: VPC endpoints" "$1"' _ "$work/out"
expect "and nothing is said to be clean" bash -c '! grep -q "nothing left" "$1"' _ "$work/out"

# --- an organization switch left on -----------------------------------------------------------------------------------
# A destroy of core that stopped before the RAM switch, or a forgotten disable of Reachability Analyzer, leaves the
# management account with a trusted access that the plan of aws/org would remove.
reset
printf 'reachabilityanalyzer.networkinsights.amazonaws.com\n' \
  >"$answers/anhnv-sso_us-east-1_organizations_list-aws-service-access-for-organization"
sweep
expect "a switch left on ends 1" [ "$rc" = 1 ]
expect "and is listed under the management account" bash -c 'grep -A 1 \
  "^LEFT  anhnv-sso: organization switches of the session still on$" "$1" |
  grep -qx reachabilityanalyzer.networkinsights.amazonaws.com' _ "$work/out"
expect "the switch is read in us-east-1" grep -q -- '--profile anhnv-sso --region us-east-1 organizations' "$log"

# --- Organizations accounts and OUs carrying the Lab tag --------------------------------------------------------------
# The lab root account tags the svp-network account and its OU; they live across sessions and are not leftovers.
org_arns='arn:aws:organizations::000000000000:account/o-abcdefghij/555555555555\t'
org_arns+='arn:aws:organizations::000000000000:ou/o-abcdefghij/ou-abcd-efghijkl\n'
reset
printf '%b' "$org_arns" >"$answers/anhnv-sso_us-east-1_resourcegroupstaggingapi_get-resources"
sweep
expect "tagged Organizations account and OU alone end 0" [ "$rc" = 0 ]
expect "and the tag list of the management account reads none" grep -qx \
  'none  anhnv-sso us-east-1: resources tagged Lab=multi-account-networking' "$work/out"
reset
printf '%b%s\n' "$org_arns" arn:aws:ec2:us-east-1:000000000000:instance/i-01 \
  >"$answers/anhnv-sso_us-east-1_resourcegroupstaggingapi_get-resources"
sweep
expect "an Organizations ARN beside another ARN still ends 1" [ "$rc" = 1 ]
expect "and only the other ARN is listed" bash -c 'grep -A 2 \
  "^LEFT  anhnv-sso us-east-1: resources tagged Lab=multi-account-networking$" "$1" |
  grep -qx "arn:aws:ec2:us-east-1:000000000000:instance/i-01" && ! grep -q organizations "$1"' _ "$work/out"

# --- a list that cannot be read ---------------------------------------------------------------------------------------
reset
echo FAIL >"$answers/anhnv-prd_ec2_describe-vpcs"
sweep
expect "a failed list ends 1" [ "$rc" = 1 ]
expect "and is marked ERROR, not none" bash -c 'grep -q "^ERROR anhnv-prd: VPCs" "$1" &&
  ! grep -q "^none  anhnv-prd: VPCs" "$1"' _ "$work/out"
expect "and nothing is said to be clean" bash -c '! grep -q "nothing left" "$1"' _ "$work/out"
expect "the error says why" grep -q 'lists marked ERROR were not read' "$work/err"
expect "the other lists still run" grep -q '^none  anhnv-sso: Reachability Analyzer paths$' "$work/out"

# --- an expired session, a missing variable, a wrong account ----------------------------------------------------------
reset
echo FAIL >"$answers/anhnv-stg_sts_get-caller-identity"
sweep
expect "an expired session fails before any list" bash -c '[ "$1" = 1 ] && [ ! -s "$2" ] &&
  grep -q "with profile anhnv-stg" "$3"' _ "$rc" "$work/out" "$work/err"
reset
network='' sweep
expect "no network account variable: fails without an aws call" bash -c '[ "$1" = 1 ] && [ ! -s "$2" ] &&
  grep -q "SVP_AWS_NETWORK_ACCOUNT_ID" "$3"' _ "$rc" "$log" "$work/err"
reset
echo 111111111111 >"$answers/anhnv-network_sts_get-caller-identity"
sweep
expect "a profile on another account: fails before any list" bash -c '[ "$1" = 1 ] &&
  grep -q "profile anhnv-network signs in to 111111111111" "$2" && ! grep -q -v " sts get-caller-identity " "$3"' \
  _ "$rc" "$work/err" "$log"

if [ "$failures" -gt 0 ]; then
  echo "FAIL  $failures check(s) failed" >&2
  exit 1
fi
echo "ok    every check passed"
