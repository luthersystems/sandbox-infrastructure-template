#!/usr/bin/env bash
set -euo pipefail

# Tests what the plays get for a network of one organization, for one of
# several, and with voting on (docs/voting.md). The first matters most: a
# running network takes an update of this repository, and another endorsement
# policy, more peers or another gateway version there would change it with no
# one having asked.
#
# It needs ansible-playbook, as tests/test-fabric-collections.sh.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ANSIBLE_PLAYBOOK="${ANSIBLE_PLAYBOOK:-ansible-playbook}"
WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

pass() { echo "  PASS: $1"; }
fail() {
  echo "  FAIL: $1"
  exit 1
}

# check NAME INVENTORY CONDITION...: with the inventory vars (JSON), every
# condition holds.
check() {
  local name="$1" inventory="$2" c
  shift 2
  {
    cat <<EOF
- hosts: localhost
  connection: local
  gather_facts: false
  vars:
    phylum_version: v7
    luther_env: default
    project_id: test
    substrate_chaincode_version: v3.0.0
    k8s_fabric_network_domain_root: example.com
EOF
    # umbrella.yaml is read as a whole, so each name in it needs a value.
    for c in app_version domain frontend_certificate_arn luther_project_name oracle_image_repo substrate_license \
      connectorhub_service_account_iam_role_arn oracle_service_account_iam_role_arn connectorhub_version \
      k8s_fabric_crypto_config shiroclient_gateway_version umbrella_connectorhub_storage_class \
      umbrella_connectorhub_storage_size umbrella_connectorhub_volume_type_override; do
      echo "    $c: any"
    done
    cat <<EOF
  vars_files:
    - $REPO_ROOT/ansible/vars/umbrella.yaml
    - $WORKDIR/inventory.json
    - $REPO_ROOT/ansible/vars/fabric_network_vars.yaml
    - $REPO_ROOT/ansible/vars/phylum_vars.yaml
    - $REPO_ROOT/ansible/vars/phylum_vote_vars.yaml
  tasks:
    - assert:
        that:
EOF
    for c in "$@"; do printf '          - >-\n            %s\n' "$c"; done
  } >"$WORKDIR/play.yaml"
  printf '%s' "$inventory" >"$WORKDIR/inventory.json"
  if ! "$ANSIBLE_PLAYBOOK" -i localhost, "$WORKDIR/play.yaml" >"$WORKDIR/out" 2>&1; then
    cat "$WORKDIR/out"
    fail "$name"
  fi
  pass "$name"
}

as_before=(
  "fabric_orgs == [{'name': 'org1', 'msp': 'Org1MSP', 'peers': 1}]"
  "fabric_chaincode_endorsement_policy == \"OR('Org1MSP.member')\""
  "fabric_shiroclient_client_mode == ''"
  "shiroclient_cli_org == 'org1' and shiroclient_cli_msp == 'Org1MSP'"
  "shiroclient_cli_other_orgs == []"
  "fabric_external_orgs == []"
  "umbrella_values.shiroclient.sdk.network.mspID == 'Org1MSP' and umbrella_values.connectorhub.dlt.mspID == 'Org1MSP'"
  "phylum_gateway_version == 'v7'"
)
check "one organization is as before" '{"org_names": ["org1"]}' "${as_before[@]}"
check "more names in org_names alone change nothing" \
  '{"org_names": ["org1", "org2", "org3"]}' "${as_before[@]}"
check "several organizations: more than half must endorse" \
  '{"org_names": ["org1", "org2", "org3"], "fabric_org_names": "{{ org_names }}"}' \
  "fabric_orgs | map(attribute='msp') | list == ['Org1MSP', 'Org2MSP', 'Org3MSP']" \
  "fabric_chaincode_endorsement_policy == \"OutOf(2,'Org1MSP.member','Org2MSP.member','Org3MSP.member')\"" \
  "fabric_shiroclient_client_mode == 'gateway'" \
  "shiroclient_cli_other_orgs == [{'org': 'org2', 'mspID': 'Org2MSP'}, {'org': 'org3', 'mspID': 'Org3MSP'}]"
