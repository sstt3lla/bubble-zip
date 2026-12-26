#!/usr/bin/env python3
"""Checks a finished release package and signs it for the in-app updater.

Runs on Linux in publish.yml; needs only Python and OpenSSL 3.
    BZ_UPDATE_KEY=<base64 private key> python3 scripts/app/sign-package.py <package.pkg or installer.exe> <version> <sha256>
Writes <package>.sig, the same signature as sign-update.swift.
Refuses a package with another checksum or version, and a key that does not
match the public key in the app.
"""
import base64
import hashlib
import os
import re
import struct
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OPENSSL = os.environ.get("OPENSSL", "openssl")
# DER headers that go before the 32 raw bytes of an Ed25519 key.
PRIVATE_DER = bytes.fromhex("302e020100300506032b657004220420")
PUBLIC_DER = bytes.fromhex("302a300506032b6570032100")


def die(text):
    sys.exit(text)


def installer_version(path):
    """The product version in the resources of a Windows installer."""
    with open(path, "rb") as f:
        data = f.read()
    if data[:2] != b"MZ":
        die("not a Windows program")
    found = re.search("ProductVersion".encode("utf-16-le") + rb"\0+((?:[0-9.]\0)+)", data)
    if not found:
        die("the installer has no version")
    return found.group(1).decode("utf-16-le")


def package_version(path):
    """The version in the installer's Distribution file (a .pkg is a xar archive)."""
    if path.endswith(".exe"):
        return installer_version(path)
    with open(path, "rb") as f:
        magic, header, _, packed, _, _ = struct.unpack(">4sHHQQI", f.read(28))
        if magic != b"xar!":
            die("not an installer package")
        f.seek(header)
        toc = ET.fromstring(zlib.decompress(f.read(packed)))
        for item in toc.iterfind("./toc/file"):
            if item.findtext("name") == "Distribution":
                f.seek(header + packed + int(item.findtext("data/offset")))
                raw = f.read(int(item.findtext("data/length")))
                if "gzip" in item.find("data/encoding").get("style", ""):
                    raw = zlib.decompress(raw)
                for ref in ET.fromstring(raw).iter("pkg-ref"):
                    if ref.get("id") == "com.bubblezip.app.pkg" and ref.get("version"):
                        return ref.get("version")
    die("the package has no Bubble Zip version")


def openssl(*args):
    return subprocess.run([OPENSSL, *args], check=True, capture_output=True).stdout


def main():
    if len(sys.argv) != 4:
        die("usage: sign-package.py <package.pkg> <version> <sha256>")
    path, version, expected = sys.argv[1:]
    if not re.fullmatch(r"[0-9]{1,5}(\.[0-9]{1,5}){1,3}", version):
        die("unusual version number")
    with open(path, "rb") as f:
        sha = hashlib.file_digest(f, "sha256").hexdigest()
    if sha != expected.strip().lower():
        die(f"wrong checksum: {sha}")
    found = package_version(path)
    if found != version:
        die(f"the package is version {found}, not {version}")

    try:
        private = base64.b64decode(os.environ.get("BZ_UPDATE_KEY", "").strip(), validate=True)
    except ValueError:
        private = b""
    if len(private) != 32:
        die("BZ_UPDATE_KEY is missing or malformed")
    with open(os.path.join(ROOT, "app/Sources/BubbleZipCore/UpdateSignature.swift"), encoding="utf-8") as f:
        public = base64.b64decode(re.search(r'publicKey = "([^"]+)"', f.read()).group(1))

    with tempfile.TemporaryDirectory() as tmp:  # mode 700
        def put(name, data):
            with open(os.path.join(tmp, name), "wb") as f:
                f.write(data)
            return f.name

        key = put("key.der", PRIVATE_DER + private)
        if openssl("pkey", "-inform", "DER", "-in", key, "-pubout", "-outform", "DER") != PUBLIC_DER + public:
            die("BZ_UPDATE_KEY does not match the public key in UpdateSignature.swift")
        # Same text as UpdateSignature.message.
        message = put("message", f"bubblezip-update\n{version}\n{sha}\n".encode())
        signature = openssl("pkeyutl", "-sign", "-rawin", "-keyform", "DER", "-inkey", key, "-in", message)
        openssl("pkeyutl", "-verify", "-rawin", "-pubin", "-keyform", "DER", "-inkey",
                put("public.der", PUBLIC_DER + public), "-in", message, "-sigfile", put("signature", signature))
    with open(path + ".sig", "w", encoding="ascii") as f:
        f.write(base64.b64encode(signature).decode() + "\n")
    print(f"signed {os.path.basename(path)} as {version}")


if __name__ == "__main__":
    main()
