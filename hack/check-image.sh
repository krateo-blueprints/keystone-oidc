#!/usr/bin/env bash
# hack/check-image.sh <local image> <contract tag>: what must be true of the image before it is published.
#
# 1. The Keystone release and the OS inside are the ones the tag names.
# 2. mod_auth_openidc is there, PyJWT is not a version CVE-2026-102268 affects, and Keystone's source has the fix of
#    bugs 2159643 and 2158931 (a delegated token cannot read or change stored credentials).
# 3. It starts as the openstack blueprint's keystone chart starts it: Apache as user 42424, a read-only root file system,
#    `a2enmod auth_openidc`, the virtual host in conf-enabled, Keystone as a WSGI script. Then Keystone answers, a sign-in address
#    is redirected to the identity provider with PKCE, and every process runs as 42424.
# No identity provider is contacted: its addresses are written in the test's configuration, and the container has no network.
set -euo pipefail
image=$1 contract=$2
fail() { echo "::error::$*"; exit 1; }
series=${contract%%-*} distro=${contract#*-ubuntu_}

inside=$(docker run --rm --network none --entrypoint /bin/sh "$image" -c '. /etc/os-release; echo "$VERSION_CODENAME"; keystone-manage --version 2>/dev/null')
codename=$(printf '%s\n' "$inside" | sed -n 1p) ver=$(printf '%s\n' "$inside" | tail -n 1)
# Keystone's major version per series (openstack/releases).
case "$series" in
  2025.1) want=27 ;;
  2025.2) want=28 ;;
  2026.1) want=29 ;;
  2026.2) want=30 ;;
  *) fail "no Keystone major known for series $series: add it here" ;;
esac
echo "tag $contract: inside keystone $ver, $codename"
[ "${ver%%.*}" = "$want" ] || fail "keystone $ver is not $series (major $want)"
[ "$codename" = "$distro" ] || fail "OS $codename is not $distro"

docker run --rm --network none --entrypoint /bin/sh "$image" -c 'test -f /usr/lib/apache2/modules/mod_auth_openidc.so' || fail "mod_auth_openidc.so is missing"
docker run --rm --network none --entrypoint dpkg-query "$image" -W libapache2-mod-auth-openidc apache2 libapache2-mod-wsgi-py3
docker run --rm --network none --entrypoint /var/lib/openstack/bin/python3 "$image" -W ignore -c '
import importlib.metadata as m, sys, jwt
import keystone.token.providers.jws.core
v = m.version("PyJWT")
print("python", sys.version.split()[0], "PyJWT", v)
assert v == jwt.__version__, (v, jwt.__version__)
assert tuple(map(int, v.split(".")[:2])) >= (2, 14), "PyJWT %s has CVE-2026-102268" % v
' || fail "PyJWT or the Keystone module that uses it"
docker run --rm --network none --entrypoint /var/lib/openstack/bin/python3 "$image" -W ignore -c '
import inspect
from keystone.api import credentials, users
from keystone.credential import schema
fields = set(schema.update_request_body["properties"]["credential"]["properties"])
assert fields == {"blob"}, "PATCH /v3/credentials takes %s" % sorted(fields)
# one use in the list, create, show, update and delete of each resource, besides the definition
for module, guard, uses in (credentials, "_require_primary_auth", 5), (users, "_require_primary_auth_for_ec2", 4):
    n = inspect.getsource(module).count(guard + "(") - 1
    assert n == uses, "%s uses %s %d times, want %d" % (module.__name__, guard, n, uses)
print("stored credentials: closed to delegated tokens, PATCH takes only blob")
' || fail "Keystone lacks the fix of bugs 2159643 and 2158931"

d=$(mktemp -d); name=keystone-oidc-check-$$
trap 'docker rm -f "$name" >/dev/null 2>&1 || true; rm -rf "$d"' EXIT
: > "$d/ports.conf"
cat > "$d/keystone.conf" <<'C'
[DEFAULT]
use_stderr = true
[database]
connection = sqlite:////tmp/keystone.db
[fernet_tokens]
key_repository = /tmp/fernet-keys
[fernet_receipts]
key_repository = /tmp/fernet-keys
[credential]
key_repository = /tmp/credential-keys
[auth]
methods = password,token,openid
[openid]
remote_id_attribute = HTTP_OIDC_ISS
C
cat > "$d/wsgi.py" <<'C'
import threading

from keystone.server import wsgi

application = None
lock = threading.Lock()
with lock:
    if application is None:
        application = wsgi.initialize_public_application()
