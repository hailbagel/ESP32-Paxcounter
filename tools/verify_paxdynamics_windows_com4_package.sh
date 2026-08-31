#!/usr/bin/env bash
set -euo pipefail

PACKAGE_DIR="${1:-.paperclip-build/artifact/VUT-145-paxdynamics-windows-com4-gateway-corrected}"

if [[ ! -d "${PACKAGE_DIR}" ]]; then
  echo "Missing package directory: ${PACKAGE_DIR}" >&2
  exit 1
fi

required_files=(
  "flash-com4.ps1"
  "tools/paxdynamics-token-store.ps1"
  "tools/windows-com4-gateway.ps1"
  "tools/install-unattended-paxdynamics-com4-gateway.ps1"
  "tools/start-com4-tbeam-gateway-task.ps1"
  "tools/stop-com4-tbeam-gateway-task.ps1"
  "tools/status-com4-tbeam-gateway-task.ps1"
  "tools/uninstall-com4-tbeam-gateway-task.ps1"
  "tools/start-com4-gateway.cmd"
  "sample.ndjson"
  "README.md"
  "FLASH-MANIFEST.md"
  "SHA256SUMS.txt"
)

for file in "${required_files[@]}"; do
  if [[ ! -f "${PACKAGE_DIR}/${file}" ]]; then
    echo "Missing package file: ${file}" >&2
    exit 1
  fi
done

require_text() {
  local file="$1"
  local text="$2"
  if ! grep -Fq "$text" "${PACKAGE_DIR}/${file}"; then
    echo "Missing expected text in ${file}: ${text}" >&2
    exit 1
  fi
}

require_absent() {
  local file="$1"
  local text="$2"
  if grep -Fq "$text" "${PACKAGE_DIR}/${file}"; then
    echo "Unexpected text in ${file}: ${text}" >&2
    exit 1
  fi
}

require_text "tools/windows-com4-gateway.ps1" "System.Threading.Mutex"
require_text "tools/windows-com4-gateway.ps1" "Global\\PaxDynamicsCom4TBeamGateway"
require_text "tools/windows-com4-gateway.ps1" "PostRetryCount"
require_text "tools/windows-com4-gateway.ps1" "ReconnectDelaySeconds"
require_text "tools/windows-com4-gateway.ps1" "tbeam_connected"
require_text "tools/windows-com4-gateway.ps1" "api_reachable"
require_text "tools/windows-com4-gateway.ps1" "last_successful_measurement_at"
require_text "tools/install-unattended-paxdynamics-com4-gateway.ps1" "flash-com4.ps1"
require_text "tools/install-unattended-paxdynamics-com4-gateway.ps1" "MultipleInstances IgnoreNew"
require_text "tools/install-unattended-paxdynamics-com4-gateway.ps1" "validation_status"
require_text "tools/status-com4-tbeam-gateway-task.ps1" "com4-tbeam-gateway.log"
require_text "tools/status-com4-tbeam-gateway-task.ps1" "com4-tbeam-gateway-status.json"
require_text "README.md" "Run this one operator installation action"
require_text "README.md" "install-unattended-paxdynamics-com4-gateway.ps1"
require_absent "README.md" "powershell -NoProfile -ExecutionPolicy Bypass -File .\\flash-com4.ps1"

install_action_count="$(
  grep -F "powershell -NoProfile -ExecutionPolicy Bypass -File .\\tools\\install-unattended-paxdynamics-com4-gateway.ps1" "${PACKAGE_DIR}/README.md" | wc -l
)"
if [[ "${install_action_count}" -ne 1 ]]; then
  echo "README must contain exactly one initial install command; found ${install_action_count}." >&2
  exit 1
fi

if grep -RE "github_pat_|ghp_|Bearer [A-Za-z0-9_.-]{20,}|PAXDYNAMICS_INGEST_TOKEN[[:space:]]*=[[:space:]]*['\"][^'\"]+" "${PACKAGE_DIR}" >/dev/null; then
  echo "Potential secret material found in package." >&2
  exit 1
fi

(cd "${PACKAGE_DIR}" && sha256sum -c SHA256SUMS.txt >/dev/null)

echo "PaxDynamics Windows COM4 package verification passed: ${PACKAGE_DIR}"
