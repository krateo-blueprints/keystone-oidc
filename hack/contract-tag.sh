#!/usr/bin/env bash
# Prints the contract tag, <series>-ubuntu_<distro>, taken from the Dockerfile's FROM line. The base may be named by its
# series tag or by a dated build of it (-YYYYMMDD), and must be pinned by digest: a tag alone would silently change what is shipped.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$(grep -cE '^FROM ' Dockerfile)" = 1 ] || { echo "::error::Dockerfile must have exactly one FROM" >&2; exit 1; }
from=$(grep -E '^FROM ' Dockerfile)
tag=$(printf '%s\n' "$from" | sed -nE 's#^FROM quay\.io/airshipit/keystone:([0-9]{4}\.[12]-ubuntu_[a-z]+)(-20[0-9]{6})?@sha256:[0-9a-f]{64}$#\1#p')
[ -n "$tag" ] || { echo "::error::FROM must be quay.io/airshipit/keystone:<series>-ubuntu_<distro>[-YYYYMMDD]@sha256:<digest>, got: $from" >&2; exit 1; }
echo "$tag"
