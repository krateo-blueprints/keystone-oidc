# Keystone with mod_auth_openidc — OIDC federation for Krateo CMP child clusters.
#
# Stock Keystone cannot speak OIDC. Federating a child Krateo's Keycloak into
# OpenStack requires Apache's mod_auth_openidc, which upstream Keystone images do
# not ship. This image is that base plus the apt package with the module, and one
# newer Python package (PYJWT below).
#
# BASE. quay.io/airshipit/keystone is the OpenStack LOCI build published by the
# Airship project. Pinned by tag *and* digest: the tag is rebuilt periodically
# upstream, so tag alone would silently change what we ship.
#
#   PROJECT      keystone            PROJECT_REF  stable/2026.1
#   base OS      Ubuntu 24.04 noble
#
# SERIES. The base must be the same OpenStack series as the Keystone the blueprint
# runs everywhere else (quay.io/airshipit/keystone:<series> for db-sync, bootstrap,
# fernet and credential jobs). keystone-api is the only container that runs this
# image, so a different series here runs keystone-api against a schema migrated by
# another release. The published tag is derived from this FROM line (release.yaml),
# so the tag always names the series that is inside it.
#
# PROVENANCE. The first build (2025.1, Ubuntu 22.04 jammy, LOCI profiles fluent
# apache ldap, PIP_PACKAGES python-openstackclient, UID/GID 42424) was RECOVERED,
# not written from scratch; its image stays published as 2025.1-ubuntu_jammy. The
# original image (ghcr.io/braghettos/keystone-oidc:2025.1-ubuntu_jammy) had no
# source repository anywhere. It was reconstructed on 2026-08-16 by reading the
# published image's OCI config: its layer history gave the LOCI build arguments
# above and the single RUN below. The reconstruction was then verified by layer
# digest comparison — 7 of the original's 8 layers match this base exactly, and
# the base contributes no layer the original lacked. The 8th is the RUN here.

# SECURITY FIX. This build has keystone commit cd24d88b2 of stable/2026.1 (bugs
# 2159643 and 2158931, merged on 2026-12-11): a token made from an application
# credential or a trust can no longer read or change a user's stored credentials.
# hack/check-image.sh looks for it in the image's source.
FROM quay.io/airshipit/keystone:2026.1-ubuntu_noble-20261228@sha256:bb4c2b64745b8339eb7525f02cf9db8d3c392f3181fd1f6102b86b622eebd3eb

USER root

RUN apt-get update \
 && apt-get install -y --no-install-recommends libapache2-mod-auth-openidc \
 && rm -rf /var/lib/apt/lists/*

# PYJWT. The base's PyJWT is older than 2.14.0, and CVE-2026-102268 affects it;
# 2.14.0 has the fix. Keystone 2026.1 asks for PyJWT>=1.6.1. The base's virtual
# environment has no pip, so a temporary one installs the wheel into it, by hash
# and without dependencies. `pip check` must say the same before and after. Remove this step
# when the base carries 2.14.0 or newer.
RUN set -eu; \
    py=/var/lib/openstack/bin/python3; \
    /usr/bin/python3 -m venv /tmp/pip; \
    /tmp/pip/bin/pip --python "$py" check > /tmp/before || true; \
    echo 'PyJWT==2.14.0 --hash=sha256:ad0cef71c756a56e74863c2919cf0985f72decbcfcb550ee2f422e7c62b5eedc' > /tmp/pyjwt.txt; \
    /tmp/pip/bin/pip --python "$py" install --no-cache-dir --no-compile --no-deps --only-binary :all: --require-hashes -r /tmp/pyjwt.txt; \
    /tmp/pip/bin/pip --python "$py" check > /tmp/after || true; \
    cat /tmp/after; \
    cmp /tmp/before /tmp/after; \
    sed -i 's/^pyjwt==.*/pyjwt==2.14.0/I' /etc/image_info/pip.txt; \
    find /var/lib/openstack -name __pycache__ -prune -exec rm -rf {} +; \
    rm -rf /tmp/pip /tmp/before /tmp/after /tmp/pyjwt.txt

# Deliberately left as root. The recovered image's OCI config records User=root,
# and Apache needs it to bind :80. Do not "improve" this to the 42424 openstack
# user — that changes runtime identity from the image this replaces.
