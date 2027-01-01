# keystone-oidc

OpenStack Keystone with Apache's `mod_auth_openidc`. This branch, `release/2026.1`, holds the
OpenStack 2026.1 series and takes security fixes only; `main` holds the current series.

```
ghcr.io/krateo-blueprints/keystone-oidc:2026.1-ubuntu_noble-0.2.1   # Keystone 29.x, mod_auth_openidc 2.4.15, PyJWT 2.14.0: use this one
ghcr.io/krateo-blueprints/keystone-oidc:2026.1-ubuntu_noble-0.2.0   # without the fix below
ghcr.io/krateo-blueprints/keystone-oidc:2026.1-ubuntu_noble         # the same image as 0.2.0: a published tag never moves
```

Use the tag whose series matches the Keystone the rest of the deployment runs. keystone-api
is the only container that runs this image; db-sync, bootstrap and the other keystone jobs
run the stock base, and a series mismatch runs keystone-api against a schema another release
migrated.

Stock Keystone cannot speak OIDC. Federating a child Krateo's Keycloak into
OpenStack needs `mod_auth_openidc`, which upstream Keystone images do not ship.
This image is a public LOCI base plus the apt package with the module, and PyJWT 2.14.0
in place of the base's older one (CVE-2026-102268) — nothing else.

Consumed by `krateo-blueprints/child-sso-federation` (`keystoneImage`) and, through
it, by `krateo-selfservice-blueprint` when provisioning an SSO-federated child.

## What 0.2.1 fixes

Keystone commit `cd24d88b2` of `stable/2026.1` (bugs
[2159643](https://bugs.launchpad.net/keystone/+bug/2159643) and
[2158931](https://bugs.launchpad.net/keystone/+bug/2158931)). With 0.2.0, a token made from an
application credential or a trust can read and change credentials that Keystone stores for the
user (`/v3/credentials` and `/v3/users/<id>/credentials/OS-EC2`). With 0.2.1 such a request is
refused with HTTP 403, and the list of `/v3/credentials` is empty.

What changes for clients:
- a program that signs in with an application credential or a trust can no longer manage EC2 or
  other stored credentials. It needs a token from a password or from single sign-on.
- `PATCH /v3/credentials/<id>` takes only `blob`, with every kind of token. To change the type,
  user or project, delete the credential and create it again.

## Why this repository exists

The image existed before this repo did, at `ghcr.io/braghettos/keystone-oidc`, with
**no source anywhere** — no Dockerfile, no build workflow, in any organisation. It
could be pulled but not rebuilt, which meant it could not be patched when Keystone
or the OIDC module needed a security update, and it made the `braghettos` package
unsafe to delete.

A related failure had already been introduced: a commit sweeping `braghettos` →
`krateo-blueprints` across the blueprints repointed `keystoneImage` at an org where
the image had never been published. The text moved; the artifact did not. Any child
built from `krateo-selfservice-blueprint` 0.2.9 would fail to pull Keystone.

## How the Dockerfile was recovered

Not rewritten from guesswork — reconstructed from the published image itself
(2026-08-16):

1. **Read the OCI config** of `ghcr.io/braghettos/keystone-oidc:2025.1-ubuntu_jammy`.
   Its `history` records every build instruction, which gave the full LOCI argument
   set (`PROJECT=keystone`, `PROJECT_REF=stable/2025.1`, `PROFILES=fluent apache ldap`,
   `PIP_PACKAGES=python-openstackclient`, Ubuntu 22.04, UID/GID 42424) and the single
   custom `RUN` that installs `libapache2-mod-auth-openidc`.
2. **Located the base.** `openstackhelm/keystone` publishes no 2025.1 tags, but the
   Airship project's LOCI build does: `quay.io/airshipit/keystone:2025.1-ubuntu_jammy`.
3. **Proved it by digest.** 7 of the original's 8 layer digests match that base
   exactly, and the base contributes no layer the original lacks. The 8th layer is
   the `RUN` above. The base is therefore identified, not assumed.

The base is pinned by digest as well as tag, because Airship rebuilds that tag
periodically — tag alone would silently change what ships.

`USER` is deliberately left as `root`, matching the recovered image's config; Apache
needs it to bind `:80`.

## Releasing

Push a bare-semver git tag `0.2.<n>` on `release/2026.1`. CI builds `linux/amd64` (the only architecture the
base publishes), checks and scans the image, and only then pushes:

| tag | meaning |
|---|---|
| `<series>-ubuntu_<distro>-<version>`, e.g. `2026.1-ubuntu_noble-0.2.1` | immutable per-release tag: pin this one |
| `<series>-ubuntu_<distro>`, e.g. `2026.1-ubuntu_noble` | the contract tag, pushed only when it does not exist yet |

A published tag is never pushed again, so a later release of the same series has only its
own per-release tag. A pull request that changes the image builds, checks and scans it, and
publishes nothing.

The contract tag is derived from the Dockerfile's `FROM` line (`hack/contract-tag.sh`), so it
always names the series inside the image. Nothing is published when:
- `FROM` is not a single digest-pinned `quay.io/airshipit/keystone:<series>-ubuntu_<distro>[-YYYYMMDD]`;
- `hack/check-image.sh` fails: the Keystone major version or the OS inside disagrees with the
  tag, `mod_auth_openidc.so` or the fix above is absent, or the image does not start as the openstack
  blueprint starts it (Apache as user 42424, read-only root) and redirect a sign-in address
  to the identity provider;
- `hack/scan-image.sh` finds a CRITICAL vulnerability that a newer package fixes.

Then create the GitHub release by hand, so that "Latest" stays on the current series:

```
gh release create 0.2.<n> --verify-tag --latest=false --title 0.2.<n> --notes-file notes.md
```

## Updating the base

Change the base tag and digest together in `FROM`, to a later `2026.1-ubuntu_noble-<date>`, and
move `COMPARE` in the workflow with it. Another OpenStack series belongs on `main`.
