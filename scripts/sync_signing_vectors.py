#!/usr/bin/env python3
"""
Keeps the message-signing test vectors in shared/signing/ the same as the ones the server SDKs publish.

The vectors say how a signed in-app message is checked: key texts, signatures, the check of one message step by
step, and revocation notices. They are written once, in the server SDKs' repository
(server/conformance/vectors/signing/), and every implementation runs them. The phones run eleven of the files
(keys, signatures, the one byte form of a signed text, the shape of documents, the check of a message, revocations,
the reading of addresses, the tables that decide which values may fill a placeholder, a generated corpus that
says for some thousands of such values whether they may, signed settings, and withdrawal notices), copied here so
that builds and CI need no other checkout.

One file is copied in two parts. The manifests of verification.json that carry signed settings or withdrawal
notices, and the ones after them, are run only by the SDKs that take those in. They are kept in manifests.json,
and verification.json holds everything before them, so that an SDK opts in by reading manifests.json after it.

    python3 scripts/sync_signing_vectors.py                # copy them from the checkout next to this repository
    python3 scripts/sync_signing_vectors.py --from PATH    # ... or from PATH (the folder that holds the vectors)
    python3 scripts/sync_signing_vectors.py --check        # fail if a copy differs from its source

Without --from, --check is skipped when no checkout of the server SDKs with these vectors sits next to this
repository (for example in this repository's own CI).
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
COPIES = ROOT / "shared" / "signing"
SIBLING = ROOT.parent / "clikgate_sdks" / "server" / "conformance" / "vectors" / "signing"
FILES = (
    "keys.json",
    "signatures.json",
    "canonical.json",
    "documents.json",
    "revocations.json",
    "addresses.json",
    "data.json",
    "corpus.json",
    "settings.json",
    "withdrawals.json",
)
SPLIT = "verification.json"
REST = "manifests.json"
OPT_IN = ("withdrawals", "signed_settings")


def parts(source: Path) -> dict[str, bytes]:
    """What each copy holds: the files as they are, and verification.json in its two parts."""
    out = {name: (source / name).read_bytes() for name in FILES}
    whole = json.loads((source / SPLIT).read_text(encoding="utf-8"))
    manifests = whole["manifests"]
    cut = next((i for i, m in enumerate(manifests) if any(key in m["manifest"] for key in OPT_IN)), len(manifests))
    rest = {
        "description": "The manifests of verification.json that carry signed settings or withdrawal notices, and "
        "the ones after them. The same phone takes them in, in order, after the manifests of verification.json.",
        "manifests": manifests[cut:],
    }
    whole["manifests"] = manifests[:cut]
    out[SPLIT] = (json.dumps(whole, indent=2) + "\n").encode("utf-8")
    out[REST] = (json.dumps(rest, indent=2) + "\n").encode("utf-8")
    return out


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--check", action="store_true", help="fail if a copy differs from its source; write nothing")
    ap.add_argument("--from", dest="source", type=Path, help="the folder that holds the vectors")
    args = ap.parse_args()

    source = args.source or SIBLING
    missing = [name for name in (*FILES, SPLIT) if not (source / name).is_file()]
    if missing:
        if args.check and args.source is None:
            print(f"signing vectors: no source next to this repository ({source}); nothing compared")
            return 0
        sys.exit(f"error: {source} has no {', '.join(missing)}")

    wanted = parts(source)
    stale = [name for name, data in wanted.items() if not (COPIES / name).is_file() or (COPIES / name).read_bytes() != data]
    if args.check:
        for name in stale:
            print(f"shared/signing/{name} differs from what {source} gives")
        if stale:
            print("Run scripts/sync_signing_vectors.py, then the tests of every SDK that reads them.")
            return 1
        print(f"shared/signing matches {source}")
        return 0
    COPIES.mkdir(parents=True, exist_ok=True)
    for name in stale:
        (COPIES / name).write_bytes(wanted[name])
        print(f"updated shared/signing/{name}")
    if not stale:
        print("shared/signing is up to date")
    return 0


if __name__ == "__main__":
    sys.exit(main())
