#!/usr/bin/env python3
# COS2 authenticated admin flows via the relay — BismiLLAH. 7 Rojab 1448 AH.
# Env: COS2_FLOW (census|ensure-buckets|repair), COS2_BASE/USER/PASS/PAYLOAD (b64).
# Results: results/<ts>-cos2flow-<flow>.json committed to the relay repo.
import base64, json, os, subprocess, time, urllib.request, urllib.error

def b64d(s):
    return base64.b64decode(s or "").decode() if s else ""

FLOW = os.environ.get("COS2_FLOW", "census")
BASE = b64d(os.environ.get("COS2_BASE")).rstrip("/")
USER = b64d(os.environ.get("COS2_USER")) or "admin"
PASS = b64d(os.environ.get("COS2_PASS"))
PAYLOAD = b64d(os.environ.get("COS2_PAYLOAD"))
TOKEN_JAR = "/tmp/cos2-cookies.txt"
OUT = {"flow": FLOW, "base": BASE}

def req(method, path, body=None, headers=None):
    url = BASE + path
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(url, data=data, method=method)
    r.add_header("Content-Type", "application/json")
    for k, v in (headers or {}).items():
        r.add_header(k, v)
    cookie = ""
    if os.path.exists(TOKEN_JAR):
        cookie = open(TOKEN_JAR).read().strip()
    if cookie:
        r.add_header("Cookie", "cos2_admin=" + cookie)
    try:
        with urllib.request.urlopen(r, timeout=60) as resp:
            raw = resp.read().decode()
            sc = resp.status
            setc = resp.headers.get("Set-Cookie", "")
            if setc and "cos2_admin=" in setc:
                tok = setc.split("cos2_admin=")[1].split(";")[0]
                open(TOKEN_JAR, "w").write(tok)
            try:
                return sc, json.loads(raw)
            except Exception:
                return sc, raw[:800]
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read().decode())
        except Exception:
            return e.code, ""

def login():
    sc, v = req("POST", "/admin/login", {"user": USER, "password": PASS})
    OUT["login"] = sc
    return sc == 200

