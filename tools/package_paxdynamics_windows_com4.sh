#!/usr/bin/env bash
set -euo pipefail

ENV_NAME="${ENV_NAME:-tbeam12-usb-validation}"
PACKAGE_NAME="${PACKAGE_NAME:-VUT-142-paxdynamics-windows-com4-gateway}"
OUTPUT_ROOT="${OUTPUT_ROOT:-.paperclip-build/artifact}"
INGEST_URL="${INGEST_URL:-https://paxdynamics.srv1878172.hstgr.cloud/api/measurements}"
PORT_NAME="${PORT_NAME:-COM4}"
BAUD_RATE="${BAUD_RATE:-115200}"
FLASH_BAUD="${FLASH_BAUD:-921600}"

BUILD_DIR=".pio/build/${ENV_NAME}"
PACKAGE_DIR="${OUTPUT_ROOT}/${PACKAGE_NAME}"
BOOT_APP0="${BOOT_APP0:-}"

if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
  PIO_CMD="${PIO_CMD:-pio}"
  "${PIO_CMD}" run -e "${ENV_NAME}"
fi

FIRMWARE_BIN="$(find "${BUILD_DIR}" -maxdepth 1 -type f -name 'firmware_*.bin' | sort | tail -n 1 || true)"

if [[ -z "${BOOT_APP0}" ]]; then
  BOOT_APP0="$(
    find .pio "${PLATFORMIO_CORE_DIR:-${HOME}/.platformio}" /paperclip/.platformio \
      -path '*/framework-arduinoespressif32/tools/partitions/boot_app0.bin' \
      -type f 2>/dev/null | sort | head -n 1 || true
  )"
fi

if [[ -z "${FIRMWARE_BIN}" || ! -f "${FIRMWARE_BIN}" ]]; then
  echo "Missing firmware binary under ${BUILD_DIR}; run: pio run -e ${ENV_NAME}" >&2
  exit 1
fi

for file in "${BUILD_DIR}/bootloader.bin" "${BUILD_DIR}/partitions.bin" "${BOOT_APP0}"; do
  if [[ ! -f "${file}" ]]; then
    echo "Missing required flash file: ${file}" >&2
    exit 1
  fi
done

rm -rf "${PACKAGE_DIR}" "${PACKAGE_DIR}.zip"
mkdir -p "${PACKAGE_DIR}/tools"

cp "${BUILD_DIR}/bootloader.bin" "${PACKAGE_DIR}/bootloader.bin"
cp "${BUILD_DIR}/partitions.bin" "${PACKAGE_DIR}/partitions.bin"
cp "${BOOT_APP0}" "${PACKAGE_DIR}/boot_app0.bin"
cp "${FIRMWARE_BIN}" "${PACKAGE_DIR}/$(basename "${FIRMWARE_BIN}")"

cat > "${PACKAGE_DIR}/flash-com4.ps1" <<PS1
\$ErrorActionPreference = "Stop"

\$required = @(
  "bootloader.bin",
  "partitions.bin",
  "boot_app0.bin",
  "$(basename "${FIRMWARE_BIN}")"
)

foreach (\$file in \$required) {
  if (-not (Test-Path -LiteralPath \$file)) {
    throw "Missing required flash file: \$file"
  }
}

try {
  py -m esptool version | Out-Null
} catch {
  py -m pip install --user esptool==4.5.1
}

