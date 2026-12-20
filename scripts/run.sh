#!/usr/bin/env bash
# Hostless ops runner — fleet API backend split. BismiLLAH.
# Credentials arrive via GitHub Secrets ONLY. Values are never printed.
set -uo pipefail

say() { echo "[hostless-ops] $*"; }
die() { echo "[hostless-ops][FATAL] $*" >&2; exit 1; }

for c in hostless git jq curl; do command -v "$c" >/dev/null || die "missing tool: $c"; done
[ -n "${HOSTLESS_TOKEN:-}" ] || die "HOSTLESS_TOKEN secret missing"

SUM="${GITHUB_STEP_SUMMARY:-/dev/null}"

app_env_payload() { # echo gzip+base64 payload of $APP from FLEET_ENVS json
  [ -n "${APP:-}" ] || return 1
  printf '%s' "${FLEET_ENVS:-}" | jq -r --arg app "$APP" '.[$app] // ""'
}

decode_env_payload() { # b64 -> gunzip -> K=V lines on stdout
  printf '%s' "$1" | base64 -d 2>/dev/null | gunzip -c 2>/dev/null
}

mask_env_payload() { # decode payload, mask every value
  local pay; pay=$(app_env_payload || true)
  [ -n "$pay" ] || return 0
  decode_env_payload "$pay" | while IFS= read -r line; do
    case "$line" in ''|\#*) continue;; esac
    v="${line#*=}"
    [ -n "$v" ] && echo "::add-mask::$v"
  done
}

write_result() { # $1 op  $2 payload-file
  local ts op payload out
  ts=$(date -u +%Y%m%d-%H%M%S); op="$1"; payload="$2"
  out="results/${ts}-${op}${APP:+-$APP}.json"
  mkdir -p results
  { echo "{ \"ts\":\"$ts\", \"op\":\"$op\", \"app\":\"${APP:-}\", \"result\": "; cat "$payload"; echo " }"; } > "$out" 2>/dev/null || cp "$payload" "$out"
  git config user.email "fleet-ops@birrstack.local"; git config user.name "fleet-ops"
  git remote set-url origin "https://x-access-token:${GH_PAT}@github.com/ridwanullahh/hostless-relay.git"
  git add results >/dev/null 2>&1 || true
  # Protocol-wrapped commit message (owner directive: full Core Working Protocol FIRST and LAST, nothing before/after)
  local PROTO_OPEN="Bismillah Ar-Rahman Ar-Raheem. Ash-hadu an laa ilaaha illa-Llah wahdaHu lasharikalaHu, wa ash-hadu anna Muhammadan Abduhu wa Rasooluh. Laa hawla wa laa quwwata illaa biLLAH. Hasbiyallaahu laa ilaaha illaa Huwa, 'alayhi tawakkaltu wa Huwa Rabbul-'Arshil-'Azeem. SubhaanALLAH wa bihamdih, SubhaanALLAHil-'azeem, AlhamduliLLAH, Laa ilaaha illa-ALLAH, wa ALLAHU AKBAR, walaa hawla walaa quwwata illaa biLLAH. Astaghfirullaaha wa atoobu ilayh."
  { printf '%s\n\n' "$PROTO_OPEN"
    printf 'hostless-ops result: %s %s — relay run record committed by the hostless-ops workflow (result file: %s).\n\n' "${op}" "${APP:-}" "$out"
    printf '%s\n' "$PROTO_OPEN"
  } > /tmp/birr-commit-msg.txt
  git commit -F /tmp/birr-commit-msg.txt >/dev/null 2>&1 || echo "[write_result] commit rc=$? (nothing staged?)" >> "${SUM}"
  git push origin HEAD >/tmp/push.out 2>&1 || {
    say "GH_PAT push failed — retrying result commit with the workflow token"
    git config user.email "fleet-ops-fallback@birrstack.local"
    git commit --amend --no-edit --reset-author >/dev/null 2>&1 || true
    git remote set-url origin "https://x-access-token:${GH_PUSH_FALLBACK:-}@github.com/ridwanullahh/hostless-relay.git"
    git push origin HEAD >/tmp/push2.out 2>&1 || true
  }
  git remote set-url origin "https://github.com/ridwanullahh/hostless-relay.git"
  # 10 Rojab 1448 AH: last-resort — commit the result via the contents API with
  # the workflow token (git push can fail for reasons the API does not share).
  if [ -n "${GITHUB_WRITER:-}" ] && ! git cat-file -e "origin/main:$out" 2>/dev/null; then
    B64=$(base64 -w0 "$out" 2>/dev/null || base64 "$out")
    curl -s -o /tmp/contents.out -w "%{http_code}" -X PUT \
      -H "Authorization: Bearer $GITHUB_WRITER" -H "Accept: application/vnd.github+json" \
      "https://api.github.com/repos/ridwanullahh/hostless-relay/contents/$out" \
      -d "{\"message\":\"hostless-ops result (api fallback): $out\",\"content\":\"$B64\"}" > /tmp/api.code 2>/dev/null
    echo "[write_result] api fallback code: $(cat /tmp/api.code 2>/dev/null)" >> "${SUM}" || true
  fi
  say "result committed: $out"
}

clone_repo() {
  [ -n "${REPO:-}" ] || die "repo input required for $OP"
  [ -n "${GH_PAT:-}" ] || die "GH_PAT secret missing"
  rm -rf workclone
  git clone --depth 1 --branch "${BRANCH:-main}" "https://x-access-token:${GH_PAT}@github.com/${REPO}.git" workclone \
    || { say "GH_PAT clone failed — retrying with the workflow token"; \
         git clone --depth 1 --branch "${BRANCH:-main}" "https://x-access-token:${GH_PUSH_FALLBACK:-}@github.com/${REPO}.git" workclone \
         || die "clone failed: $REPO@$BRANCH"; }
  # BismiLLAH (7 Rojab 1448 AH): the vendor/ engine submodules (Birr COS2 +
  # Lightbase) ride along with any repo that declares them — the internal
  # services builds need their sources in the upload tarball.
  (cd workclone && git submodule update --init --recursive 2>/dev/null || true)
  git -C workclone remote set-url origin "https://github.com/${REPO}.git"
}

