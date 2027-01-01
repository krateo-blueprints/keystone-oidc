#!/usr/bin/env bash
# hack/scan-image.sh <local image> <published image>...: Trivy's CRITICAL and HIGH findings of the image that was built, beside
# those of the images it is compared with. Fails when the built image has a CRITICAL finding that a newer package version fixes.
# The scanner is the openstack blueprint's (.github/workflows/image-scan.yaml there), checked against a digest written here.
set -euo pipefail
version=0.76.1 sha256=c7cbe3137fb8a48a17574bede3dd6beb16742d1e9772929940fc90082c39d9c0
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
curl -fsSL --retry 5 --retry-all-errors -o "$d/trivy.tgz" "https://github.com/aquasecurity/trivy/releases/download/v${version}/trivy_${version}_Linux-64bit.tar.gz"
echo "$sha256  $d/trivy.tgz" | sha256sum -c -
tar -xzf "$d/trivy.tgz" -C "$d" trivy
scan() { "$d/trivy" image "$1" --cache-dir "$d/cache" --image-src "$2" --platform linux/amd64 --scanners vuln --severity CRITICAL,HIGH --timeout 30m --quiet --format json --output "$3"; }
scan "$1" docker "$d/0.json"; n=0
for other in "${@:2}"; do n=$((n+1)); scan "$other" remote "$d/$n.json"; done
python3 - "$d" "$n" <<'P'
import collections, json, sys
d, n = sys.argv[1], int(sys.argv[2])
bad = []
for i in range(n + 1):
    rep = json.load(open("%s/%d.json" % (d, i)))
    found = [v for r in rep.get("Results") or [] for v in r.get("Vulnerabilities") or []]
    if not rep.get("Results"):
        sys.exit("::error::no scan result for %s" % rep.get("ArtifactName"))
    c = collections.Counter(v["Severity"] for v in found)
    print("%s: CRITICAL %d, HIGH %d" % (rep["ArtifactName"], c["CRITICAL"], c["HIGH"]))
    for v in sorted(found, key=lambda v: (v["Severity"], v["PkgName"], v["VulnerabilityID"])):
        if i == 0 or v["Severity"] == "CRITICAL":
            print("   %s %s %s %s (fixed in: %s)" % (v["Severity"], v["VulnerabilityID"], v["PkgName"], v["InstalledVersion"], v.get("FixedVersion") or "-"))
        if i == 0 and v["Severity"] == "CRITICAL" and v.get("FixedVersion"):
            bad.append("%s %s" % (v["VulnerabilityID"], v["PkgName"]))
if bad:
    sys.exit("::error::CRITICAL with a fix available: %s" % ", ".join(sorted(set(bad))))
P
