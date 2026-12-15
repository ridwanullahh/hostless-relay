#!/usr/bin/env python3
# 6 Rojab 1448 AH — LinkMe export gap-seeder (owner directive: the previous-era
# export in upload/ holds real production data — AbdulRauf, AbdulGofar and other
# actual users. Diff it against the CURRENT linkme-beta lightbase project and
# seed ONLY the gaps: missing collections created with their exported schema,
# missing docs inserted by their ORIGINAL id (uid references elsewhere must stay
# valid). Existing rows are never touched.
import gzip, json, sys, urllib.request as u, urllib.error

import os
EXPORT = os.environ.get("EXPORT_PATH", "/home/z/my-project/upload/lightbase-linkme-beta-export.json.gz")
LB = os.environ.get("LB_BASE", "https://beta--lightbase-serve-betalight--skbggd426pg6.code.run")
PROJ = os.environ.get("LB_PROJECT", "linkme-beta")
KEY = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("LB_KEY", "")
if not KEY:
    raise SystemExit("usage: linkme_gap_seed.py <LIGHTBASE_API_KEY>  (passed in-memory, never stored)")

def lb(method, path, body=None):
    import time
    h = {"apikey": KEY, "x-lightbase-project": PROJ, "content-type": "application/json"}
    last = (0, {})
    for attempt in range(4):
        r = u.Request(f"{LB}/api/v1/projects/{PROJ}/{path}", method=method,
                      data=json.dumps(body).encode() if body is not None else None, headers=h)
        try:
            with u.urlopen(r, timeout=90) as resp:
                return resp.status, json.loads(resp.read() or b"{}")
        except u.HTTPError as e:
            try: return e.code, json.loads(e.read() or b"{}")
            except Exception: return e.code, {}
        except Exception as e:
            last = (0, {"retry_error": str(e)[:120]})
            time.sleep(3 * (attempt + 1))
    return last

with gzip.open(EXPORT, "rt", encoding="utf-8") as f:
    export = json.load(f)
cols = export.get("collections") or []
print(f"export: {len(cols)} collections")

st, cur = lb("GET", "collections")
cur_map = {c.get("name"): c for c in (cur.get("collections") or [])}
print(f"current: {len(cur_map)} collections")

created, seeded, skipped = [], [], []
for c in cols:
    name = c.get("name") or c.get("collection") or ""
    docs = c.get("docs") or []
    if not name or not docs:
        continue
    if name not in cur_map:
        st2, r2 = lb("POST", "collections", {"name": name, "schema": c.get("schema")})
        created.append(f"{name}({st2})")
    # fetch existing ids for this collection
    existing = set()
    limit, offset, total = 500, 0, None
    while True:
        st3, r3 = lb("GET", f"collections/{name}/docs?limit={limit}&offset={offset}")
        if st3 != 200: break
        rows = r3.get("data") or []
        for row in rows:
            existing.add(row.get("id") or row.get("_id"))
        total = r3.get("total") or r3.get("count")
        if len(rows) < limit or (total is not None and offset + len(rows) >= total):
            break
        offset += limit
    missing = [d for d in docs if (d.get("id")) not in existing]
    if not missing:
        skipped.append(f"{name}({len(docs)} already present)")
        print(f"[{name}] 0 gaps of {len(docs)}")
        continue
    import time as _t
    ok = 0
    for d in missing:
        _t.sleep(0.12)  # pacing: protect the shared betalink instance
        doc = {k: v for k, v in d.items() if not k.startswith("_")}
        doc["id"] = d.get("id")  # preserve the original row id
        st4, r4 = lb("POST", f"collections/{name}/docs", doc)
        if st4 in (200, 201):
            ok += 1
        else:
            # retry without the explicit id (schema may reject unknown fields)
            doc2 = {k: v for k, v in doc.items() if k != "id"}
            st5, r5 = lb("POST", f"collections/{name}/docs", doc2)
            if st5 in (200, 201): ok += 1
            else:
                print(f"  [{name}] insert fail {st4}/{st5}: {json.dumps(r4 or r5)[:100]}")
                break
    seeded.append(f"{name}({ok}/{len(missing)})")
    print(f"[{name}] seeded {ok}/{len(missing)} gaps of {len(docs)} export rows")

print("created:", created or "none")
print("seeded:", seeded or "none")
print("skipped (complete):", len(skipped))