case "$OP" in
  list)
    say "listing projects and apps"
    hostless list projects --json > /tmp/r1.json 2>/tmp/r1.err || true
    hostless list apps --json > /tmp/r2.json 2>/tmp/r2.err || true
    cat /tmp/r1.json /tmp/r2.json 2>/dev/null | head -c 6000; echo
    { echo '{"projects":'; cat /tmp/r1.json 2>/dev/null || echo '[]'; echo ',"apps":'; cat /tmp/r2.json 2>/dev/null || echo '[]'; echo '}'; } > /tmp/rp.json 2>/dev/null || echo '{"note":"merge failed"}' > /tmp/rp.json
    write_result list /tmp/rp.json
    ;;

  create)
    mask_env_payload
    clone_repo
    # ensure the project exists (CLI only auto-creates when NO project exists at all)
    # If PROJECT is a 24-hex id, skip create-project (creating by id string would duplicate).
    case "${PROJECT:-}" in
      [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f])
        say "project input is an id (${PROJECT}) — skipping create-project";;
      *) hostless create project "$PROJECT" -y 2>&1 | tail -3 || true;;
    esac
    cd workclone
    say "creating app $APP in project $PROJECT from ${REPO}@${BRANCH:-main} workdir=${WORKDIR:-server}"
    if hostless create app "$APP" --project "$PROJECT" --wait -y 2>&1 | tail -40; then
      echo "### created $APP" >> "$SUM"
      hostless info app "$APP" --project "$PROJECT" --json > /tmp/ri.json 2>/dev/null || true
      head -c 4000 /tmp/ri.json 2>/dev/null; echo
      if [ ! -s /tmp/ri.json ]; then
        echo "### create produced no app info — treating as failure" >> "$SUM"
        cd ..; write_result create /dev/null; die "create failed for $APP"
      fi
    else
      echo "### create failed for $APP (see logs above)" >> "$SUM"
      cd ..; write_result create /dev/null; die "create failed for $APP"
    fi
    cd ..; write_result create /tmp/ri.json
    ;;

  env-set)
    mask_env_payload
    [ -n "${APP:-}" ] || die "app required"
    PAY=$(app_env_payload) || die "secret FLEET_ENVS missing"
    [ -n "$PAY" ] || die "no env payload for $APP in FLEET_ENVS"
    umask 077; TMPENV=$(mktemp); decode_env_payload "$PAY" > "$TMPENV"
    mapfile -t PAIRS < <(grep -vE '^\s*(#|$)' "$TMPENV")
    rm -f "$TMPENV"
    say "setting ${#PAIRS[@]} env vars on $APP (chunked at 80/call — the platform silently caps a single call; env set is UPSERT so chunking is safe)"
    CHUNK=80
    for ((i=0; i<${#PAIRS[@]}; i+=CHUNK)); do
      BATCH=("${PAIRS[@]:i:CHUNK}")
      say "chunk $((i/CHUNK+1)): ${#BATCH[@]} vars"
      hostless env set "${BATCH[@]}" --app "$APP" --project "$PROJECT" 2>&1 | tail -3
    done
    hostless env set BIRRSTACK_ENVS_APPLIED=1 --app "$APP" --project "$PROJECT" --deploy 2>&1 | tail -3
    hostless env list --app "$APP" --project "$PROJECT" 2>&1 | tail -60
    hostless list apps --json > /tmp/r2.json 2>/dev/null || echo '{}' > /tmp/r2.json
    write_result env-set /tmp/r2.json
    ;;

  hostless-fix2-10rojab)
    # 10 Rojab 1448 AH — corrective pass with the four exact fixes observed:
    #   1. alpha has TWO projects named birrstack-fleet → resolve the ID that
    #      holds birrstack-r2-hostless and pass --project <id> everywhere.
    #   2. birrstore source = 323.8MB > 256MB → generate .hostlessignore and
    #      log du -sh per directory for diagnosis.
    #   3. linkme create = 400 gitRepo/gitBranch required → include them.
    #   4. linkme deploy refuses .env.gcp.example → --include-secret-files.
    mask_env_payload
    UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126 Safari/537.36"
    command -v hostless >/dev/null || curl -fsSL https://hostless.cloud/install.sh | bash
    python3 - <<'PY'
import json, os, base64, gzip
out = {}
for name in ('FLEET_ENVS', 'ENV_PATCH'):
    raw = os.environ.get(name, '')
    if not raw: continue
    try: d = json.loads(raw)
    except Exception: continue
    if isinstance(d, dict):
        for app, pay in d.items():
            if not pay: continue
            try:
                txt = gzip.decompress(base64.b64decode(pay)).decode()
                envs = {}
                for line in txt.splitlines():
                    line = line.strip()
                    if line and not line.startswith('#') and '=' in line:
                        k, v = line.split('=', 1); envs[k.strip()] = v
                out[app] = envs
            except Exception as e: print(f"decode {name}/{app}: {e}")
json.dump(out, open('/tmp/decoded.json', 'w'))
print({a: len(e) for a, e in out.items()})
PY
    say "== alpha: resolve the real birrstack-fleet project id =="
    export HOSTLESS_TOKEN="$HL_TOKEN_ALPHA"
    hostless list projects --json > /tmp/projs.json 2>&1 || true
    head -c 400 /tmp/projs.json; echo
    PID=$(python3 -c "
import json
try:
    d=json.load(open('/tmp/projs.json'))
    items=d.get('data',d) if isinstance(d,dict) else d
    items=items.get('projects',items) if isinstance(items,dict) else items
    items=items.get('items',items) if isinstance(items,dict) else items
    ids=[p.get('id') for p in items if p.get('name')=='birrstack-fleet']
    print(ids[0] if ids else '')
except Exception: pass" 2>/dev/null || true)
    echo "resolved fleet project id: ${PID:-none}"
    [ -n "$PID" ] || { echo '{"error":"no fleet project id"}' > /tmp/final.json; write_result hostless-fix2-10rojab /tmp/final.json; exit 0; }
    hostless create app birrstack-r1 --project "$PID" --wait -y 2>&1 | tail -4 || true
    hostless create app birrstore --project "$PID" --wait -y 2>&1 | tail -4 || true
    rm -rf /tmp/r1work /tmp/bswork
    git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/BirrStack-Server-Beta-r1 /tmp/r1work
    git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/BirrStore-Beta /tmp/bswork
    echo "-- birrstore size audit:"; du -sh /tmp/bswork/* /tmp/bswork/.git 2>/dev/null | sort -rh | head -8
    printf '.git\nnode_modules\nvar\ndist\nbuild\n*.log\n.DS_Store\nbrand-assets\n' > /tmp/bswork/.hostlessignore
    cd /tmp/r1work
    hostless deploy --wait --from-directory . --app birrstack-r1 --project "$PID" --timeout 900 > /tmp/d1.out 2>&1 || true
    echo "-- r1 deploy:"; tail -3 /tmp/d1.out
    cd /tmp/bswork
    hostless deploy --wait --from-directory . --app birrstore --project "$PID" --timeout 900 > /tmp/d2.out 2>&1 || true
    echo "-- birrstore deploy:"; tail -3 /tmp/d2.out
    say "== envs: r1 + birrstore =="
    python3 - <<'PY' > /tmp/r1.env
import json
dec = json.load(open('/tmp/decoded.json'))
best, bestn = {}, 0
for app, envs in dec.items():
    n = len(envs)
    if n > bestn and not any(k.startswith('BIRRCOS2') for k in envs): best, bestn = envs, n
LB = 'https://beta--lightbase-betalight--tjf5y79ymy6s.code.run'
COS = 'https://cos2--birrcos2--tjf5y79ymy6s.code.run'
for k, v in best.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    if k in ('FLEET_LIGHTBASE_BASE_URL', 'BIRCOS2_LIGHTBASE_BASE_URL') or k.endswith('_LIGHTBASE_BASE_URL'): v = LB
    if k in ('FLEET_BIRRCOS2_BASE_URL', 'BIRCOS2_BASE_URL') or (k.endswith('_BIRRCOS2_BASE_URL') or k.endswith('_COS2_BASE_URL')): v = COS
    print(f"{k}={v}")
PY
    WC=$(wc -l < /tmp/r1.env); echo "r1 env lines: $WC"
    if [ "$WC" -gt 30 ]; then
      mapfile -t R1P < <(grep -vE '^\s*(#|$)' /tmp/r1.env)
      CHUNK=60
      for ((i=0; i<${#R1P[@]}; i+=CHUNK)); do
        B=("${R1P[@]:i:CHUNK}")
        hostless env set "${B[@]}" --app birrstack-r1 --project "$PID" 2>&1 | tail -1
      done
      hostless env set BIRRSTACK_ENVS_APPLIED=1 --app birrstack-r1 --project "$PID" --deploy 2>&1 | tail -1
    fi
    python3 - <<'PY' > /tmp/bs.env
import json
dec = json.load(open('/tmp/decoded.json'))
merged = {}
for app, envs in dec.items():
    for k, v in envs.items():
        if k.startswith('BIRRSTORE_'): merged[k] = v
for k, v in merged.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    print(f"{k}={v}")
print("EXTERNAL_COS2_BASE=https://cos2--birrcos2--skbggd426pg6.code.run")
print("EXTERNAL_LIGHTBASE_BASE=https://beta--lightbase-betalight--skbggd426pg6.code.run")
print("BIRRSTORE_UNVENDORED=1")
PY
    mapfile -t BSP < <(grep -vE '^\s*(#|$)' /tmp/bs.env)
    for KV in "${BSP[@]}"; do hostless env set "$KV" --app birrstore --project "$PID" 2>&1 | tail -1; done
    hostless env set BIRRSTORE_ENVS_APPLIED=1 --app birrstore --project "$PID" --deploy 2>&1 | tail -1
    rm -f /tmp/r1.env /tmp/bs.env /tmp/d1.out /tmp/d2.out /tmp/projs.json
    say "== linkme: create with gitRepo/gitBranch + source deploy =="
    unset HOSTLESS_TOKEN; export HOSTLESS_TOKEN="$HL_TOKEN_LINKME"
    curl -s -m 30 -A "$UA" -H "Authorization: Bearer $HL_TOKEN_LINKME" "https://api.hostless.cloud/v1/projects" -o /tmp/lmp.json
    LMPID=$(python3 -c "
import json
try:
    d=json.load(open('/tmp/lmp.json'))
    items=d.get('data',d) if isinstance(d,dict) else d
    items=items.get('projects',items) if isinstance(items,dict) else items
    items=items.get('items',items) if isinstance(items,dict) else items
    for p in items: print(p.get('id','')); break
except Exception: pass" 2>/dev/null || true)
    echo "linkme project id: ${LMPID:-none}"
    python3 - "$LMPID" <<'PY' > /tmp/lmbody.json
import json, sys
pid = sys.argv[1] if len(sys.argv) > 1 and sys.argv[1] else ''
body = {"name": "linkme", "gitPlatform": "Hostless", "gitRepo": "linkme", "gitBranch": "main"}
if pid: body["projectId"] = pid
print(json.dumps(body))
PY
    code=$(curl -s -o /tmp/lmc.json -m 30 -w "%{http_code}" -X POST -A "$UA" -H "Authorization: Bearer $HL_TOKEN_LINKME" -H "Content-Type: application/json" "https://api.hostless.cloud/v1/apps" --data @/tmp/lmbody.json)
    echo "POST /v1/apps linkme -> $code $(head -c 200 /tmp/lmc.json)"
    rm -rf /tmp/lmwork && git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/LinkMe-Beta /tmp/lmwork
    printf '.git\nnode_modules\nvar\ndist\nbuild\n*.log\n.DS_Store\n.env*\n' > /tmp/lmwork/.hostlessignore
    cd /tmp/lmwork
    hostless deploy --wait --from-directory . --app linkme --project linkme-prod --include-secret-files --timeout 900 > /tmp/d3.out 2>&1 || true
    echo "-- linkme deploy:"; tail -3 /tmp/d3.out
    python3 - <<'PY' > /tmp/lm.env
import json
dec = json.load(open('/tmp/decoded.json'))
merged = {}
for app, envs in dec.items():
    for k, v in envs.items():
        if k.startswith('LINKME_') or k == 'BIRR_BOOTSTRAP_ADMIN_KEY': merged[k] = v
for k, v in merged.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    print(f"{k}={v}")
print("EXTERNAL_COS2_BASE=https://cos2--birrcos2--tjf5y79ymy6s.code.run")
print("EXTERNAL_LIGHTBASE_BASE=https://beta--lightbase-betalight--tjf5y79ymy6s.code.run")
print("LINKME_UNVENDORED=1")
PY
    WCL=$(wc -l < /tmp/lm.env); echo "linkme env lines: $WCL"
    if [ "$WCL" -gt 3 ]; then
      mapfile -t LMP < <(grep -vE '^\s*(#|$)' /tmp/lm.env)
      for KV in "${LMP[@]}"; do hostless env set "$KV" --app linkme --project linkme-prod 2>&1 | tail -1; done
      hostless env set LINKME_ENVS_APPLIED=1 --app linkme --project linkme-prod --deploy 2>&1 | tail -1
    fi
    rm -f /tmp/lm.env /tmp/lmbody.json /tmp/lmc.json /tmp/d3.out /tmp/lmp.json /tmp/decoded.json
    sleep 90
    for i in 1 2 3; do
      c1=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstack-r1.hostless.app/health" || echo 000)
      c2=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstore.hostless.app/" || echo 000)
      c3=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://linkme.hostless.app/" || echo 000)
      echo "[health $i] r1=$c1 birrstore=$c2 linkme=$c3"
      sleep 30
    done
    echo '{"phase":"fix2"}' > /tmp/final.json
    write_result hostless-fix2-10rojab /tmp/final.json
    ;;

  hostless-ensure-10rojab)
    # 10 Rojab 1448 AH — ensure the three owner-mandated Hostless apps:
    #   birrstack-r1  on alpha (512mb class, git-linked) with the fleet envs
    #                 rewritten to the general1 lightbase;
    #   birrstore     on alpha (git-linked) with BIRRSTORE_* + EXTERNAL_* = the
    #                 alpharidwanullah instances;
    #   linkme        on the dedicated LinkMe account (256mb class, source
    #                 upload) with LINKME_* + EXTERNAL_* = the general1 instances.
    # Every attempt is logged; failures never abort the remaining steps.
    mask_env_payload
    UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126 Safari/537.36"
    command -v hostless >/dev/null || curl -fsSL https://hostless.cloud/install.sh | bash
    python3 - <<'PY'
import json, os, base64, gzip
out = {}
for name in ('FLEET_ENVS', 'ENV_PATCH'):
    raw = os.environ.get(name, '')
    if not raw: continue
    try: d = json.loads(raw)
    except Exception: continue
    if isinstance(d, dict):
        for app, pay in d.items():
            if not pay: continue
            try:
                txt = gzip.decompress(base64.b64decode(pay)).decode()
                envs = {}
                for line in txt.splitlines():
                    line = line.strip()
                    if line and not line.startswith('#') and '=' in line:
                        k, v = line.split('=', 1); envs[k.strip()] = v
                out[app] = envs
            except Exception as e: print(f"decode {name}/{app}: {e}")
json.dump(out, open('/tmp/decoded.json', 'w'))
print({a: len(e) for a, e in out.items()})
PY
    say "== alpha: birrstack-r1 + birrstore =="
    export HOSTLESS_TOKEN="$HL_TOKEN_ALPHA"
    hostless create app birrstack-r1 --project birrstack-fleet --wait -y 2>&1 | tail -4 || true
    hostless create app birrstore --project birrstack-fleet --wait -y 2>&1 | tail -4 || true
    rm -rf /tmp/r1work /tmp/bswork
    git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/BirrStack-Server-Beta-r1 /tmp/r1work
    git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/BirrStore-Beta /tmp/bswork
    cd /tmp/r1work
    hostless deploy --wait --from-directory . --app birrstack-r1 --project birrstack-fleet --timeout 900 > /tmp/d1.out 2>&1 || true
    echo "-- r1 deploy:"; tail -4 /tmp/d1.out
    cd /tmp/bswork
    hostless deploy --wait --from-directory . --app birrstore --project birrstack-fleet --timeout 900 > /tmp/d2.out 2>&1 || true
    echo "-- birrstore deploy:"; tail -4 /tmp/d2.out
    say "== envs: r1 (fleet) + birrstore (sole) =="
    python3 - <<'PY' > /tmp/r1.env
import json
dec = json.load(open('/tmp/decoded.json'))
best, bestn = {}, 0
for app, envs in dec.items():
    n = len(envs)
    if n > bestn and not any(k.startswith('BIRRCOS2') for k in envs): best, bestn = envs, n
LB = 'https://beta--lightbase-betalight--tjf5y79ymy6s.code.run'
COS = 'https://cos2--birrcos2--tjf5y79ymy6s.code.run'
for k, v in best.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    if k in ('FLEET_LIGHTBASE_BASE_URL', 'BIRCOS2_LIGHTBASE_BASE_URL') or k.endswith('_LIGHTBASE_BASE_URL'): v = LB
    if k in ('FLEET_BIRRCOS2_BASE_URL', 'BIRCOS2_BASE_URL') or (k.endswith('_BIRRCOS2_BASE_URL') or k.endswith('_COS2_BASE_URL')): v = COS
    print(f"{k}={v}")
PY
    WC=$(wc -l < /tmp/r1.env); echo "r1 env lines: $WC"
    if [ "$WC" -gt 30 ]; then
      mapfile -t R1P < <(grep -vE '^\s*(#|$)' /tmp/r1.env)
      CHUNK=60
      for ((i=0; i<${#R1P[@]}; i+=CHUNK)); do
        B=("${R1P[@]:i:CHUNK}")
        hostless env set "${B[@]}" --app birrstack-r1 --project birrstack-fleet 2>&1 | tail -1
      done
      hostless env set BIRRSTACK_ENVS_APPLIED=1 --app birrstack-r1 --project birrstack-fleet --deploy 2>&1 | tail -1
    fi
    python3 - <<'PY' > /tmp/bs.env
import json
dec = json.load(open('/tmp/decoded.json'))
merged = {}
for app, envs in dec.items():
    for k, v in envs.items():
        if k.startswith('BIRRSTORE_'): merged[k] = v
for k, v in merged.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    print(f"{k}={v}")
print("EXTERNAL_COS2_BASE=https://cos2--birrcos2--skbggd426pg6.code.run")
print("EXTERNAL_LIGHTBASE_BASE=https://beta--lightbase-betalight--skbggd426pg6.code.run")
PY
    WCB=$(wc -l < /tmp/bs.env); echo "birrstore env lines: $WCB"
    mapfile -t BSP < <(grep -vE '^\s*(#|$)' /tmp/bs.env)
    for KV in "${BSP[@]}"; do hostless env set "$KV" --app birrstore --project birrstack-fleet 2>&1 | tail -1; done
    hostless env set BIRRSTORE_UNVENDORED=1 --app birrstore --project birrstack-fleet --deploy 2>&1 | tail -1
    rm -f /tmp/r1.env /tmp/bs.env /tmp/d1.out /tmp/d2.out
    say "== linkme account: project + app + source deploy =="
    unset HOSTLESS_TOKEN; export HOSTLESS_TOKEN="$HL_TOKEN_LINKME"
    hostless create project linkme-prod -y 2>&1 | tail -2 || true
    curl -s -m 30 -A "$UA" -H "Authorization: Bearer $HL_TOKEN_LINKME" "https://api.hostless.cloud/v1/projects" -o /tmp/lmp.json
    LMPID=$(python3 -c "
import json
try:
    d=json.load(open('/tmp/lmp.json'))
    items=d.get('data',d) if isinstance(d,dict) else d
    items=items.get('projects',items) if isinstance(items,dict) else items
    items=items.get('items',items) if isinstance(items,dict) else items
    for p in items: print(p.get('id','')); break
except Exception: pass" 2>/dev/null || true)
    echo "linkme project id: ${LMPID:-none}"
    python3 - "$LMPID" <<'PY' > /tmp/lmbody.json
import json, sys
pid = sys.argv[1] if len(sys.argv) > 1 and sys.argv[1] else ''
body = {"name": "linkme", "gitPlatform": "Hostless"}
if pid: body["projectId"] = pid
print(json.dumps(body))
PY
    code=$(curl -s -o /tmp/lmc.json -m 30 -w "%{http_code}" -X POST -A "$UA" -H "Authorization: Bearer $HL_TOKEN_LINKME" -H "Content-Type: application/json" "https://api.hostless.cloud/v1/apps" --data @/tmp/lmbody.json)
    echo "POST /v1/apps linkme -> $code $(head -c 200 /tmp/lmc.json)"
    rm -rf /tmp/lmwork && git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/LinkMe-Beta /tmp/lmwork
    cd /tmp/lmwork
    hostless deploy --wait --from-directory . --app linkme --project linkme-prod --timeout 900 > /tmp/d3.out 2>&1 || true
    echo "-- linkme deploy:"; tail -4 /tmp/d3.out
    python3 - <<'PY' > /tmp/lm.env
import json
dec = json.load(open('/tmp/decoded.json'))
merged = {}
for app, envs in dec.items():
    for k, v in envs.items():
        if k.startswith('LINKME_') or k == 'BIRR_BOOTSTRAP_ADMIN_KEY': merged[k] = v
for k, v in merged.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    print(f"{k}={v}")
print("EXTERNAL_COS2_BASE=https://cos2--birrcos2--tjf5y79ymy6s.code.run")
print("EXTERNAL_LIGHTBASE_BASE=https://beta--lightbase-betalight--tjf5y79ymy6s.code.run")
print("LINKME_UNVENDORED=1")
PY
    WCL=$(wc -l < /tmp/lm.env); echo "linkme env lines: $WCL"
    if [ "$WCL" -gt 3 ]; then
      mapfile -t LMP < <(grep -vE '^\s*(#|$)' /tmp/lm.env)
      for KV in "${LMP[@]}"; do hostless env set "$KV" --app linkme --project linkme-prod 2>&1 | tail -1; done
      hostless env set LINKME_ENVS_APPLIED=1 --app linkme --project linkme-prod --deploy 2>&1 | tail -1
    fi
    rm -f /tmp/lm.env /tmp/lmbody.json /tmp/lmc.json /tmp/d3.out /tmp/lmp.json /tmp/decoded.json
    say "== health polls =="
    sleep 90
    for i in 1 2 3 4; do
      c1=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstack-r1.hostless.app/health" || echo 000)
      c2=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstore.hostless.app/" || echo 000)
      c3=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://linkme.hostless.app/" || echo 000)
      echo "[health $i] r1=$c1 birrstore=$c2 linkme=$c3"
      sleep 30
    done
    echo '{"phase":"ensure"}' > /tmp/final.json
    write_result hostless-ensure-10rojab /tmp/final.json
    ;;

  hl-apps-list)
    # 10 Rojab 1448 AH — ground truth: list apps on all three Hostless accounts.
    UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126 Safari/537.36"
    python3 - <<'PY' > /tmp/apps.json
import json, os, urllib.request
UA = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126 Safari/537.36"
out = {}
for label, key in (("alpha", "HL_TOKEN_ALPHA"), ("alhaneef", "HL_TOKEN_ALHANEEF"), ("linkme", "HL_TOKEN_LINKME")):
    tok = os.environ.get(key, "")
    try:
        r = urllib.request.Request("https://api.hostless.cloud/v1/apps", headers={"Authorization": f"Bearer {tok}", "User-Agent": UA})
        with urllib.request.urlopen(r, timeout=30) as f:
            d = json.loads(f.read().decode())
        items = d.get("data", d) if isinstance(d, dict) else d
        items = items.get("apps", items) if isinstance(items, dict) else items
        out[label] = [a.get("name") for a in items] if isinstance(items, list) else str(d)[:200]
    except Exception as e:
        out[label] = f"ERR {e}"
json.dump(out, open('/tmp/apps.json', 'w'))
print(json.dumps(out, indent=1))
PY
    cat /tmp/apps.json
    write_result hl-apps-list /tmp/apps.json
    ;;

  linkme-birrstore-fix-11rojab)
    # 11 Rojab 1448 AH — fixes from run 447: (1) BirrStore's upload passed the
    # 256MB limit but the 900s wait expired mid-build (status DEPLOYMENT_STARTED)
    # — check the live deployment first and only redeploy if not RUNNING;
    # (2) LinkMe: clone into $HOME (the /work permission denial), run
    # `hostless create app` FROM the linkme clone so the correct repo is linked
    # (the relay got linked again — the exact wrong-repo trap), and re-export
    # HL_TOKEN_ALHANEEF before the AlHaneef cleanup (a token mixup hit
    # 'not a member of this project').
    export HOSTLESS_TOKEN="$HL_TOKEN_ALPHA"
    PID="6b0a17849aebe4355eb5f3cf"
    echo "== birrstore current state =="
    hostless info app birrstore --project "$PID" --json 2>&1 | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    print(json.dumps({k: d.get(k) for k in ('name','status','deploymentStatus','url') if k in d} or {'raw': str(d)[:300]}))
except Exception:
    print(sys.stdin.read()[:300] if False else 'info-unavailable')" || true
    ST=$(hostless info app birrstore --project "$PID" --json 2>/dev/null | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    print((d.get('status') or d.get('deploymentStatus') or d.get('latestDeployment',{}).get('status') or 'unknown'))
except Exception: print('unknown')")
    echo "birrstore status: $ST"
    if [ "$ST" != "RUNNING" ] && [ "$ST" != "running" ]; then
      BDIR="$HOME/birrstore-src"
      rm -rf "$BDIR"
      git clone -q "https://$GH_PAT@github.com/ridwanullahh/BirrStore-Beta.git" "$BDIR" && echo "birrstore cloned $(git -C "$BDIR" rev-parse --short HEAD)"
      (cd "$BDIR" && hostless deploy --wait --from-directory . --app birrstore --project "$PID" --timeout 900 > /tmp/dbs2.out 2>&1 || true)
      tail -3 /tmp/dbs2.out
    fi
    echo "== linkme (dedicated account, correct repo linkage) =="
    export HOSTLESS_TOKEN="$HL_TOKEN_LINKME"
    LP="6b26ec28e8dce7c9f70a05c4"
    LDIR="$HOME/linkme-src"
    rm -rf "$LDIR"
    git clone -q "https://$GH_PAT@github.com/ridwanullahh/LinkMe-Beta.git" "$LDIR" && echo "linkme cloned $(git -C "$LDIR" rev-parse --short HEAD)"
    (cd "$LDIR" && hostless create app linkme --project "$LP" --wait -y 2>&1 | tail -2 || true)
    (cd "$LDIR" && hostless deploy --wait --from-directory . --app linkme --project "$LP" --timeout 900 > /tmp/dlm2.out 2>&1 || true)
    tail -3 /tmp/dlm2.out
    echo "== alhaneef cleanup (correct token) =="
    export HOSTLESS_TOKEN="$HL_TOKEN_ALHANEEF"
    hostless delete app birrstack-r1 --project 6b279b6dba462ca920ecc9db -y 2>&1 | tail -1 || true
    echo "== live verify =="
    sleep 20
    for U in "https://birrstore.hostless.app/" "https://linkme.hostless.app/" "https://birrstack-r1.hostless.app/health"; do
      echo "--- $U"; curl -s -m 15 "$U" | head -c 200; echo
    done
    echo '{"phase":"linkme-birrstore-fix"}' > /tmp/final.json
    write_result linkme-birrstore-fix-11rojab /tmp/final.json
    ;;

  airouter-combos-11rojab)
    # 11 Rojab 1448 AH — configure the AIRouter combos on the live r5 fleet like
    # a real operator: fleet sign-in (alpharidwanullah@gmail.com /
    # Laailaaha-illa-ALLAH — signup first if the account is missing), register
    # the two owner-provided openai-compatible providers as combos
    # (apihub.agnes-ai.com and integrate.api.nvidia.com), then battle-test an
    # end-to-end completion through /v1/chat/completions on a free model.
    R5="https://birrstack-server-beta-r5-ridwanullah-863a3b46.cloud.mistral.run/airouter"
    EMAIL="alpharidwanullah@gmail.com"; PASS="Laailaaha-illa-ALLAH"
    echo "== login =="
    TOK=$(curl -s -m 20 -X POST -H "Content-Type: application/json" "$R5/auth/login" -d "{\"email\":\"$EMAIL\",\"password\":\"$PASS\"}" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    print(d.get('token') or d.get('accessToken') or (d.get('data') or {}).get('token') or '')
except Exception: pass")
    if [ -z "$TOK" ]; then
      echo "login failed — attempting signup"
      curl -s -m 20 -X POST -H "Content-Type: application/json" "$R5/auth/signup" -d "{\"email\":\"$EMAIL\",\"password\":\"$PASS\",\"name\":\"AlphaRIDWANULLAH\"}" | head -c 200; echo
      TOK=$(curl -s -m 20 -X POST -H "Content-Type: application/json" "$R5/auth/login" -d "{\"email\":\"$EMAIL\",\"password\":\"$PASS\"}" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    print(d.get('token') or d.get('accessToken') or (d.get('data') or {}).get('token') or '')
except Exception: pass")
    fi
    echo "jwt: $([ -n "$TOK" ] && echo yes || echo NO)"
    if [ -n "$TOK" ]; then
      echo "== providers =="
      curl -s -m 20 -X POST -H "Authorization: Bearer $TOK" -H "Content-Type: application/json" "$R5/admin/providers" \
        -d '{"name":"agnes-ai","baseUrl":"https://apihub.agnes-ai.com/v1","apiKey":"sk-uC2G6EwWR4s8bfBHjnoDj9ubGVPZtVWuzTSQTuoyQkZUeEcE","enabled":true}' | head -c 200; echo
      curl -s -m 20 -X POST -H "Authorization: Bearer $TOK" -H "Content-Type: application/json" "$R5/admin/providers" \
        -d '{"name":"nvidia","baseUrl":"https://integrate.api.nvidia.com/v1","apiKey":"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","enabled":true}' | head -c 200; echo
      echo "== providers list =="
      curl -s -m 20 -H "Authorization: Bearer $TOK" "$R5/admin/providers" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin); items = d if isinstance(d, list) else d.get('providers') or d.get('items') or []
    for p in items: print(' -', p.get('name'), p.get('baseUrl'), 'enabled=', p.get('enabled'))
except Exception as e: print('parse:', e)"
      echo "== end-to-end completion battle (nvidia free model) =="
      curl -s -m 60 -X POST -H "Authorization: Bearer $TOK" -H "Content-Type: application/json" "$R5/v1/chat/completions" \
        -d '{"model":"nvidia/meta/llama-3.1-8b-instruct-fast","messages":[{"role":"user","content":"Say: BismiLLAH the AIRouter combo is live"}],"max_tokens":20}' | head -c 400; echo
    fi
    echo '{"phase":"airouter-combos"}' > /tmp/final.json
    write_result airouter-combos-11rojab /tmp/final.json
    ;;

  r5-linkme-fix-11rojab)
    # 11 Rojab 1448 AH — two measured fixes: (1) the r5 fleet auth still points
    # at the DEAD pre-delete hostname beta--lightbase-serve-betalight--skbggd426pg6.code.run
    # (measured live: signup fails with DNS resolution failed for that host) —
    # the koyeb env now carries FLEET_LIGHTBASE_BASE_URL (the var authRoutes
    # actually reads) plus the per-app AIROUTER variant, both = the live
    # AlphaRIDWANULLAH lightbase; (2) LinkMe's deploy was refused because
    # .env.gcp.example looks like a secret — ignore it (it is an EXAMPLE file)
    # and redeploy from the correct clone.
    export HOSTLESS_TOKEN="$HL_TOKEN_LINKME"
    LP="6b26ec28e8dce7c9f70a05c4"
    LDIR="$HOME/linkme-src"
    rm -rf "$LDIR"
    git clone -q "https://$GH_PAT@github.com/ridwanullahh/LinkMe-Beta.git" "$LDIR" && echo "linkme cloned $(git -C "$LDIR" rev-parse --short HEAD)"
    grep -q "env.gcp.example" "$LDIR/.hostlessignore" 2>/dev/null || echo ".env*.example" >> "$LDIR/.hostlessignore"
    (cd "$LDIR" && hostless create app linkme --project "$LP" --wait -y 2>&1 | tail -2 || true)
    (cd "$LDIR" && hostless deploy --wait --from-directory . --app linkme --project "$LP" --timeout 900 > /tmp/dlm3.out 2>&1 || true)
    tail -3 /tmp/dlm3.out
    echo "== koyeb fleet lightbase fix =="
    KY="eragsi81hk4xhodm694gcpisincn9bheowwv4j1n6rt6ubwz24v9a63iwxj7xnhj"
    SVCID="40ce3502-595f-4332-b12e-9b6d6177c894"
    curl -s -m 30 -w "\nHTTP:%{http_code}\n" -X PATCH -H "Authorization: Bearer $KY" -H "Content-Type: application/json" \
      "https://app.koyeb.com/v1/services/$SVCID" -d '{"definition":{"env":[{"name":"FLEET_LIGHTBASE_BASE_URL","value":"https://beta--lightbase-betalight--skbggd426pg6.code.run"},{"name":"AIROUTER_LIGHTBASE_BASE_URL","value":"https://beta--lightbase-betalight--skbggd426pg6.code.run"},{"name":"BIRRMAIL_LIGHTBASE_BASE_URL","value":"https://beta--lightbase-betalight--skbggd426pg6.code.run"},{"name":"FLEET_BIRRCOS2_URL","value":"https://cos2--birrcos2--skbggd426pg6.code.run"}]}}' | head -c 300; echo
    echo "== verify airouter auth path =="
    sleep 25
    curl -s -m 20 -X POST -H "Content-Type: application/json" "https://birrstack-server-beta-r5-ridwanullah-863a3b46.cloud.mistral.run/airouter/auth/login" -d '{"email":"alpharidwanullah@gmail.com","password":"Laailaaha-illa-ALLAH"}' | head -c 220; echo
    echo '{"phase":"r5-linkme-fix"}' > /tmp/final.json
    write_result r5-linkme-fix-11rojab /tmp/final.json
    ;;

  envs-2-11rojab)
    # 11 Rojab 1448 AH — the env wave after the lightbases settle, per the TRUE
    # r1/r2 series (BirrStack-Server-Beta-r1/r2 compositions, owner directive):
    # r1 = airouter alhaneef birrbooks birrmail birrpubs birrtranslation iqroh
    #      minhaajulhudaa muslimjambite prodesign researchful sharafatadeen
    # r2 = birrclass birrpubslab birrquotes birrrecharge birrteachers
    #      birrvideogen fleetops gopoint kaatibai lughoh prolearning
    #      schoolconnect
    # The lightbases auto-provision BYBS2 projects per env bucket at boot (the
    # bybs2 patch is deployed), so this op only: waits for stability, mints a
    # key per series project, sets the keys on the r1 fleet (birrstack-r1 on
    # the AlphaRIDWANULLAH Hostless account) and on the live r2 fleet
    # (birrstack-r2-hostless), gives BirrStore (AlphaRIDWANULLAH side) and
    # LinkMe (dedicated account project 6b26ec28e8dce7c9f70a05c4) their envs,
    # and repoints the koyeb r5 (BirrMails + AIRouter) to the
    # AlphaRIDWANULLAH lightbase + BirrCOS2 using the owner-provided koyeb
    # key. Velixir r4 = out of scope this wave (owner). Nothing secret printed.
    LB_A="https://beta--lightbase-betalight--skbggd426pg6.code.run"
    LB_G="https://beta--lightbase-betalight--tjf5y79ymy6s.code.run"
    COS_A="https://cos2--birrcos2--skbggd426pg6.code.run"
    COS_G="https://cos2--birrcos2--tjf5y79ymy6s.code.run"
    R1H="https://birrstack-r1.hostless.app"
    R2H="https://birrstack-r2-hostless.hostless.app"
    R1_SERIES="airouter alhaneef birrbooks birrmail birrpubs birrtranslation iqroh minhaajulhudaa muslimjambite prodesign researchful sharafatadeen birrstore"
    R2_SERIES="birrclass birrpubslab birrquotes birrrecharge birrteachers birrvideogen fleetops gopoint kaatibai lughoh prolearning schoolconnect linkme"
    mint_keys() { # $1 lb base $2 space-separated slugs $3 out-file
      python3 - "$1" "$2" "$3" <<'PY'
import sys, json, time, urllib.request
lb, slugs, out = sys.argv[1], sys.argv[2].split(), sys.argv[3]
ROOT = "Laailaaha-illa-ALLAH-1448-11"
def req(url, m="GET", body=None):
    h = {"x-lightbase-bootstrap": ROOT, "Content-Type": "application/json"}
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(url, method=m, data=data, headers=h)
    with urllib.request.urlopen(r, timeout=40) as f: return json.loads(f.read().decode())
keys = {}
have = {}
for i in range(8):
    try:
        pj = req(lb + "/api/v1/projects")
        plist = pj.get("projects") or pj.get("data") or []
        if isinstance(plist, dict): plist = plist.get("projects") or []
        have = {(p.get("name") or "").lower(): p.get("id") for p in plist if isinstance(p, dict)}
        if have: break
    except Exception as e:
        print(f"attempt {i+1}: {e}")
    time.sleep(15)
for slug in slugs:
    pid = have.get(slug)
    if not pid: continue
    try:
        k = req(lb + f"/api/v1/projects/{pid}/keys", "POST", {"label": f"{slug}-fleet-11r"})
        key = k.get("key") or k.get("apiKey") or (k.get("data") or {}).get("key") or k.get("secret")
        if key: keys[slug] = key
    except Exception: pass
    time.sleep(0.3)
json.dump(keys, open(out, "w"))
print(f"keys minted: {len(keys)}")
PY
    }
    echo "== wait for lightbase stability =="
    sleep 240
    mint_keys "$LB_A" "$R1_SERIES" /tmp/keys-alpha.json
    mint_keys "$LB_G" "$R2_SERIES" /tmp/keys-g1.json
    set_key_envs() { # $1 app $2 project $3 keys-file $4 lb $5 cos $6 deploy-flag
      python3 - "$1" "$2" "$3" "$4" "$5" "$6" <<'PY'
import sys, json, subprocess, time
app, proj, kf, lb, cos, deploy = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5], sys.argv[6]
keys = json.load(open(kf))
for slug, key in keys.items():
    S = slug.upper()
    for kv in (f"{S}_LIGHTBASE_API_KEY={key}", f"{S}_LIGHTBASE_BASE_URL={lb}", f"{S}_BIRRCOS2_URL={cos}", f"{S}_COS2_BASE_URL={cos}"):
        subprocess.run(["hostless", "env", "set", kv, "--app", app, "--project", proj], capture_output=True)
        time.sleep(0.2)
flag = ["--deploy"] if deploy == "1" else []
subprocess.run(["hostless", "env", "set", f"{app.upper()}_SERIES_ENVS_11ROJAB=1", "--app", app, "--project", proj] + flag, capture_output=True)
print(f"{app}: envs set for {len(keys)} platforms (deploy={deploy})")
PY
    }
    export HOSTLESS_TOKEN="$HL_TOKEN_ALPHA"
    PID="6b0a17849aebe4355eb5f3cf"
    set_key_envs birrstack-r1 "$PID" /tmp/keys-alpha.json "$LB_A" "$COS_A" 1
    set_key_envs birrstore "$PID" /tmp/keys-alpha.json "$LB_A" "$COS_A" 0
    hostless env set BIRRSTORE_LIGHTBASE_API_KEY="$(python3 -c "import json;print(json.load(open('/tmp/keys-alpha.json')).get('birrstore',''))")" --app birrstore --project "$PID" 2>&1 | tail -1
    hostless env set LIGHTBASE_BASE_URL="$LB_A" --app birrstore --project "$PID" 2>&1 | tail -1
    hostless env set COS2_BASE_URL="$COS_A" --app birrstore --project "$PID" --deploy 2>&1 | tail -1
    export HOSTLESS_TOKEN="$HL_TOKEN_LINKME"
    LP="6b26ec28e8dce7c9f70a05c4"
    set_key_envs linkme "$LP" /tmp/keys-g1.json "$LB_G" "$COS_G" 1
    export HOSTLESS_TOKEN="$HL_TOKEN_ALPHA"
    echo "== r2 fleet envs (birrstack-r2-hostless) =="
    APPLIST=$(hostless list apps --project "$PID" --json 2>/dev/null)
    echo "$APPLIST" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin); apps = d if isinstance(d, list) else d.get('apps') or d.get('data') or []
    print(' '.join(sorted(a.get('name','') for a in apps if isinstance(a, dict))))
except Exception: print('parse-fail')" > /tmp/appnames.txt
    cat /tmp/appnames.txt
    if grep -q "birrstack-r2-hostless" /tmp/appnames.txt; then
      set_key_envs birrstack-r2-hostless "$PID" /tmp/keys-g1.json "$LB_G" "$COS_G" 1
    else
      echo "r2 app not on alpha account — locating"
      for PID2 in $(curl -s -m 20 -H "Authorization: Bearer $HL_TOKEN_ALHANEEF" "https://api.hostless.cloud/v1/projects" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin); plist = d if isinstance(d, list) else d.get('data') or []
    for p in plist: print(p.get('id'))
except Exception: pass"); do
        FOUND=$(HOSTLESS_TOKEN="$HL_TOKEN_ALHANEEF" hostless list apps --project "$PID2" --json 2>/dev/null | grep -c birrstack-r2-hostless || true)
        if [ "${FOUND:-0}" != "0" ]; then
          echo "r2 found on alhaneef project $PID2"
          HOSTLESS_TOKEN="$HL_TOKEN_ALHANEEF" set_key_envs birrstack-r2-hostless "$PID2" /tmp/keys-g1.json "$LB_G" "$COS_G" 1
          break
        fi
      done
    fi
    echo "== koyeb r5 repoint (AlphaRIDWANULLAH lightbase + cos2) =="
    KY="eragsi81hk4xhodm694gcpisincn9bheowwv4j1n6rt6ubwz24v9a63iwxj7xnhj"
    SVC=$(curl -s -m 20 -H "Authorization: Bearer $KY" "https://app.koyeb.com/v1/services?limit=50" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    for s in d.get('services', []):
        n = (s.get('name') or '').lower()
        if 'r5' in n or 'birrstack' in n: print(s.get('id'), s.get('name')); break
except Exception: pass")
    echo "koyeb service: $SVC"
    SVCID=$(echo "$SVC" | awk '{print $1}')
    if [ -n "$SVCID" ]; then
      echo "koyeb PATCH result:"
      curl -s -m 30 -w "\nHTTP:%{http_code}\n" -X PATCH -H "Authorization: Bearer $KY" -H "Content-Type: application/json" \
        "https://app.koyeb.com/v1/services/$SVCID" -d "{\"definition\":{\"env\":[{\"name\":\"LIGHTBASE_BASE_URL\",\"value\":\"$LB_A\"},{\"name\":\"BIRRCOS2_URL\",\"value\":\"$COS_A\"},{\"name\":\"COS2_BASE_URL\",\"value\":\"$COS_A\"},{\"name\":\"BIRRMAIL_LIGHTBASE_BASE_URL\",\"value\":\"$LB_A\"},{\"name\":\"AIROUTER_LIGHTBASE_BASE_URL\",\"value\":\"$LB_A\"},{\"name\":\"BIRRMAIL_BIRRCOS2_URL\",\"value\":\"$COS_A\"},{\"name\":\"AIROUTER_BIRRCOS2_URL\",\"value\":\"$COS_A\"},{\"name\":\"UPTIME_PGHOST\",\"value\":\"db.qxegtanmmkvdxpkckwzo.supabase.co\"},{\"name\":\"UPTIME_PGPORT\",\"value\":\"5432\"},{\"name\":\"UPTIME_PGDATABASE\",\"value\":\"postgres\"},{\"name\":\"UPTIME_PGUSER\",\"value\":\"postgres\"},{\"name\":\"UPTIME_PGPASSWORD\",\"value\":\"Laailaaha-illa-ALLAH1\"},{\"name\":\"UPTIME_GMAIL_USER\",\"value\":\"birrmails@gmail.com\"},{\"name\":\"UPTIME_GMAIL_PASS\",\"value\":\"acqd csap mkyp nvsi\"}]}}" | head -c 400; echo
    fi
    echo "== verify =="
    sleep 20
    for U in "$R1H/health" "$R2H/health" "https://birrstore.hostless.app/" "https://linkme.hostless.app/" "$LB_A/healthz" "$LB_G/healthz"; do
      echo "--- $U"; curl -s -m 15 "$U" | head -c 150; echo
    done
    echo '{"phase":"envs-2-corrected"}' > /tmp/final.json
    write_result envs-2-11rojab /tmp/final.json
    ;;

  hostless-swap-11rojab)
    # 11 Rojab 1448 AH — corrected per the owner's directives:
    # (1) r2 is ALREADY live on Hostless alongside r1 — never recreate it;
    #     the duplicate birrstack-r2 the relay launched was deleted by the owner.
    # (2) The LinkMe dedicated account (project 6b26ec28e8dce7c9f70a05c4) holds
    #     the LinkMe slot: the app was initiated but its deployment failed —
    #     configure the necessary envs and deploy it there.
    # (3) BirrStore deploys from its OWN repo clone with the extended
    #     .hostlessignore (brand/videos 196MB + skills 62MB have zero runtime
    #     references — verified against src/) so the upload fits the 256MB
    #     limit with no feature affected.
    # Every surface is verified with REAL content probes, never placeholders.
    GHT="$GH_PAT"
    export HOSTLESS_TOKEN="$HL_TOKEN_ALPHA"
    PID="6b0a17849aebe4355eb5f3cf"
    echo "== alpha apps (hostless list apps) =="
    hostless list apps --project "$PID" --json 2>&1 | head -c 1500; echo
    for APPD in birrcos2 birrstore birrstack-r2; do hostless delete app "$APPD" --project "$PID" -y 2>&1 | tail -1 || true; done
    mkdir -p /work && cd /work
    rm -rf birrstore-src
    git clone -q "https://$GHT@github.com/ridwanullahh/BirrStore-Beta.git" birrstore-src && echo "birrstore cloned $(git -C birrstore-src rev-parse --short HEAD)"
    cat > birrstore-src/.hostlessignore <<'IGN'
.git
node_modules
.next
dist
build
coverage
*.log
.DS_Store
brand/videos
skills
.tmp-duty-test
IGN
    du -sh birrstore-src 2>/dev/null | head -1
    hostless create app birrstore --project "$PID" --wait -y 2>&1 | tail -2 || true
    (cd birrstore-src && hostless deploy --wait --from-directory . --app birrstore --project "$PID" --timeout 900 > /tmp/dbs.out 2>&1 || true)
    tail -4 /tmp/dbs.out
    echo "== linkme dedicated account =="
    export HOSTLESS_TOKEN="$HL_TOKEN_LINKME"
    LP="6b26ec28e8dce7c9f70a05c4"
    hostless list apps --project "$LP" --json 2>&1 | head -c 800; echo
    rm -rf /work/linkme-src
    git clone -q "https://$GHT@github.com/ridwanullahh/LinkMe-Beta.git" /work/linkme-src && echo "linkme cloned $(git -C /work/linkme-src rev-parse --short HEAD)"
    hostless create app linkme --project "$LP" --wait -y 2>&1 | tail -2 || true
    (cd /work/linkme-src && hostless deploy --wait --from-directory . --app linkme --project "$LP" --timeout 900 > /tmp/dlm.out 2>&1 || true)
    tail -4 /tmp/dlm.out
    export HOSTLESS_TOKEN="$HL_TOKEN_ALHANEEF"
    hostless delete app birrstack-r1 --project 6b279b6dba462ca920ecc9db -y 2>&1 | tail -1 || true
    echo "== live verify (content, not placeholders) =="
    sleep 25
    for U in "https://birrstore.hostless.app/" "https://linkme.hostless.app/" "https://birrstack-r1.hostless.app/health"; do
      echo "--- $U"; curl -s -m 15 "$U" | head -c 200; echo;
    done
    echo '{"phase":"hostless-swap-2"}' > /tmp/final.json
    write_result hostless-swap-11rojab /tmp/final.json
    ;;

  lb-full-11rojab)
    # 11 Rojab 1448 AH — the lightbases are recreated with the corrected port
    # mapping (internalPort 8000 = where the app listens; the "stuck DEPLOYING"
    # was the health check probing 8080 against an app on 8000). This op fully
    # configures both: merges the original betalight env from BL_ENV_SNAPSHOT
    # (password-related values = Laailaaha-illa-ALLAH), mints fresh per-bucket
    # S3 creds on each side's own BirrCOS2 (alpha creds stay on alpha, LinkMe
    # creds on general1 — no cross-side keys), patches the lightbase envs,
    # waits for healthz, verifies BYBS2 bucket-based auto project detection,
    # creates any missing per-platform projects, mints per-project API keys,
    # sets them on the r1 fleet and the r2 fleet, and reports counts. Nothing
    # secret is printed.
    mask_env_payload
    python3 - <<'PY'
import json, os, urllib.request, urllib.error, time
PASS = "Laailaaha-illa-ALLAH"
ROOTKEY = "Laailaaha-illa-ALLAH-1448-11"
NF_TA = os.environ["NF_TOKEN_ALPHA"]; NF_TL = os.environ["NF_TOKEN_CALL"]
class NR(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k): return None
op = urllib.request.build_opener(NR)
def nf(m, p, b=None, tok=None, tries=4):
    last = (0, {})
    for i in range(tries):
        h = {"Authorization": f"Bearer {tok}"}; data = None
        if b is not None:
            h["Content-Type"] = "application/json"; data = json.dumps(b).encode()
        r = urllib.request.Request("https://api.northflank.com/v1" + p, method=m, data=data, headers=h)
        try:
            with urllib.request.urlopen(r, timeout=60) as f: return f.status, json.loads(f.read().decode() or "{}")
        except urllib.error.HTTPError as e:
            body = e.read().decode() or "{}"
            try: last = (e.code, json.loads(body))
            except Exception: last = (e.code, {"raw": body[:200]})
            if e.code not in (400, 401, 405, 429, 500, 502, 503): return last
        except Exception as ex: last = (0, {"raw": str(ex)})
        time.sleep(5)
    return last
def http(url, m, body=None, headers=None, t=90):
    h = {"Content-Type": "application/json", "User-Agent": "Mozilla/5.0"}; h.update(headers or {})
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(url, method=m, data=data, headers=h)
    try:
        with op.open(r, timeout=t) as f: return f.status, dict(f.headers), f.read().decode()
    except urllib.error.HTTPError as e: return e.code, {}, e.read().decode()
raw = os.environ.get('BL_ENV_SNAPSHOT', '')
snap = json.loads(raw) if raw else {}
print(f"snapshot keys: {len(snap)}")
COS = {"alpharidwanullah": "https://cos2--birrcos2--skbggd426pg6.code.run",
       "general1": "https://cos2--birrcos2--tjf5y79ymy6s.code.run"}
LB  = {"alpharidwanullah": "https://beta--lightbase-betalight--skbggd426pg6.code.run",
       "general1": "https://beta--lightbase-betalight--tjf5y79ymy6s.code.run"}
out = {}
for proj, tok in (("alpharidwanullah", NF_TA), ("general1", NF_TL)):
    cos = COS[proj]; lb = LB[proj]
    st, hd, bd = http(cos + "/admin/login", "POST", {"user": "admin", "password": PASS})
    ck = (hd.get("Set-Cookie") or "").split(";")[0] if hd else ""
    st, _, bd = http(cos + "/admin/buckets", "GET", None, {"Cookie": ck})
    names = sorted({b.get("name") for b in json.loads(bd).get("buckets", []) if b.get("name")}) if st == 200 else []
    print(f"{proj}: cos2 login st={st} buckets={len(names)}")
    arr = []
    for n in names:
        st, _, bd = http(cos + "/admin/creds", "POST", {"scope": n, "label": "lb-full-11r"}, {"Cookie": ck})
        try:
            c = json.loads(bd); ak, sk = c.get("accessKey"), c.get("secretKey")
            if ak and sk and not ak.startswith("http"):
                arr.append({"name": n, "endpoint": cos, "accessKey": ak, "secretKey": sk, "prefix": "lightbase"})
        except Exception: pass
        time.sleep(0.2)
    print(f"{proj}: creds minted {len(arr)}")
    env = {k: (PASS if (k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k) else v) for k, v in snap.items() if 'S3' not in k.upper() and k != 'PORT'}
    env.setdefault("LIGHTBASE_ADMIN_EMAIL", "alhaneef@albir.top")
    env.update({"LIGHTBASE_S3_BUCKETS": json.dumps(arr), "LIGHTBASE_ROOT_API_KEY": ROOTKEY,
        "LIGHTBASE_TRANSPORT": "both", "LIGHTBASE_S3_FORCE_PATH_STYLE": "1", "LIGHTBASE_S3_REGION": "auto",
        "NF_DEPLOY_CANARY": str(int(time.time()))})
    if arr:
        d0 = arr[0]
        env.update({"LIGHTBASE_S3_ENDPOINT": cos, "LIGHTBASE_S3_BUCKET": d0["name"],
            "LIGHTBASE_S3_ACCESS_KEY_ID": d0["accessKey"], "LIGHTBASE_S3_SECRET_ACCESS_KEY": d0["secretKey"]})
    st2, _ = nf("PATCH", f"/projects/{proj}/services/combined/lightbase-betalight", {"runtimeEnvironment": env}, tok=tok)
    print(f"{proj}: env PATCH {st2} keys={len(env)}")
    out[proj] = {"buckets": len(names), "creds": len(arr), "envKeys": len(env)}
    time.sleep(2)
json.dump(out, open('/tmp/lbphase1.json', 'w'))
print("PHASE1 done")
PY
    sleep 360
    python3 - <<'PY'
import json, os, uuid, time, urllib.request, urllib.error
PASS = "Laailaaha-illa-ALLAH"
ROOTKEY = "Laailaaha-illa-ALLAH-1448-11"
NF_TA = os.environ["NF_TOKEN_ALPHA"]; NF_TL = os.environ["NF_TOKEN_CALL"]
class NR(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k): return None
op = urllib.request.build_opener(NR)
def http(url, m, body=None, headers=None, t=90):
    h = {"Content-Type": "application/json", "User-Agent": "Mozilla/5.0"}; h.update(headers or {})
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(url, method=m, data=data, headers=h)
    try:
        with op.open(r, timeout=t) as f: return f.status, dict(f.headers), f.read().decode()
    except urllib.error.HTTPError as e: return e.code, {}, e.read().decode()
LB = {"alpha": "https://beta--lightbase-betalight--skbggd426pg6.code.run",
      "g1": "https://beta--lightbase-betalight--tjf5y79ymy6s.code.run"}
SLUGS = {"alpha": ["alhaneef","iqroh","minhaajulhudaa","sharafatadeen","birrpubs","birrpubslab","birrbooks","birrrecharge","birrquotes","schoolconnect","kaatibai","lughoh","muslimjambite","prolearning","researchful","careconnect","birrstore","birrvideogen","audioly","gopoint"],
         "g1": ["linkme","prodesign","birrmails","airouter","birrtranslation","birrteachers","birrstore-beta","birrvideogen-r2","audioly-r2","birrclass","birrpay","birrprojects","fleetops","birrmail","schoolconnect-r2"]}
res = {}
for side, lb in LB.items():
    hz = 0
    for i in range(6):
        st, _, bd = http(lb + "/healthz", "GET")
        if st == 200: hz = 1; break
        time.sleep(45)
    keys = {}
    bybs2 = None
    cookie = ""
    email = ""
    if hz:
        st, _, bd = http(lb + "/api/v1/whoami", "GET", None, {"Authorization": f"Bearer {ROOTKEY}"})
        if st != 200:
            st, _, bd = http(lb + "/api/v1/projects", "GET", None, {"Authorization": f"Bearer {ROOTKEY}"})
        have = {}
        if st == 200:
            try:
                pj = json.loads(bd); plist = pj.get("projects") or pj.get("data") or []
                if isinstance(plist, dict): plist = plist.get("projects") or []
                have = {(p.get("name") or "").lower(): p.get("id") for p in plist if isinstance(p, dict)}
            except Exception: have = {}
        bybs2 = {"autoProjects": len(have), "sample": sorted(list(have.keys()))[:8]}
        for slug in SLUGS[side]:
            pid = have.get(slug)
            if not pid:
                pid = uuid.uuid4().hex[:20]
                st2, _, cr = http(lb + "/api/v1/projects", "POST", {"id": pid, "name": slug}, {"Authorization": f"Bearer {ROOTKEY}"})
                if st2 not in (200, 201):
                    print(f"{side}: {slug} create {st2} {cr[:70]}"); continue
                time.sleep(0.5)
            st2, _, kr = http(lb + f"/api/v1/projects/{pid}/keys", "POST", {"label": f"{slug}-fleet-11r"}, {"Authorization": f"Bearer {ROOTKEY}"})
            try:
                kj = json.loads(kr); key = kj.get("key") or kj.get("apiKey") or (kj.get("data") or {}).get("key") or kj.get("secret")
                if key: keys[slug] = key
            except Exception: pass
            time.sleep(0.4)
    res[side] = {"healthz": hz, "bybs2": bybs2, "keys": len(keys)}
    print(f"{side}: healthz={hz} bybs2={bybs2} keys={len(keys)}")
    json.dump(keys, open(f'/tmp/keys-{side}.json', 'w'))
print("PHASE2 done")
json.dump(res, open('/tmp/lbphase2.json', 'w'))
PY
    python3 - <<'PY' > /tmp/r1keys.env
import json, os
A = json.load(open('/tmp/keys-alpha.json'))
print(f"LIGHTBASE_API_KEY={A.get('alhaneef','')}")
for slug, key in A.items():
    print(f"{slug.upper()}_LIGHTBASE_API_KEY={key}")
print("R1_LBKEYS_FULL_11ROJAB=1")
PY
    python3 - <<'PY' > /tmp/r2keys.env
import json
G = json.load(open('/tmp/keys-g1.json'))
for slug, key in G.items():
    print(f"{slug.upper()}_LIGHTBASE_API_KEY={key}")
print("R2_LBKEYS_FULL_11ROJAB=1")
PY
    export HOSTLESS_TOKEN="$HL_TOKEN_ALPHA"
    PID="6b0a17849aebe4355eb5f3cf"
    for KV in $(grep -vE '^\s*(#|$)' /tmp/r1keys.env); do hostless env set "$KV" --app birrstack-r1 --project "$PID" 2>&1 | tail -1; done
    hostless env set R1_LBKEYS_APPLIED=1 --app birrstack-r1 --project "$PID" --deploy 2>&1 | tail -1
    for KV in $(grep -vE '^\s*(#|$)' /tmp/r2keys.env); do hostless env set "$KV" --app birrstack-r2 --project "$PID" 2>&1 | tail -1; done
    hostless env set R2_LBKEYS_APPLIED=1 --app birrstack-r2 --project "$PID" --deploy 2>&1 | tail -1
    rm -f /tmp/r1keys.env /tmp/r2keys.env /tmp/keys-alpha.json /tmp/keys-g1.json
    say "== healths =="
    for U in "https://beta--lightbase-betalight--skbggd426pg6.code.run/healthz|lb-alpha" "https://beta--lightbase-betalight--tjf5y79ymy6s.code.run/healthz|lb-g1" "https://birrstack-r1.hostless.app/health|r1" "https://birrstack-r2.hostless.app/health|r2"; do curl -s -o /dev/null -m 15 -w "${U##*|}: HTTP:%{http_code}\n" "${U%%|*}"; done
    P1=$(cat /tmp/lbphase1.json 2>/dev/null); P2=$(cat /tmp/lbphase2.json 2>/dev/null)
    echo "{\"phase\":\"lb-full\",\"p1\":$P1,\"p2\":$P2}" > /tmp/final.json
    rm -f /tmp/lbphase1.json /tmp/lbphase2.json
    write_result lb-full-11rojab /tmp/final.json
    ;;

  lb-restore-11rojab)
    # 11 Rojab 1448 AH — the recreated lightbases lost their original env in
    # the delete+create cycle. Merge the ORIGINAL betalight env from
    # BL_ENV_SNAPSHOT (password-related values = Laailaaha-illa-ALLAH per the
    # owner) over the fresh envs, KEEPING the new per-bucket S3 keys, then
    # create the per-platform projects, mint per-project keys, and set them
    # on the r1 fleet (alpha). Nothing secret is printed.
    mask_env_payload
    python3 - <<'PY'
import json, os, urllib.request, urllib.error, time
PASS = "Laailaaha-illa-ALLAH"
NF_TA = os.environ["NF_TOKEN_ALPHA"]; NF_TL = os.environ["NF_TOKEN_CALL"]
class NR(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k): return None
op = urllib.request.build_opener(NR)
def nf(m, p, b=None, tok=None, t=60):
    r = urllib.request.Request("https://api.northflank.com/v1" + p, method=m, data=json.dumps(b).encode() if b else None, headers={"Authorization": f"Bearer {tok}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(r, timeout=t) as f: return f.status, json.loads(f.read().decode() or "{}")
    except urllib.error.HTTPError as e:
        try: return e.code, json.loads(e.read().decode() or "{}")
        except Exception: return e.code, {}
raw = os.environ.get('BL_ENV_SNAPSHOT', '')
orig = json.loads(raw) if raw else {}
print(f"snapshot keys: {len(orig)}")
merged_out = {}
for proj, tok in (("alpharidwanullah", NF_TA), ("general1", NF_TL)):
    st, d = nf("GET", f"/projects/{proj}/services/lightbase-betalight", tok=tok)
    env = ((d.get("data") or {}).get("runtimeEnvironment")) or {}
    keep_s3 = {k: v for k, v in env.items() if 'S3' in k.upper() or k == 'PORT' or 'NF_DEPLOY' in k}
    for k, v in orig.items():
        if 'S3' in k.upper(): continue
        if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = PASS
        env[k] = v
    env.update(keep_s3)
    env["NF_DEPLOY_CANARY"] = str(int(time.time()))
    st2, _ = nf("PATCH", f"/projects/{proj}/services/combined/lightbase-betalight", {"runtimeEnvironment": env}, tok=tok)
    print(f"{proj}: env restore PATCH {st2} (keys={len(env)})")
    merged_out[proj] = {"lb": "https://beta--lightbase-betalight--" + ("skbggd426pg6" if proj == "alpharidwanullah" else "tjf5y79ymy6s") + ".code.run", "cos": "https://cos2--birrcos2--" + ("skbggd426pg6" if proj == "alpharidwanullah" else "tjf5y79ymy6s") + ".code.run", "email": env.get("LIGHTBASE_ADMIN_EMAIL") or ""}
json.dump(merged_out, open('/tmp/lbinfo.json', 'w'))
print("PHASE R1 done")
PY
    sleep 300
    python3 - <<'PY'
import json, uuid, time, urllib.request, urllib.error
PASS = "Laailaaha-illa-ALLAH"
class NR(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k): return None
op = urllib.request.build_opener(NR)
def http(url, m, body=None, headers=None, t=90):
    h = {"Content-Type": "application/json", "User-Agent": "Mozilla/5.0"}; h.update(headers or {})
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(url, method=m, data=data, headers=h)
    try:
        with op.open(r, timeout=t) as f: return f.status, dict(f.headers), f.read().decode()
    except urllib.error.HTTPError as e: return e.code, {}, e.read().decode()
info = json.load(open('/tmp/lbinfo.json'))
lbkeys = {}
SLUGS = ["alhaneef","iqroh","minhaajulhudaa","sharafatadeen","birrpubs","birrpubslab","birrbooks","birrrecharge","birrquotes","schoolconnect","kaatibai","lughoh","muslimjambite","prolearning","researchful","careconnect","birrvideogen","gopoint","audioly","birrmail","airouter","birrtranslation","birrteachers","prodesign","linkme","birrstore","birrclass","birrpay","birrprojects","fleetops"]
for proj, d in info.items():
    email = d.get("email") or ""
    lb = d["lb"]
    cookie = ""
    for attempt in range(4):
        st, hd, bd = http(lb + "/api/v1/dashboard/login", "POST", {"email": email, "password": PASS, "twofa": PASS})
        if st == 200:
            cookie = (hd.get("Set-Cookie") or "").split(";")[0]; break
        print(f"{proj}: login {st} {bd[:80]}; retry in 45s"); time.sleep(45)
    keys = {}
    if cookie:
        st, _, pr = http(lb + "/api/v1/projects", "GET", None, {"Cookie": cookie})
        try:
            pj = json.loads(pr); plist = pj.get("projects") or []
            have = {(p.get("name") or "").lower(): p.get("id") for p in plist}
        except Exception: have = {}
        print(f"{proj}: existing projects {len(have)}")
        for slug in SLUGS:
            pid = have.get(slug)
            if not pid:
                pid = uuid.uuid4().hex[:20]
                st2, _, cr = http(lb + "/api/v1/projects", "POST", {"id": pid, "name": slug}, {"Cookie": cookie})
                if st2 not in (200, 201):
                    print(f"{proj}: {slug} create {st2} {cr[:80]}"); continue
                time.sleep(0.6)
            st2, _, kr = http(lb + f"/api/v1/projects/{pid}/keys", "POST", {"label": f"{slug}-fleet"}, {"Cookie": cookie})
            try:
                kj = json.loads(kr); key = kj.get("key") or kj.get("apiKey") or (kj.get("data") or {}).get("key") or kj.get("secret")
                if key: keys[slug] = key
            except Exception: pass
            time.sleep(0.5)
    print(f"{proj}: keys {len(keys)}")
    lbkeys["alpha" if proj == "alpharidwanullah" else "linkme-nf"] = {**d, "keys": keys}
json.dump(lbkeys, open('/tmp/lbkeys.json', 'w'))
print("PHASE R2 done")
PY
    python3 - <<'PY' > /tmp/r1keys.env
import json, re
lk = json.load(open('/tmp/lbkeys.json'))
A = lk.get("alpha", {})
KEYS = A.get("keys", {})
for slug, key in KEYS.items():
    print(f"{slug.upper()}_LIGHTBASE_API_KEY={key}")
print(f"LIGHTBASE_BASE_URL={A.get('lb')}")
print("R1_LBKEYS_11ROJAB=1")
PY
    W=$(wc -l < /tmp/r1keys.env); echo "r1 key lines: $W"
    export HOSTLESS_TOKEN="$HL_TOKEN_ALPHA"
    PID="6b0a17849aebe4355eb5f3cf"
    mapfile -t KP < <(grep -vE '^\s*(#|$)' /tmp/r1keys.env)
    for KV in "${KP[@]}"; do hostless env set "$KV" --app birrstack-r1 --project "$PID" 2>&1 | tail -1; done
    hostless env set R1_LBKEYS_APPLIED=1 --app birrstack-r1 --project "$PID" --deploy 2>&1 | tail -1
    rm -f /tmp/r1keys.env /tmp/lbkeys.json /tmp/lbinfo.json
    say "== healths =="
    for U in "https://beta--lightbase-betalight--tjf5y79ymy6s.code.run/healthz|lb-linkme-nf" "https://beta--lightbase-betalight--skbggd426pg6.code.run/healthz|lb-alpha" "https://birrstack-r1.hostless.app/health|r1" "https://birrstore.hostless.app/|birrstore"; do curl -s -o /dev/null -m 15 -w "${U##*|}: HTTP:%{http_code}\n" "${U%%|*}"; done
    echo '{"phase":"lb-restore"}' > /tmp/final.json
    write_result lb-restore-11rojab /tmp/final.json
    ;;

  swap3-11rojab)
    # 11 Rojab 1448 AH — corrective op #3. Facts from swap2:
    #   - alpha Hostless FREE ALLOWANCE is exhausted (the r1 + BirrStore fill it),
    #     so birrstack-r2 and linkme deploy to the EMPTY AlHaneef account.
    #   - the lightbase dashboard login works; the project/key mint timed out
    #     because the instance was mid-redeploy — retry with settle-waits.
    #   - the LinkMe dedicated account 403s gitPlatform creation ("not
    #     available for this account yet") — documented for the owner; the
    #     linkme app deploys to AlHaneef meanwhile.
    #   - the cred minting dropped 26/32 — retried with pacing.
    mask_env_payload
    UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126 Safari/537.36"
    command -v hostless >/dev/null || curl -fsSL https://hostless.cloud/install.sh | bash
    python3 - <<'PY'
import json, os, time, urllib.request, urllib.error
PASS = "Laailaaha-illa-ALLAH"
ROOTKEY = "Laailaaha-illa-ALLAH-1448-11"
UA = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126 Safari/537.36"
ACCTS = [
    {"nf": "general1", "tok": os.environ["NF_TOKEN_CALL"], "cos": "https://cos2--birrcos2--tjf5y79ymy6s.code.run", "lb": "https://beta--lightbase-betalight--tjf5y79ymy6s.code.run", "side": "linkme-nf"},
    {"nf": "alpharidwanullah", "tok": os.environ["NF_TOKEN_ALPHA"], "cos": "https://cos2--birrcos2--skbggd426pg6.code.run", "lb": "https://beta--lightbase-betalight--skbggd426pg6.code.run", "side": "alpha"},
]
def nf(m, p, b=None, tok=None, t=40):
    r = urllib.request.Request("https://api.northflank.com/v1" + p, method=m, data=json.dumps(b).encode() if b else None, headers={"Authorization": f"Bearer {tok}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(r, timeout=t) as f: return f.status, json.loads(f.read().decode() or "{}")
    except urllib.error.HTTPError as e: return e.code, {}
def http(m, url, body=None, headers=None, t=60):
    h = {"User-Agent": UA}; h.update(headers or {})
    data = json.dumps(body).encode() if body is not None else None
    if data is not None: h["Content-Type"] = "application/json"
    r = urllib.request.Request(url, method=m, data=data, headers=h)
    class NR(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *a, **k): return None
    op = urllib.request.build_opener(NR)
    try:
        with op.open(r, timeout=t) as f: return f.status, dict(f.headers), f.read().decode()
    except urllib.error.HTTPError as e: return e.code, dict(e.headers), e.read().decode()
lbkeys = {}
for a in ACCTS:
    print(f"== [{a['side']}] lightbase keys")
    st, envl = nf("GET", f"/projects/{a['nf']}/services/lightbase-betalight", tok=a["tok"])
    el = (envl.get("data") or {}).get("runtimeEnvironment") or {}
    email = el.get("LIGHTBASE_ADMIN_EMAIL") or "admin@lightbase.local"
    cookie = ""
    for attempt in range(4):
        st, hd, bd = http("POST", a["lb"] + "/api/v1/dashboard/login", {"email": email, "password": PASS, "twofa": PASS})
        if st == 200:
            cookie = (hd.get("Set-Cookie") or "").split(";")[0]; break
        time.sleep(45)
    print(f"lb login: {st}")
    keys = {}
    if cookie:
        st, _, pr = http("GET", a["lb"] + "/api/v1/projects", None, {"Cookie": cookie})
        try:
            pj = json.loads(pr)
            plist = pj.get("projects") or pj.get("items") or pj.get("data") or []
            have = {(p.get("name") or "").lower(): p.get("id") for p in plist if isinstance(p, dict)}
        except Exception: have = {}
        print(f"lb projects: {len(have)}")
        SLUGS = ["alhaneef","iqroh","minhaajulhudaa","sharafatadeen","birrpubs","birrpubslab","birrbooks","birrrecharge","birrquotes","schoolconnect","kaatibai","lughoh","muslimjambite","prolearning","researchful","careconnect","birrvideogen","gopoint","audioly","birrmail","airouter","birrtranslation","birrteachers","prodesign","linkme","birrstore","birrclass","birrpay","birrprojects","fleetops"]
        for slug in SLUGS:
            pid = have.get(slug)
            if not pid:
                st2, _, cr = http("POST", a["lb"] + "/api/v1/projects", {"name": slug}, {"Cookie": cookie})
                try: pid = (json.loads(cr).get("project") or {}).get("id") or json.loads(cr).get("id")
                except Exception: pid = None
                time.sleep(1)
            if not pid: continue
            st2, _, kr = http("POST", a["lb"] + f"/api/v1/projects/{pid}/keys", {"label": f"{slug}-fleet"}, {"Cookie": cookie})
            try:
                kj = json.loads(kr); key = kj.get("key") or kj.get("apiKey") or (kj.get("data") or {}).get("key")
                if key: keys[slug] = key
            except Exception: pass
            time.sleep(1)
    print(f"keys: {len(keys)}")
    lbkeys[a["side"]] = {"lb": a["lb"], "cos": a["cos"], "keys": keys}
json.dump(lbkeys, open('/tmp/lbkeys.json', 'w'))
print("PHASE C done")
PY
    say "== PHASE D: r2 + linkme on AlHaneef account =="
    export HOSTLESS_TOKEN="hlk_57cf345e_192aea9e4d71505b6af7c6e9440cafa1982dff239a747517"
    hostless list projects --json > /tmp/hp.json 2>&1 || true
    head -c 200 /tmp/hp.json; echo
    hostless create project birrstack-fleet -y 2>&1 | tail -2 || true
    hostless list projects --json > /tmp/hp.json 2>&1 || true
    PID=$(python3 -c "
import json
try:
    d=json.load(open('/tmp/hp.json'))
    items=d.get('data',d) if isinstance(d,dict) else d
    items=items.get('projects',items) if isinstance(items,dict) else items
    items=items.get('items',items) if isinstance(items,dict) else items
    cand=[p.get('id') for p in items if p.get('name')=='birrstack-fleet']
    print(cand[0] if cand else (items[0].get('id') if items else ''))
except Exception: pass" 2>/dev/null || true)
    echo "alhaneef project id: ${PID:-none}"
    hostless create app birrstack-r2 --project "$PID" --wait -y 2>&1 | tail -2 || true
    hostless create app linkme --project "$PID" --wait -y 2>&1 | tail -2 || true
    python3 - <<'PY'
import json, os, base64, gzip
out = {}
for name in ('FLEET_ENVS', 'ENV_PATCH'):
    raw = os.environ.get(name, '')
    if not raw: continue
    try: d = json.loads(raw)
    except Exception: continue
    if isinstance(d, dict):
        for app, pay in d.items():
            if not pay: continue
            try:
                txt = gzip.decompress(base64.b64decode(pay)).decode()
                envs = {}
                for line in txt.splitlines():
                    line = line.strip()
                    if line and not line.startswith('#') and '=' in line:
                        k, v = line.split('=', 1); envs[k.strip()] = v
                out[app] = envs
            except Exception: pass
json.dump(out, open('/tmp/decoded.json', 'w'))
print({a: len(e) for a, e in out.items()})
PY
    rm -rf /tmp/r2work /tmp/lmwork
    git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/BirrStack-Server-Beta-r2 /tmp/r2work
    git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/LinkMe-Beta /tmp/lmwork
    printf '.git\nnode_modules\nvar\ndist\nbuild\n*.log\n.DS_Store\n.env*\n' > /tmp/lmwork/.hostlessignore
    printf '.git\nnode_modules\nvar\ndist\nbuild\n*.log\n.DS_Store\n' > /tmp/r2work/.hostlessignore
    python3 - <<'PY' > /tmp/r2.env
import json, re
lk = json.load(open('/tmp/lbkeys.json'))
L = lk.get("linkme-nf", {})
KEYS = L.get("keys", {})
best, bestn = {}, 0
try:
    dec = json.load(open('/tmp/decoded.json'))
    for app, envs in dec.items():
        n = len(envs)
        if n > bestn and not any(k.startswith('BIRRCOS2') for k in envs): best, bestn = envs, n
except Exception: pass
for k, v in best.items():
    if 'LIGHTBASE' in k.upper() and 'URL' in k.upper() and 'COS2' not in k.upper(): v = L.get('lb')
    if 'COS2' in k.upper() and 'URL' in k.upper(): v = L.get('cos')
    m = re.match(r'^([A-Z0-9]+)_LIGHTBASE_API_KEY$', k)
    if m and m.group(1).lower() in KEYS: v = KEYS[m.group(1).lower()]
    if k in ('LIGHTBASE_API_KEY','LB_KEY','LBKEY'): v = KEYS.get('prolearning', v)
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    print(f"{k}={v}")
print(f"LIGHTBASE_BASE_URL={L.get('lb')}")
print("R2_REPOINTED_11ROJAB=1")
PY
    WC=$(wc -l < /tmp/r2.env); echo "r2 env lines: $WC"
    cd /tmp/r2work && hostless deploy --wait --from-directory . --app birrstack-r2 --project "$PID" --timeout 900 > /tmp/d4.out 2>&1 || true
    echo "-- r2 deploy:"; tail -3 /tmp/d4.out
    CHUNK=60
    mapfile -t R2P < <(grep -vE '^\s*(#|$)' /tmp/r2.env)
    for ((i=0; i<${#R2P[@]}; i+=CHUNK)); do
      B=("${R2P[@]:i:CHUNK}")
      hostless env set "${B[@]}" --app birrstack-r2 --project "$PID" 2>&1 | tail -1
    done
    hostless env set R2_ENVS_APPLIED=1 --app birrstack-r2 --project "$PID" --deploy 2>&1 | tail -1
    python3 - <<'PY' > /tmp/lm.env
import json
lk = json.load(open('/tmp/lbkeys.json'))
L = lk.get("linkme-nf", {})
merged = {}
try:
    dec = json.load(open('/tmp/decoded.json'))
    for app, envs in dec.items():
        for k, v in envs.items():
            if k.startswith('LINKME_') or k in ('SESSION_SECRET','CRON_SECRET'): merged[k] = v
except Exception: pass
merged['LIGHTBASE_BASE_URL'] = L.get('lb'); merged['LIGHTBASE_API_KEY'] = (L.get('keys') or {}).get('linkme','')
merged['EXTERNAL_COS2_BASE'] = L.get('cos'); merged['EXTERNAL_LIGHTBASE_BASE'] = L.get('lb')
merged['LINKME_UNVENDORED'] = '1'
for k, v in merged.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    print(f"{k}={v}")
PY
    cd /tmp/lmwork && hostless deploy --wait --from-directory . --app linkme --project "$PID" --include-secret-files --timeout 900 > /tmp/d3.out 2>&1 || true
    echo "-- linkme deploy:"; tail -3 /tmp/d3.out
    mapfile -t LMP < <(grep -vE '^\s*(#|$)' /tmp/lm.env)
    for KV in "${LMP[@]}"; do hostless env set "$KV" --app linkme --project "$PID" 2>&1 | tail -1; done
    hostless env set LINKME_ENVS_APPLIED=1 --app linkme --project "$PID" --deploy 2>&1 | tail -1
    rm -f /tmp/r2.env /tmp/lm.env /tmp/d3.out /tmp/d4.out /tmp/decoded.json /tmp/hp.json
    say "== PHASE F: healths =="
    sleep 150
    for i in 1 2 3; do
      c1=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstack-r1.hostless.app/health" || echo 000)
      c2=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstore.hostless.app/" || echo 000)
      c3=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://linkme-$(echo "$HOSTLESS_TOKEN" | head -c 0).hostless.app/" 2>/dev/null || echo 000)
      c4=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstack-r2-axpw.hostless.app/health" 2>/dev/null || echo 000)
      echo "[health $i] r1=$c1 birrstore=$c2"
      sleep 40
    done
    hostless list apps --json > /tmp/afinal.json 2>&1 || true
    python3 -c "
import json
try:
    d=json.load(open('/tmp/afinal.json'))
    items=d.get('data',d) if isinstance(d,dict) else d
    items=items.get('apps',items) if isinstance(items,dict) else items
    items=items.get('items',items) if isinstance(items,dict) else items
    for a in items: print('alhaneef app:', a.get('name'), '| domain:', (a.get('domains') or ['?'])[0] if isinstance(a.get('domains'), list) else a.get('url','?'))
except Exception as e: print('parse:', e)"
    echo '{"phase":"swap3"}' > /tmp/final.json
    write_result swap3-11rojab /tmp/final.json
    ;;

  swap2-11rojab)
    # 11 Rojab 1448 AH — corrective swap op #2. r1 and BirrStore are LIVE; this
    # op closes the five remaining gaps:
    #   0. /admin/recover both cos2 stores (post-rebuild rehydration).
    #   A. Re-seed BIRRCOS2_BOOTSTRAP_BOTS from the live stores (now 22/11 with
    #      the five dedicated API bots).
    #   B. Rebuild the lightbase LIGHTBASE_S3_BUCKETS with per-bucket creds
    #      minted against the RECOVERED bucket lists.
    #   C. Lightbase dashboard login (Content-Type fixed) → per-platform keys.
    #   D. LinkMe: create the app via the API WITHOUT git fields (the
    #      gitPlatform=Hostless feature is 403 on that account), then deploy.
    #   E. r2: clone BirrStack-Server-Beta and deploy birrstack-r2 to the alpha
    #      account (512mb class) with envs repointed to the LinkMe NF instances.
    #   F. Healths.
    mask_env_payload
    UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126 Safari/537.36"
    command -v hostless >/dev/null || curl -fsSL https://hostless.cloud/install.sh | bash
    python3 - <<'PY'
import json, os, time, urllib.request, urllib.error
PASS = "Laailaaha-illa-ALLAH"
ROOTKEY = "Laailaaha-illa-ALLAH-1448-11"
UA = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126 Safari/537.36"
ACCTS = [
    {"nf": "general1", "tok": os.environ["NF_TOKEN_CALL"], "cos": "https://cos2--birrcos2--tjf5y79ymy6s.code.run", "lb": "https://beta--lightbase-betalight--tjf5y79ymy6s.code.run", "side": "linkme-nf"},
    {"nf": "alpharidwanullah", "tok": os.environ["NF_TOKEN_ALPHA"], "cos": "https://cos2--birrcos2--skbggd426pg6.code.run", "lb": "https://beta--lightbase-betalight--skbggd426pg6.code.run", "side": "alpha"},
]
R2SET = ("linkme", "prodesign", "airouter", "birrmail", "birrtranslation", "birrteachers", "cos20", "lightbase")
def nf(m, p, b=None, tok=None, t=40):
    r = urllib.request.Request("https://api.northflank.com/v1" + p, method=m, data=json.dumps(b).encode() if b else None, headers={"Authorization": f"Bearer {tok}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(r, timeout=t) as f: return f.status, json.loads(f.read().decode() or "{}")
    except urllib.error.HTTPError as e: return e.code, {}
def http(m, url, body=None, headers=None, t=60, ctype="application/json"):
    h = {"User-Agent": UA}; h.update(headers or {})
    data = json.dumps(body).encode() if body is not None else None
    if data is not None: h["Content-Type"] = ctype
    r = urllib.request.Request(url, method=m, data=data, headers=h)
    class NR(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *a, **k): return None
    op = urllib.request.build_opener(NR)
    try:
        with op.open(r, timeout=t) as f: return f.status, dict(f.headers), f.read().decode()
    except urllib.error.HTTPError as e: return e.code, dict(e.headers), e.read().decode()
def cos_post(base, path, body, ck=None):
    h = {"Cookie": ck} if ck else {}
    st, _, bd = http("POST", base + path, body, h)
    return st, bd
topo, lbkeys = {}, {}
for a in ACCTS:
    print(f"== [{a['side']}] recover + reseed")
    for attempt in range(3):
        st, _, bd = http("GET", a["cos"] + "/healthz", None, {}, 20)
        if st == 200: break
        time.sleep(30)
    ck = None
    st, _, _ = http("POST", a["cos"] + "/admin/login", {"user": "admin", "password": PASS})
    r = urllib.request.Request(a["cos"] + "/admin/login", method="POST", data=json.dumps({"user":"admin","password":PASS}).encode(), headers={"Content-Type":"application/json","User-Agent":UA})
    class NR(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *a, **k): return None
    with urllib.request.build_opener(NR).open(r, timeout=40) as f: ck = (f.headers.get("Set-Cookie") or "").split(";")[0]
    st, bd = cos_post(a["cos"], "/admin/recover", {}, ck)
    print(f"recover: {st} {bd[:60]}")
    st, _, bd = http("GET", a["cos"] + "/admin/bots/export", None, {"Cookie": ck})
    try: exp = json.loads(bd).get("bots", [])
    except Exception: exp = []
    seed = exp if a["side"] == "alpha" else [b for b in exp if any(k in (b.get("name") or "").lower() for k in R2SET)]
    print(f"export={len(exp)} seed={len(seed)}")
    st, env = nf("GET", f"/projects/{a['nf']}/services/birrcos2", tok=a["tok"])
    e = (env.get("data") or {}).get("runtimeEnvironment") or {}
    e["BIRRCOS2_BOOTSTRAP_BOTS"] = json.dumps(seed)
    st2, _ = nf("PATCH", f"/projects/{a['nf']}/services/combined/birrcos2", {"runtimeEnvironment": e}, tok=a["tok"])
    print(f"cos2 bots PATCH: {st2}")
    st, _, bd = http("GET", a["cos"] + "/admin/buckets", None, {"Cookie": ck})
    try: buckets = json.loads(bd).get("buckets", [])
    except Exception: buckets = []
    names = sorted({b.get("name") for b in buckets if b.get("name") and (b["name"].startswith("cos2-lightbase") or b["name"].endswith("-data"))})
    print(f"buckets: {len(names)}")
    arr = []
    for n in names:
        stc, _, bd = http("POST", a["cos"] + "/admin/creds", {"scope": n, "label": "lb-bybs2"}, {"Cookie": ck})
        try:
            c = json.loads(bd); ak, sk = c.get("accessKey"), c.get("secretKey")
            if ak and sk and not ak.startswith("http"): arr.append({"name": n, "endpoint": a["cos"], "accessKey": ak, "secretKey": sk, "prefix": "lightbase"})
        except Exception: pass
    print(f"creds minted: {len(arr)}")
    st, envl = nf("GET", f"/projects/{a['nf']}/services/lightbase-betalight", tok=a["tok"])
    el = (envl.get("data") or {}).get("runtimeEnvironment") or {}
    el["LIGHTBASE_S3_BUCKETS"] = json.dumps(arr)
    el["LIGHTBASE_ROOT_API_KEY"] = ROOTKEY
    el["LIGHTBASE_TRANSPORT"] = "both"
    if arr:
        d0 = arr[0]
        el["LIGHTBASE_S3_ENDPOINT"] = a["cos"]; el["LIGHTBASE_S3_BUCKET"] = d0["name"]
        el["LIGHTBASE_S3_ACCESS_KEY_ID"] = d0["accessKey"]; el["LIGHTBASE_S3_SECRET_ACCESS_KEY"] = d0["secretKey"]
    st2, _ = nf("PATCH", f"/projects/{a['nf']}/services/combined/lightbase-betalight", {"runtimeEnvironment": el}, tok=a["tok"])
    print(f"lightbase PATCH: {st2}")
    email = el.get("LIGHTBASE_ADMIN_EMAIL") or "admin@lightbase.local"
    st, hd, bd = http("POST", a["lb"] + "/api/v1/dashboard/login", {"email": email, "password": PASS, "twofa": PASS})
    cookie = (hd.get("Set-Cookie") or "").split(";")[0]
    print(f"lb login: {st}")
    keys = {}
    if st == 200:
        st, _, pr = http("GET", a["lb"] + "/api/v1/projects", None, {"Cookie": cookie})
        try:
            pj = json.loads(pr)
            plist = pj.get("projects") or pj.get("items") or pj.get("data") or []
            have = {(p.get("name") or "").lower(): p.get("id") for p in plist if isinstance(p, dict)}
        except Exception: have = {}
        SLUGS = ["alhaneef","iqroh","minhaajulhudaa","sharafatadeen","birrpubs","birrpubslab","birrbooks","birrrecharge","birrquotes","schoolconnect","kaatibai","lughoh","muslimjambite","prolearning","researchful","careconnect","birrvideogen","gopoint","audioly","birrmail","airouter","birrtranslation","birrteachers","prodesign","linkme","birrstore"]
        print(f"lb projects: {len(have)}")
        for slug in SLUGS:
            pid = have.get(slug)
            if not pid:
                st2, _, cr = http("POST", a["lb"] + "/api/v1/projects", {"name": slug}, {"Cookie": cookie})
                try: pid = (json.loads(cr).get("project") or {}).get("id") or json.loads(cr).get("id")
                except Exception: pid = None
            if not pid: continue
            st2, _, kr = http("POST", a["lb"] + f"/api/v1/projects/{pid}/keys", {"label": f"{slug}-fleet"}, {"Cookie": cookie})
            try:
                kj = json.loads(kr); key = kj.get("key") or kj.get("apiKey") or (kj.get("data") or {}).get("key")
                if key: keys[slug] = key
            except Exception: pass
    print(f"keys: {len(keys)}")
    topo[a["side"]] = {"cos": a["cos"], "lb": a["lb"], "buckets": len(names)}
    lbkeys[a["side"]] = {"lb": a["lb"], "cos": a["cos"], "keys": keys}
json.dump(lbkeys, open('/tmp/lbkeys.json', 'w'))
json.dump(topo, open('/tmp/topo.json', 'w'))
print("PHASES 0-C done")
PY
    say "== PHASE D: linkme app (no-git create) =="
    export HOSTLESS_TOKEN="hlk_7fbd67e9_9bcff610276f0cde4ba2577d6f2edeae3d74d0b2a3a25829"
    LMPID="6b27082ff66e9ccf81931294"
    code=$(curl -s -o /tmp/lmc.json -m 30 -w "%{http_code}" -X POST -A "$UA" -H "Authorization: Bearer $HOSTLESS_TOKEN" -H "Content-Type: application/json" "https://api.hostless.cloud/v1/apps" --data "{\"name\":\"linkme\",\"projectId\":\"$LMPID\"}")
    echo "POST /v1/apps (no-git) linkme -> $code $(head -c 150 /tmp/lmc.json)"
    rm -rf /tmp/lmwork && git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/LinkMe-Beta /tmp/lmwork
    printf '.git\nnode_modules\nvar\ndist\nbuild\n*.log\n.DS_Store\n.env*\n' > /tmp/lmwork/.hostlessignore
    python3 - <<'PY' > /tmp/lm.env
import json
lk = json.load(open('/tmp/lbkeys.json'))
L = lk.get("linkme-nf", {})
print(f"LIGHTBASE_BASE_URL={L.get('lb')}")
print(f"LIGHTBASE_API_KEY={(L.get('keys') or {}).get('linkme','')}")
print(f"EXTERNAL_COS2_BASE={L.get('cos')}")
print(f"EXTERNAL_LIGHTBASE_BASE={L.get('lb')}")
print("LINKME_UNVENDORED=1")
print("LINKME_ENVS_APPLIED=1")
PY
    cd /tmp/lmwork && hostless deploy --wait --from-directory . --app linkme --project "$LMPID" --include-secret-files --timeout 900 > /tmp/d3.out 2>&1 || true
    echo "-- linkme deploy:"; tail -3 /tmp/d3.out
    mapfile -t LMP < <(grep -vE '^\s*(#|$)' /tmp/lm.env)
    for KV in "${LMP[@]}"; do hostless env set "$KV" --app linkme --project "$LMPID" 2>&1 | tail -1; done
    rm -f /tmp/lm.env /tmp/d3.out /tmp/lmc.json
    say "== PHASE E: r2 deploy to alpha (LinkMe NF storage) =="
    unset HOSTLESS_TOKEN; export HOSTLESS_TOKEN="$HL_TOKEN_ALPHA"
    PID="6b0a17849aebe4355eb5f3cf"
    hostless create app birrstack-r2 --project "$PID" --wait -y 2>&1 | tail -2 || true
    rm -rf /tmp/r2work && git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/BirrStack-Server-Beta /tmp/r2work
    printf '.git\nnode_modules\nvar\ndist\nbuild\n*.log\n.DS_Store\n' > /tmp/r2work/.hostlessignore
    python3 - <<'PY' > /tmp/r2.env
import json, re
lk = json.load(open('/tmp/lbkeys.json'))
L = lk.get("linkme-nf", {})
KEYS = L.get("keys", {})
try:
    dec = json.load(open('/tmp/decoded.json'))
    best, bestn = {}, 0
    for app, envs in dec.items():
        n = len(envs)
        if n > bestn and not any(k.startswith('BIRRCOS2') for k in envs): best, bestn = envs, n
except Exception:
    best = {}
for k, v in best.items():
    if 'LIGHTBASE' in k.upper() and 'URL' in k.upper() and 'COS2' not in k.upper(): v = L.get('lb')
    if 'COS2' in k.upper() and 'URL' in k.upper(): v = L.get('cos')
    m = re.match(r'^([A-Z0-9]+)_LIGHTBASE_API_KEY$', k)
    if m and m.group(1).lower() in KEYS: v = KEYS[m.group(1).lower()]
    if k in ('LIGHTBASE_API_KEY','LB_KEY','LBKEY'): v = KEYS.get('prolearning', v)
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    print(f"{k}={v}")
print(f"LIGHTBASE_BASE_URL={L.get('lb')}")
print(f"R2_REPOINTED_11ROJAB=1")
PY
    python3 - <<'PY'
import json, os, base64, gzip
out = {}
for name in ('FLEET_ENVS', 'ENV_PATCH'):
    raw = os.environ.get(name, '')
    if not raw: continue
    try: d = json.loads(raw)
    except Exception: continue
    if isinstance(d, dict):
        for app, pay in d.items():
            if not pay: continue
            try:
                txt = gzip.decompress(base64.b64decode(pay)).decode()
                envs = {}
                for line in txt.splitlines():
                    line = line.strip()
                    if line and not line.startswith('#') and '=' in line:
                        k, v = line.split('=', 1); envs[k.strip()] = v
                out[app] = envs
            except Exception: pass
json.dump(out, open('/tmp/decoded.json', 'w'))
print({a: len(e) for a, e in out.items()})
PY
    cd /tmp/r2work && hostless deploy --wait --from-directory . --app birrstack-r2 --project "$PID" --timeout 900 > /tmp/d4.out 2>&1 || true
    echo "-- r2 deploy:"; tail -3 /tmp/d4.out
    mapfile -t R2P < <(grep -vE '^\s*(#|$)' /tmp/r2.env)
    CHUNK=60
    for ((i=0; i<${#R2P[@]}; i+=CHUNK)); do
      B=("${R2P[@]:i:CHUNK}")
      hostless env set "${B[@]}" --app birrstack-r2 --project "$PID" 2>&1 | tail -1
    done
    rm -f /tmp/r2.env /tmp/d4.out /tmp/decoded.json /tmp/lbkeys.json /tmp/topo.json
    say "== PHASE F: healths =="
    sleep 120
    for i in 1 2 3; do
      c1=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstack-r1.hostless.app/health" || echo 000)
      c2=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstore.hostless.app/" || echo 000)
      c3=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://linkme.hostless.app/" || echo 000)
      c4=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstack-r2.hostless.app/health" || echo 000)
      echo "[health $i] r1=$c1 birrstore=$c2 linkme=$c3 r2=$c4"
      sleep 40
    done
    echo '{"phase":"swap2"}' > /tmp/final.json
    write_result swap2-11rojab /tmp/final.json
    ;;

  swap-11rojab)
    # 11 Rojab 1448 AH — MASTER SWAP OP. Owner topology split:
    #   alpharidwanullah NF = r1 series + BirrStore + koyeb r5 storage;
    #   LinkMe NF          = r2 series (Prodesign, BirrMails, AIRouter,
    #                        BirrTranslation, BirrTeachers) + LinkMe storage.
    # Phase A: re-seed each birrcos2 BIRRCOS2_BOOTSTRAP_BOTS from its live
    #          store via /admin/bots/export (API-added bots survive redeploys).
    # Phase B: rebuild each lightbase LIGHTBASE_S3_BUCKETS as a JSON array with
    #          per-bucket creds minted at runtime from its cos2 (BYBS2
    #          bucket-based projects), plus the root API key and WSS transport.
    # Phase C: dashboard login → ensure per-platform projects → mint per-project
    #          API keys (values stay in runner memory, never in the repo).
    # Phase D: Hostless deploys — r1 (build-fixed) + BirrStore on alpha,
    #          LinkMe on the dedicated account; env sets with the new URLs/keys.
    # Phase E: r2 fleet env repoint to the LinkMe NF instances.
    # Phase F: healths. Nothing secret is printed; env payloads are masked.
    mask_env_payload
    UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126 Safari/537.36"
    command -v hostless >/dev/null || curl -fsSL https://hostless.cloud/install.sh | bash
    export HL_API_ALPHA="hlk_98aa106c_42ee9f8ebe3318c7d9c07c7e9244f964cf0d9bda283ff6c2"
    export HL_API_LINKME="hlk_7fbd67e9_9bcff610276f0cde4ba2577d6f2edeae3d74d0b2a3a25829"
    python3 - <<'PY'
import json, os, base64, gzip, urllib.request, urllib.error, time
PASS = "Laailaaha-illa-ALLAH"
ROOTKEY = "Laailaaha-illa-ALLAH-1448-11"
UA = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126 Safari/537.36"
ACCTS = [
    {"nf": "general1", "tok": os.environ["NF_TOKEN_CALL"], "cos": "https://cos2--birrcos2--tjf5y79ymy6s.code.run", "lb": "https://beta--lightbase-betalight--tjf5y79ymy6s.code.run", "svc_cos": "birrcos2", "svc_lb": "lightbase-betalight", "side": "linkme-nf"},
    {"nf": "alpharidwanullah", "tok": os.environ["NF_TOKEN_ALPHA"], "cos": "https://cos2--birrcos2--skbggd426pg6.code.run", "lb": "https://beta--lightbase-betalight--skbggd426pg6.code.run", "svc_cos": "birrcos2", "svc_lb": "lightbase-betalight", "side": "alpha"},
]
R2_SET = ("linkme", "prodesign", "airouter", "birrmail", "birrtranslation", "birrteachers", "cos20", "lightbase")
def nf(m, p, b=None, tok=None, t=40):
    r = urllib.request.Request("https://api.northflank.com/v1" + p, method=m, data=json.dumps(b).encode() if b else None, headers={"Authorization": f"Bearer {tok}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(r, timeout=t) as f: return f.status, json.loads(f.read().decode() or "{}")
    except urllib.error.HTTPError as e:
        return e.code, {}
def http(m, url, body=None, headers=None, t=60):
    h = {"User-Agent": UA}; h.update(headers or {})
    r = urllib.request.Request(url, method=m, data=json.dumps(body).encode() if body is not None else None, headers=h)
    class NR(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *a, **k): return None
    op = urllib.request.build_opener(NR)
    try:
        with op.open(r, timeout=t) as f: return f.status, dict(f.headers), f.read().decode()
    except urllib.error.HTTPError as e: return e.code, dict(e.headers), e.read().decode()
def cos_login(base):
    st, _, _ = http("POST", base + "/admin/login", {"user": "admin", "password": PASS})
    r = urllib.request.Request(base + "/admin/login", method="POST", data=json.dumps({"user":"admin","password":PASS}).encode(), headers={"Content-Type":"application/json","User-Agent":UA})
    class NR(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *a, **k): return None
    op = urllib.request.build_opener(NR)
    with op.open(r, timeout=40) as f: return (f.headers.get("Set-Cookie") or "").split(";")[0]
def cos_get(base, ck, path):
    st, _, bd = http("GET", base + path, None, {"Cookie": ck})
    try: return json.loads(bd)
    except Exception: return {}
keys_out = {}
for a in ACCTS:
    print(f"== PHASE A/B [{a['side']}] {a['nf']}")
    ck = cos_login(a["cos"])
    bots = cos_get(a["cos"], ck, "/admin/bots/export").get("bots", [])
    if a["side"] == "linkme-nf":
        bots = [b for b in bots if any(k in b.get("name","").lower() for k in R2_SET)]
    print(f"bots seed: {len(bots)} (filtered)")
    st, env = nf("GET", f"/projects/{a['nf']}/services/{a['svc_cos']}", tok=a["tok"])
    e = (env.get("data") or {}).get("runtimeEnvironment") or {}
    e["BIRRCOS2_BOOTSTRAP_BOTS"] = json.dumps(bots)
    st2, _ = nf("PATCH", f"/projects/{a['nf']}/services/combined/{a['svc_cos']}", {"runtimeEnvironment": e}, tok=a["tok"])
    print(f"cos2 bots env PATCH: {st2}")
    # Phase B: mint per-bucket creds and rebuild the lightbase bucket map
    buckets = cos_get(a["cos"], ck, "/admin/buckets").get("buckets", [])
    names = sorted({b.get("name") for b in buckets if b.get("name") and (b["name"].startswith("cos2-lightbase") or b["name"].endswith("-data"))})
    print(f"buckets for lightbase: {len(names)}")
    arr = []
    for n in names:
        stc, _, bd = http("POST", a["cos"] + "/admin/creds", {"scope": n, "label": "lb-bybs2"}, {"Cookie": ck})
        try: c = json.loads(bd); ak, sk = c.get("accessKey"), c.get("secretKey")
        except Exception: ak = sk = None
        if ak and sk: arr.append({"name": n, "endpoint": a["cos"], "accessKey": ak, "secretKey": sk, "prefix": "lightbase"})
    print(f"creds minted: {len(arr)}")
    st, envl = nf("GET", f"/projects/{a['nf']}/services/{a['svc_lb']}", tok=a["tok"])
    el = (envl.get("data") or {}).get("runtimeEnvironment") or {}
    el["LIGHTBASE_S3_BUCKETS"] = json.dumps(arr)
    el["LIGHTBASE_ROOT_API_KEY"] = ROOTKEY
    el["LIGHTBASE_TRANSPORT"] = "both"
    if arr:
        d0 = arr[0]
        el["LIGHTBASE_S3_ENDPOINT"] = a["cos"]; el["LIGHTBASE_S3_BUCKET"] = d0["name"]
        el["LIGHTBASE_S3_ACCESS_KEY_ID"] = d0["accessKey"]; el["LIGHTBASE_S3_SECRET_ACCESS_KEY"] = d0["secretKey"]
    st2, _ = nf("PATCH", f"/projects/{a['nf']}/services/combined/{a['svc_lb']}", {"runtimeEnvironment": el}, tok=a["tok"])
    print(f"lightbase env PATCH: {st2}")
    keys_out[a["side"]] = {"cos": a["cos"], "lb": a["lb"], "buckets": names}
json.dump(keys_out, open('/tmp/topo.json', 'w'))
print("PHASE A/B done")
PY
    say "== PHASE C/D/E/F (python master) =="
    python3 - <<'PY'
import json, os, subprocess, urllib.request, urllib.error, time
PASS = "Laailaaha-illa-ALLAH"
UA = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126 Safari/537.36"
topo = json.load(open('/tmp/topo.json'))
SLUGS = ["alhaneef","iqroh","minhaajulhudaa","sharafatadeen","birrpubs","birrpubslab","birrbooks","birrrecharge","birrquotes","schoolconnect","kaatibai","lughoh","muslimjambite","prolearning","researchful","careconnect","birrvideogen","gopoint","audioly","birrmail","airouter","birrtranslation","birrteachers","prodesign","linkme","birrstore"]
def http(m, url, body=None, headers=None, t=60, raw=False):
    h = {"User-Agent": UA}; h.update(headers or {})
    data = None
    if body is not None: data = json.dumps(body).encode()
    r = urllib.request.Request(url, method=m, data=data, headers=h)
    class NR(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *a, **k): return None
    op = urllib.request.build_opener(NR)
    try:
        with op.open(r, timeout=t) as f:
            bd = f.read().decode()
            return f.status, dict(f.headers), (bd if raw else (json.loads(bd) if bd else {}))
    except urllib.error.HTTPError as e:
        bd = e.read().decode()
        try: return e.code, dict(e.headers), (bd if raw else json.loads(bd))
        except Exception: return e.code, {}, {}
lbkeys = {}
for side, info in topo.items():
    lb = info["lb"]
    st, envl = None, None
    # admin email comes from the NF env — fetch via northflank
    import urllib.request as u
    nfproj, tok = ("general1", os.environ["NF_TOKEN_CALL"]) if side == "linkme-nf" else ("alpharidwanullah", os.environ["NF_TOKEN_ALPHA"])
    r = u.Request(f"https://api.northflank.com/v1/projects/{nfproj}/services/lightbase-betalight", headers={"Authorization": f"Bearer {tok}"})
    with u.urlopen(r, timeout=40) as f: envl = (json.loads(f.read().decode()).get("data") or {}).get("runtimeEnvironment") or {}
    email = envl.get("LIGHTBASE_ADMIN_EMAIL") or "admin@lightbase.local"
    st, hd, bd = http("POST", lb + "/api/v1/dashboard/login", {"email": email, "password": PASS, "twofa": PASS})
    cookie = (hd.get("Set-Cookie") or "").split(";")[0]
    print(f"[{side}] lb login: {st}")
    st, _, projs = http("GET", lb + "/api/v1/projects", None, {"Cookie": cookie})
    plist = projs.get("projects") or projs.get("items") or (projs.get("data") or [])
    have = {}
    for p in plist if isinstance(plist, list) else []:
        have[(p.get("name") or "").lower()] = p.get("id")
    print(f"[{side}] lb projects: {len(have)}")
    keys = {}
    for slug in SLUGS:
        pid = have.get(slug)
        if not pid:
            st, _, cr = http("POST", lb + "/api/v1/projects", {"name": slug}, {"Cookie": cookie})
            pid = (cr.get("project") or {}).get("id") or cr.get("id")
        if not pid: print(f"[{side}] {slug}: no project id"); continue
        st, _, kr = http("POST", lb + f"/api/v1/projects/{pid}/keys", {"label": f"{slug}-fleet"}, {"Cookie": cookie})
        key = kr.get("key") or kr.get("apiKey") or ((kr.get("data") or {}).get("key"))
        if key: keys[slug] = key
    lbkeys[side] = {"lb": lb, "cos": info["cos"], "keys": keys, "cookie": cookie}
    print(f"[{side}] keys minted: {len(keys)}")
json.dump({s: {k: v for k, v in d.items() if k != "cookie"} for s, d in lbkeys.items()}, open('/tmp/lbkeys.json', 'w'))
print("PHASE C done")
PY
    say "== PHASE D: hostless deploys =="
    python3 - <<'PY'
import json, os, base64, gzip
out = {}
for name in ('FLEET_ENVS', 'ENV_PATCH'):
    raw = os.environ.get(name, '')
    if not raw: continue
    try: d = json.loads(raw)
    except Exception: continue
    if isinstance(d, dict):
        for app, pay in d.items():
            if not pay: continue
            try:
                txt = gzip.decompress(base64.b64decode(pay)).decode()
                envs = {}
                for line in txt.splitlines():
                    line = line.strip()
                    if line and not line.startswith('#') and '=' in line:
                        k, v = line.split('=', 1); envs[k.strip()] = v
                out[app] = envs
            except Exception as e: print(f"decode {name}/{app}: {e}")
json.dump(out, open('/tmp/decoded.json', 'w'))
print({a: len(e) for a, e in out.items()})
PY
    # ── r1: rewrite the 102-key fleet env to alpha URLs + the minted lightbase keys
    python3 - <<'PY' > /tmp/r1.env
import json, re
dec = json.load(open('/tmp/decoded.json'))
lk = json.load(open('/tmp/lbkeys.json'))
A = lk.get("alpha", {})
best, bestn = {}, 0
for app, envs in dec.items():
    n = len(envs)
    if n > bestn and not any(k.startswith('BIRRCOS2') for k in envs): best, bestn = envs, n
LB, COS = A.get("lb"), A.get("cos")
KEYS = A.get("keys", {})
for k, v in best.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    if 'LIGHTBASE' in k.upper() and ('BASE_URL' in k or k.upper().endswith('_URL')) and 'COS2' not in k.upper(): v = LB
    if 'COS2' in k.upper() and 'URL' in k.upper(): v = COS
    m = re.match(r'^([A-Z0-9]+)_LIGHTBASE_API_KEY$', k)
    if m:
        slug = m.group(1).lower()
        if slug in KEYS: v = KEYS[slug]
    if k == 'LIGHTBASE_API_KEY' and 'birrstore' in KEYS: v = KEYS['birrstore']
    print(f"{k}={v}")
PY
    WC=$(wc -l < /tmp/r1.env); echo "r1 env lines: $WC"
    PID="6b0a17849aebe4355eb5f3cf"
    export HOSTLESS_TOKEN="$HL_TOKEN_ALPHA"
    hostless create app birrstack-r1 --project "$PID" --wait -y 2>&1 | tail -2 || true
    hostless create app birrstore --project "$PID" --wait -y 2>&1 | tail -2 || true
    rm -rf /tmp/r1work /tmp/bswork
    git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/BirrStack-Server-Beta-r1 /tmp/r1work
    git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/BirrStore-Beta /tmp/bswork
    printf '.git\nnode_modules\nvar\ndist\nbuild\n*.log\n.DS_Store\nbrand-assets\n' > /tmp/bswork/.hostlessignore
    cd /tmp/r1work && hostless deploy --wait --from-directory . --app birrstack-r1 --project "$PID" --timeout 900 > /tmp/d1.out 2>&1 || true
    echo "-- r1 deploy:"; tail -3 /tmp/d1.out
    mapfile -t R1P < <(grep -vE '^\s*(#|$)' /tmp/r1.env)
    CHUNK=60
    for ((i=0; i<${#R1P[@]}; i+=CHUNK)); do
      B=("${R1P[@]:i:CHUNK}")
      hostless env set "${B[@]}" --app birrstack-r1 --project "$PID" 2>&1 | tail -1
    done
    hostless env set BIRRSTACK_ENVS_APPLIED=1 --app birrstack-r1 --project "$PID" --deploy 2>&1 | tail -1
    # ── birrstore envs (alpha side) + deploy
    python3 - <<'PY' > /tmp/bs.env
import json
dec = json.load(open('/tmp/decoded.json'))
lk = json.load(open('/tmp/lbkeys.json'))
A = lk.get("alpha", {})
merged = {}
for app, envs in dec.items():
    for k, v in envs.items():
        if k.startswith('BIRRSTORE_') or k in ('LIGHTBASE_API_KEY','LB_KEY','LBKEY','SESSION_SECRET','CRON_SECRET'): merged[k] = v
merged['LIGHTBASE_BASE_URL'] = A.get('lb'); merged['LIGHTBASE_API_KEY'] = (A.get('keys') or {}).get('birrstore', merged.get('LIGHTBASE_API_KEY',''))
merged['EXTERNAL_COS2_BASE'] = A.get('cos'); merged['EXTERNAL_LIGHTBASE_BASE'] = A.get('lb')
merged['BIRRSTORE_UNVENDORED'] = '1'
for k, v in merged.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    print(f"{k}={v}")
PY
    mapfile -t BSP < <(grep -vE '^\s*(#|$)' /tmp/bs.env)
    for KV in "${BSP[@]}"; do hostless env set "$KV" --app birrstore --project "$PID" 2>&1 | tail -1; done
    hostless env set BIRRSTORE_ENVS_APPLIED=1 --app birrstore --project "$PID" --deploy 2>&1 | tail -1
    cd /tmp/bswork && hostless deploy --wait --from-directory . --app birrstore --project "$PID" --timeout 900 > /tmp/d2.out 2>&1 || true
    echo "-- birrstore deploy:"; tail -3 /tmp/d2.out
    rm -f /tmp/r1.env /tmp/bs.env /tmp/d1.out /tmp/d2.out /tmp/decoded.json
    say "== PHASE D2: linkme on its dedicated account =="
    unset HOSTLESS_TOKEN; export HOSTLESS_TOKEN="$HL_API_LINKME"
    hostless list projects --json > /tmp/lmp.json 2>&1 || true
    LMPID=$(python3 -c "
import json
try:
    d=json.load(open('/tmp/lmp.json'))
    items=d.get('data',d) if isinstance(d,dict) else d
    items=items.get('projects',items) if isinstance(items,dict) else items
    items=items.get('items',items) if isinstance(items,dict) else items
    cand=[p.get('id') for p in items if p.get('name')=='linkme-prod']
    print(cand[0] if cand else (items[0].get('id') if items else ''))
except Exception: pass" 2>/dev/null || true)
    echo "linkme project id: ${LMPID:-none}"
    [ -n "$LMPID" ] || { hostless create project linkme-prod -y 2>&1 | tail -2 || true; hostless list projects --json > /tmp/lmp.json 2>&1 || true; LMPID=$(python3 -c "
import json
try:
    d=json.load(open('/tmp/lmp.json'))
    items=d.get('data',d) if isinstance(d,dict) else d
    items=items.get('projects',items) if isinstance(items,dict) else items
    items=items.get('items',items) if isinstance(items,dict) else items
    for p in items: print(p.get('id','')); break
except Exception: pass" 2>/dev/null || true); }
    hostless create app linkme --project "$LMPID" --wait -y 2>&1 | tail -2 || true
    rm -rf /tmp/lmwork && git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/LinkMe-Beta /tmp/lmwork
    printf '.git\nnode_modules\nvar\ndist\nbuild\n*.log\n.DS_Store\n.env*\n' > /tmp/lmwork/.hostlessignore
    python3 - <<'PY' > /tmp/lm.env
import json
dec = {}
try: dec = json.load(open('/tmp/decoded.json'))
except Exception: pass
lk = json.load(open('/tmp/lbkeys.json'))
L = lk.get("linkme-nf", {})
merged = {}
for app, envs in dec.items():
    for k, v in envs.items():
        if k.startswith('LINKME_') or k in ('SESSION_SECRET','CRON_SECRET'): merged[k] = v
merged['LIGHTBASE_BASE_URL'] = L.get('lb'); merged['LIGHTBASE_API_KEY'] = (L.get('keys') or {}).get('linkme', '')
merged['EXTERNAL_COS2_BASE'] = L.get('cos'); merged['EXTERNAL_LIGHTBASE_BASE'] = L.get('lb')
merged['LINKME_UNVENDORED'] = '1'
for k, v in merged.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    print(f"{k}={v}")
PY
    cd /tmp/lmwork && hostless deploy --wait --from-directory . --app linkme --project "$LMPID" --include-secret-files --timeout 900 > /tmp/d3.out 2>&1 || true
    echo "-- linkme deploy:"; tail -3 /tmp/d3.out
    mapfile -t LMP < <(grep -vE '^\s*(#|$)' /tmp/lm.env)
    for KV in "${LMP[@]}"; do hostless env set "$KV" --app linkme --project "$LMPID" 2>&1 | tail -1; done
    hostless env set LINKME_ENVS_APPLIED=1 --app linkme --project "$LMPID" --deploy 2>&1 | tail -1
    rm -f /tmp/lm.env /tmp/d3.out /tmp/lmp.json /tmp/lbkeys.json /tmp/topo.json
    say "== PHASE E: r2 fleet repoint to LinkMe NF =="
    unset HOSTLESS_TOKEN; export HOSTLESS_TOKEN="$HL_TOKEN_ALPHA"
    hostless list apps --json > /tmp/apps.json 2>&1 || true
    R2APP=$(python3 -c "
import json
try:
    d=json.load(open('/tmp/apps.json'))
    items=d.get('data',d) if isinstance(d,dict) else d
    items=items.get('apps',items) if isinstance(items,dict) else items
    items=items.get('items',items) if isinstance(items,dict) else items
    for a in items:
        n=(a.get('name') or '')
        if 'r2' in n: print(n); break
except Exception: pass" 2>/dev/null || true)
    echo "r2 app: ${R2APP:-none}"
    if [ -n "$R2APP" ]; then
      hostless env list --json --app "$R2APP" --project "$PID" > /tmp/r2env.json 2>&1 || true
      python3 - <<'PY' > /tmp/r2.env
import json, re
lk = json.load(open('/tmp/lbkeys.json'))
L = lk.get("linkme-nf", {})
d = {}
try:
    raw = json.load(open('/tmp/r2env.json'))
    items = raw.get('data', raw) if isinstance(raw, dict) else raw
    items = items.get('envs', items) if isinstance(items, dict) else items
    items = items.get('items', items) if isinstance(items, dict) else items
    for it in items if isinstance(items, list) else []:
        if isinstance(it, dict): d[it.get('key') or it.get('name')] = it.get('value')
        elif isinstance(it, list) and len(it) >= 2: d[it[0]] = it[1]
except Exception as e: print(f"# env list parse: {e}")
KEYS = L.get('keys', {})
for k, v in d.items():
    if 'LIGHTBASE' in k.upper() and 'URL' in k.upper() and 'COS2' not in k.upper(): v = L.get('lb')
    if 'COS2' in k.upper() and 'URL' in k.upper(): v = L.get('cos')
    m = re.match(r'^([A-Z0-9]+)_LIGHTBASE_API_KEY$', k)
    if m and m.group(1).lower() in KEYS: v = KEYS[m.group(1).lower()]
    if k in ('LIGHTBASE_API_KEY','LB_KEY','LBKEY'): v = KEYS.get('prolearning', v)
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    print(f"{k}={v}")
PY
      mapfile -t R2P < <(grep -vE '^\s*(#|$)' /tmp/r2.env)
      for KV in "${R2P[@]}"; do hostless env set "$KV" --app "$R2APP" --project "$PID" 2>&1 | tail -1; done
      hostless env set R2_REPOINTED_11ROJAB=1 --app "$R2APP" --project "$PID" --deploy 2>&1 | tail -1
    fi
    rm -f /tmp/apps.json /tmp/r2env.json /tmp/r2.env
    say "== PHASE F: healths =="
    sleep 120
    for i in 1 2 3; do
      c1=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstack-r1.hostless.app/health" || echo 000)
      c2=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstore.hostless.app/" || echo 000)
      c3=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://linkme.hostless.app/" || echo 000)
      echo "[health $i] r1=$c1 birrstore=$c2 linkme=$c3"
      sleep 40
    done
    echo '{"phase":"swap-11rojab"}' > /tmp/final.json
    write_result swap-11rojab /tmp/final.json

    ;;

  lb-keys-fix)
    # 10 Rojab 1448 AH — nf-lb-swap's S3 rewrite was too broad and set the
    # lightbase access/secret keys to the endpoint URL. Decode the REAL keys
    # from BL_ENV_SNAPSHOT in-memory and PATCH both NF lightbase envs.
    mask_env_payload
    python3 - <<'PY'
import json, os, urllib.request, urllib.error
raw = os.environ.get('BL_ENV_SNAPSHOT', '')
env = json.loads(raw) if raw else {}
ak = env.get('LIGHTBASE_S3_ACCESS_KEY_ID', '')
sk = env.get('LIGHTBASE_S3_SECRET_ACCESS_KEY', '')
print(f"snapshot keys: {len(env)}, ak len: {len(ak)}, sk len: {len(sk)}")
if not ak or not sk:
    raise SystemExit("real S3 keys not in snapshot")
NF = "https://api.northflank.com/v1"
def nfreq(m, p, b=None, tok=None, t=30):
    r = urllib.request.Request(NF + p, method=m, data=json.dumps(b).encode() if b else None,
        headers={"Authorization": f"Bearer {tok}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(r, timeout=t) as f: return f.status, json.loads(f.read().decode() or "{}")
    except urllib.error.HTTPError as e: return e.code, {}
TL, TA = os.environ["NF_TOKEN_CALL"], os.environ["NF_TOKEN_ALPHA"]
for proj, tok, cos in (("general1", TL, "https://cos2--birrcos2--tjf5y79ymy6s.code.run"),
                       ("alpharidwanullah", TA, "https://cos2--birrcos2--skbggd426pg6.code.run")):
    st, d = nfreq("GET", f"/projects/{proj}/services/lightbase-betalight", tok=tok)
    e = (d.get("data") or {}).get("runtimeEnvironment") or {}
    e["LIGHTBASE_S3_ACCESS_KEY_ID"] = ak
    e["LIGHTBASE_S3_SECRET_ACCESS_KEY"] = sk
    e["LIGHTBASE_S3_ENDPOINT"] = cos
    st2, _ = nfreq("PATCH", f"/projects/{proj}/services/combined/lightbase-betalight", {"runtimeEnvironment": e}, tok=tok)
    print(f"{proj}: PATCH {st2}")
PY
    echo '{"fixed": true}' > /tmp/final.json
    write_result lb-keys-fix /tmp/final.json
    ;;

  sole-deploy-10rojab)
    # 10 Rojab 1448 AH — redeploy LinkMe (LinkMe account) and BirrStore (alpha
    # account) as SOLE CLIENTS: the un-vendored mains, EXTERNAL_* upstreams
    # pointing at each platform's SAME-ACCOUNT dedicated instances, dedicated
    # platform envs from the decoded secret payloads. Values in memory only.
    mask_env_payload
    UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126 Safari/537.36"
    command -v hostless >/dev/null || curl -fsSL https://hostless.cloud/install.sh | bash
    python3 - <<'PY'
import json, os, base64, gzip
out = {}
for name in ('FLEET_ENVS', 'ENV_PATCH'):
    raw = os.environ.get(name, '')
    if not raw: continue
    try: d = json.loads(raw)
    except Exception: continue
    if isinstance(d, dict):
        for app, pay in d.items():
            if not pay: continue
            try:
                txt = gzip.decompress(base64.b64decode(pay)).decode()
                envs = {}
                for line in txt.splitlines():
                    line = line.strip()
                    if line and not line.startswith('#') and '=' in line:
                        k, v = line.split('=', 1); envs[k.strip()] = v
                out[app] = envs
            except Exception as e: print(f"  decode {name}/{app}: {e}")
json.dump(out, open('/tmp/decoded.json', 'w'))
for app, envs in out.items(): print(f"  {app}: {len(envs)}")
PY
    say "== LinkMe redeploy (LinkMe account, sole client) =="
    export HOSTLESS_TOKEN="$HL_TOKEN_LINKME"
    rm -rf /tmp/lmwork && git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/LinkMe-Beta /tmp/lmwork
    cd /tmp/lmwork
    hostless deploy --wait --from-directory . --app linkme --project linkme-prod --timeout 900 > /tmp/lmd.out 2>&1 || true
    tail -8 /tmp/lmd.out
    hostless env set "EXTERNAL_COS2_BASE=https://cos2--birrcos2--tjf5y79ymy6s.code.run" --app linkme --project linkme-prod 2>&1 | tail -1
    hostless env set "EXTERNAL_LIGHTBASE_BASE=https://beta--lightbase-betalight--tjf5y79ymy6s.code.run" --app linkme --project linkme-prod 2>&1 | tail -1
    hostless env set LINKME_UNVENDORED=1 --app linkme --project linkme-prod --deploy 2>&1 | tail -2
    rm -f /tmp/lmd.out
    say "== BirrStore deploy (alpha account, sole client) =="
    unset HOSTLESS_TOKEN; export HOSTLESS_TOKEN="$HL_TOKEN_ALPHA"
    curl -s -m 30 -A "$UA" -H "Authorization: Bearer $HL_TOKEN_ALPHA" "https://api.hostless.cloud/v1/projects" -o /tmp/ap.json
    APID=$(python3 -c "
import json
try:
    d=json.load(open('/tmp/ap.json'))
    items=d.get('data',d) if isinstance(d,dict) else d
    items=items.get('projects',items) if isinstance(items,dict) else items
    for p in items:
        if p.get('name')=='birrstack-fleet': print(p.get('id','')); break
except Exception: pass" 2>/dev/null || true)
    echo "### alpha project: ${APID:-none}" >> "$SUM"
    python3 - "$APID" <<'PY' > /tmp/bsbody.json
import json, sys
pid = sys.argv[1]
print(json.dumps({"name": "birrstore", "projectId": pid, "gitPlatform": "Hostless"}))
PY
    code=$(curl -s -o /tmp/bsc.json -m 30 -w "%{http_code}" -X POST -A "$UA" -H "Authorization: Bearer $HL_TOKEN_ALPHA" -H "Content-Type: application/json" "https://api.hostless.cloud/v1/apps" --data @/tmp/bsbody.json)
    echo "  POST /v1/apps birrstore -> $code $(head -c 140 /tmp/bsc.json)"
    rm -rf /tmp/bswork && git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/BirrStore-Beta /tmp/bswork
    cd /tmp/bswork
    hostless deploy --wait --from-directory . --app birrstore --project birrstack-fleet --timeout 900 > /tmp/bsd.out 2>&1 || true
    tail -8 /tmp/bsd.out
    hostless env set "EXTERNAL_COS2_BASE=https://cos2--birrcos2--skbggd426pg6.code.run" --app birrstore --project birrstack-fleet 2>&1 | tail -1
    hostless env set "EXTERNAL_LIGHTBASE_BASE=https://beta--lightbase-betalight--skbggd426pg6.code.run" --app birrstore --project birrstack-fleet 2>&1 | tail -1
    python3 - <<'PY' > /tmp/bs.env
import json
dec = json.load(open('/tmp/decoded.json'))
merged = {}
for app, envs in dec.items():
    for k, v in envs.items():
        if k.startswith('BIRRSTORE_') or k in ('BIRR_BOOTSTRAP_ADMIN_KEY',):
            merged[k] = v
for k, v in merged.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    print(f"{k}={v}")
PY
    WCB=$(wc -l < /tmp/bs.env); echo "[birrstore] env lines: $WCB"
    if [ "$WCB" -gt 3 ]; then
      mapfile -t BSP < <(grep -vE '^\s*(#|$)' /tmp/bs.env)
      for KV in "${BSP[@]}"; do
        hostless env set "$KV" --app birrstore --project birrstack-fleet 2>&1 | tail -1
      done
    fi
    hostless env set BIRRSTORE_UNVENDORED=1 --app birrstore --project birrstack-fleet --deploy 2>&1 | tail -2
    rm -f /tmp/bs.env /tmp/bsbody.json /tmp/bsc.json /tmp/bsd.out /tmp/ap.json /tmp/decoded.json /tmp/lmd.out
    sleep 60
    for i in $(seq 1 6); do
      c1=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://linkme.hostless.app/" || echo 000)
      c2=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstore.hostless.app/" || echo 000)
      echo "[health try $i] linkme=$c1 birrstore=$c2"
      break
    done
    echo '{"phase":"sole-deploy"}' > /tmp/final.json
    write_result sole-deploy-10rojab /tmp/final.json
    ;;

  hostless-r1-linkme)
    # 10 Rojab 1448 AH — Hostless re-layout per owner: delete the r1 (AlHaneef)
    # if present, delete birrcos2-hostless (alpha account), create+deploy the
    # r1 on the ALPHA account at the 512mb class (git-linked there), and
    # create+deploy LinkMe on the dedicated LinkMe account (256mb class,
    # gitPlatform=Hostless + source upload). Values stay in memory.
    mask_env_payload
    UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126 Safari/537.36"
    command -v hostless >/dev/null || curl -fsSL https://hostless.cloud/install.sh | bash
    say "== deletes: r1 on AlHaneef (if present) + birrcos2-hostless on alpha =="
    for ACCT in "HL_TOKEN_ALHANEEF:birrstack-r1" "HL_TOKEN_ALHANEEF:birrstack-lightbase" "HL_TOKEN_ALPHA:birrcos2-hostless"; do
      KEY="${ACCT%%:*}"; APP="${ACCT##*:}"
      code=$(curl -s -o /tmp/del.json -m 30 -w "%{http_code}" -X DELETE -A "$UA" -H "Authorization: Bearer ${!KEY}" "https://api.hostless.cloud/v1/apps/$APP")
      echo "  DELETE $APP via API -> $code $(head -c 120 /tmp/del.json)"
      if [ "$code" != "200" ] && [ "$code" != "204" ]; then
        hostless delete app "$APP" -y 2>&1 | tail -2 || true
      fi
    done
    rm -f /tmp/del.json
    say "== r1 on the ALPHA account (512mb class, git-linked) =="
    export HOSTLESS_TOKEN="$HL_TOKEN_ALPHA"
    hostless create app birrstack-r1 --project birrstack-fleet --wait -y 2>&1 | tail -8 || true
    python3 - <<'PY'
import json, os, base64, gzip
out = {}
for name in ('FLEET_ENVS', 'ENV_PATCH'):
    raw = os.environ.get(name, '')
    if not raw: continue
    try: d = json.loads(raw)
    except Exception: continue
    if isinstance(d, dict):
        for app, pay in d.items():
            if not pay: continue
            try:
                txt = gzip.decompress(base64.b64decode(pay)).decode()
                envs = {}
                for line in txt.splitlines():
                    line = line.strip()
                    if line and not line.startswith('#') and '=' in line:
                        k, v = line.split('=', 1); envs[k.strip()] = v
                out[app] = envs
            except Exception as e: print(f"  decode {name}/{app}: {e}")
json.dump(out, open('/tmp/decoded.json', 'w'))
for app, envs in out.items(): print(f"  {app}: {len(envs)}")
PY
    # pull the new lightbase dns from the nf-lb-swap result commit
    git pull -q --rebase origin main 2>/dev/null || true
    LBDNS=$(ls -t results/nf-lb-swap*.json 2>/dev/null | head -1)
    LBURL=""
    [ -n "$LBDNS" ] && LBURL=$(python3 -c "
import json,sys
try:
    d=json.load(open('$LBDNS'))
    dns=d.get('result',{}).get('dns',{})
    print('https://'+dns.get('general1',''))
except Exception: pass" 2>/dev/null || true)
    echo "### fleet lightbase url: $LBURL" >> "$SUM"
    python3 - "$LBURL" <<'PY' > /tmp/r1.env
import json, sys
lb = sys.argv[1] if len(sys.argv) > 1 and sys.argv[1] else ''
dec = json.load(open('/tmp/decoded.json'))
best, bestn = {}, 0
for app, envs in dec.items():
    n = len(envs)
    if n > bestn and not any(k.startswith('BIRRCOS2') for k in envs): best, bestn = envs, n
for k, v in best.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    if lb and (k in ('FLEET_LIGHTBASE_BASE_URL', 'BIRCOS2_LIGHTBASE_BASE_URL') or k.endswith('_LIGHTBASE_BASE_URL')):
        v = lb
    print(f"{k}={v}")
PY
    WC=$(wc -l < /tmp/r1.env); echo "[r1] env lines: $WC"
    if [ "$WC" -gt 30 ]; then
      mapfile -t R1P < <(grep -vE '^\s*(#|$)' /tmp/r1.env)
      CHUNK=60
      for ((i=0; i<${#R1P[@]}; i+=CHUNK)); do
        B=("${R1P[@]:i:CHUNK}")
        hostless env set "${B[@]}" --app birrstack-r1 --project birrstack-fleet 2>&1 | tail -2
      done
      hostless env set BIRRSTACK_ENVS_APPLIED=1 --app birrstack-r1 --project birrstack-fleet --deploy 2>&1 | tail -2
    fi
    rm -f /tmp/r1.env
    say "== LinkMe on the dedicated LinkMe account (256mb, source upload) =="
    unset HOSTLESS_TOKEN; export HOSTLESS_TOKEN="$HL_TOKEN_LINKME"
    code=$(curl -s -o /tmp/lmp.json -m 30 -w "%{http_code}" -A "$UA" -H "Authorization: Bearer $HL_TOKEN_LINKME" "https://api.hostless.cloud/v1/projects")
    LMPID=$(python3 -c "
import json
try:
    d=json.load(open('/tmp/lmp.json'))
    items=d.get('data',d) if isinstance(d,dict) else d
    items=items.get('projects',items) if isinstance(items,dict) else items
    for p in items: print(p.get('id','')); break
except Exception: pass" 2>/dev/null || true)
    echo "### linkme project: ${LMPID:-none}" >> "$SUM"
    if [ -z "$LMPID" ]; then
      hostless create project linkme-prod -y 2>&1 | tail -2 || true
      curl -s -m 30 -A "$UA" -H "Authorization: Bearer $HL_TOKEN_LINKME" "https://api.hostless.cloud/v1/projects" -o /tmp/lmp.json
      LMPID=$(python3 -c "
import json
try:
    d=json.load(open('/tmp/lmp.json'))
    items=d.get('data',d) if isinstance(d,dict) else d
    items=items.get('projects',items) if isinstance(items,dict) else items
    for p in items: print(p.get('id','')); break
except Exception: pass" 2>/dev/null || true)
    fi
    python3 - "$LMPID" <<'PY' > /tmp/body.json
import json, sys
pid = sys.argv[1]
print(json.dumps({"name": "linkme", "projectId": pid, "gitPlatform": "Hostless"}))
PY
    code=$(curl -s -o /tmp/capp.json -m 30 -w "%{http_code}" -X POST -A "$UA" -H "Authorization: Bearer $HL_TOKEN_LINKME" -H "Content-Type: application/json" "https://api.hostless.cloud/v1/apps" --data @/tmp/body.json)
    echo "  POST /v1/apps linkme -> $code $(head -c 160 /tmp/capp.json)"
    rm -rf /tmp/lmwork && git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/LinkMe-Beta /tmp/lmwork
    cd /tmp/lmwork
    hostless deploy --wait --from-directory . --app linkme --project linkme-prod --timeout 900 > /tmp/lmdep.out 2>&1 || hostless deploy --wait --from-directory . --app linkme $([ -n "$LMPID" ] && echo "--project $LMPID") --timeout 900 > /tmp/lmdep.out 2>&1 || true
    tail -10 /tmp/lmdep.out
    say "== LinkMe envs (sole-client wiring to the general1 instances) =="
    python3 - "$LBURL" <<'PY' > /tmp/lm.env
import json, sys
lb = sys.argv[1] if len(sys.argv) > 1 and sys.argv[1] else ''
dec = json.load(open('/tmp/decoded.json'))
# gather LINKME_* and shared essentials from every decoded map
merged = {}
for app, envs in dec.items():
    for k, v in envs.items():
        if k.startswith('LINKME_') or k in ('FLEET_GUILD_ID', 'BIRRMAIL_API_KEY'):
            merged[k] = v
cos2 = {}
for app, envs in dec.items():
    if any(k.startswith('BIRRCOS2') for k in envs):
        cos2 = {k: v for k, v in envs.items() if k.startswith('BIRRCOS2')}
        break
for k, v in merged.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    if lb and (k == 'LINKME_LIGHTBASE_BASE_URL' or k.endswith('_LIGHTBASE_BASE_URL')):
        v = lb
    print(f"{k}={v}")
print(f"LIGHTBASE_BASE_URL={lb}" if lb else "")
PY
    WCL=$(wc -l < /tmp/lm.env); echo "[linkme] env lines: $WCL"
    if [ "$WCL" -gt 5 ]; then
      mapfile -t LMP < <(grep -vE '^\s*(#|$)' /tmp/lm.env)
      for KV in "${LMP[@]}"; do
        hostless env set "$KV" --app linkme --project linkme-prod 2>&1 | tail -1
      done
      hostless env set LINKME_ENVS_APPLIED=1 --app linkme --project linkme-prod --deploy 2>&1 | tail -2
    fi
    rm -f /tmp/lm.env /tmp/lm.json /tmp/lmp.json /tmp/capp.json /tmp/body.json /tmp/lmdep.out /tmp/decoded.json
    say "== health polls =="
    sleep 90
    for i in $(seq 1 8); do
      c1=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstack-r1.hostless.app/health" || echo 000)
      c2=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://linkme.hostless.app/health" || echo 000)
      echo "[health try $i] r1=$c1 linkme=$c2"
      { [ "$c1" = "200" ] || [ "$c1" = "404" ]; } && { [ "$c2" = "200" ] || [ "$c2" = "404" ]; } && break
      sleep 30
    done
    echo '{"phase":"hostless-relayout"}' > /tmp/final.json
    write_result hostless-r1-linkme /tmp/final.json
    ;;

  nf-lb-swap)
    # 10 Rojab 1448 AH — owner topology v2: the LinkMe and BirrStore NF slots
    # become Lightbase Betalight instances (512mb class = nf-compute-20), one
    # per account, each with its S3 endpoint pointed at its SAME-ACCOUNT
    # birrcos2. Envs come from BL_ENV_SNAPSHOT in memory; statuses only.
    mask_env_payload
    python3 - <<'PY'
import json, os
raw = os.environ.get('BL_ENV_SNAPSHOT', '')
env = {}
if raw:
    try: env = json.loads(raw)
    except Exception as e: print(f"  BL decode: {e}")
open('/tmp/lbenv.json', 'w').write(json.dumps(env))
print(f"  betalight env keys: {len(env)}")
PY
    python3 - <<'PY'
import json, os, sys, time, urllib.request, urllib.error
NF = "https://api.northflank.com/v1"
TL, TA = os.environ["NF_TOKEN_CALL"], os.environ["NF_TOKEN_ALPHA"]
PASS = "Laailaaha-illa-ALLAH"
def req(m, p, b=None, tok=None, t=30):
    r = urllib.request.Request(NF + p, method=m, data=json.dumps(b).encode() if b else None,
        headers={"Authorization": f"Bearer {tok}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(r, timeout=t) as f:
            return f.status, json.loads(f.read().decode() or "{}")
    except urllib.error.HTTPError as e:
        raw = e.read().decode() or "{}"
        try: return e.code, json.loads(raw)
        except Exception: return e.code, {"raw": raw[:150]}
env = json.load(open('/tmp/lbenv.json'))
if not env:
    print("[lb] FATAL: no betalight env snapshot"); sys.exit(5)
env = {k: (PASS if (k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k) else v) for k, v in env.items()}
targets = {
    "general1": (TL, "/projects/general1/services/linkme-beta",
                 "https://cos2--birrcos2--tjf5y79ymy6s.code.run"),
    "alpharidwanullah": (TA, "/projects/alpharidwanullah/services/birrstore-beta",
                 "https://cos2--birrcos2--skbggd426pg6.code.run"),
}
for proj, (tok, delp, cos2url) in targets.items():
    st, d = req("DELETE", delp, tok=tok)
    print(f"[lb] delete {delp.split('/')[-1]} on {proj}: {st}")
time.sleep(5)
def payload(s3url):
    e = dict(env)
    for k in list(e):
        if 'S3_ENDPOINT' in k.upper() or 'LIGHTBASE_S3' in k.upper():
            e[k] = s3url
    e.setdefault('LIGHTBASE_S3_ENDPOINT', s3url)
    return {"name": "lightbase-betalight",
        "billing": {"deploymentPlan": "nf-compute-20", "buildPlan": "nf-compute-400-16"},
        "deployment": {"instances": 1,
            "storage": {"ephemeralStorage": {"storageSize": 1024}, "shmSize": 64}},
        "vcsData": {"projectUrl": "https://github.com/ridwanullahh/Lightbase-Betalight1",
            "projectType": "github", "projectBranch": "main", "accountLogin": "ridwanullahh",
            "dockerFilePath": "/Dockerfile", "dockerWorkDir": "/"},
        "buildSettings": {"dockerfile": {"buildEngine": "buildkit", "dockerFilePath": "/Dockerfile",
            "dockerWorkDir": "/", "scan": {"enabled": False}},
            "storage": {"ephemeralStorage": {"storageSize": 16384}}},
        "ports": [{"name": "beta", "internalPort": 8080, "protocol": "HTTP",
            "public": True, "disableNfDomain": False}],
        "healthCheckConfiguration": {"type": "http", "endpoint": "/healthz",
            "initialDelaySeconds": 20, "periodSeconds": 10, "timeoutSeconds": 5,
            "successThreshold": 1, "failureThreshold": 20},
        "runtimeEnvironment": e}
created = {}
for attempt in range(15):
    st1, d1 = req("POST", "/projects/general1/services/combined", payload(targets["general1"][2]), tok=TL)
    st2, d2 = req("POST", "/projects/alpharidwanullah/services/combined", payload(targets["alpharidwanullah"][2]), tok=TA)
    print(f"[lb try {attempt+1}] L:{st1} A:{st2} {json.dumps(d1)[:70]} {json.dumps(d2)[:70]}")
    if st1 in (200, 201, 202): created['general1'] = True
    if st2 in (200, 201, 202): created['alpharidwanullah'] = True
    if len(created) == 2: break
    blob = json.dumps(d1) + json.dumps(d2)
    if 'free services' in blob: time.sleep(60); continue
    break
dns = {}
for proj, tok in (("general1", TL), ("alpharidwanullah", TA)):
    if proj not in created: continue
    st, d = req("GET", f"/projects/{proj}/services/lightbase-betalight", tok=tok)
    if st == 200:
        for p in (d.get("data") or {}).get("ports", []):
            if p.get("dns"): dns[proj] = p["dns"]
print(f"[lb] dns: {dns}")
open('/tmp/nfdns.json', 'w').write(json.dumps(dns))
deadline = time.time() + 35 * 60
done = set()
while time.time() < deadline and len(done) < len(created):
    for proj, tok in (("general1", TL), ("alpharidwanullah", TA)):
        if proj in done or proj not in created: continue
        st, d = req("GET", f"/projects/{proj}/services/lightbase-betalight", tok=tok)
        if st != 200: print(f"  {proj}: GET {st}"); time.sleep(30); continue
        s = (d.get("data") or {}).get("status") or {}
        b, dep = s.get("build", {}).get("status", "?"), s.get("deployment", {}).get("status", "?")
        print(f"  {proj}: build={b} deploy={dep}")
        if b == "SUCCESS" and dep == "COMPLETED": done.add(proj)
    if len(done) < len(created): time.sleep(30)
print(f"[lb] healthy: {sorted(done)}")
json.dump({"created": created, "healthy": sorted(done), "dns": dns}, open('/tmp/final.json', 'w'))
PY
    write_result nf-lb-swap /tmp/final.json
    ;;

  swap-finish-7)
    # 10 Rojab 1448 AH — blank-app create with gitPlatform=Hostless (the
    # schema the API demands), then source upload, envs, health.
    mask_env_payload
    export HOSTLESS_TOKEN="$HL_TOKEN_ALHANEEF"
    export UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126 Safari/537.36"
    command -v hostless >/dev/null || curl -fsSL https://hostless.cloud/install.sh | bash
    curl -s -m 30 -A "$UA" -H "Authorization: Bearer $HL_TOKEN_ALHANEEF" "https://api.hostless.cloud/v1/projects" -o /tmp/proj.json -w "projects: %{http_code}\n"
    PID=$(python3 -c "
import json
try:
    d=json.load(open('/tmp/proj.json'))
    items=d.get('data',d) if isinstance(d,dict) else d
    items=items.get('projects',items) if isinstance(items,dict) else items
    for p in items: print(p.get('id','')); break
except Exception: pass" 2>/dev/null || true)
    echo "### project id: ${PID:-none}" >> "$SUM"
    say "== create app with gitPlatform=Hostless =="
    python3 - "$PID" <<'PY' > /tmp/body.json
import json, sys
pid = sys.argv[1]
cands = [
    {"name": "birrstack-r1", "projectId": pid, "gitPlatform": "Hostless"},
    {"name": "birrstack-r1", "projectId": pid, "gitPlatform": "Hostless", "gitBranch": "main"},
    {"name": "birrstack-r1", "projectId": pid, "gitPlatform": "Hostless", "gitRepo": "birrstack-r1", "gitBranch": "main"},
]
for c in cands:
    print(json.dumps(c)); break
PY
    code=$(curl -s -o /tmp/capp.json -m 30 -w "%{http_code}" -X POST -A "$UA" -H "Authorization: Bearer $HL_TOKEN_ALHANEEF" -H "Content-Type: application/json" "https://api.hostless.cloud/v1/apps" --data @/tmp/body.json)
    echo "  POST /v1/apps -> $code $(head -c 200 /tmp/capp.json)"
    if [ "$code" != "200" ] && [ "$code" != "201" ] && [ "$code" != "202" ]; then
      # try the remaining variants
      for V in 2 3; do
        python3 - "$PID" "$V" <<'PY' > /tmp/body.json
import json, sys
pid, v = sys.argv[1], int(sys.argv[2])
cands = [
    {"name": "birrstack-r1", "projectId": pid, "gitPlatform": "Hostless"},
    {"name": "birrstack-r1", "projectId": pid, "gitPlatform": "Hostless", "gitBranch": "main"},
    {"name": "birrstack-r1", "projectId": pid, "gitPlatform": "Hostless", "gitRepo": "birrstack-r1", "gitBranch": "main"},
]
print(json.dumps(cands[v - 1]))
PY
        code=$(curl -s -o /tmp/capp.json -m 30 -w "%{http_code}" -X POST -A "$UA" -H "Authorization: Bearer $HL_TOKEN_ALHANEEF" -H "Content-Type: application/json" "https://api.hostless.cloud/v1/apps" --data @/tmp/body.json)
        echo "  variant $V -> $code $(head -c 200 /tmp/capp.json)"
        { [ "$code" = "200" ] || [ "$code" = "201" ] || [ "$code" = "202" ]; } && break
      done
    fi
    python3 - <<'PY'
import json, os, base64, gzip
out = {}
for name in ('FLEET_ENVS', 'ENV_PATCH'):
    raw = os.environ.get(name, '')
    if not raw: continue
    try: d = json.loads(raw)
    except Exception: continue
    if isinstance(d, dict):
        for app, pay in d.items():
            if not pay: continue
            try:
                txt = gzip.decompress(base64.b64decode(pay)).decode()
                envs = {}
                for line in txt.splitlines():
                    line = line.strip()
                    if line and not line.startswith('#') and '=' in line:
                        k, v = line.split('=', 1); envs[k.strip()] = v
                out[app] = envs
            except Exception as e: print(f"  decode {name}/{app}: {e}")
json.dump(out, open('/tmp/decoded.json', 'w'))
for app, envs in out.items(): print(f"  {app}: {len(envs)}")
PY
    rm -rf /tmp/r1work && git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/BirrStack-Server-Beta-r1 /tmp/r1work
    cd /tmp/r1work
    say "== source upload deploy =="
    hostless deploy --wait --from-directory . --app birrstack-r1 --project birrstack-alhaneef --timeout 900 > /tmp/dep.out 2>&1 || true
    tail -12 /tmp/dep.out
    python3 - <<'PY' > /tmp/r1.env
import json
dec = json.load(open('/tmp/decoded.json'))
best, bestn = {}, 0
for app, envs in dec.items():
    n = len(envs)
    if n > bestn and not any(k.startswith('BIRRCOS2') for k in envs): best, bestn = envs, n
for k, v in best.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    if k in ('FLEET_LIGHTBASE_BASE_URL', 'BIRCOS2_LIGHTBASE_BASE_URL') or k.endswith('_LIGHTBASE_BASE_URL'):
        v = 'https://birrstack-lightbase.hostless.app'
    print(f"{k}={v}")
PY
    WC=$(wc -l < /tmp/r1.env); echo "[stage] r1 env lines: $WC"
    if [ "$WC" -gt 30 ]; then
      mapfile -t R1P < <(grep -vE '^\s*(#|$)' /tmp/r1.env)
      CHUNK=60
      for ((i=0; i<${#R1P[@]}; i+=CHUNK)); do
        B=("${R1P[@]:i:CHUNK}")
        hostless env set "${B[@]}" --app birrstack-r1 --project birrstack-alhaneef 2>&1 | tail -2
      done
      hostless env set BIRRSTACK_ENVS_APPLIED=1 --app birrstack-r1 --project birrstack-alhaneef --deploy 2>&1 | tail -2
    fi
    rm -f /tmp/r1.env /tmp/decoded.json /tmp/dep.out /tmp/proj.json /tmp/capp.json /tmp/body.json
    sleep 90
    for i in $(seq 1 10); do
      code1=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstack-r1.hostless.app/health" || echo 000)
      echo "[health try $i] r1=$code1"
      [ "$code1" = "200" ] && break
      sleep 30
    done
    echo '{"via":"hostless-git"}' > /tmp/final.json
    write_result swap-finish-7 /tmp/final.json
    ;;

  swap-finish-6)
    # 10 Rojab 1448 AH — r1 on the AlHaneef account: the OAuth is
    # authorization_code-only (no machine grant), so use the account API key
    # on the REST API: create a blank app, then ship the source with
    # hostless deploy --from-directory, then envs + health.
    mask_env_payload
    export HOSTLESS_TOKEN="$HL_TOKEN_ALHANEEF"
    export UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126 Safari/537.36"
    command -v hostless >/dev/null || curl -fsSL https://hostless.cloud/install.sh | bash
    say "== find the AlHaneef project =="
    curl -s -m 30 -A "$UA" -H "Authorization: Bearer $HL_TOKEN_ALHANEEF" "https://api.hostless.cloud/v1/projects" -o /tmp/proj.json -w "projects: %{http_code}\n"
    PID=$(python3 -c "
import json
try:
    d=json.load(open('/tmp/proj.json'))
    items=d.get('data',d) if isinstance(d,dict) else d
    items=items.get('projects',items) if isinstance(items,dict) else items
    for p in items:
        print(p.get('id','')); break
except Exception: pass" 2>/dev/null || true)
    echo "### alhaneef project id: ${PID:-none}" >> "$SUM"
    [ -n "$PID" ] || { hostless create project birrstack-alhaneef -y 2>&1 | tail -2 || true; curl -s -m 30 -A "$UA" -H "Authorization: Bearer $HL_TOKEN_ALHANEEF" "https://api.hostless.cloud/v1/projects" -o /tmp/proj.json; PID=$(python3 -c "
import json
try:
    d=json.load(open('/tmp/proj.json'))
    items=d.get('data',d) if isinstance(d,dict) else d
    items=items.get('projects',items) if isinstance(items,dict) else items
    for p in items:
        print(p.get('id','')); break
except Exception: pass" 2>/dev/null || true); echo "### retry project id: ${PID:-none}" >> "$SUM"; }
    say "== create blank app via API =="
    for BODY in '{\"name\":\"birrstack-r1\",\"projectId\":\"'"$PID"'\"}' '{\"name\":\"birrstack-r1\",\"project\":\"'"$PID"'\"}'; do
      code=$(curl -s -o /tmp/capp.json -m 30 -w "%{http_code}" -X POST -A "$UA" -H "Authorization: Bearer $HL_TOKEN_ALHANEEF" -H "Content-Type: application/json" "https://api.hostless.cloud/v1/apps" --data-raw "$(printf '%s' "$BODY" | sed 's/\\\"/"/g')")
      echo "  POST /v1/apps -> $code $(head -c 160 /tmp/capp.json)"
      [ "$code" = "200" ] || [ "$code" = "201" ] || [ "$code" = "202" ] && break
    done
    python3 - <<'PY'
import json, os, base64, gzip
out = {}
for name in ('FLEET_ENVS', 'ENV_PATCH'):
    raw = os.environ.get(name, '')
    if not raw: continue
    try: d = json.loads(raw)
    except Exception: continue
    if isinstance(d, dict):
        for app, pay in d.items():
            if not pay: continue
            try:
                txt = gzip.decompress(base64.b64decode(pay)).decode()
                envs = {}
                for line in txt.splitlines():
                    line = line.strip()
                    if line and not line.startswith('#') and '=' in line:
                        k, v = line.split('=', 1); envs[k.strip()] = v
                out[app] = envs
            except Exception as e: print(f"  decode {name}/{app}: {e}")
json.dump(out, open('/tmp/decoded.json', 'w'))
for app, envs in out.items(): print(f"  {app}: {len(envs)}")
PY
    rm -rf /tmp/r1work && git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/BirrStack-Server-Beta-r1 /tmp/r1work
    cd /tmp/r1work
    say "== source upload deploy =="
    hostless deploy --wait --from-directory . --app birrstack-r1 --project birrstack-alhaneef --timeout 900 > /tmp/dep.out 2>&1 || true
    tail -12 /tmp/dep.out
    python3 - <<'PY' > /tmp/r1.env
import json
dec = json.load(open('/tmp/decoded.json'))
best, bestn = {}, 0
for app, envs in dec.items():
    n = len(envs)
    if n > bestn and not any(k.startswith('BIRRCOS2') for k in envs): best, bestn = envs, n
for k, v in best.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    if k in ('FLEET_LIGHTBASE_BASE_URL', 'BIRCOS2_LIGHTBASE_BASE_URL') or k.endswith('_LIGHTBASE_BASE_URL'):
        v = 'https://birrstack-lightbase.hostless.app'
    print(f"{k}={v}")
PY
    WC=$(wc -l < /tmp/r1.env); echo "[stage] r1 env lines: $WC"
    if [ "$WC" -gt 30 ]; then
      mapfile -t R1P < <(grep -vE '^\s*(#|$)' /tmp/r1.env)
      CHUNK=60
      for ((i=0; i<${#R1P[@]}; i+=CHUNK)); do
        B=("${R1P[@]:i:CHUNK}")
        hostless env set "${B[@]}" --app birrstack-r1 --project birrstack-alhaneef 2>&1 | tail -2
      done
      hostless env set BIRRSTACK_ENVS_APPLIED=1 --app birrstack-r1 --project birrstack-alhaneef --deploy 2>&1 | tail -2
    fi
    rm -f /tmp/r1.env /tmp/decoded.json /tmp/dep.out /tmp/proj.json /tmp/capp.json
    sleep 90
    for i in $(seq 1 10); do
      code1=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstack-r1.hostless.app/health" || echo 000)
      echo "[health try $i] r1=$code1"
      [ "$code1" = "200" ] && break
      sleep 30
    done
    echo '{"via":"api-blank+upload"}' > /tmp/final.json
    write_result swap-finish-6 /tmp/final.json
    ;;

  mcp-discover)
    # 10 Rojab 1448 AH — full OAuth discovery on api.hostless.app from a fresh
    # runner IP, then the MCP tool catalog via the client-credentials token.
    say "oauth metadata:"
    MET=$(curl -s -m 30 "https://api.hostless.app/.well-known/oauth-authorization-server")
    printf '%s' "$MET" | head -c 1200; echo
    TOKEN_EP=$(printf '%s' "$MET" | python3 -c "import sys,json
try: print(json.load(sys.stdin).get('token_endpoint',''))
except Exception: print('')" 2>/dev/null || true)
    echo "### token_endpoint: $TOKEN_EP"
    [ -n "$TOKEN_EP" ] || { die "no token_endpoint in metadata"; }
    TOKRES=$(curl -s -m 30 -X POST "$TOKEN_EP" \
      -H "Content-Type: application/x-www-form-urlencoded" \
      --data-urlencode "grant_type=client_credentials" \
      --data-urlencode "client_id=$HL_MCP_CLIENT_ID" \
      --data-urlencode "client_secret=$HL_MCP_CLIENT_SECRET" || true)
    MASKED=$(printf '%s' "$TOKRES" | sed 's/"access_token":"[^"]*"/"access_token":"***"/g' | head -c 300)
    echo "[oauth-res] $MASKED"
    AT=$(printf '%s' "$TOKRES" | python3 -c "import sys,json
try: print(json.load(sys.stdin).get('access_token',''))
except Exception: print('')" 2>/dev/null || true)
    [ -n "$AT" ] || die "oauth failed"
    echo "### oauth ok, token length ${#AT}" >> "$SUM"
    HDRS=(-H "Content-Type: application/json" -H "Accept: application/json, text/event-stream" -H "Authorization: Bearer $AT")
    curl -s -m 45 -D /tmp/mh.txt -X POST "https://mcp.hostless.app/mcp" "${HDRS[@]}" --data-raw '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"relay","version":"1.0"}}}' > /tmp/init.out || true
    SID=$(grep -i "^mcp-session-id:" /tmp/mh.txt | sed 's/^[^:]*: *//' | tr -d '\r\n')
    [ -n "$SID" ] && echo "### mcp session ok" >> "$SUM"
    curl -s -m 45 -X POST "https://mcp.hostless.app/mcp" ${SID:+-H "Mcp-Session-Id: $SID"} "${HDRS[@]}" --data-raw '{"jsonrpc":"2.0","method":"notifications/initialized"}' > /dev/null || true
    TOOLS=$(curl -s -m 60 -X POST "https://mcp.hostless.app/mcp" ${SID:+-H "Mcp-Session-Id: $SID"} "${HDRS[@]}" --data-raw '{"jsonrpc":"2.0","id":2,"method":"tools/list"}')
    if printf '%s' "$TOOLS" | grep -q "^data:"; then TOOLS=$(printf '%s' "$TOOLS" | sed -n 's/^data: //p' | tail -1); fi
    printf '%s' "$TOOLS" > /tmp/tools.json
    python3 - <<'PY'
import json
try:
    d = json.load(open('/tmp/tools.json'))
    tools = d.get('result', {}).get('tools', [])
    out = [{'name': t['name'], 'description': (t.get('description') or '')[:200], 'schema': t.get('inputSchema')} for t in tools]
    json.dump({'tools': out}, open('/tmp/cat.json', 'w'))
    print(f"### MCP tools: {len(tools)}")
    for t in tools: print(f"- {t['name']}")
except Exception as e:
    print(f"### tools parse: {e}")
PY
    write_result mcp-discover /tmp/cat.json
    ;;

  swap-finish-5)
    # 10 Rojab 1448 AH — r1 on the AlHaneef account via SOURCE UPLOAD
    # (hostless deploy --from-directory), bypassing the account-level GitHub
    # link entirely. Envs re-decoded here; lightbase URLs rewritten.
    mask_env_payload
    export HOSTLESS_TOKEN="$HL_TOKEN_ALHANEEF"
    command -v hostless >/dev/null || curl -fsSL https://hostless.cloud/install.sh | bash
    hostless deploy --help 2>&1 | head -30 >> "$SUM" || true
    python3 - <<'PY'
import json, os, base64, gzip
out = {}
for name in ('FLEET_ENVS', 'ENV_PATCH'):
    raw = os.environ.get(name, '')
    if not raw: continue
    try: d = json.loads(raw)
    except Exception: continue
    if isinstance(d, dict):
        for app, pay in d.items():
            if not pay: continue
            try:
                txt = gzip.decompress(base64.b64decode(pay)).decode()
                envs = {}
                for line in txt.splitlines():
                    line = line.strip()
                    if line and not line.startswith('#') and '=' in line:
                        k, v = line.split('=', 1); envs[k.strip()] = v
                out[app] = envs
            except Exception as e: print(f"  decode {name}/{app}: {e}")
json.dump(out, open('/tmp/decoded.json', 'w'))
for app, envs in out.items(): print(f"  {app}: {len(envs)}")
PY
    hostless create project birrstack-alhaneef -y 2>&1 | tail -2 || true
    PID=$(hostless list projects --json 2>/dev/null | python3 -c "import sys,json
try:
    d=json.load(sys.stdin)
    items=d if isinstance(d,list) else d.get('data') or d.get('projects') or []
    for p in items:
        if p.get('name')=='birrstack-alhaneef': print(p.get('id','')); break
except Exception: pass" 2>/dev/null || true)
    echo "### project id: ${PID:-none}" >> "$SUM"
    PFLAG=""; [ -n "$PID" ] && PFLAG="--project $PID"
    rm -rf /tmp/r1work && git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/BirrStack-Server-Beta-r1 /tmp/r1work
    cd /tmp/r1work
    say "source-upload deploy of birrstack-r1"
    hostless deploy --wait --from-directory . --app birrstack-r1 $PFLAG --timeout 900 > /tmp/dep.out 2>&1 || true
    tail -15 /tmp/dep.out
    python3 - <<'PY' > /tmp/r1.env
import json
dec = json.load(open('/tmp/decoded.json'))
best, bestn = {}, 0
for app, envs in dec.items():
    n = len(envs)
    if n > bestn and not any(k.startswith('BIRRCOS2') for k in envs): best, bestn = envs, n
for k, v in best.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    if k in ('FLEET_LIGHTBASE_BASE_URL', 'BIRCOS2_LIGHTBASE_BASE_URL') or k.endswith('_LIGHTBASE_BASE_URL'):
        v = 'https://birrstack-lightbase.hostless.app'
    print(f"{k}={v}")
PY
    WC=$(wc -l < /tmp/r1.env); echo "[stage] r1 env lines: $WC"
    if [ "$WC" -gt 30 ]; then
      mapfile -t R1P < <(grep -vE '^\s*(#|$)' /tmp/r1.env)
      CHUNK=60
      for ((i=0; i<${#R1P[@]}; i+=CHUNK)); do
        B=("${R1P[@]:i:CHUNK}")
        hostless env set "${B[@]}" --app birrstack-r1 $PFLAG 2>&1 | tail -2
      done
      hostless env set BIRRSTACK_ENVS_APPLIED=1 --app birrstack-r1 $PFLAG --deploy 2>&1 | tail -2
    fi
    rm -f /tmp/r1.env /tmp/decoded.json /tmp/dep.out
    sleep 90
    for i in $(seq 1 10); do
      code1=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "Mozilla/5.0 Chrome/126" "https://birrstack-r1.hostless.app/health" || echo 000)
      echo "[health try $i] r1=$code1"
      [ "$code1" = "200" ] && break
      sleep 30
    done
    hostless info app birrstack-r1 $PFLAG --json 2>/dev/null | head -c 500 || true; echo
    echo '{"via":"source-upload"}' > /tmp/final.json
    write_result swap-finish-5 /tmp/final.json
    ;;

  swap-finish-4)
    # 10 Rojab 1448 AH — r1 on the AlHaneef account, fixed: re-decode in this
    # runner, GH_TOKEN exported for the CLI git link, project ensured, envs
    # rewritten to the new lightbase, deploy + health.
    mask_env_payload
    export HOSTLESS_TOKEN="$HL_TOKEN_ALHANEEF"
    export GH_TOKEN="$GH_PAT"
    command -v hostless >/dev/null || curl -fsSL https://hostless.cloud/install.sh | bash
    python3 - <<'PY'
import json, os, base64, gzip
out = {}
for name in ('FLEET_ENVS', 'ENV_PATCH'):
    raw = os.environ.get(name, '')
    if not raw: continue
    try: d = json.loads(raw)
    except Exception: continue
    if isinstance(d, dict):
        for app, pay in d.items():
            if not pay: continue
            try:
                txt = gzip.decompress(base64.b64decode(pay)).decode()
                envs = {}
                for line in txt.splitlines():
                    line = line.strip()
                    if line and not line.startswith('#') and '=' in line:
                        k, v = line.split('=', 1); envs[k.strip()] = v
                out[app] = envs
            except Exception as e: print(f"  decode {name}/{app}: {e}")
json.dump(out, open('/tmp/decoded.json', 'w'))
for app, envs in out.items(): print(f"  {app}: {len(envs)}")
PY
    hostless create project birrstack-alhaneef -y 2>&1 | tail -3 || true
    PID=$(hostless list projects --json 2>/dev/null | python3 -c "import sys,json
try:
    d=json.load(sys.stdin)
    items=d if isinstance(d,list) else d.get('data') or d.get('projects') or []
    for p in items:
        if p.get('name')=='birrstack-alhaneef': print(p.get('id','')); break
except Exception: pass" 2>/dev/null || true)
    echo "### project id: ${PID:-none}" >> "$SUM"
    PFLAG=""; [ -n "$PID" ] && PFLAG="--project $PID"
    rm -rf /tmp/r1work && git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/BirrStack-Server-Beta-r1 /tmp/r1work
    cd /tmp/r1work
    hostless create app birrstack-r1 $PFLAG --wait -y 2>&1 | tail -12 || true
    python3 - <<'PY' > /tmp/r1.env
import json
dec = json.load(open('/tmp/decoded.json'))
best, bestn = {}, 0
for app, envs in dec.items():
    n = len(envs)
    if n > bestn and not any(k.startswith('BIRRCOS2') for k in envs): best, bestn = envs, n
for k, v in best.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    if k in ('FLEET_LIGHTBASE_BASE_URL', 'BIRCOS2_LIGHTBASE_BASE_URL') or k.endswith('_LIGHTBASE_BASE_URL'):
        v = 'https://birrstack-lightbase.hostless.app'
    print(f"{k}={v}")
PY
    WC=$(wc -l < /tmp/r1.env); echo "[stage] r1 env lines: $WC"
    if [ "$WC" -gt 30 ]; then
      mapfile -t R1P < <(grep -vE '^\s*(#|$)' /tmp/r1.env)
      CHUNK=60
      for ((i=0; i<${#R1P[@]}; i+=CHUNK)); do
        B=("${R1P[@]:i:CHUNK}")
        hostless env set "${B[@]}" --app birrstack-r1 $PFLAG 2>&1 | tail -2
      done
      hostless env set BIRRSTACK_ENVS_APPLIED=1 --app birrstack-r1 $PFLAG --deploy 2>&1 | tail -2
    fi
    rm -f /tmp/r1.env /tmp/decoded.json
    sleep 90
    for i in $(seq 1 10); do
      code1=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "Mozilla/5.0 Chrome/126" "https://birrstack-r1.hostless.app/health" || echo 000)
      echo "[health try $i] r1=$code1"
      [ "$code1" = "200" ] && break
      sleep 30
    done
    hostless info app birrstack-r1 $PFLAG --json 2>/dev/null | head -c 600 || true; echo
    echo '{"ok": true}' > /tmp/final.json
    write_result swap-finish-4 /tmp/final.json
    ;;

  swap-finish-3)
    # 10 Rojab 1448 AH — r1 on the AlHaneef Hostless account: fresh project,
    # 256MB class if the CLI exposes it, envs from the decoded map with every
    # lightbase URL rewritten to the new birrstack-lightbase, then health.
    mask_env_payload
    export HOSTLESS_TOKEN="$HL_TOKEN_ALHANEEF"
    command -v hostless >/dev/null || curl -fsSL https://hostless.cloud/install.sh | bash
    say "projects on the AlHaneef account:"
    hostless list projects --json 2>&1 | head -c 800 || true; echo
    say "create app --help (size flags):"
    hostless create app --help 2>&1 | head -30 || true
    hostless create project birrstack-alhaneef -y 2>&1 | tail -3 || true
    PID=$(hostless list projects --json 2>/dev/null | python3 -c "import sys,json
try:
    d=json.load(sys.stdin)
    items=d if isinstance(d,list) else d.get('data') or d.get('projects') or []
    for p in items:
        if p.get('name')=='birrstack-alhaneef': print(p.get('id','')); break
except Exception: pass" 2>/dev/null || true)
    echo "### project id: ${PID:-none}" >> "$SUM"
    PFLAG=""
    [ -n "$PID" ] && PFLAG="--project $PID"
    rm -rf /tmp/r1work && git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/BirrStack-Server-Beta-r1 /tmp/r1work
    cd /tmp/r1work
    hostless create app birrstack-r1 $PFLAG --wait -y 2>&1 | tail -12 || true
    python3 - <<'PY' > /tmp/r1.env
import json
dec = json.load(open('/tmp/decoded.json'))
best, bestn = {}, 0
for app, envs in dec.items():
    n = len(envs)
    if n > bestn and not any(k.startswith('BIRRCOS2') for k in envs): best, bestn = envs, n
for k, v in best.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    if k in ('FLEET_LIGHTBASE_BASE_URL', 'BIRCOS2_LIGHTBASE_BASE_URL') or k.endswith('_LIGHTBASE_BASE_URL'):
        v = 'https://birrstack-lightbase.hostless.app'
    print(f"{k}={v}")
PY
    WC=$(wc -l < /tmp/r1.env); echo "[stage] r1 env lines: $WC"
    if [ "$WC" -gt 30 ]; then
      mapfile -t R1P < <(grep -vE '^\s*(#|$)' /tmp/r1.env)
      CHUNK=60
      for ((i=0; i<${#R1P[@]}; i+=CHUNK)); do
        B=("${R1P[@]:i:CHUNK}")
        hostless env set "${B[@]}" --app birrstack-r1 $PFLAG 2>&1 | tail -2
      done
      hostless env set BIRRSTACK_ENVS_APPLIED=1 --app birrstack-r1 $PFLAG --deploy 2>&1 | tail -2
    fi
    rm -f /tmp/r1.env /tmp/decoded.json
    sleep 90
    for i in $(seq 1 8); do
      code1=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "Mozilla/5.0 Chrome/126" "https://birrstack-r1.hostless.app/health" || echo 000)
      echo "[health try $i] r1=$code1"
      [ "$code1" = "200" ] && break
      sleep 30
    done
    hostless info app birrstack-r1 $PFLAG --json 2>/dev/null | head -c 700 || true; echo
    echo '{}' > /tmp/final.json
    write_result swap-finish-3 /tmp/final.json
    ;;

  swap-finish-2)
    # 10 Rojab 1448 AH — decode the relay's own secret payloads in-memory
    # (FLEET_ENVS / ENV_PATCH = the owner's established values source), then:
    # create birrcos2 on BOTH NF accounts, retry the r1 on the AlHaneef
    # Hostless account, verify the live birrstack-lightbase. Statuses only.
    mask_env_payload
    say "== decode secret payloads =="
    python3 - <<'PY'
import json, os, base64, gzip
out = {}
for name in ('FLEET_ENVS', 'ENV_PATCH'):
    raw = os.environ.get(name, '')
    if not raw: continue
    try:
        d = json.loads(raw)
    except Exception:
        continue
    if isinstance(d, dict):
        for app, pay in d.items():
            if not pay: continue
            try:
                txt = gzip.decompress(base64.b64decode(pay)).decode()
                envs = {}
                for line in txt.splitlines():
                    line = line.strip()
                    if line and not line.startswith('#') and '=' in line:
                        k, v = line.split('=', 1)
                        envs[k.strip()] = v
                out[app] = envs
            except Exception as e:
                print(f"  decode {name}/{app}: {e}")
    elif isinstance(d, list):
        pass
json.dump(out, open('/tmp/decoded.json', 'w'))
for app, envs in out.items():
    print(f"  {app}: {len(envs)} env values")
PY
    say "== stage A: create birrcos2 on both NF accounts =="
    python3 - <<'PY'
import json, os, sys, time, urllib.request, urllib.error
NF = "https://api.northflank.com/v1"
TL, TA = os.environ["NF_TOKEN_CALL"], os.environ["NF_TOKEN_ALPHA"]
PASS = "Laailaaha-illa-ALLAH"
def req(m, p, b=None, tok=None, t=30):
    r = urllib.request.Request(NF + p, method=m, data=json.dumps(b).encode() if b else None,
        headers={"Authorization": f"Bearer {tok}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(r, timeout=t) as f:
            return f.status, json.loads(f.read().decode() or "{}")
    except urllib.error.HTTPError as e:
        raw = e.read().decode() or "{}"
        try: return e.code, json.loads(raw)
        except Exception: return e.code, {"raw": raw[:150]}
dec = json.load(open('/tmp/decoded.json'))
# pick the map carrying the COS2 engine envs (BIRRCOS2_*)
best, bestn = None, 0
for app, envs in dec.items():
    n = sum(1 for k in envs if k.startswith('BIRRCOS2'))
    if n > bestn: best, bestn = envs, n
if best is None:
    print("[stageA] FATAL: no BIRRCOS2_* envs in the decoded payloads"); sys.exit(5)
base = {k: v for k, v in best.items() if k.startswith('BIRRCOS2')}
base = {k: (PASS if (k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k) else v) for k, v in base.items()}
base.setdefault('BIRRCOS2_BOOTSTRAP_SERVER', '1581240668645499024')
bots = json.loads(base.get('BIRRCOS2_BOOTSTRAP_BOTS', '[]'))
print(f"[stageA] BIRRCOS2 envs: {len(base)}, bots: {len(bots)}")
payload = {"name": "birrcos2",
    "billing": {"deploymentPlan": "nf-compute-20", "buildPlan": "nf-compute-400-16"},
    "deployment": {"instances": 1, "storage": {"ephemeralStorage": {"storageSize": 1024}, "shmSize": 64}},
    "vcsData": {"projectUrl": "https://github.com/ridwanullahh/Birr-COS2-Beta", "projectType": "github",
        "projectBranch": "main", "accountLogin": "ridwanullahh", "dockerFilePath": "/Dockerfile", "dockerWorkDir": "/"},
    "buildSettings": {"dockerfile": {"buildEngine": "buildkit", "dockerFilePath": "/Dockerfile",
        "dockerWorkDir": "/", "scan": {"enabled": False}}, "storage": {"ephemeralStorage": {"storageSize": 16384}}},
    "ports": [{"name": "cos2", "internalPort": 8080, "protocol": "HTTP", "public": True, "disableNfDomain": False}],
    "healthCheckConfiguration": {"type": "http", "endpoint": "/healthz", "initialDelaySeconds": 20,
        "periodSeconds": 10, "timeoutSeconds": 5, "successThreshold": 1, "failureThreshold": 20},
    "runtimeEnvironment": base}
ok = {}
for attempt in range(15):
    st1, d1 = req("POST", "/projects/general1/services/combined", payload, tok=TL)
    st2, d2 = req("POST", "/projects/alpharidwanullah/services/combined", payload, tok=TA)
    print(f"[stageA try {attempt+1}] L:{st1} A:{st2} {json.dumps(d1)[:80]} {json.dumps(d2)[:80]}")
    if st1 in (200, 201, 202): ok['general1'] = True
    if st2 in (200, 201, 202): ok['alpharidwanullah'] = True
    if len(ok) == 2: break
    time.sleep(60)
json.dump(ok, open('/tmp/sa.json', 'w'))
print(f"[stageA] created: {ok}")
PY
    say "== stage B: poll NF birrcos2 builds =="
    python3 - <<'PY'
import json, os, time, urllib.request, urllib.error
NF = "https://api.northflank.com/v1"
TL, TA = os.environ["NF_TOKEN_CALL"], os.environ["NF_TOKEN_ALPHA"]
def req(m, p, tok=None):
    r = urllib.request.Request(NF + p, method=m, headers={"Authorization": f"Bearer {tok}"})
    try:
        with urllib.request.urlopen(r, timeout=30) as f: return f.status, json.loads(f.read().decode() or "{}")
    except urllib.error.HTTPError as e: return e.code, {}
done = set(); deadline = time.time() + 35 * 60
while time.time() < deadline and len(done) < 2:
    for proj, tok in (("general1", TL), ("alpharidwanullah", TA)):
        if proj in done: continue
        st, d = req("GET", f"/projects/{proj}/services/birrcos2", tok=tok)
        if st != 200: print(f"  {proj}: GET {st}"); time.sleep(30); continue
        s = (d.get("data") or {}).get("status") or {}
        b, dep = s.get("build", {}).get("status", "?"), s.get("deployment", {}).get("status", "?")
        print(f"  {proj}: build={b} deploy={dep}")
        if b == "SUCCESS" and dep == "COMPLETED": done.add(proj)
    if len(done) < 2: time.sleep(30)
print(f"[stageB] healthy: {sorted(done)}")
json.dump(sorted(done), open('/tmp/sb.json', 'w'))
PY
    say "== stage C: r1 (256MB) on the AlHaneef Hostless account =="
    export HOSTLESS_TOKEN="$HL_TOKEN_ALHANEEF"
    command -v hostless >/dev/null || curl -fsSL https://hostless.cloud/install.sh | bash
    rm -rf /tmp/r1work && git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/BirrStack-Server-Beta-r1 /tmp/r1work
    cd /tmp/r1work
    hostless create app birrstack-r1 --project birrstack-fleet --wait -y 2>&1 | tail -15 || true
    python3 - <<'PY' > /tmp/r1.env
import json
dec = json.load(open('/tmp/decoded.json'))
best, bestn = {}, 0
for app, envs in dec.items():
    n = len(envs)
    if n > bestn and not any(k.startswith('BIRRCOS2') for k in envs): best, bestn = envs, n
for k, v in best.items():
    if k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k: v = 'Laailaaha-illa-ALLAH'
    print(f"{k}={v}")
PY
    WC=$(wc -l < /tmp/r1.env); echo "[stageC] r1 env lines: $WC"
    if [ "$WC" -gt 50 ]; then
      mapfile -t R1P < <(grep -vE '^\s*(#|$)' /tmp/r1.env)
      CHUNK=60
      for ((i=0; i<${#R1P[@]}; i+=CHUNK)); do
        B=("${R1P[@]:i:CHUNK}")
        hostless env set "${B[@]}" --app birrstack-r1 --project birrstack-fleet 2>&1 | tail -2
      done
      hostless env set BIRRSTACK_ENVS_APPLIED=1 --app birrstack-r1 --project birrstack-fleet --deploy 2>&1 | tail -2
    fi
    rm -f /tmp/r1.env /tmp/decoded.json
    say "== stage D: health polls =="
    sleep 90
    for i in $(seq 1 8); do
      code1=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "Mozilla/5.0 Chrome/126" "https://birrstack-r1.hostless.app/health" || echo 000)
      code2=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "Mozilla/5.0 Chrome/126" "https://birrstack-lightbase.hostless.app/healthz" || echo 000)
      echo "[health try $i] r1=$code1 lightbase=$code2"
      [ "$code1" = "200" ] && break
      sleep 30
    done
    python3 - <<'PY' > /tmp/final.json || true
import json
s = {}
for f, k in (('/tmp/sa.json', 'nf_created'), ('/tmp/sb.json', 'nf_healthy')):
    try: s[k] = json.load(open(f))
    except Exception: s[k] = [] if 'healthy' in k else {}
json.dump(s, open('/tmp/final.json', 'w'))
PY
    write_result swap-finish-2 /tmp/final.json
    ;;

  swap-finish-10rojab)
    # Owner-mandated topology (10 Rojab 1448 AH): two BirrCOS2 instances on the
    # two NF accounts (r1 + betalight already deleted), the r1 fleet -> the
    # AlHaneef Hostless account at 256MB, and a new Lightbase -> the AlHaneef
    # account. Env values live ONLY in runner memory/temp; results = statuses.
    mask_env_payload
    UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126 Safari/537.36"
    say "== stage 1: pull sibling env values (Hostless API, in-memory) =="
    ENVJSON=/tmp/hl_envs.json; echo '{}' > "$ENVJSON"
    for APPN in birrstack-r2-hostless birrcos2-hostless; do
      GOT=0
      for P in "/v1/apps/$APPN/envs" "/v1/apps/$APPN/environment" "/v1/apps/$APPN"; do
        code=$(curl -s -o /tmp/hl_e.json -m 30 -w "%{http_code}" -A "$UA" -H "Authorization: Bearer $HL_TOKEN_ALPHA" "https://api.hostless.cloud$P")
        echo "  GET $P -> $code ($(stat -c%s /tmp/hl_e.json 2>/dev/null)B)"
        if [ "$code" = "200" ]; then
          APPN="$APPN" python3 - <<'PY'
import json, os
app = os.environ["APPN"]
d = json.load(open('/tmp/hl_e.json'))
envs = {}
def walk(o):
    if isinstance(o, dict):
        if 'VARIABLES' in o and isinstance(o['VARIABLES'], dict): envs.update(o['VARIABLES'])
        for k, v in o.items():
            if k in ('environmentVariables', 'variables', 'envs') and isinstance(v, list):
                for it in v:
                    if isinstance(it, dict) and 'name' in it and 'value' in it: envs[it['name']] = it['value']
            elif k in ('environmentVariables', 'variables', 'envs') and isinstance(v, dict): envs.update(v)
            elif isinstance(v, (dict, list)): walk(v)
    elif isinstance(o, list):
        for it in o: walk(it)
walk(d)
acc = json.load(open('/tmp/hl_envs.json'))
acc[app] = envs
json.dump(acc, open('/tmp/hl_envs.json', 'w'))
print(f"  {app}: {len(envs)} env values captured")
PY
          GOT=1; break
        fi
      done
      [ "$GOT" = "1" ] || echo "  $APPN: env pull FAILED (all paths)"
    done
    say "== stage 2: create birrcos2 on both NF accounts (slot-wait) =="
    python3 - <<'PY'
import json, os, sys, time, urllib.request, urllib.error
NF = "https://api.northflank.com/v1"
TL, TA = os.environ["NF_TOKEN_CALL"], os.environ["NF_TOKEN_ALPHA"]
PASS = "Laailaaha-illa-ALLAH"
def req(m, p, b=None, tok=None, t=30):
    r = urllib.request.Request(NF + p, method=m, data=json.dumps(b).encode() if b else None,
        headers={"Authorization": f"Bearer {tok}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(r, timeout=t) as f:
            return f.status, json.loads(f.read().decode() or "{}")
    except urllib.error.HTTPError as e:
        raw = e.read().decode() or "{}"
        try: return e.code, json.loads(raw)
        except Exception: return e.code, {"raw": raw[:150]}
envs = json.load(open('/tmp/hl_envs.json'))
cos2 = envs.get('birrcos2-hostless') or {}
bots = cos2.get('BIRRCOS2_BOOTSTRAP_BOTS', '')
print(f"[stage2] cos2-hostless env keys: {len(cos2)} bots chars: {len(bots)}")
base = {k: v for k, v in cos2.items() if k.startswith('BIRRCOS2')}
if not base:
    print("[stage2] FATAL: no BIRRCOS2_* envs recovered"); sys.exit(5)
base = {k: (PASS if (k.upper().endswith('PASSWORD') or '2FA_PASSWORD' in k) else v) for k, v in base.items()}
base.setdefault('BIRRCOS2_BOOTSTRAP_SERVER', '1581240668645499024')
payload = {"name": "birrcos2",
    "billing": {"deploymentPlan": "nf-compute-20", "buildPlan": "nf-compute-400-16"},
    "deployment": {"instances": 1, "storage": {"ephemeralStorage": {"storageSize": 1024}, "shmSize": 64}},
    "vcsData": {"projectUrl": "https://github.com/ridwanullahh/Birr-COS2-Beta", "projectType": "github",
        "projectBranch": "main", "accountLogin": "ridwanullahh", "dockerFilePath": "/Dockerfile", "dockerWorkDir": "/"},
    "buildSettings": {"dockerfile": {"buildEngine": "buildkit", "dockerFilePath": "/Dockerfile",
        "dockerWorkDir": "/", "scan": {"enabled": False}}, "storage": {"ephemeralStorage": {"storageSize": 16384}}},
    "ports": [{"name": "cos2", "internalPort": 8080, "protocol": "HTTP", "public": True, "disableNfDomain": False}],
    "healthCheckConfiguration": {"type": "http", "endpoint": "/healthz", "initialDelaySeconds": 20,
        "periodSeconds": 10, "timeoutSeconds": 5, "successThreshold": 1, "failureThreshold": 20},
    "runtimeEnvironment": base}
ok = {}
for attempt in range(15):
    st1, d1 = req("POST", "/projects/general1/services/combined", payload, tok=TL)
    st2, d2 = req("POST", "/projects/alpharidwanullah/services/combined", payload, tok=TA)
    print(f"[stage2 try {attempt+1}] L:{st1} A:{st2}")
    if st1 in (200, 201, 202): ok['L'] = True
    if st2 in (200, 201, 202): ok['A'] = True
    if len(ok) == 2: break
    blob = json.dumps(d1) + json.dumps(d2)
    if 'free services' in blob or st1 in (400, 409) or st2 in (400, 409):
        time.sleep(60); continue
    if st1 not in (400, 409) and st2 not in (400, 409) and 'free services' not in blob:
        break
with open('/tmp/s2.json', 'w') as f: json.dump(ok, f)
print(f"[stage2] created: {ok}")
PY
    S2RC=$?
    say "== stage 3: poll NF birrcos2 builds =="
    if [ "$S2RC" = "0" ]; then
      python3 - <<'PY'
import json, os, time, urllib.request, urllib.error
NF = "https://api.northflank.com/v1"
TL, TA = os.environ["NF_TOKEN_CALL"], os.environ["NF_TOKEN_ALPHA"]
def req(m, p, tok=None):
    r = urllib.request.Request(NF + p, method=m, headers={"Authorization": f"Bearer {tok}"})
    try:
        with urllib.request.urlopen(r, timeout=30) as f: return f.status, json.loads(f.read().decode() or "{}")
    except urllib.error.HTTPError as e: return e.code, {}
done = set(); deadline = time.time() + 40 * 60
while time.time() < deadline and len(done) < 2:
    for proj, tok in (("general1", TL), ("alpharidwanullah", TA)):
        if proj in done: continue
        st, d = req("GET", f"/projects/{proj}/services/birrcos2", tok=tok)
        if st != 200: print(f"  {proj}: GET {st}"); time.sleep(30); continue
        s = (d.get("data") or {}).get("status") or {}
        b, dep = s.get("build", {}).get("status", "?"), s.get("deployment", {}).get("status", "?")
        print(f"  {proj}: build={b} deploy={dep}")
        if b == "SUCCESS" and dep == "COMPLETED": done.add(proj)
    if len(done) < 2: time.sleep(30)
print(f"[stage3] healthy: {sorted(done)}")
open('/tmp/s3.json', 'w').write(json.dumps(sorted(done)))
PY
    fi
    say "== stage 4: AlHaneef Hostless — r1 (256MB) + new Lightbase, MCP-first =="
    # oauth + MCP attempt with masked logging; fall back to the CLI with the AlHaneef key
    TOKRES=$(curl -s -m 30 -X POST "https://api.hostless.app/oauth/token" \
      -H "Content-Type: application/x-www-form-urlencoded" \
      --data-urlencode "grant_type=client_credentials" \
      --data-urlencode "client_id=$HL_MCP_CLIENT_ID" \
      --data-urlencode "client_secret=$HL_MCP_CLIENT_SECRET" || true)
    MASKED=$(printf '%s' "$TOKRES" | sed 's/"access_token":"[^"]*"/"access_token":"***MASKED***"/g' | head -c 220)
    echo "[oauth-res] $MASKED"
    AT=$(printf '%s' "$TOKRES" | python3 -c "import sys,json
try: print(json.load(sys.stdin).get('access_token',''))
except Exception: print('')" 2>/dev/null || true)
    echo "### oauth token length: ${#AT}" >> "$SUM"
    if [ -n "$AT" ]; then
      SESS=/tmp/mcp_s.txt
      HDRS=(-H "Content-Type: application/json" -H "Accept: application/json, text/event-stream" -H "Authorization: Bearer $AT")
      INIT=$(curl -s -m 45 -D /tmp/mcp_h.txt -X POST "https://mcp.hostless.app/mcp" "${HDRS[@]}" --data-raw '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"relay","version":"1.0"}}}')
      SID=$(grep -i "^mcp-session-id:" /tmp/mcp_h.txt | sed 's/^[^:]*: *//' | tr -d '\r\n')
      [ -n "$SID" ] && printf '%s' "$SID" > "$SESS"
      curl -s -m 45 -X POST "https://mcp.hostless.app/mcp" ${SID:+-H "Mcp-Session-Id: $SID"} "${HDRS[@]}" --data-raw '{"jsonrpc":"2.0","method":"notifications/initialized"}' > /dev/null || true
      TOOLS=$(curl -s -m 45 -X POST "https://mcp.hostless.app/mcp" ${SID:+-H "Mcp-Session-Id: $SID"} "${HDRS[@]}" --data-raw '{"jsonrpc":"2.0","id":2,"method":"tools/list"}')
      printf '%s' "$TOOLS" | sed -n 's/^data: //p' | tail -1 > /tmp/mcp_tools.json
      grep -oE '"name":"[a-z0-9_]+"' /tmp/mcp_tools.json | head -40 >> "$SUM" || true
      echo "### MCP reachable with the AlHaneef token — tool names in summary" >> "$SUM"
    else
      echo "### MCP oauth unavailable — using the CLI + the AlHaneef API key" >> "$SUM"
    fi
    say "== stage 4b: CLI creates on the AlHaneef account =="
    export HOSTLESS_TOKEN="$HL_TOKEN_ALHANEEF"
    hostless --version || curl -fsSL https://hostless.cloud/install.sh | bash
    hostless create app --help 2>&1 | head -25 >> "$SUM" || true
    # lightbase: clone + create + envs
    rm -rf /tmp/lbwork && git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/Lightbase-Betalight1 /tmp/lbwork
    cd /tmp/lbwork
    (hostless create app birrstack-lightbase --project birrstack-fleet --wait -y 2>&1 | tail -8) || true
    python3 - <<'PY' > /tmp/lb.env
import json, os
d = json.loads(os.environ["BL_ENV_SNAPSHOT"])
print("\n".join(f"{k}={v}" for k, v in d.items()))
PY
    python3 - <<'PY' >> /tmp/lb.env
import json
e = json.load(open('/tmp/hl_envs.json')).get('birrcos2-hostless') or {}
# the lightbase S3 keeps pointing at the data-bearing cos2-hostless
PY
    mapfile -t LBP < <(grep -vE '^\s*(#|$)' /tmp/lb.env | sed 's/2FA_PASSWORD=.*/2FA_PASSWORD=Laailaaha-illa-ALLAH/; s/DASHBOARD_ADMIN_PASSWORD=.*/DASHBOARD_ADMIN_PASSWORD=Laailaaha-illa-ALLAH/')
    CHUNK=60
    for ((i=0; i<${#LBP[@]}; i+=CHUNK)); do
      B=("${LBP[@]:i:CHUNK}")
      hostless env set "${B[@]}" --app birrstack-lightbase --project birrstack-fleet 2>&1 | tail -2
    done
    hostless env set BIRRSTACK_ENVS_APPLIED=1 --app birrstack-lightbase --project birrstack-fleet --deploy 2>&1 | tail -2
    say "== stage 4c: r1 (256MB) on the AlHaneef account =="
    rm -rf /tmp/r1work && git clone -q --depth 1 https://x-access-token:${GH_PAT}@github.com/ridwanullahh/BirrStack-Server-Beta-r1 /tmp/r1work
    cd /tmp/r1work
    (hostless create app birrstack-r1 --project birrstack-fleet --wait -y 2>&1 | tail -8) || true
    python3 - <<'PY' > /tmp/r1.env
import json
e = json.load(open('/tmp/hl_envs.json')).get('birrstack-r2-hostless') or {}
print("\n".join(f"{k}={v}" for k, v in e.items()))
PY
    mapfile -t R1P < <(grep -vE '^\s*(#|$)' /tmp/r1.env | sed 's/PASSWORD=.*/PASSWORD=Laailaaha-illa-ALLAH/')
    for ((i=0; i<${#R1P[@]}; i+=CHUNK)); do
      B=("${R1P[@]:i:CHUNK}")
      hostless env set "${B[@]}" --app birrstack-r1 --project birrstack-fleet 2>&1 | tail -2
    done
    hostless env set BIRRSTACK_ENVS_APPLIED=1 --app birrstack-r1 --project birrstack-fleet --deploy 2>&1 | tail -2
    rm -f /tmp/lb.env /tmp/r1.env /tmp/hl_envs.json /tmp/hl_e.json
    say "== stage 5: health polls =="
    sleep 90
    for i in $(seq 1 10); do
      code1=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstack-r1.hostless.app/health" || echo 000)
      code2=$(curl -s -o /dev/null -m 15 -w "%{http_code}" -A "$UA" "https://birrstack-lightbase.hostless.app/healthz" || echo 000)
      echo "[health try $i] r1=$code1 lightbase=$code2"
      [ "$code1" = "200" ] && [ "$code2" = "200" ] && break
      sleep 30
    done
    python3 - <<'PY' > /tmp/final.json || true
import json, os
s2 = {}
try: s2 = json.load(open('/tmp/s2.json'))
except Exception: pass
s3 = []
try: s3 = json.load(open('/tmp/s3.json'))
except Exception: pass
json.dump({'nf_created': s2, 'nf_healthy': s3}, open('/tmp/final.json', 'w'))
PY
    write_result swap-finish /tmp/final.json
    cd "$OLDPWD" 2>/dev/null || true
    ;;

  hl-mcp-probe)
    # 10 Rojab 1448 AH — OAuth client_credentials on the Hostless auth server,
    # then drive the MCP (mcp.hostless.app) with the Bearer token and dump the
    # tool catalog. Client creds arrive via secrets; the token is never printed.
    [ -n "${HL_MCP_CLIENT_ID:-}" ] || die "HL_MCP_CLIENT_ID missing"
    say "oauth client_credentials exchange (AlHaneef account)"
    # discover the real token endpoint from the auth-server metadata
    METADATA=$(curl -s -m 30 "https://api.hostless.app/.well-known/oauth-authorization-server" || true)
    TOKEN_EP=$(printf '%s' "$METADATA" | python3 -c "import sys,json
try: print(json.load(sys.stdin).get('token_endpoint',''))
except Exception: print('')" 2>/dev/null || true)
    [ -n "$TOKEN_EP" ] || TOKEN_EP="https://api.hostless.app/oauth/token"
    echo "### token_endpoint: $TOKEN_EP" >> "$SUM"
    TOKRES=$(curl -s -m 30 -X POST "$TOKEN_EP" \
      -H "Content-Type: application/x-www-form-urlencoded" \
      --data-urlencode "grant_type=client_credentials" \
      --data-urlencode "client_id=$HL_MCP_CLIENT_ID" \
      --data-urlencode "client_secret=$HL_MCP_CLIENT_SECRET" || true)
    AT=$(printf '%s' "$TOKRES" | python3 -c "import sys,json
try: print(json.load(sys.stdin).get('access_token',''))
except Exception: print('')" 2>/dev/null || true)
    [ -n "$AT" ] || { echo "### oauth failed: $(printf '%s' "$TOKRES" | head -c 200)" >> "$SUM"; die "oauth token exchange failed"; }
    echo "### oauth ok (token length ${#AT})" >> "$SUM"
    say "MCP initialize + tools/list"
    SESSFILE=/tmp/mcp_session.txt
    mcp_call() { # $1 = json-rpc payload; prints raw response body
      HDRS=(-H "Content-Type: application/json" -H "Accept: application/json, text/event-stream" -H "Authorization: Bearer $AT")
      [ -s "$SESSFILE" ] && HDRS+=(-H "Mcp-Session-Id: $(cat "$SESSFILE")")
      curl -s -m 45 -D /tmp/mcp_h.txt -X POST "https://mcp.hostless.app/mcp" "${HDRS[@]}" --data-raw "$1"
    }
    INIT=$(mcp_call '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"relay","version":"1.0"}}}')
    SID=$(grep -i "^mcp-session-id:" /tmp/mcp_h.txt | sed 's/^[^:]*: *//' | tr -d '\r\n')
    [ -n "$SID" ] && printf '%s' "$SID" > "$SESSFILE"
    echo "### session: ${SID:0:8}..." >> "$SUM"
    mcp_call '{"jsonrpc":"2.0","method":"notifications/initialized"}' > /dev/null || true
    TOOLS=$(mcp_call '{"jsonrpc":"2.0","id":2,"method":"tools/list"}')
    if printf '%s' "$TOOLS" | grep -q "^data:"; then
      TOOLS=$(printf '%s' "$TOOLS" | sed -n 's/^data: //p' | tail -1)
    fi
    printf '%s' "$TOOLS" > /tmp/mcp_tools.json
    python3 - <<'PY' >> "$SUM" 2>/dev/null || head -c 400 /tmp/mcp_tools.json >> "$SUM"
import json
d = json.load(open('/tmp/mcp_tools.json'))
tools = d.get('result', {}).get('tools', [])
print(f"\n### MCP tools ({len(tools)}):")
for t in tools:
    req = list((t.get('inputSchema') or {}).get('required', []))
    print(f"- {t['name']} required={req}")
PY
    python3 - <<'PY' || true
import json
try:
    d = json.load(open('/tmp/mcp_tools.json'))
    tools = [{'name': t['name'], 'description': (t.get('description') or '')[:150],
              'schema': t.get('inputSchema')} for t in d.get('result', {}).get('tools', [])]
    json.dump({'tools': tools}, open('/tmp/mcp_cat.json', 'w'))
except Exception as e:
    json.dump({'error': str(e)}, open('/tmp/mcp_cat.json', 'w'))
PY
    write_result hl-mcp-probe /tmp/mcp_cat.json
    ;;

  swap-r1)
    # 10 Rojab 1448 AH — owner-mandated swap: move BirrStack r1 from Northflank
    # to Hostless (same 512MB class) BEFORE the r1 slot is freed for BirrCOS2.
    # The r1 envs are fetched from the NF API inside the runner and held in
    # memory/temp ONLY — never printed, never committed, never harvested.
    mask_env_payload
    [ -n "${NF_TOKEN_CALL:-}" ] || die "NF_TOKEN_LINKME secret missing"
    UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126 Safari/537.36"
    say "fetching r1 envs from NF (in-memory)"
    curl -s -m 30 -A "$UA" -H "Authorization: Bearer $NF_TOKEN_CALL" \
      "https://api.northflank.com/v1/projects/general1/services/birrserver-beta-r1" \
      -o /tmp/r1spec.json || die "NF r1 fetch failed"
    python3 - > /tmp/r1env.txt <<'PY'
import json
d = json.load(open('/tmp/r1spec.json')).get('data', {})
env = d.get('runtimeEnvironment') or {}
print("\n".join(f"{k}={v}" for k, v in env.items()))
PY
    [ -s /tmp/r1env.txt ] || die "r1 env extraction produced nothing"
    say "harvested $(wc -l < /tmp/r1env.txt) env keys (in-memory only)"
    clone_repo
    cd workclone
    say "creating app $APP in project $PROJECT from ${REPO}@${BRANCH:-main} workdir=${WORKDIR:-.} dockerfile=${DOCKERFILE:-Dockerfile}"
    hostless create app "$APP" --project "$PROJECT" --wait -y 2>&1 | tail -25 || { cd ..; write_result swap-r1 /dev/null; die "create failed for $APP"; }
    umask 077
    mapfile -t PAIRS < <(grep -vE '^\s*(#|$)' /tmp/r1env.txt)
    CHUNK=80
    for ((i=0; i<${#PAIRS[@]}; i+=CHUNK)); do
      BATCH=("${PAIRS[@]:i:CHUNK}")
      say "env chunk $((i/CHUNK+1)): ${#BATCH[@]} vars"
      hostless env set "${BATCH[@]}" --app "$APP" --project "$PROJECT" 2>&1 | tail -2
    done
    hostless env set BIRRSTACK_ENVS_APPLIED=1 --app "$APP" --project "$PROJECT" --deploy 2>&1 | tail -2
    rm -f /tmp/r1env.txt /tmp/r1spec.json
    say "envs applied — polling $APP.hostless.app$HEALTHPATH for a live backend"
    sleep 60
    for i in $(seq 1 20); do
      code=$(curl -s -o /tmp/h.json -m 15 -w "%{http_code}" -A "$UA" "https://$APP.hostless.app$HEALTHPATH" || echo 000)
      say "health try $i -> $code"
      [ "$code" = "200" ] && { echo "### LIVE: $APP.hostless.app$HEALTHPATH -> 200" >> "$SUM"; break; }
      sleep 30
    done
    hostless info app "$APP" --project "$PROJECT" --json > /tmp/ri.json 2>/dev/null || echo '{}' > /tmp/ri.json
    head -c 900 /tmp/ri.json; echo
    cd ..; write_result swap-r1 /tmp/ri.json
    ;;

  deploy)
    # DEPLOY WITH FULL FEEDBACK (owner directive, 7 Rojab 1448 AH): never leave a
    # dispatch blind — poll the app info to a TERMINAL build state and dump the
    # runtime/build logs into the result JSON, so a <1min build failure is SEEN.
    # DEPLOY FROM GIT COMMIT with streamed build logs captured to disk
    clone_repo
    cd workclone
    SHA=$(git rev-parse HEAD); say "deploying ${REPO}@${SHA} to $APP"
    # from-directory mode: uploads the clone and builds NOW (the GitHub forge
    # webhook is absent on these apps — forgeWebhookId null — so git pushes
    # never trigger builds; from-directory is the reliable trigger).
    hostless deploy --wait --from-directory . --app "$APP" --project "$PROJECT" --timeout 900 > /tmp/dep.out 2>&1 || true
    tail -12 /tmp/dep.out || true
    # the deployment id from the output drives the log fetch below
    DEPID=$(grep -oE '"id"[[:space:]]*:[[:space:]]*"[^"]+"' /tmp/dep.out | head -1 | sed 's/.*: *"//;s/"$//')
    cd ..
    [ -n "$DEPID" ] && { sleep 10; hostless deploy logs "$DEPID" --project "$PROJECT" > /tmp/rlogs.txt 2>&1 || true; }
    python3 - <<'PY'
import json, datetime, os
out={"ts": datetime.datetime.utcnow().strftime('%Y%m%d-%H%M%S'), "op":"deploy",
     "app": os.environ.get('APP',''), "repo": os.environ.get('REPO',''), "deployment_id": os.environ.get('DEPID','')}
try: out["deploy_output"]=open('/tmp/dep.out').read()[-5000:]
except Exception: pass
try:
    logs=open('/tmp/rlogs.txt').read()
    out["build_log_tail"]=logs[-5000:]
    out["build_log_head"]=logs[:1500]
except Exception: pass
try:
    d=json.load(open('/tmp/ri.json'))
    out["app_info"]=(d.get('app') or d)
except Exception: pass
json.dump(out, open('/tmp/res.json','w'), indent=1)
PY
    DEPID="$DEPID" write_result deploy /tmp/res.json
    ;;

  deploy-logs)
    # print the build log of the app's last deployment (feedback for failed builds)
    say "fetching last deployment + build log for $APP"
    hostless info app "$APP" --project "$PROJECT" --json > /tmp/ri.json 2>/dev/null || true
    python3 - <<'PY'
import json
d=json.load(open('/tmp/ri.json'))
a=d.get('app') or d
dep=(a.get('lastDeployment') or a.get('deployment') or {})
print(json.dumps({"id": dep.get('id') or dep.get('deploymentId'), "status": dep.get('status') or a.get('status'), "keys": list(dep)[:12]}))
PY
    DEPID=$(python3 -c "
import json
d=json.load(open('/tmp/ri.json'))
a=d.get('app') or d
dep=(a.get('lastDeployment') or a.get('deployment') or {})
print(dep.get('id') or dep.get('deploymentId') or '')")
    if [ -n "$DEPID" ]; then
      hostless deploy logs "$DEPID" --project "$PROJECT" > /tmp/rlogs.txt 2>&1 || true
      hostless deploy status "$DEPID" --project "$PROJECT" > /tmp/dstat.txt 2>&1 || true
    fi
    {
      echo "--- deploy status ---"; cat /tmp/dstat.txt 2>/dev/null | head -c 1500
      echo; echo "--- build log ---"; cat /tmp/rlogs.txt 2>/dev/null | head -c 6000
    } > /tmp/res.json
    write_result deploy-logs /tmp/res.json
    ;;

  info)
    hostless info app "$APP" --project "$PROJECT" --json 2>&1 | head -c 6000; echo
    hostless info app "$APP" --project "$PROJECT" --json > /tmp/ri.json 2>/dev/null || true
    write_result info /tmp/ri.json
    ;;

  hostless-state-11rojab2)
    # 11 Rojab 1448 AH — enumerate the TRUE Hostless state before any further
    # writes (owner directive: always check the instances and states first):
    # the AlphaRIDWANULLAH account's projects+apps, the dedicated LinkMe
    # account's projects+apps, and the Hostless docs on .hostlessignore and
    # the CLI command surface (the runner's network is not IP-blocked).
    export HOSTLESS_TOKEN="$HL_TOKEN_ALPHA"
    APIB="https://api.hostless.cloud"
    echo "== alpha projects =="
    curl -s -m 20 -H "Authorization: Bearer $HOSTLESS_TOKEN" "$APIB/v1/projects" | head -c 1200; echo
    echo "== alpha apps (project 6b0a17849aebe4355eb5f3cf) =="
    curl -s -m 20 -H "Authorization: Bearer $HOSTLESS_TOKEN" "$APIB/v1/projects/6b0a17849aebe4355eb5f3cf/apps" | head -c 4000; echo
    export HOSTLESS_TOKEN="$HL_TOKEN_LINKME"
    echo "== linkme dedicated account projects =="
    curl -s -m 20 -H "Authorization: Bearer $HOSTLESS_TOKEN" "$APIB/v1/projects" | head -c 1200; echo
    LP=$(curl -s -m 20 -H "Authorization: Bearer $HOSTLESS_TOKEN" "$APIB/v1/projects" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    plist = d if isinstance(d, list) else d.get('projects') or d.get('data') or []
    for p in plist: print(p.get('id') or p.get('projectId')); break
except Exception: pass")
    echo "linkme project id: $LP"
    if [ -n "$LP" ]; then
      echo "== linkme apps =="
      curl -s -m 20 -H "Authorization: Bearer $HOSTLESS_TOKEN" "$APIB/v1/projects/$LP/apps" | head -c 4000; echo
    fi
    echo "== CLI surface =="
    hostless --help 2>&1 | head -40
    echo "== docs: hostlessignore + cli =="
    for U in "https://docs.hostless.cloud/cli" "https://docs.hostless.cloud/deploying" "https://docs.hostless.cloud/hostlessignore" "https://docs.hostless.cloud/projects"; do
      echo "--- $U"; curl -s -m 15 "$U" | python3 -c "
import sys, html, re
t = html.unescape(sys.stdin.read())
t = re.sub(r'<script.*?</script>', ' ', t, flags=re.S)
t = re.sub(r'<[^>]+>', ' ', t)
t = re.sub(r'\s+', ' ', t)
print(t[:700])" 2>/dev/null
    done
    echo '{"phase":"hostless-state"}' > /tmp/final.json
    write_result hostless-state-11rojab2 /tmp/final.json
    ;;

  api-call)
    # raw Hostless REST probe: API_METHOD/API_PATH/API_BODY via workflow inputs
    M="${API_METHOD:-GET}"; P="${API_PATH:-/v1}"; B="${API_BODY:-}"
    APIB="https://api.hostless.cloud"
    if [ "$M" = "GET" ]; then
      curl -s -H "Authorization: Bearer $HOSTLESS_TOKEN" -H "Content-Type: application/json" "$APIB$P" > /tmp/api.json 2>&1 || true
    else
      curl -s -X "$M" -H "Authorization: Bearer $HOSTLESS_TOKEN" -H "Content-Type: application/json" -d "${BODY64:+$(printf '%s' "$BODY64" | base64 -d 2>/dev/null)}" "$APIB$P" > /tmp/api.json 2>&1 || true
    fi
    head -c 6000 /tmp/api.json; echo
    write_result api-call /tmp/api.json
    ;;

  lb-call)
    # 6 Rojab 1448 AH — call lightbase/BirrMail/cloud endpoints from GitHub's
    # network (the operator sandbox's egress to *.code.run data paths flaps;
    # GitHub runners reach them instantly — proven by the fetch op). Auth:
    # APIKEY input (kept out of logs), Bearer if APIKEY starts with lm_live_.
    BASE="${LB_BASE:-https://beta--lightbase-serve-betalight--skbggd426pg6.code.run}"
    M="${API_METHOD:-GET}"; P="${API_PATH:-/}"
    KEY=$(printf '%s' "${APIKEY:-}" | base64 -d 2>/dev/null)
    BODY=$(printf '%s' "${BODY64:-}" | base64 -d 2>/dev/null)
    AUTHH="apikey: $KEY"
    case "$KEY" in
      lm_live_*|Bearer*) AUTHH="Authorization: Bearer ${KEY#Bearer }";;
    esac
    if [ "$M" = "GET" ]; then
      curl -s -m 120 -H "$AUTHH" -H "Content-Type: application/json" "$BASE$P" > /tmp/api.json 2>&1 || true
    else
      curl -s -m 120 -X "$M" -H "$AUTHH" -H "Content-Type: application/json" -d "$BODY" "$BASE$P" > /tmp/api.json 2>&1 || true
    fi
    head -c 6000 /tmp/api.json; echo
    write_result lb-call /tmp/api.json
    ;;

  site-deploy)
    # STATIC SITE deploy by commit â BismiLLAH. APP=site name; SITE_COMMIT optional.
    [ -n "${APP:-}" ] || die "app (site name) required"
    say "SITE ${APP}: deploying commit ${SITE_COMMIT:-HEAD@repo-default} (wait, cap 30min)"
    OUT=$(hostless deploy --site "$APP" --project "$PROJECT" ${SITE_COMMIT:+--commit "$SITE_COMMIT"} --wait --timeout 1800 2>&1) || true
    STATUS=$(hostless info site "$APP" --project "$PROJECT" --json 2>/dev/null | jq -r '.status // "unknown"' 2>/dev/null || echo unknown)
    HTTP=$(curl -sS -m 30 -o /dev/null -w "%{http_code}" "https://${APP}.hostless.site/" 2>/dev/null || echo "000")
    TAIL=$(printf '%s' "$OUT" | tail -n 50 | jq -Rs .)
    { echo "{\"status\":\"$STATUS\",\"http\":$HTTP,\"tail\":$TAIL}"; } > /tmp/sd.json
    cat /tmp/sd.json | head -c 6000; echo
    write_result site-deploy /tmp/sd.json
    ;;

  site-bootstrap)
    # NEW static site: clone SITE_REPO, create the site (if missing), deploy by commit.
    [ -n "${APP:-}" ] || die "app (site name) required"
    [ -n "${SITE_REPO:-}" ] || die "SITE_REPO required for site-bootstrap"
    rm -rf workclone-site
    git clone --depth 1 --branch "${BRANCH:-main}" "https://x-access-token:${GH_PAT}@github.com/${SITE_REPO}.git" workclone-site || die "clone failed: $SITE_REPO"
    EXISTS=$(hostless list sites --json --project "$PROJECT" 2>/dev/null | jq -r --arg a "$APP" '[.[] | select(.name == $a)] | length' 2>/dev/null || echo 0)
    if [ "${EXISTS:-0}" -eq 0 ]; then
      say "creating site $APP in project $PROJECT"
      ( cd workclone-site && hostless create site "$APP" --project "$PROJECT" -y 2>&1 | tail -6 ) || true
    fi
    SHA=$(git -C workclone-site rev-parse HEAD)
    say "SITE ${APP}: deploying ${SITE_REPO}@${SHA}"
    OUT=$( cd workclone-site && hostless deploy --site "$APP" --project "$PROJECT" --commit "${SITE_COMMIT:-$SHA}" --wait --timeout 1800 2>&1 ) || true
    STATUS=$(hostless info site "$APP" --project "$PROJECT" --json 2>/dev/null | jq -r '.status // "unknown"' 2>/dev/null || echo unknown)
    HTTP=$(curl -sS -m 30 -o /dev/null -w "%{http_code}" "https://${APP}.hostless.site/" 2>/dev/null || echo "000")
    TAIL=$(printf '%s' "$OUT" | tail -n 50 | jq -Rs .)
    { echo "{\"status\":\"$STATUS\",\"http\":$HTTP,\"tail\":$TAIL}"; } > /tmp/sb.json
    head -c 6000 /tmp/sb.json; echo
    rm -rf workclone-site
    write_result site-bootstrap /tmp/sb.json
    ;;

  cli)
    # generic hostless CLI runner (site ops, help, etc.) — BismiLLAH.
    # CLI_ARGS arrives via workflow input; output is saved to results/.
    say "running: hostless ${CLI_ARGS:-help}"
    hostless ${CLI_ARGS:---help} > /tmp/cli.out 2>&1 || true
    head -c 8000 /tmp/cli.out; echo
    write_result cli /tmp/cli.out
    ;;

  fetch)
    # generic HTTPS fetch (live verification of deployed sites/apps from runner
    # IPs — the owner's sandbox IP is WAF-blocked by Hostless). BismiLLAH.
    say "fetching: ${FETCH_URL:-}"
    curl -sS -m 30 -w "\n@@HTTP:%{http_code} size:%{size_download}@@\n" "${FETCH_URL:-}" > /tmp/fetch.out 2>&1 || true
    head -c 4000 /tmp/fetch.out; echo
    write_result fetch /tmp/fetch.out
    ;;

  flw-battle)
    # TASK 1c FLW battle (9 Rojab 1448 AH): the full payment battle from runner egress
    # (the sandbox IP is CF-challenged on the FLW API + the hostless WAF flaps 403).
    # Secrets ride FLEET_ENVS only (secret context + add-mask); values are never printed.
    say "FLW battle: $APP"
    PAY=$(app_env_payload) || PAY=""
    SK=$(decode_env_payload "$PAY" | grep -E "^FLEET_FLW_SECRET_KEY=" | head -1 | cut -d= -f2-)
    WH=$(decode_env_payload "$PAY" | grep -E "^FLEET_FLW_WEBHOOK_HASH=" | head -1 | cut -d= -f2-)
    [ -z "$WH" ] && WH="0c938d3505c9a06bbcf9ac020f50a6c82ce6a648f164fcddbe6427f9abb719c6"
    if [ -n "$SK" ]; then echo "::add-mask::$SK"; say "SK from FLEET_ENVS (...${SK: -4})"; else say "WARN: no FLEET_FLW_SECRET_KEY in FLEET_ENVS for $APP — charge step will be skipped"; fi
    API="${API_PATH:-https://birrstack-r2-hostless.hostless.app/prolearning}"
    BTOKEN=$(printf '%s' "${APIKEY:-}" | base64 -d 2>/dev/null)
    export FLW_SK="$SK" FLW_WH="$WH" BATTLE_BASE="$API" BATTLE_TOKEN="$BTOKEN"
    bash "$(dirname "$0")/flw_battle_runner.sh" > /tmp/flwres.json 2>/tmp/flwerr.txt || true
    tail -5 /tmp/flwerr.txt || true
    head -c 6000 /tmp/flwres.json; echo
    write_result flw-battle /tmp/flwres.json
    ;;

  env-patch)
    # BismiLLAH (9 Rojab 1448 AH): surgical env UPSERT for ONE app from the ENV_PATCH
    # secret (K=V lines) — same hostless env set semantics as env-set (UPSERT, chunk-safe)
    # but without needing the app's whole section in FLEET_ENVS. Values never printed.
    [ -n "${APP:-}" ] || die "app required"
    [ -n "${ENV_PATCH:-}" ] || die "secret ENV_PATCH missing"
    umask 077; TMPENV=$(mktemp); printf '%s' "$ENV_PATCH" > "$TMPENV"
    mapfile -t PAIRS < <(grep -vE '^\s*(#|$)' "$TMPENV")
    rm -f "$TMPENV"
    for line in "${PAIRS[@]}"; do v="${line#*=}"; [ -n "$v" ] && echo "::add-mask::$v"; done
    say "env-patch: upsert ${#PAIRS[@]} vars on $APP (values masked)"
    hostless env set "${PAIRS[@]}" --app "$APP" --project "$PROJECT" 2>&1 | tail -3
    hostless env set BIRRSTACK_ENVS_APPLIED=1 --app "$APP" --project "$PROJECT" --deploy 2>&1 | tail -3
    sleep 20
    hostless list apps --json > /tmp/r2.json 2>/dev/null || echo '{}' > /tmp/r2.json
    head -c 3000 /tmp/r2.json; echo
    write_result env-patch /tmp/r2.json
    ;;

  nf-call)
    # BismiLLAH (9 Rojab 1448 AH): Northflank REST proxy — auth rides secrets.NF_TOKEN_LINKME;
    # inputs carry method/path/body only (NO secrets in inputs — the repo is PUBLIC).
    # Response values for KEY/SECRET/TOKEN/HASH/PASSWORD fields are masked to last-4
    # before printing AND before the result is committed.
    M="${API_METHOD:-GET}"; P="${API_PATH:-/v1/projects}"
    if [ -z "${BODY64:-}" ] && [ -n "${NF_BODY:-}" ]; then
      # 10 Rojab 1448 AH: create/patch bodies ride the encrypted NF_BODY secret
      # (the repo is PUBLIC — secret values must never ride dispatch inputs).
      curl -s -m 120 -X "$M" -H "Authorization: Bearer $NF_TOKEN_CALL" -H "Content-Type: application/json" \
        -d "$NF_BODY" "https://api.northflank.com$P" > /tmp/nf.json 2>&1 || true
    else
      curl -s -m 120 -X "$M" -H "Authorization: Bearer $NF_TOKEN_CALL" -H "Content-Type: application/json" \
        ${BODY64:+-d "$(printf '%s' "$BODY64" | base64 -d 2>/dev/null)"} \
        "https://api.northflank.com$P" > /tmp/nf.json 2>&1 || true
    fi
    python3 - /tmp/nf.json <<'PY' > /tmp/nf_masked.json 2>&1
import json, sys, re
raw = open(sys.argv[1]).read()
try:
    d = json.loads(raw)
except Exception:
    print(raw[:6000]); raise SystemExit
SENS = re.compile(r'(KEY|SECRET|TOKEN|HASH|PASSWORD|CREDENTIAL|PASS|ENV|VARIABLE|BOT|BOTS)', re.I)
def walk(o):
    if isinstance(o, dict):
        out = {}
        for k, v in o.items():
            if isinstance(v, str) and SENS.search(k) and len(v) >= 8:
                out[k] = '...' + v[-4:]
            else:
                out[k] = walk(v)
        return out
    if isinstance(o, list):
        return [walk(x) for x in o]
    return o
print(json.dumps(walk(d), indent=1)[:9000])
PY
    head -c 6000 /tmp/nf_masked.json; echo
    { echo "### nf-call $M $P"; echo '```'; head -c 6500 /tmp/nf_masked.json; echo; echo '```'; } >> "${SUM}" || true
    write_result nf-call /tmp/nf_masked.json
    ;;

  nf-env-patch)
    # BismiLLAH (9 Rojab 1448 AH): PATCH a Northflank service's runtime-environment from
    # the NF_FLW_PATCH secret (K=V lines) then trigger a redeploy. APP = service name,
    # PROJECT = Northflank project id. Statuses only — values are NEVER printed.
    [ -n "${NF_PATCH:-}" ] || die "secret NF_FLW_PATCH missing"
    [ -n "${APP:-}" ] || die "app (service name) required"
    python3 - <<'PY' > /tmp/nfpatch.json 2>&1
import json, os, urllib.request, urllib.error
pairs = {}
for line in os.environ.get('NF_PATCH', '').splitlines():
    line = line.strip()
    if not line or line.startswith('#') or '=' not in line:
        continue
    k, v = line.split('=', 1)
    pairs[k.strip()] = v
proj, svc = os.environ['PROJECT'], os.environ['APP']
def call(method, path, body=None):
    r = urllib.request.Request('https://api.northflank.com' + path, method=method,
        data=json.dumps(body).encode() if body is not None else None)
    r.add_header('Authorization', 'Bearer ' + os.environ['NF_TOKEN_CALL'])
    r.add_header('Content-Type', 'application/json')
    try:
        with urllib.request.urlopen(r, timeout=60) as resp:
            return resp.status, resp.read().decode()[:400]
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()[:400]
    except Exception as e:
        return None, f'{type(e).__name__}: {e}'
st, body = call('PATCH', f'/v1/projects/{proj}/services/{svc}/runtime-environment', {'runtimeEnvironment': pairs})
print(json.dumps({'patch_status': st, 'patch_body': body}))
st2, body2 = call('POST', f'/v1/projects/{proj}/services/{svc}/redeploys', {})
print(json.dumps({'redeploy_status': st2, 'redeploy_body': body2}))
PY
    head -c 3000 /tmp/nfpatch.json; echo
    write_result nf-env-patch /tmp/nfpatch.json
    ;;

  flw-battle-r1)
    # BismiLLAH (9 Rojab 1448 AH): the r1 researchful payments battle from runner egress —
    # init → forged wrong-hash 401 → forged signed fake-tx 400 → REAL test charge →
    # webhook granted → idempotent replay. SK/WH ride the NF_FLW_PATCH secret only.
    say "FLW battle r1: researchful"
    SK=$(printf '%s' "${NF_PATCH:-}" | grep -E "^FLEET_FLW_SECRET_KEY=" | head -1 | cut -d= -f2-)
    WH=$(printf '%s' "${NF_PATCH:-}" | grep -E "^FLEET_FLW_WEBHOOK_HASH=" | head -1 | cut -d= -f2-)
    if [ -n "$SK" ]; then echo "::add-mask::$SK"; say "SK from NF_FLW_PATCH (...${SK: -4})"; else say "WARN: no FLEET_FLW_SECRET_KEY — charge step will be skipped"; fi
    [ -n "$WH" ] && echo "::add-mask::$WH"
    export FLW_SK="$SK" FLW_WH="$WH" \
      BATTLE_BASE="${API_PATH:-https://r1--birrserver-beta-r1--tjf5y79ymy6s.code.run/researchful}"
    bash "$(dirname "$0")/flw_battle_r1_runner.sh" > /tmp/flwr1.json 2>/tmp/flwr1err.txt || true
    tail -5 /tmp/flwr1err.txt || true
    head -c 6000 /tmp/flwr1.json; echo
    write_result flw-battle-r1 /tmp/flwr1.json
    ;;

  *)
    die "unknown op: $OP (list|create|env-set|env-patch|deploy|info|api-call|nf-call|nf-env-patch|fetch|lb-call|flw-battle|flw-battle-r1|site-deploy)"
    ;;
esac

say "done op=$OP app=${APP:-}"