C
cat > "$d/oidc.conf" <<'C'
OIDCClientSecret ${OIDC_CLIENT_SECRET}
OIDCCryptoPassphrase ${OIDC_CRYPTO_PASSPHRASE}
C
cat > "$d/wsgi-keystone.conf" <<'C'
Listen 0.0.0.0:5000
ErrorLog /dev/stdout
OIDCClaimPrefix "OIDC-"
OIDCClaimDelimiter ";"
OIDCXForwardedHeaders "X-Forwarded-Proto"
OIDCResponseType "code"
OIDCScope "openid profile"
OIDCProviderIssuer https://idp.example.test
OIDCProviderAuthorizationEndpoint https://idp.example.test/authorize
OIDCProviderTokenEndpoint https://idp.example.test/token
OIDCProviderJwksUri https://idp.example.test/certs
OIDCClientID check
OIDCRedirectURI https://keystone.example.test/v3/auth/OS-FEDERATION/identity_providers/platform/protocols/openid/redirect_uri
OIDCPKCEMethod S256
OIDCSessionMaxDuration 60
<VirtualHost *:5000>
  WSGIDaemonProcess keystone-public processes=1 threads=1 user=keystone group=keystone display-name=%{GROUP}
  WSGIProcessGroup keystone-public
  WSGIScriptAlias / /var/www/cgi-bin/keystone/wsgi.py
  WSGIApplicationGroup %{GLOBAL}
  WSGIPassAuthorization On
  ErrorLog /dev/stdout
  CustomLog /dev/stdout combined
  <Location ~ "/v3/auth/OS-FEDERATION/identity_providers/platform/protocols/openid/(websso|redirect_uri)">
    Require valid-user
    AuthType openid-connect
  </Location>
</VirtualHost>
C
chmod -R a+rX "$d"
docker run -d --name "$name" --network none --read-only --user 42424:42424 --security-opt no-new-privileges \
  -e OIDC_CLIENT_SECRET=check -e OIDC_CRYPTO_PASSPHRASE=only-for-this-check \
  --tmpfs /tmp:mode=1777 --tmpfs /var/log/apache2:mode=0777 --tmpfs /run/apache2:mode=0777 \
  -v "$d/keystone.conf:/etc/keystone/keystone.conf:ro" -v "$d/wsgi.py:/var/www/cgi-bin/keystone/wsgi.py:ro" \
  -v "$d/ports.conf:/etc/apache2/ports.conf:ro" -v "$d/wsgi-keystone.conf:/etc/apache2/conf-enabled/wsgi-keystone.conf:ro" \
  -v "$d/oidc.conf:/etc/apache2/conf-enabled/oidc-secrets.conf:ro" \
  --entrypoint /bin/bash "$image" -c 'set -e; keystone-manage fernet_setup; keystone-manage credential_setup; a2enmod auth_openidc; source /etc/apache2/envvars; exec apache2 -DFOREGROUND' >/dev/null
# The start of the log: a WSGI script that failed once fails differently on every later request.
logs() { docker logs "$name" 2>&1 | head -n 90; }
code=
for _ in $(seq 45); do
  code=$(docker exec "$name" curl -s -o /tmp/v3 -w '%{http_code}' http://localhost:5000/v3 || true)
  case "$code" in 200|5??) break ;; esac
  [ "$(docker inspect -f '{{.State.Running}}' "$name")" = true ] || { logs; fail "Apache stopped"; }
  sleep 2
done
[ "$code" = 200 ] || { logs; fail "GET /v3 answered '$code', want 200"; }
echo "GET /v3: 200 $(docker exec "$name" head -c 120 /tmp/v3)"
answer=$(docker exec "$name" curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -H 'Host: keystone.example.test' -H 'X-Forwarded-Proto: https' -H 'Accept: text/html' \
  'http://localhost:5000/v3/auth/OS-FEDERATION/identity_providers/platform/protocols/openid/websso?origin=https%3A%2F%2Fhorizon.example.test%2F')
case "$answer" in
  "302 https://idp.example.test/authorize?"*code_challenge_method=S256*) echo "sign-in address: redirected to the identity provider, with PKCE" ;;
  *) logs; fail "the sign-in address answered: $answer" ;;
esac
uids=$(docker exec "$name" sh -c 'cat /proc/[0-9]*/status 2>/dev/null' | awk '$1 == "Uid:" {print $2, $3}' | sort -u)
[ "$uids" = "42424 42424" ] || fail "processes run as: $uids"
echo "every process runs as 42424"