py -m esptool --chip esp32 --port ${PORT_NAME} --baud ${FLASH_BAUD} --before default_reset --after hard_reset write_flash -z --flash_mode dio --flash_freq 40m --flash_size detect \`
  0x1000 .\\bootloader.bin \`
  0x8000 .\\partitions.bin \`
  0xe000 .\\boot_app0.bin \`
  0x10000 .\\$(basename "${FIRMWARE_BIN}")
PS1

cat > "${PACKAGE_DIR}/tools/windows-com4-gateway.ps1" <<PS1
param(
  [string]\$PortName = "${PORT_NAME}",
  [string]\$IngestUrl = "${INGEST_URL}",
  [string]\$Token = \$env:PAXDYNAMICS_INGEST_TOKEN,
  [int]\$BaudRate = ${BAUD_RATE},
  [string]\$InputPath,
  [switch]\$UseStdin
)

\$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace(\$Token)) {
  throw "Set -Token or PAXDYNAMICS_INGEST_TOKEN before starting the gateway."
}

\$headers = @{
  Authorization = "Bearer \$Token"
}

function Send-GatewayLine {
  param([string]\$Line)

  if ([string]::IsNullOrWhiteSpace(\$Line)) {
    return
  }

  try {
    \$measurement = \$Line.Trim() | ConvertFrom-Json
  } catch {
    Write-Warning "Skipping non-JSON serial line: \$Line"
    return
  }

  if (\$measurement.type -and \$measurement.type -ne "measurement") {
    Write-Warning "Skipping unsupported telemetry type: \$(\$measurement.type)"
    return
  }

  \$measurement | Add-Member -NotePropertyName source -NotePropertyValue "windows-com4-gateway" -Force
  \$body = \$measurement | ConvertTo-Json -Compress
  Invoke-RestMethod -Method Post -Uri \$IngestUrl -Headers \$headers -ContentType "application/json" -Body \$body | Out-Null
  Write-Host "Forwarded measurement: \$body"
}

if (\$InputPath) {
  Get-Content -Path \$InputPath | ForEach-Object { Send-GatewayLine -Line \$_ }
  exit 0
}

if (\$UseStdin) {
  while ((\$line = [Console]::In.ReadLine()) -ne \$null) {
    Send-GatewayLine -Line \$line
  }
  exit 0
}

\$serial = [System.IO.Ports.SerialPort]::new(\$PortName, \$BaudRate)
\$serial.NewLine = "\`n"
\$serial.ReadTimeout = 1000

try {
  \$serial.Open()
  Write-Host "Reading \$PortName at \$BaudRate baud and forwarding to \$IngestUrl"

  while (\$true) {
    try {
      Send-GatewayLine -Line \$serial.ReadLine()
    } catch [System.TimeoutException] {
      continue
    }
  }
} finally {
  if (\$serial.IsOpen) {
    \$serial.Close()
  }
}
PS1

cat > "${PACKAGE_DIR}/tools/start-com4-gateway.cmd" <<'CMD'
@echo off
setlocal

set "SCRIPT_DIR=%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%windows-com4-gateway.ps1" -PortName COM4 %*
CMD

cat > "${PACKAGE_DIR}/sample.ndjson" <<'NDJSON'
{"type":"measurement","device_id":"tbeam12-usb-validation","boot_id":"sample","seq":1,"uptime_ms":30000,"pax":4,"wifi":3,"ble":1,"fw":"3.7.1"}
NDJSON

cat > "${PACKAGE_DIR}/README.md" <<README
# PaxDynamics Windows COM4 Gateway Package

This package flashes the T-Beam V1.2 USB validation firmware and starts an unattended Windows COM4 serial gateway for PaxDynamics telemetry.

## Prerequisites

- Windows host with PowerShell and Python launcher \`py\`.
- T-Beam connected over USB and visible as \`${PORT_NAME}\`.
- Production ingest token in the user environment as \`PAXDYNAMICS_INGEST_TOKEN\`.
- Network access to \`${INGEST_URL}\`.

Do not store the ingest token in this package.

## Flash Firmware

From this extracted directory:

\`\`\`powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\\flash-com4.ps1
\`\`\`

The flash script installs user-local \`esptool==4.5.1\` only when \`py -m esptool version\` is unavailable.

## Start Gateway

\`\`\`bat
tools\\start-com4-gateway.cmd
\`\`\`

Equivalent PowerShell command:

\`\`\`powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\\tools\\windows-com4-gateway.ps1 -PortName ${PORT_NAME}
\`\`\`

The gateway reads newline-delimited PaxDynamics JSON telemetry at ${BAUD_RATE} baud and posts each valid measurement to \`${INGEST_URL}\`.

## Replay Test Without Hardware

\`\`\`powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\\tools\\windows-com4-gateway.ps1 -InputPath .\\sample.ndjson -IngestUrl http://127.0.0.1:4173/api/measurements
\`\`\`

## Rollback

Stop the gateway by closing its PowerShell window or pressing \`Ctrl+C\`. Reflash previous firmware with the previous flash package if needed.
README

(
  cd "${PACKAGE_DIR}"
  sha256sum bootloader.bin partitions.bin boot_app0.bin "$(basename "${FIRMWARE_BIN}")" flash-com4.ps1 tools/windows-com4-gateway.ps1 tools/start-com4-gateway.cmd sample.ndjson README.md > SHA256SUMS.txt
)

BOOTLOADER_SHA="$(sha256sum "${PACKAGE_DIR}/bootloader.bin" | awk '{print $1}')"
PARTITIONS_SHA="$(sha256sum "${PACKAGE_DIR}/partitions.bin" | awk '{print $1}')"
BOOT_APP0_SHA="$(sha256sum "${PACKAGE_DIR}/boot_app0.bin" | awk '{print $1}')"
FIRMWARE_SHA="$(sha256sum "${PACKAGE_DIR}/$(basename "${FIRMWARE_BIN}")" | awk '{print $1}')"
FLASH_SCRIPT_SHA="$(sha256sum "${PACKAGE_DIR}/flash-com4.ps1" | awk '{print $1}')"
GATEWAY_SCRIPT_SHA="$(sha256sum "${PACKAGE_DIR}/tools/windows-com4-gateway.ps1" | awk '{print $1}')"

cat > "${PACKAGE_DIR}/FLASH-MANIFEST.md" <<MANIFEST
# VUT-142 PaxDynamics Windows COM4 Gateway Package

Build source:
- PlatformIO environment: ${ENV_NAME}
- HAL: shared/hal/ttgobeam12_usb_validation.h
- Firmware: $(basename "${FIRMWARE_BIN}")
- Flash port: ${PORT_NAME}
- Flash baud: ${FLASH_BAUD}
- Gateway serial baud: ${BAUD_RATE}
- Ingest URL: ${INGEST_URL}

Package behavior:
- \`flash-com4.ps1\` flashes the firmware on Windows \`${PORT_NAME}\` without interactive prompts.
- \`tools/start-com4-gateway.cmd\` starts the unattended COM4 gateway.
- \`tools/windows-com4-gateway.ps1\` reads NDJSON telemetry from \`${PORT_NAME}\` and forwards valid JSON measurements using \`PAXDYNAMICS_INGEST_TOKEN\`.
- \`sample.ndjson\` supports replay validation without attached hardware.

Flash files:

| Offset | File | SHA256 |
| --- | --- | --- |
| 0x1000 | bootloader.bin | ${BOOTLOADER_SHA} |
| 0x8000 | partitions.bin | ${PARTITIONS_SHA} |
| 0xe000 | boot_app0.bin | ${BOOT_APP0_SHA} |
| 0x10000 | $(basename "${FIRMWARE_BIN}") | ${FIRMWARE_SHA} |

Script checksums:

| File | SHA256 |
| --- | --- |
| flash-com4.ps1 | ${FLASH_SCRIPT_SHA} |
| tools/windows-com4-gateway.ps1 | ${GATEWAY_SCRIPT_SHA} |

Expected successful flash output ends with:

\`\`\`text
Hash of data verified.

Leaving...
Hard resetting via RTS pin...
\`\`\`
MANIFEST

(
  cd "${OUTPUT_ROOT}"
  python3 - <<PY
import pathlib
import zipfile

package = pathlib.Path("${PACKAGE_NAME}")
archive = pathlib.Path("${PACKAGE_NAME}.zip")
with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED) as zf:
    for path in sorted(package.rglob("*")):
        zf.write(path, path)
PY
)

echo "${PACKAGE_DIR}.zip"
