#!/usr/bin/env python3
"""Issue an offline STC A license matching a specific MT5 login and server."""
import argparse
import base64
from datetime import date
from pathlib import Path

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding


def main() -> None:
    root = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--license-id", required=True)
    parser.add_argument("--customer", required=True)
    parser.add_argument("--account", required=True, help="MT5 account login number")
    parser.add_argument("--server", required=True, help="Exact MT5 account server name")
    parser.add_argument("--expires", required=True, help="Expiry date in YYYY-MM-DD format")
    parser.add_argument("--private-key", type=Path, default=root / "keys" / "issuer_private.pem")
    parser.add_argument("--out", type=Path, default=Path("STC_A.lic"))
    args = parser.parse_args()

    expiry = date.fromisoformat(args.expires)
    for value in (args.license_id, args.customer, args.account, args.server):
        if "|" in value or "\n" in value or "\r" in value:
            parser.error("license fields cannot contain '|', CR, or LF")
    key = serialization.load_pem_private_key(args.private_key.read_bytes(), password=None)
    payload = f"STCA1|{args.license_id}|{args.customer}|{args.account}|{args.server}|{expiry.isoformat()}"
    signature = key.sign(payload.encode("utf-8"), padding.PKCS1v15(), hashes.SHA256())
    # Windows CryptoAPI signatures use little-endian RSA signature byte order.
    encoded_signature = base64.b64encode(signature[::-1]).decode("ascii")
    args.out.write_text(payload + "\n" + encoded_signature + "\n", encoding="ascii")
    print(f"Wrote license for account {args.account}, server {args.server}, expiry {expiry.isoformat()}: {args.out}")


if __name__ == "__main__":
    main()