def main():
    if not login():
        OUT["error"] = "login failed"
        return finish()
    if FLOW == "census":
        for name, path in (("stats", "/admin/stats"), ("buckets", "/admin/buckets"),
                           ("bots", "/admin/bots"), ("servers", "/admin/servers"),
                           ("creds", "/admin/creds")):
            sc, v = req("GET", path)
            if name == "creds" and isinstance(v, dict):
                for c in v.get("creds", []):
                    c.pop("sk_enc", None)
            OUT[name] = {"status": sc, "data": v}
        # live identity probe per bot
        bots = OUT.get("bots", {}).get("data", {}).get("bots", [])
        probes = []
        for b in bots:
            sc, v = req("GET", f"/admin/bots/{b.get('id')}")
            ident = v.get("identity") if isinstance(v, dict) else None
            probes.append({"name": b.get("name"), "id": b.get("id"), "ok": b.get("ok"),
                           "liveIdentity": bool(ident and isinstance(ident, dict) and ident.get("id")),
                           "discordId": (ident or {}).get("id") if isinstance(ident, dict) else None,
                           "probeStatus": sc})
        OUT["botProbes"] = probes
        # per-bucket object census
        cens = []
        for b in OUT.get("buckets", {}).get("data", {}).get("buckets", []):
            sc, v = req("GET", f"/admin/buckets/{b.get('name')}/objects")
            objs = v.get("objects", []) if isinstance(v, dict) else []
            st = {}
            for o in objs:
                st[o.get("state", "?")] = st.get(o.get("state", "?"), 0) + 1
            cens.append({"bucket": b.get("name"), "botIds": b.get("botIds"),
                         "serverId": b.get("serverId"), "channelId": b.get("channelId"),
                         "objects": len(objs), "states": st, "status": sc})
        OUT["bucketCensus"] = cens
    elif FLOW == "ensure-buckets":
        out = []
        for spec in json.loads(PAYLOAD or "[]").get("buckets", []):
            sc, v = req("POST", "/admin/buckets", spec)
            rec = {"name": spec.get("name"), "createStatus": sc, "bucket": v if isinstance(v, dict) else None}
            if sc in (200, 201):
                sc2, v2 = req("POST", "/admin/creds", {"scope": spec.get("name"), "label": spec.get("name")})
                rec["credStatus"] = sc2
                rec["accessKey"] = v2.get("accessKey") if isinstance(v2, dict) else None
                rec["secretKey"] = v2.get("secretKey") if isinstance(v2, dict) else None
            out.append(rec)
            time.sleep(0.5)
        OUT["created"] = out
    elif FLOW == "full-setup":
        # ONE-SHOT: census (bots live-probed) + create desired buckets (bot
        # names resolved server-side) + creds + repair sweep. BismiLLAH.
        sc, stats = req("GET", "/admin/stats")
        OUT["stats"] = {"status": sc, "data": stats}
        sc, botsv = req("GET", "/admin/bots")
        bots = botsv.get("bots", []) if isinstance(botsv, dict) else []
        probes = []
        for b in bots:
            sc, v = req("GET", f"/admin/bots/{b.get('id')}")
            ident = v.get("identity") if isinstance(v, dict) else None
            probes.append({"name": b.get("name"), "id": b.get("id"), "ok": b.get("ok"),
                           "liveIdentity": bool(isinstance(ident, dict) and ident.get("id")),
                           "discordId": ident.get("id") if isinstance(ident, dict) else None,
                           "probeStatus": sc})
        OUT["botProbes"] = probes
        name2id = {b.get("name"): b.get("id") for b in bots}
        sc, serversv = req("GET", "/admin/servers")
        servers = serversv.get("servers", []) if isinstance(serversv, dict) else []
        default_server = (servers[0].get("id") if servers else "")
        sc, buckv = req("GET", "/admin/buckets")
        allb = buckv.get("buckets", []) if isinstance(buckv, dict) else []
        existing = {b.get("name") for b in allb}
        OUT["bucketsBefore"] = [{"name": b.get("name"), "botIds": b.get("botIds"),
                                 "serverId": b.get("serverId"), "channelId": b.get("channelId")}
                                for b in allb]
        cens = []
        for b in allb:
            sc, v = req("GET", f"/admin/buckets/{b.get('name')}/objects")
            objs = v.get("objects", []) if isinstance(v, dict) else []
            st = {}
            for o in objs:
                st[o.get("state", "?")] = st.get(o.get("state", "?"), 0) + 1
            cens.append({"bucket": b.get("name"), "objects": len(objs), "states": st})
        OUT["bucketCensus"] = cens
        created = []
        for spec in json.loads(PAYLOAD or "{}").get("buckets", []):
            name = spec.get("name")
            if name in existing:
                created.append({"name": name, "skipped": "already exists"})
                continue
            bot_ids = [name2id[n] for n in spec.get("botNames", []) if n in name2id]
            body = {"name": name, "serverId": spec.get("serverId", default_server),
                    "botIds": bot_ids, "publicRead": False}
            sc, v = req("POST", "/admin/buckets", body)
            rec = {"name": name, "createStatus": sc, "botIds": bot_ids}
            if sc in (200, 201):
                sc2, v2 = req("POST", "/admin/creds", {"scope": name, "label": name})
                rec["credStatus"] = sc2
                rec["accessKey"] = v2.get("accessKey") if isinstance(v2, dict) else None
                rec["secretKey"] = v2.get("secretKey") if isinstance(v2, dict) else None
            created.append(rec)
            time.sleep(0.5)
        OUT["created"] = created
        sc, v = req("POST", "/admin/repair", {"relist": True, "rescan": False})
        OUT["repair"] = {"status": sc, "result": v if isinstance(v, dict) else str(v)[:400]}
    elif FLOW == "repair":
        sc, v = req("POST", "/admin/repair", json.loads(PAYLOAD or "{}"))
        OUT["status"] = sc
        OUT["result"] = v
    elif FLOW == "call":
        spec = json.loads(PAYLOAD or "{}")
        sc, v = req(spec.get("method", "GET"), spec.get("path", "/"), spec.get("body"))
        OUT["status"] = sc
        OUT["result"] = v
    return finish()

def finish():
    ts = time.strftime("%Y%m%d-%H%M%S", time.gmtime())
    path = f"results/{ts}-cos2flow-{FLOW}.json"
    os.makedirs("results", exist_ok=True)
    with open(path, "w") as f:
        json.dump(OUT, f, indent=1)
    subprocess.run(["git", "config", "user.email", "fleet-ops@birrstack.local"], check=False)
    subprocess.run(["git", "config", "user.name", "fleet-ops"], check=False)
    tok = os.environ.get("GH_PAT", "")
    if tok:
        subprocess.run(["git", "remote", "set-url", "origin",
                        f"https://x-access-token:{tok}@github.com/ridwanullahh/hostless-relay.git"], check=False)
    subprocess.run(["git", "add", "results"], check=False)
    msg = open("ops/commit-msg.txt").read() if os.path.exists("ops/commit-msg.txt") else "cos2-flow result"
    subprocess.run(["git", "commit", "-m", f"cos2-flow {FLOW} result ({path})\n\n{msg}"], check=False,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    subprocess.run(["git", "push", "origin", "HEAD"], check=False,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    subprocess.run(["git", "remote", "set-url", "origin", "https://github.com/ridwanullahh/hostless-relay.git"], check=False)
    print(json.dumps({"resultFile": path, "login": OUT.get("login", "n/a"),
                      "flow": FLOW, "summary": str(OUT)[:600]}))
    with open(os.environ.get("GITHUB_STEP_SUMMARY", "/dev/null"), "a") as f:
        f.write(f"### cos2-flow {FLOW}\nresult: `{path}`\n")

main()
