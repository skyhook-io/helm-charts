#!/usr/bin/env python3
"""Check the hub's checksum/secret annotation against the rendered Secret.

Reads `helm template` output on stdin. The annotation is the sha256 of
secret.yaml rendered a second time, so a value generated with randAlphaNum
on each render makes it stale, and the next upgrade restarts the hub.
Exits 0 when the annotation matches the secret.yaml that was rendered.
"""
import hashlib
import re
import sys

out = sys.stdin.read()
docs = {}
for doc in re.split(r"^---\n", out, flags=re.M):
    m = re.match(r"# Source: [^/]+/templates/(\S+)\n", doc)
    if m:
        docs.setdefault(m.group(1), []).append(doc[m.end():])
hub = docs.get("deployment-hub.yaml")
if not hub:
    sys.exit("no deployment-hub.yaml in the render")
found = re.findall(r"^\s+checksum/secret: (\S+)$", hub[0], flags=re.M)
if len(found) != 1:
    sys.exit(f"deployment-hub.yaml has {len(found)} checksum/secret annotations, want 1")
rendered = "\n---\n".join(d.rstrip("\n") for d in docs.get("secret.yaml", []))
# helm template trims the whitespace around each document; try the forms
# the file's own output can take.
sums = {hashlib.sha256(v.encode()).hexdigest()
        for v in (rendered, rendered + "\n", "\n" + rendered, "\n" + rendered + "\n")}
if found[0] not in sums:
    sys.exit("checksum/secret does not match the rendered Secret")
