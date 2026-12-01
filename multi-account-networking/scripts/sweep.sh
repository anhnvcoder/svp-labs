#!/usr/bin/env bash
# Read-only leftover sweep after hybrid and core are destroyed: tag Lab=multi-account-networking or prefix svp-lab-net
# in svp-network (the main path's sweep never reads it), svp-stg, svp-prd, management, plus the two org switches.
# Exits 1 when a list is not empty or could not be read.
# Usage: scripts/sweep.sh, with SVP_AWS_MGMT_ACCOUNT_ID, _NETWORK_, _STG_ and _PRD_ACCOUNT_ID exported
set -euo pipefail
export AWS_PAGER=""

lab=svp-lab-net
tag=multi-account-networking
home=ap-southeast-1
found=0
failed=0

# The profile of each account and the variable that holds its 12 digits.
accounts='anhnv-sso SVP_AWS_MGMT_ACCOUNT_ID
anhnv-network SVP_AWS_NETWORK_ACCOUNT_ID
anhnv-stg SVP_AWS_STG_ACCOUNT_ID
anhnv-prd SVP_AWS_PRD_ACCOUNT_ID'

fail() {
  echo "sweep: $*" >&2
  exit 1
}

aws_() {
  local profile=$1 region=$2
  shift 2
  aws --profile "$profile" --region "$region" "$@"
}

# list TITLE COMMAND...: prints TITLE and what COMMAND lists, one item per line; "None" and blanks count as nothing.
# A list that could not be read proves nothing, so it is marked ERROR, never none.
list() {
  local title=$1 out
  shift
  if ! out=$("$@"); then
    printf 'ERROR %s\n' "$title"
    failed=1
    return 0
  fi
  out=$(tr '\t' '\n' <<<"$out" | grep -v -e '^None$' -e '^$' || true)
  if [ -n "$out" ]; then
    printf 'LEFT  %s\n%s\n' "$title" "$out"
    found=1
  else
    printf 'none  %s\n' "$title"
  fi
}

# tagged PROFILE REGION: ARNs tagged Lab=$tag, minus Organizations accounts and OUs. The lab root account tags the
# svp-network account and its OU, which outlive every session, so they never count as a leftover.
tagged() {
  local out
  out=$(aws_ "$1" "$2" resourcegroupstaggingapi get-resources --tag-filters "Key=Lab,Values=$tag" \
    --query 'ResourceTagMappingList[].ResourceARN' --output text) || return
  tr '\t' '\n' <<<"$out" | grep -v '^arn:aws:organizations::' || true
}

while read -r p v; do
  [[ ${!v:-} =~ ^[0-9]{12}$ ]] || fail "export $v=<the 12 digits of the account of profile $p> first (never in a file)"
done <<<"$accounts"
while read -r p v; do
  account=$(aws_ "$p" "$home" sts get-caller-identity --query Account --output text) ||
    fail "sts get-caller-identity with profile $p"
  [ "$account" = "${!v}" ] || fail "profile $p signs in to $account, not to $v"
done <<<"$accounts"

for p in anhnv-network anhnv-stg anhnv-prd anhnv-sso; do
  for region in "$home" us-east-1; do
    list "$p $region: resources tagged Lab=$tag" tagged "$p" "$region"
  done
done

# What the session builds in each member account, by name, in case a tag is missing.
for p in anhnv-network anhnv-stg anhnv-prd; do
  list "$p: transit gateway attachments" aws_ "$p" "$home" ec2 describe-transit-gateway-attachments --output text \
    --filters "Name=tag:Name,Values=$lab*" Name=state,Values=pendingAcceptance,pending,available,modifying \
    --query 'TransitGatewayAttachments[].TransitGatewayAttachmentId'
  list "$p: running or stopped instances" aws_ "$p" "$home" ec2 describe-instances --output text \
    --filters "Name=tag:Name,Values=$lab-*" Name=instance-state-name,Values=pending,running,stopping,stopped \
    --query 'Reservations[].Instances[].InstanceId'
  list "$p: VPCs" aws_ "$p" "$home" ec2 describe-vpcs --filters "Name=tag:Name,Values=$lab-*" --output text \
    --query 'Vpcs[].VpcId'
  list "$p: network interfaces of the lab's security groups" aws_ "$p" "$home" ec2 describe-network-interfaces \
    --filters "Name=group-name,Values=$lab-*" --query 'NetworkInterfaces[].NetworkInterfaceId' --output text
  list "$p: VPC endpoints" aws_ "$p" "$home" ec2 describe-vpc-endpoints --filters "Name=tag:Name,Values=$lab-*" \
    --query "VpcEndpoints[?State!='deleted'].VpcEndpointId" --output text
  list "$p: IAM roles" aws_ "$p" us-east-1 iam list-roles --output text \
    --query "Roles[?starts_with(RoleName, '$lab-')].RoleName"
