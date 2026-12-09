#!/usr/bin/env bash
# Submits a Podstack job from a GitHub workflow, streams its logs and exits with the job's outcome.
set -euo pipefail

API="${PODSTACK_API_BASE%/}"
[ -n "${PODSTACK_API_KEY:-}" ] || { echo "::error::api-key is required"; exit 1; }
command -v jq >/dev/null || { echo "::error::jq is required on the runner"; exit 1; }
echo "::add-mask::${PODSTACK_API_KEY}"

call() { # method path [body]
  local args=(-sS -X "$1" -H "Authorization: Bearer ${PODSTACK_API_KEY}" -H "Accept: application/json" -w '\n%{http_code}')
  [ $# -ge 3 ] && args+=(-H "Content-Type: application/json" --data-binary "$3")
  local out code
  out=$(curl "${args[@]}" "${API}/$2") || return 1
  code="${out##*$'\n'}"
  BODY="${out%$'\n'*}"
  [ "$code" -ge 200 ] && [ "$code" -lt 300 ]
}

name="${INPUT_NAME:-}"
if [ -z "$name" ]; then
  name="$(printf '%s' "${GITHUB_REPOSITORY##*/}-${GITHUB_RUN_ID:-run}" | tr -c 'A-Za-z0-9_.-' '-' | cut -c1-60)"
fi

script="$INPUT_SCRIPT"
env_json='{}'
if [ "${INPUT_CHECKOUT:-true}" = "true" ] && [ -n "${GITHUB_REPOSITORY:-}" ]; then
  # The clone token reaches git through GIT_CONFIG_* variables: not on a command line, not in .git/config.
  read -r -d '' prefix <<'SH' || true
set -e
command -v git >/dev/null 2>&1 || { (apt-get update -qq && apt-get install -y -qq git) >/dev/null 2>&1 || true; }
mkdir -p /workspace && cd /workspace
if [ -n "${PODSTACK_CHECKOUT_TOKEN:-}" ]; then
  auth=$(printf 'x-access-token:%s' "$PODSTACK_CHECKOUT_TOKEN" | base64 | tr -d '\n')
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="http.${PODSTACK_GIT_SERVER}/.extraheader" GIT_CONFIG_VALUE_0="AUTHORIZATION: basic $auth" \
    git clone --quiet --no-checkout "${PODSTACK_GIT_SERVER}/${PODSTACK_GIT_REPOSITORY}.git" repo
  cd repo
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="http.${PODSTACK_GIT_SERVER}/.extraheader" GIT_CONFIG_VALUE_0="AUTHORIZATION: basic $auth" \
    git fetch --quiet --depth 1 origin "$PODSTACK_GIT_SHA"
  unset auth
else
  git clone --quiet --no-checkout "${PODSTACK_GIT_SERVER}/${PODSTACK_GIT_REPOSITORY}.git" repo
  cd repo
  git fetch --quiet --depth 1 origin "$PODSTACK_GIT_SHA"
fi
unset PODSTACK_CHECKOUT_TOKEN
git checkout --quiet "$PODSTACK_GIT_SHA"
echo "Checked out ${PODSTACK_GIT_REPOSITORY} at ${PODSTACK_GIT_SHA}"
set +e
SH
  script="${prefix}
${script}"
  env_json=$(jq -n \
    --arg server "${GITHUB_SERVER_URL:-https://github.com}" \
    --arg repo "$GITHUB_REPOSITORY" \
    --arg sha "${GITHUB_SHA:-HEAD}" \
    --arg token "${INPUT_CHECKOUT_TOKEN:-}" \
    '{PODSTACK_GIT_SERVER: $server, PODSTACK_GIT_REPOSITORY: $repo, PODSTACK_GIT_SHA: $sha} + (if $token == "" then {} else {PODSTACK_CHECKOUT_TOKEN: $token} end)')
fi

secrets_json=$(jq -n --arg s "${INPUT_SECRETS:-}" '$s | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(length > 0))')
body=$(jq -n \
  --arg name "$name" --arg gpu "$INPUT_GPU_TYPE" --arg image "${INPUT_IMAGE:-pytorch/pytorch:latest}" \
  --arg script "$script" --argjson timeout "${INPUT_TIMEOUT:-3600}" \
  --argjson env "$env_json" --argjson secrets "$secrets_json" \
  '{name: $name, gpu_type: $gpu, image: $image, script: $script, timeout_seconds: $timeout, env: $env}
   + (if ($secrets | length) > 0 then {secrets: $secrets} else {} end)')

if ! call POST jobs "$body"; then
  echo "::error::Podstack refused the job: $(echo "$BODY" | jq -r '.error.message // .error // .message // .' 2>/dev/null || echo "$BODY")"
  exit 1
fi
job_id=$(echo "$BODY" | jq -r '.id // .job_id // .data.id // empty')
[ -n "$job_id" ] || { echo "::error::Podstack did not return a job id: $BODY"; exit 1; }
echo "job-id=$job_id" >> "$GITHUB_OUTPUT"
echo "Podstack job $job_id submitted on $INPUT_GPU_TYPE"

if [ "${INPUT_WAIT:-true}" != "true" ]; then
  echo "status=queued" >> "$GITHUB_OUTPUT"
  exit 0
fi

cancel() {
  echo "Workflow cancelled: cancelling Podstack job $job_id"
  call POST "jobs/$job_id/cancel" '{}' || true
  exit 1
}
trap cancel INT TERM

printed=0
status="queued"
echo "::group::Job logs"
while :; do
  if call GET "jobs/$job_id/logs"; then
    text=$(echo "$BODY" | jq -r '
      if type == "string" then .
      elif type == "array" then map(if type == "string" then . else (.text // .data // .line // .message // "") end) | join("")
      elif (.logs | type) == "string" then .logs
      elif (.data | type) == "array" then .data | map(if type == "string" then . else (.text // .data // .line // .message // "") end) | join("")
      elif (.data | type) == "string" then .data
      elif (.text | type) == "string" then .text
      elif (.lines | type) == "array" then .lines | map(if type == "string" then . else (.text // "") end) | join("")
      else "" end' 2>/dev/null || true)
    if [ "${#text}" -gt "$printed" ]; then
      printf '%s' "${text:$printed}"
      printed=${#text}
    fi
  fi
  if call GET "jobs/$job_id"; then
    status=$(echo "$BODY" | jq -r '.status // "unknown"')
    cost=$(echo "$BODY" | jq -r '.attributed_cost_usd // .cost_usd // empty')
    case "$status" in
      queued|assigned|running|pending|starting) ;;
      *) break ;;
    esac
  fi
  sleep 10
done
echo
echo "::endgroup::"
echo "status=$status" >> "$GITHUB_OUTPUT"
[ -n "${cost:-}" ] && echo "cost-usd=$cost" >> "$GITHUB_OUTPUT"
echo "Podstack job $job_id finished: $status${cost:+ (\$$cost)}"
case "$status" in
  succeeded|completed|success) exit 0 ;;
  *) echo "::error::Podstack job $job_id $status"; exit 1 ;;
esac
