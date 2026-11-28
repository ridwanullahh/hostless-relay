#!/usr/bin/env bash
# fleet-split-bulk.sh — ONE bulk pass for the fleet API backend split. BismiLLAH.
# Phase "sites": redeploy hadithgems + quransimple static sites with --wait and
#                capture the LAST build-log lines (the honest failure reason).
# Phase "apps":  for each platform app (20): create-if-missing (from its pair
#                repo, honoring hostless.yaml), env-set the COMPLETE merged set
#                from FLEET_ENVS (upsert-only, never a wipe), deploy --wait,
#                then HTTPS health-verify from the runner.
# All values masked; only statuses/URLs recorded. Results → results/fleet-split-<ts>.json
set -uo pipefail

say() { echo "[fleet-split] $*"; }

for c in hostless git jq curl; do command -v "$c" >/dev/null || { echo "missing tool: $c"; exit 1; }; done
[ -n "${HOSTLESS_TOKEN:-}" ] || { echo "HOSTLESS_TOKEN secret missing"; exit 1; }

TS=$(date -u +%Y%m%d-%H%M%S)
RESULT="results/fleet-split-${TS}.json"
mkdir -p results
SUMMARY=/tmp/fleet-split-summary.jsonl
: > "$SUMMARY"

record() { # record <kind> <name> <status> <detail-json-string>
  printf '{"kind":"%s","name":"%s","status":"%s","detail":%s}\n' "$1" "$2" "$3" "$4" >> "$SUMMARY"
}

# ── mask helper: never echo env values ──
mask_env_key() {
  local KEY="$1"
  local pay; pay=$(printf '%s' "${FLEET_ENVS:-}" | jq -r --arg app "$KEY" '.[$app] // ""') || return 0
  [ -n "$pay" ] || return 0
  printf '%s' "$pay" | base64 -d 2>/dev/null | gunzip -c 2>/dev/null | while IFS= read -r line; do
    case "$line" in ''|\#*) continue;; esac
    v="${line#*=}"
    [ -n "$v" ] && echo "::add-mask::$v"
  done
}

deploy_site() { # deploy_site <name> <commit-sha>
  local NAME="$1" SHA="$2"
  say "SITE ${NAME}: deploying commit ${SHA} (wait, cap 20min)"
  local OUT
  OUT=$(hostless deploy --site "$NAME" --project "$SITES_PROJECT" --commit "$SHA" --wait --timeout 1200 2>&1 | tail -c 6000) || true
  local STATUS TAIL
  STATUS=$(hostless info site "$NAME" --project "$SITES_PROJECT" --json 2>/dev/null | jq -r '.status // "unknown"' 2>/dev/null || echo unknown)
  TAIL=$(printf '%s' "$OUT" | tail -n 40 | jq -Rs .)
  local HTTP
  HTTP=$(curl -sS -m 30 -o /dev/null -w "%{http_code}" "https://${NAME}.hostless.site/" 2>/dev/null || echo "000")
  record "site" "$NAME" "$STATUS" "{\"http\":${HTTP},\"log_tail\":${TAIL}}"
  say "SITE ${NAME}: status=${STATUS} http=${HTTP}"
}