done

# svp-network holds nothing but the lab, so every billed kind is listed whatever its name or tag.
n=anhnv-network
list "$n: NAT gateways" aws_ "$n" "$home" ec2 describe-nat-gateways --filter Name=state,Values=pending,available \
  --query 'NatGateways[].NatGatewayId' --output text
list "$n: Elastic IPs" aws_ "$n" "$home" ec2 describe-addresses --query 'Addresses[].AllocationId' --output text
list "$n: transit gateways" aws_ "$n" "$home" ec2 describe-transit-gateways \
  --filters Name=state,Values=pending,available,modifying --query 'TransitGateways[].TransitGatewayId' --output text
list "$n: VPN connections" aws_ "$n" "$home" ec2 describe-vpn-connections \
  --filters Name=state,Values=pending,available --query 'VpnConnections[].VpnConnectionId' --output text
list "$n: customer gateways" aws_ "$n" "$home" ec2 describe-customer-gateways \
  --filters Name=state,Values=pending,available --query 'CustomerGateways[].CustomerGatewayId' --output text
list "$n: Route 53 Profiles" aws_ "$n" "$home" route53profiles list-profiles --query 'ProfileSummaries[].Name' \
  --output text
list "$n: Resolver endpoints" aws_ "$n" "$home" route53resolver list-resolver-endpoints \
  --query 'ResolverEndpoints[].Name' --output text
list "$n: Resolver forward rules" aws_ "$n" "$home" route53resolver list-resolver-rules \
  --query "ResolverRules[?RuleType=='FORWARD'].Name" --output text
list "$n: RAM shares" aws_ "$n" "$home" ram get-resource-shares --resource-owner SELF \
  --resource-share-status ACTIVE --query 'resourceShares[].name' --output text
list "$n: VPN key secrets" aws_ "$n" "$home" secretsmanager list-secrets --filters Key=name,Values=s2svpn \
  --query 'SecretList[].Name' --output text
list "$n: hosted zones" aws_ "$n" us-east-1 route53 list-hosted-zones --query 'HostedZones[].Name' --output text

list "anhnv-prd: load balancers" aws_ anhnv-prd "$home" elbv2 describe-load-balancers --output text \
  --query "LoadBalancers[?starts_with(LoadBalancerName, '$lab')].LoadBalancerName"
list "anhnv-prd: endpoint services" aws_ anhnv-prd "$home" ec2 describe-vpc-endpoint-service-configurations \
  --filters "Name=tag:Name,Values=$lab-*" --query 'ServiceConfigurations[].ServiceId' --output text

m=anhnv-sso
list "$m: Reachability Analyzer paths" aws_ "$m" "$home" ec2 describe-network-insights-paths --output text \
  --query "NetworkInsightsPaths[?Tags[?Key=='Lab' && Value=='$tag']].NetworkInsightsPathId"
list "$m: Reachability Analyzer analyses" aws_ "$m" "$home" ec2 describe-network-insights-analyses --output text \
  --query "NetworkInsightsAnalyses[?Tags[?Key=='Lab' && Value=='$tag']].NetworkInsightsAnalysisId"
ra=reachabilityanalyzer.networkinsights.amazonaws.com
switches="ServicePrincipal=='ram.amazonaws.com' || ServicePrincipal=='$ra'"
list "$m: organization switches of the session still on" aws_ "$m" us-east-1 \
  organizations list-aws-service-access-for-organization --output text \
  --query "EnabledServicePrincipals[?$switches].ServicePrincipal"

[ "$found" = 0 ] || echo "sweep: leftovers above; delete them, then run the sweep again" >&2
[ "$failed" = 0 ] ||
  echo "sweep: lists marked ERROR were not read (an expired session?); fix that, then run the sweep again" >&2
[ "$found$failed" = 00 ] || exit 1
echo "sweep: nothing left"
