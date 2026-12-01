"""Renew the LOCAL bh07-android stack anon JWT (owner-approved 30/11/2026).
Never prints secrets or the token. Backs up the two files it changes."""
import base64, hashlib, hmac, json, shutil, sys, time
from pathlib import Path

REPO = Path.cwd()  # run from repo root
PRIV = REPO / ".build" / "android-local-private"
RUNT = REPO / ".build" / "android-local-runtime"
TTL = 24 * 3600


def env(path):
    out = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            out[k] = v
    return out


def b64(obj):
    raw = json.dumps(obj, separators=(",", ":")).encode()
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode()


auth_secret = env(PRIV / "bh07-android-auth.env")["GOTRUE_JWT_SECRET"]
rest_secret = env(PRIV / "bh07-android-rest.env")["PGRST_JWT_SECRET"]
if auth_secret != rest_secret:
    sys.exit("secret mismatch between auth and rest; abort")

now = int(time.time())
head = b64({"alg": "HS256", "typ": "JWT"})
body = b64({"role": "anon", "iss": "supabase-demo", "iat": now - 60, "exp": now + TTL})
sig = base64.urlsafe_b64encode(hmac.new(auth_secret.encode(), f"{head}.{body}".encode(), hashlib.sha256).digest()).rstrip(b"=").decode()
token = f"{head}.{body}.{sig}"

kong_p = PRIV / "kong.json"
flut_p = RUNT / "flutter-local.json"
backup = PRIV / f"backup-anon-{now}"
backup.mkdir()
shutil.copy2(kong_p, backup / "kong.json")
shutil.copy2(flut_p, backup / "flutter-local.json")

kong = json.loads(kong_p.read_text(encoding="utf-8"))
anon = [c for c in kong["consumers"] if c["username"] == "anon"]
if len(anon) != 1 or len(anon[0]["keyauth_credentials"]) != 1:
    sys.exit("unexpected kong consumer shape; abort")
anon[0]["keyauth_credentials"][0]["key"] = token
kong_p.write_text(json.dumps(kong), encoding="utf-8")

fl = json.loads(flut_p.read_text(encoding="utf-8"))
fl["SUPABASE_ANON_KEY"] = token
flut_p.write_text(json.dumps(fl), encoding="utf-8")

print(json.dumps({"renewed": True, "iat": now - 60, "exp": now + TTL, "ttl_s": TTL,
                  "token_sha256_12": hashlib.sha256(token.encode()).hexdigest()[:12],
                  "backup_dir": str(backup.relative_to(REPO)), "secrets_match": True}))
