# Voting on the phylum version

The organizations of a network can vote on which phylum version runs, in place
of one organization that decides for all. Voting is off until a network turns
it on, and a network that does not stays exactly as it is: the same playbooks
serve both.

luthersystems/mars `docs/voting.md` says how a deploy works with voting, and
luthersystems/substrate `docs/vote-portal.md` has the rules and the portal. This
page has the settings and playbooks of this repository.

## Settings

Set these in `ansible/inventories/default/group_vars/all/env.yaml`. None is
needed for a network without voting.

| Setting | Use |
| --- | --- |
| `phylum_voting: true` | The application's gateway follows the live version. Set it before the vote is turned on, and keep it while voting is on. It does not turn voting on: only the organizations can. |
| `phylum_vote_charter` | The charter to propose, as a dict. It is here so that it is reviewed in a pull request. |
| `vote_portals` | The portals to run: for each organization, its `portal.yaml` (who may view and vote). |
| `shiro_phylum_init_migrations` | The most migration steps that a deploy runs after a version goes live. |
| `shiro_phylum_init_fits`, `shiro_phylum_init_source` | Texts of the proposal that a deploy makes. |

For a network of several organizations:

| Setting | Use |
| --- | --- |
| `fabric_org_names` | The organizations that this repository deploys. Default: the first one of `org_names`. `"{{ org_names }}"` deploys all. |
| `fabric_network_org_names` | Every organization whose peers endorse, when other operators run some of them. Default: `fabric_org_names`. |
| `fabric_endorsement_policy` | Default: the one organization, or more than half of several. |

`fabric_org_names` is its own setting, and does not follow `org_names`, because
the plays deployed only the first organization before it existed. A network
that was created with three names must not get two more peers and another
endorsement policy from an update.

On a running network the new endorsement policy takes effect with the next
`substrate_version`, because a chaincode definition is committed once per
version. The crypto material in `fabric.yaml` must have the organizations, and
the channel must have them as members. These plays do not add a member to a
channel.

## A separate operator for each organization

Each operator has its own repository made from this one, its own cluster, and a
`fabric.yaml` with only its own organization's private keys. The certificates of
the other organizations must be in it, because the peers and the gateway check
them.

| Setting | The operator with the orderers | Each other operator |
| --- | --- | --- |
| `org_names` | `[org1]` | its own, such as `[org2]` |
| `fabric_network_org_names` | `[org1, org2, org3]` | the same |
| `num_orderers` | as today | `0` |

`fabric_endorsement_policy`, the collections and `substrate_version` must be
equal in every repository, or the chaincode definitions do not match.

The names of the peers and orderers, such as `peer0.org2.<domain>`, must resolve
in each cluster, and ports 7051 and 7050 must be open between them.

The operator with the orderers deploys first. Each deploy then stops with
`WAITING FOR OTHER OPERATORS, not an error` until the last one has approved the
chaincode. After that, each of the others runs the same deploy once more. A new
`substrate_version` works the same way.

## Turn it on

1. Update this repository, with a mars version that has the voting roles.
2. Set a `substrate_version` that has voting and run `substrate_upgrade.yaml`,
   so that every peer runs it. Other operators of the network do the same.
3. Set `phylum_voting: true` and run `app.yaml`. Nothing else changes yet.
4. Set `vote_portals` and run `vote_portal.yaml`, if people are to vote on a
   page. The page has no address outside the cluster. Publish it inside the
   organization only, with TLS.
5. Set `phylum_vote_charter` and run `phylum_vote.yaml` with the action
   `propose-charter`. It prints the ID of the proposal.
6. Run `phylum_vote.yaml` with `accept-charter` and that ID for each
   organization that the charter names, and for the admin organization: the one
   whose deploy installed the first phylum version. The last one turns voting
   on.

A later charter change waits for the time that the charter says after its last
vote. Then `adopt-charter` with the ID puts it into effect.

To turn voting off: `propose-end`, then `accept-charter` by enough votes, and
after the wait `adopt-charter`.

An example for three organizations that one operator runs:

```yaml
phylum_voting: true
fabric_org_names: "{{ org_names }}"
phylum_vote_charter:
  purpose: Settle claims between the members.
  code: majority
  wait: 48h # from the approval until a change can take effect, 0h for none
  # Of three equal votes, majority and two-thirds are both 2. So only "all"
  # makes an emergency, which skips the wait, harder than a regular change.
  emergency: all
  charter: all
  forced: { may: go-back, msp: Org1MSP }
  voters:
    - { msp: Org1MSP, name: Northwind Insurance, votes: 1 }
    - { msp: Org2MSP, name: Alder Bank, votes: 1 }
    - { msp: Org3MSP, name: Meridian Re, votes: 1 }
vote_portals:
  org1:
    luther_auth:
      issuer: luther:auth
      audience: [vote-portal]
      jwks_url: https://auth.example.com/v1/auth/.well-known/jwks.json
      login_url: https://auth.example.com/v1/auth/oauth_login
      view_groups: [staff]
      vote_groups: [network-board]
```

## Release a version

1. Put the package in `ansible/phyla/`, with its `CHANGE.md`, set the version
   and deploy, as always. The deploy proposes the version and stops with
   `WAITING FOR VOTES, not an error`. The application is not rolled.
2. Each organization reviews the code and approves it, in its portal or with
   `phylum_approve.yaml`.
3. The version waits for the time that the charter says (`wait`). An
   organization that approved it can cancel it in this time: `phylum_vote.yaml`
   with `withdraw`, or the portal. An emergency has no wait.
4. Run the same deploy again. It makes the version live, runs its migrations
   and rolls the application.

## The vote playbooks

| Playbook | Use |
| --- | --- |
| `phylum_propose.yaml` | Propose a version with no deploy, or propose to go back to an earlier one. |
| `phylum_approve.yaml` | Approve a proposed version for one organization. |
| `phylum_vote.yaml` | Show the vote. With an action: `withdraw`, `withdraw-proposal`, `propose-charter`, `accept-charter`, `withdraw-charter`, `adopt-charter`. |
| `vote_portal.yaml` | Install the portals. |

The Deploy workflow has each playbook, with an input for each value. From a
checkout, set the values in the environment:

```bash
VOTE_ORG=org2 VOTE_VERSION=v1.4.0 VOTE_FINGERPRINT=sha512-3a5a... \
  VOTE_REASON="Reviewed by two people" \
  bash run-ansible.sh phylum_approve.yaml default false 0
```

| Value | Use |
| --- | --- |
| `VOTE_ORG` | The organization that votes. Default: the first one. There is no value for "all": each approval is its own act. |
| `VOTE_VERSION` | The version to propose or approve. |
| `VOTE_FINGERPRINT` | The fingerprint of the code that was reviewed. `shiroclient vote compare VERSION ZIP` prints it when the proposal equals your own build. |
| `VOTE_REASON` | Every organization can read it, and it cannot be deleted. No personal names. |
| `VOTE_FITS`, `VOTE_SOURCE`, `VOTE_EMERGENCY` | For a proposal. |
| `VOTE_ACTION`, `VOTE_CHARTER=end`, `VOTE_CHARTER_ID` | For `phylum_vote.yaml`. In the workflow, `propose-end` stands for the first two. |

Who can run the Deploy workflow with an organization's keys can vote for that
organization. While one operator holds the keys of every organization, the vote
is a record of who approved, and not a check on the operator. When each
organization has its own operator, each one runs these playbooks from its own
repository. Any of them can deploy a phylum version, and only one needs to
finish the release: the deploys of the others then find it live.