check "two organizations: both must endorse" \
  '{"org_names": ["org1", "org2"], "fabric_org_names": "{{ org_names }}"}' \
  "fabric_chaincode_endorsement_policy == \"OutOf(2,'Org1MSP.member','Org2MSP.member')\""
check "an operator of one organization on a shared network" \
  '{"org_names": ["org2"], "fabric_network_org_names": ["org1", "org2", "org3"]}' \
  "fabric_orgs | map(attribute='name') | list == ['org2']" \
  "shiroclient_cli_msp == 'Org2MSP'" \
  "fabric_chaincode_endorsement_policy is match('OutOf.2,')" \
  "shiroclient_cli_other_orgs | map(attribute='org') | list == ['org1', 'org3']" \
  "fabric_external_orgs | map(attribute='domain') | list == ['org1.example.com', 'org3.example.com']" \
  "umbrella_values.shiroclient.sdk.network.org == 'org2'" \
  "umbrella_values.shiroclient.sdk.network.mspID == 'Org2MSP'" \
  "umbrella_values.connectorhub.dlt.mspID == 'Org2MSP'" \
  "vote_org == 'org2' and vote_namespace == 'shiroclient-cli'"
check "an inventory can set the endorsement policy" \
  "{\"org_names\": [\"org1\"], \"fabric_endorsement_policy\": \"OR('Org9MSP.member')\"}" \
  "fabric_chaincode_endorsement_policy == \"OR('Org9MSP.member')\""
check "with voting the gateway follows the live version" \
  '{"org_names": ["org1"], "phylum_voting": true}' "phylum_gateway_version == 'latest'"
check "the vote playbook only shows the vote by default" \
  '{"org_names": ["org1"]}' "vote_action == 'status'" "vote_charter == ''" "not (vote_emergency | bool)"
VOTE_ACTION=withdraw check "phylum_approve.yaml wins over VOTE_ACTION" \
  '{"org_names": ["org1"], "vote_playbook_action": "approve"}' "vote_action == 'approve'"
VOTE_ORG=org2 VOTE_REASON='Reviewed by two people' check "the values come from the environment" \
  '{"org_names": ["org1", "org2"], "fabric_org_names": "{{ org_names }}"}' \
  "vote_org == 'org2' and vote_namespace == 'shiroclient-cli-org2'" "vote_reason == 'Reviewed by two people'"

# The mars wrapper passes the values on, each as one.
mkdir "$WORKDIR/bin"
cat >"$WORKDIR/bin/docker" <<'EOF'
#!/bin/bash
[ "$1" = run ] || exit 0
printf '%s\n' "$*"
echo "reason=$VOTE_REASON"
EOF
chmod +x "$WORKDIR/bin/docker"
out="$(cd "$REPO_ROOT" && HOME="$WORKDIR" CLONE_DIR="$WORKDIR" PATH="$WORKDIR/bin:$PATH" \
  VOTE_ORG=org2 VOTE_REASON='two words' ./mars default ansible-playbook phylum_vote.yaml)"
grep -q -- '-e VOTE_ORG ' <<<"$out" && grep -q -- '-e VOTE_REASON ' <<<"$out" && grep -qx 'reason=two words' <<<"$out" ||
  fail "the mars wrapper passes the VOTE_ values on"
if grep -q VOTE_VERSION <<<"$out"; then fail "the mars wrapper passes only values that are set"; fi
pass "the mars wrapper passes the VOTE_ values on"

# A play that names an organization by hand would leave the others out.
if grep -nE '(_org|organization|name): org[0-9]|Org[0-9]MSP' "$REPO_ROOT"/ansible/*.yaml "$REPO_ROOT"/ansible/vars/*.yaml; then
  fail "the plays take every organization from fabric_orgs"
fi
pass "the plays take every organization from fabric_orgs"
