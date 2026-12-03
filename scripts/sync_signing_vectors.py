#!/usr/bin/env python3
"""
Keeps the message-signing test vectors in shared/signing/ the same as the ones the server SDKs publish.

The vectors say how a signed in-app message is checked: key texts, signatures, the check of one message step by
step, and revocation notices. They are written once, in the server SDKs' repository
(server/conformance/vectors/signing/), and every implementation runs them. The phones run nine of the files
(keys, signatures, the one byte form of a signed text, the shape of documents, the check of a message, revocations,
the reading of addresses, the tables that decide which values may fill a placeholder, and a generated corpus that
says for some thousands of such values whether they may), copied here so that builds and CI need no other checkout.

    python3 scripts/sync_signing_vectors.py                # copy them from the checkout next to this repository
    python3 scripts/sync_signing_vectors.py --from PATH    # ... or from PATH (the folder that holds the vectors)
    python3 scripts/sync_signing_vectors.py --check        # fail if a copy differs from its source

Without --from, --check is skipped when no checkout of the server SDKs with these vectors sits next to this
repository (for example in this repository's own CI).
"""

from __future__ import annotations

import argparse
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
    "verification.json",
    "revocations.json",
    "addresses.json",
    "data.json",
    "corpus.json",
)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--check", action="store_true", help="fail if a copy differs from its source; write nothing")
    ap.add_argument("--from", dest="source", type=Path, help="the folder that holds the vectors")
    args = ap.parse_args()

    source = args.source or SIBLING
    missing = [name for name in FILES if not (source / name).is_file()]
    if missing:
        if args.check and args.source is None:
            print(f"signing vectors: no source next to this repository ({source}); nothing compared")
            return 0
        sys.exit(f"error: {source} has no {', '.join(missing)}")

    stale = [name for name in FILES if not (COPIES / name).is_file() or (COPIES / name).read_bytes() != (source / name).read_bytes()]
    if args.check:
        for name in stale:
            print(f"shared/signing/{name} differs from {source / name}")
        if stale:
            print("Run scripts/sync_signing_vectors.py, then the tests of every SDK that reads them.")
            return 1
        print(f"shared/signing matches {source}")
        return 0
    COPIES.mkdir(parents=True, exist_ok=True)
    for name in stale:
        (COPIES / name).write_bytes((source / name).read_bytes())
        print(f"updated shared/signing/{name}")
    if not stale:
        print("shared/signing is up to date")
    return 0


if __name__ == "__main__":
    sys.exit(main())
