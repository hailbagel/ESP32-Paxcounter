#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Submit and verify one simulated PaxDynamics telemetry measurement.

Usage:
  PAXDYNAMICS_API_URL=https://<deployed-host>/api/measurements \
  PAXDYNAMICS_INGEST_TOKEN=<token> \
  ./tools/smoke_paxdynamics_telemetry.sh

PAXDYNAMICS_API_URL may also be the deployment base URL; /api/measurements is
appended automatically. The script sends a uniquely identified zero-count
measurement, fetches /api/measurements, and prints PASS only when that exact
device_id and boot_id are present in the returned JSON.
EOF
}

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  usage
  exit 0
fi

if [[ -z "${PAXDYNAMICS_API_URL:-}" ]]; then
  echo "FAIL: set PAXDYNAMICS_API_URL to the deployed API URL." >&2
  usage >&2
  exit 2
fi

if [[ -z "${PAXDYNAMICS_INGEST_TOKEN:-}" ]]; then
  echo "FAIL: set PAXDYNAMICS_INGEST_TOKEN; credentials are never stored by this script." >&2
  exit 2
fi

for dependency in curl jq; do
  if ! command -v "$dependency" >/dev/null 2>&1; then
    echo "FAIL: required command not found: $dependency" >&2
    exit 2
  fi
done

api_url="${PAXDYNAMICS_API_URL%/}"
if [[ "$api_url" != */api/measurements ]]; then
  api_url="${api_url}/api/measurements"
fi

run_epoch="$(date +%s)"
device_id="paxdynamics-smoke-${run_epoch}-$$"
boot_id="$(printf '%08x' "$((run_epoch & 0xffffffff))")"
sequence="$run_epoch"
payload="$(printf \
  '{"v":1,"type":"measurement","device_id":"%s","boot_id":"%s","seq":%s,"uptime_ms":0,"pax":0,"wifi":0,"ble":0,"fw":"paxdynamics-smoke","source":"simulated-smoke-test"}' \
  "$device_id" "$boot_id" "$sequence")"

post_response="$(mktemp)"
get_response="$(mktemp)"
cleanup() {
  rm -f -- "$post_response" "$get_response"
}
trap cleanup EXIT

echo "POST simulated zero-count measurement to $api_url"
if ! post_status="$(curl --silent --show-error \
  --output "$post_response" \
  --write-out '%{http_code}' \
  --request POST \
  --header "Authorization: Bearer $PAXDYNAMICS_INGEST_TOKEN" \
  --header 'Content-Type: application/json' \
  --data "$payload" \
  "$api_url")"; then
  echo "FAIL: POST request could not reach the PaxDynamics API." >&2
  exit 1
fi

if [[ "$post_status" != 2* ]]; then
  echo "FAIL: POST returned HTTP $post_status." >&2
  sed -n '1,20p' "$post_response" >&2
  exit 1
fi

echo "VERIFY measurement via GET $api_url"
if ! get_status="$(curl --silent --show-error \
  --output "$get_response" \
  --write-out '%{http_code}' \
  --request GET \
  --header "Authorization: Bearer $PAXDYNAMICS_INGEST_TOKEN" \
  "$api_url")"; then
  echo "FAIL: verification GET could not reach the PaxDynamics API." >&2
  exit 1
fi

if [[ "$get_status" != 2* ]]; then
  echo "FAIL: verification GET returned HTTP $get_status." >&2
  sed -n '1,20p' "$get_response" >&2
  exit 1
fi

if ! jq --exit-status \
  --arg device_id "$device_id" \
  --arg boot_id "$boot_id" \
  '.. | objects | select(.device_id? == $device_id and .boot_id? == $boot_id)' \
  "$get_response" >/dev/null; then
  echo "FAIL: GET returned JSON but measurement $device_id/$boot_id was not present." >&2
  exit 1
fi

echo "PASS: verified simulated measurement $device_id/$boot_id in /api/measurements"