deploy_app() { # deploy_app <app> <repo-fullname> <env-key-SVC-NAME>
  local APP="$1" REPO="$2" ENVKEY="$3"
  mask_env_key "$ENVKEY"

  # 1) does the app already exist?
  local EXISTS
  EXISTS=$(hostless list apps --json --project "$PROJECT" 2>/dev/null | jq -r --arg a "$APP" '[.[] | select(.name == $a)] | length' 2>/dev/null || echo 0)
  if [ "${EXISTS:-0}" -eq 0 ]; then
    say "APP ${APP}: not found — cloning ${REPO} and creating from hostless.yaml"
    rm -rf "workclone-${APP}"
    if ! git clone --depth 1 "https://x-access-token:${GH_PAT}@github.com/${REPO}.git" "workclone-${APP}" >/dev/null 2>&1; then
      record "app" "$APP" "clone-failed" "\"${REPO}\""
      say "APP ${APP}: CLONE FAILED"
      return
    fi
    git -C "workclone-${APP}" remote set-url origin "https://github.com/${REPO}.git"
    local CREATE_OUT
    CREATE_OUT=$( cd "workclone-${APP}" && hostless create app "$APP" --project "$PROJECT" -y 2>&1 | tail -8 ) || true
    rm -rf "workclone-${APP}"
    local STILL_MISSING
    STILL_MISSING=$(hostless list apps --json --project "$PROJECT" 2>/dev/null | jq -r --arg a "$APP" '[.[] | select(.name == $a)] | length' 2>/dev/null || echo 0)
    if [ "${STILL_MISSING:-0}" -eq 0 ]; then
      record "app" "$APP" "create-failed" "$(printf '%s' "$CREATE_OUT" | tail -n 6 | jq -Rs .)"
      say "APP ${APP}: CREATE FAILED — ${CREATE_OUT}"
      return
    fi
    say "APP ${APP}: created"
  else
    say "APP ${APP}: exists — skipping create"
  fi

  # 2) env-set (complete merged set, upsert-only) — FLEET_ENVS is keyed by SERVICE name
  local PAY
  PAY=$(printf '%s' "${FLEET_ENVS:-}" | jq -r --arg app "$ENVKEY" '.[$app] // ""') || true
  if [ -n "$PAY" ]; then
    umask 077; TMPENV=$(mktemp)
    printf '%s' "$PAY" | base64 -d 2>/dev/null | gunzip -c 2>/dev/null > "$TMPENV"
    mapfile -t PAIRS < <(grep -vE '^\s*(#|$)' "$TMPENV")
    rm -f "$TMPENV"
    say "APP ${APP}: setting ${#PAIRS[@]} env vars (upsert, values masked)"
    hostless env set "${PAIRS[@]}" --app "$APP" --project "$PROJECT" >/dev/null 2>&1 || say "APP ${APP}: env-set returned nonzero (continuing)"
  else
    say "APP ${APP}: NO ENV PAYLOAD in FLEET_ENVS for key ${ENVKEY} — recording honestly"
    record "app" "$APP" "no-env-payload" "\"${ENVKEY}\""
  fi

  # 3) deploy --wait (cap 12 min each)
  say "APP ${APP}: deploying (wait, cap 12min)"
  hostless deploy --wait --app "$APP" --project "$PROJECT" --timeout 720 >/dev/null 2>&1 || true

  # 4) verify
  local STATUS URL HEALTH INFO
  INFO=$(hostless info app "$APP" --project "$PROJECT" --json 2>/dev/null || echo '{}')
  STATUS=$(printf '%s' "$INFO" | jq -r '.status // "unknown"' 2>/dev/null || echo unknown)
  URL=$(printf '%s' "$INFO" | jq -r '.url // empty' 2>/dev/null || echo "")
  if [ -n "$URL" ]; then
    HEALTH=$(curl -sS -m 30 -o /dev/null -w "%{http_code}" "${URL}/health" 2>/dev/null || echo "000")
  else
    HEALTH="no-url"
  fi
  record "app" "$APP" "$STATUS" "{\"health\":\"${HEALTH}\",\"url\":\"${URL:-}\"}"
  say "APP ${APP}: status=${STATUS} health=${HEALTH} url=${URL:-none}"
}

PHASE="${PHASE:-all}"

if [ "$PHASE" = "sites" ] || [ "$PHASE" = "all" ]; then
  say "── PHASE SITES ──"
  deploy_site hadithgems 97c5b67dd3e2329bc2cebaeed105f5bc1da351c0
  deploy_site quransimple 8c6f0911c04c82bd99c6ec4ca0b9de10ce4b3cc2
fi

if [ "$PHASE" = "apps" ] || [ "$PHASE" = "all" ]; then
  say "── PHASE APPS (20 platforms — env key = service name) ──"
  deploy_app mj-api        ridwanullahh/MuslimJambite-BirrStack-Pair        mj-api
  deploy_app pl-api        ridwanullahh/Prolearning-BirrStack-Pair-Beta     pl-api
  deploy_app bv-api        ridwanullahh/BirrVideogen-BirrStack-Pair-Beta    bv-api
  deploy_app cc-api        ridwanullahh/CareConnect-BirrStack-Pair-Beta     cc-api
  deploy_app ga-api        ridwanullahh/Go-Audioly-BirrStack-Pair-Beta      ga-api
  deploy_app bb-api        ridwanullahh/BirrBooks-BirrStack-Pair            bb-api
  deploy_app bc-api        ridwanullahh/BirrClass-BirrStack-Pair            bc-api
  deploy_app pd-api        ridwanullahh/Prodesign-BirrStack-Pair            pd-api
  deploy_app rf-api        ridwanullahh/Researchful-BirrStack-Pair          rf-api
  deploy_app kb-api        ridwanullahh/KaatibAI-BirrStack-Pair             kb-api
  deploy_app bp-api        ridwanullahh/BirrPubs-Beta                       bp-api
  deploy_app bpl-api       ridwanullahh/BirrPubs-Lab-Beta                   bpl-api
  deploy_app bq-api        ridwanullahh/BirrQuotes-BirrStack-Pair           bq-api
  deploy_app br-api        ridwanullahh/Birr-Recharge-Beta-BirrStack        br-api
  deploy_app bt-api        ridwanullahh/Birr-Teachers-Teaching-Aids-Beta-   bt-api
  deploy_app ah-api        ridwanullahh/Alhaneef-Institute-BirrStack-Pair   ah-api
  deploy_app iq-api        ridwanullahh/Iqroh-Beta-BirrStack                iq-api
  deploy_app lg-api        ridwanullahh/Lughoh-BirrStack                    lg-api
  deploy_app btr-api       ridwanullahh/BirrTranslation-BirrStack-Pair-Beta btr-api
  deploy_app ar-api        ridwanullahh/BirrStack-AIRouter-Pair             ar-api
fi

say "writing summary: $RESULT"
{
  echo "{ \"ts\":\"$TS\", \"phase\":\"$PHASE\", \"project\":\"$PROJECT\", \"results\": ["
  cat "$SUMMARY" | head -c 60000
  echo "] }"
} > "$RESULT" 2>/dev/null || cp "$SUMMARY" "$RESULT"
say "done"
