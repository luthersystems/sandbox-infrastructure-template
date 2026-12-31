#!/usr/bin/env bash
set -euo pipefail

# Tests the private data collections that ansible/vars/fabric_network_vars.yaml
# makes from a project's fabric.yaml. An error here stays hidden in a deploy:
# mars commits a chaincode definition once per version, so a wrong list stays
# on the channel until the next version, and a request to Connector Hub fails.
#
# It needs ansible-playbook. A GitHub runner has it; elsewhere set
# ANSIBLE_PLAYBOOK to its path.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ANSIBLE_PLAYBOOK="${ANSIBLE_PLAYBOOK:-ansible-playbook}"
WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

collection() {
  printf '{"name": "%s", "policy": "%s", "requiredPeerCount": 0, "maxPeerCount": %s, "blockToLive": 0, "memberOnlyRead": false, "memberOnlyWrite": false}' "$1" "$2" "$3"
}

# check NAME GENERATED WANT: the plays get WANT from a fabric.yaml that has
# GENERATED.
check() {
  local name="$1"
  printf 'k8s_fabric_collections: %s\n' "$(printf '%s' "$2" | base64 | tr -d '\n')" >"$WORKDIR/fabric.yaml"
  printf '%s' "$3" >"$WORKDIR/want.json"
  cat >"$WORKDIR/play.yaml" <<EOF
- hosts: localhost
  connection: local
  gather_facts: false
  vars_files:
    - $WORKDIR/fabric.yaml
    - $REPO_ROOT/ansible/vars/fabric_network_vars.yaml
  tasks:
    - name: The collections are the wanted ones
      assert:
        that: (fabric_collections_base64 | b64decode | from_json) == (lookup('file', '$WORKDIR/want.json') | from_json)
EOF
  if ! "$ANSIBLE_PLAYBOOK" -i localhost, "$WORKDIR/play.yaml" >"$WORKDIR/out" 2>&1; then
    cat "$WORKDIR/out"
    echo "  FAIL: $name"
    exit 1
  fi
  echo "  PASS: $name"
}

one="OR('Org1MSP.member')"
two="OR('Org1MSP.member','Org2MSP.member')"

check "a project from before connectorhub gets it as a copy of private" \
  "[$(collection private "$one" 0)]" \
  "[$(collection private "$one" 0), $(collection connectorhub "$one" 0)]"
check "the copy keeps the members and peer counts of private" \
  "[$(collection other "$one" 0), $(collection private "$two" 1)]" \
  "[$(collection other "$one" 0), $(collection private "$two" 1), $(collection connectorhub "$two" 1)]"
check "a project that has connectorhub keeps its own" \
  "[$(collection private "$one" 0), $(collection connectorhub "$two" 1)]" \
  "[$(collection private "$one" 0), $(collection connectorhub "$two" 1)]"

# The plays must pass the completed list, not the one in fabric.yaml.
if grep -n 'k8s_fabric_cli_collections:' "$REPO_ROOT"/ansible/*.yaml | grep -v 'fabric_collections_base64'; then
  echo "  FAIL: a play passes k8s_fabric_cli_collections without fabric_collections_base64"
  exit 1
fi
echo "  PASS: every play passes fabric_collections_base64"
