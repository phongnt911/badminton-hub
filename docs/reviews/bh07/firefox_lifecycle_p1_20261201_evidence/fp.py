import json, subprocess, sys, hashlib
from pathlib import Path
REPO = Path.cwd()  # run from repo root
sys.path.insert(0, str(REPO / "scripts" / "bh07_appheap"))
from disposable_instructions_fixture import capture_fingerprint  # noqa

DB = "bh07-android-db"

def run(args, inp=None):
    r = subprocess.run(["docker"] + args, input=inp, capture_output=True, text=True, encoding="utf-8")
    if r.returncode != 0:
        raise SystemExit(f"docker failed: {args[:3]} rc={r.returncode}")
    return r.stdout

def q(sql):
    out = run(["exec", "-i", DB, "psql", "-X", "-U", "postgres", "-d", "postgres", "-v", "ON_ERROR_STOP=1", "-t", "-A"], sql).strip()
    return json.loads(out) if out else {}

def dump():
    return run(["exec", DB, "pg_dump", "-U", "postgres", "--schema-only", "postgres"])

fp = capture_fingerprint(q, dump)
out = Path(sys.argv[1])
out.write_text(json.dumps(fp, sort_keys=True, indent=2), encoding="utf-8")
seq = [s for s in fp["sequences"] if s["schemaname"] == "auth" and s["sequencename"] == "refresh_tokens_id_seq"]
print(json.dumps({"public_tables": len(fp["public"]), "public_rows": sum(v["rows"] for v in fp["public"].values()),
                  "auth_refresh_seq": seq[0]["last_value"] if seq else None,
                  "sha256": hashlib.sha256(json.dumps(fp, sort_keys=True).encode()).hexdigest()}))
