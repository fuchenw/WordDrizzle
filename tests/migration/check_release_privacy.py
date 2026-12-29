"""Read only the Git index of a release candidate; never scan machine-private ignored files.

This is a bounded tracked-file/path and common credential-pattern gate, not proof
that arbitrary source text contains no secret. Human review of diffs remains required.
"""
import re
import subprocess
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[2]
SAMPLE = "ios9-native/Resources/sample_content.sqlite"
MANIFESTS = {"package.json", "package-lock.json", "tsconfig.json", "metadata.json"}
PRIVATE_COMPONENTS = {"data", "public", "dist", "dist-ssr", "dist-ipad", "runtime",
                      "local_private", "node_modules", "sdks", ".theos", "obj", ".obj", "build"}
PRIVATE_SUFFIX = re.compile(r"\.(?:epub|mobi|azw[^/]*|pdf|zip|7z|xlsx|xls|csv|tsv|dict(?:\.dz)?|ifo|idx(?:\.gz)?|syn|mdx|mdd|db|sqlite[^/]*|deb|ipa|sdk|app|dylib|o|framework|pem|p12|pfx|key|jks|jsonl|bak)$", re.I)
PATTERNS = [
    ("GitHub credential", re.compile(rb"\b(?:gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{40,})\b")),
    ("AWS access key", re.compile(rb"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b")),
    ("Private key", re.compile(rb"-----BEGIN (?:RSA |EC |OPENSSH |DSA |ENCRYPTED )?PRIVATE KEY-----")),
    ("API credential", re.compile(rb"\b(?:sk-(?:proj-|svcacct-)?[A-Za-z0-9_-]{24,}|AIza[A-Za-z0-9_-]{35})\b")),
]

def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT)

def inspect():
    entries=git("ls-files","--stage","-z").split(b"\0")
    failures=[]
    total=0
    for entry in filter(None,entries):
        meta,raw=entry.split(b"\t",1)
        mode,oid,stage=meta.decode("ascii").split(" ")
        name=raw.decode("utf-8")
        path=PurePosixPath(name)
        total+=1
        if mode not in {"100644","100755"} or stage!="0":
            failures.append((name, "unexpected tracked file mode or merge stage"))
            continue
        parts=set(p.lower() for p in path.parts[:-1])
        if parts & PRIVATE_COMPONENTS or path.name.lower().startswith(".env") or path.name.lower()=="credentials":
            failures.append((name, "private/generated directory or filename"))
        if name==SAMPLE:
            continue  # exact synthetic SQLite checksum and schema checked by smoke-guard.
        lower=name.lower()
        if PRIVATE_SUFFIX.search(lower):
            failures.append((name, "prohibited asset or sensitive file type"))
        if lower.endswith(".json") and not (path.name in MANIFESTS or name.startswith(("shared/fixtures/","shared/schema/"))):
            failures.append((name, "unexpected tracked JSON outside synthetic/manifest allowlist"))
        if lower.endswith((".yaml",".yml")) and not name.startswith(".github/workflows/"):
            failures.append((name, "unexpected tracked YAML outside workflow allowlist"))
        data=git("cat-file","blob",oid)
        if b"\0" in data:
            failures.append((name, "unexpected binary outside canonical synthetic SQLite"))
        for label,pattern in PATTERNS:
            if pattern.search(data):
                failures.append((name,label))  # never print a matched credential
    if failures:
        for name,reason in failures:
            print(f"Privacy FAIL: {name}: {reason}")
        raise SystemExit(1)
    print(f"Tracked release privacy PASS · {total} files · canonical sample only; no credential-pattern matches")

if __name__=="__main__":
    inspect()
