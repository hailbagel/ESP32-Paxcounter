#!/usr/bin/env bash
set -euo pipefail

ENV_NAME="${ENV_NAME:-tbeam12-usb-validation}"
PACKAGE_NAME="${PACKAGE_NAME:-VUT-143-paxdynamics-windows-com4-gateway-final}"
OUTPUT_ROOT="${OUTPUT_ROOT:-.paperclip-build/artifact}"
INGEST_URL="${INGEST_URL:-https://paxdynamics.srv1951760.hstgr.cloud/api/measurements}"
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

cat > "${PACKAGE_DIR}/tools/paxdynamics-token-store.ps1" <<'PS1'
$ErrorActionPreference = "Stop"

$script:PaxDynamicsSecretDirectory = Join-Path $env:APPDATA "PaxDynamics"
$script:PaxDynamicsSecretPath = Join-Path $script:PaxDynamicsSecretDirectory "com4-gateway-token.dpapi"

function Get-PaxDynamicsTokenStorePath {
  return $script:PaxDynamicsSecretPath
}

function Save-PaxDynamicsIngestToken {
  param([Parameter(Mandatory = $true)][securestring]$Token)

  if (-not (Test-Path -LiteralPath $script:PaxDynamicsSecretDirectory)) {
    New-Item -ItemType Directory -Path $script:PaxDynamicsSecretDirectory -Force | Out-Null
  }

  $Token | ConvertFrom-SecureString | Set-Content -LiteralPath $script:PaxDynamicsSecretPath -Encoding ASCII -NoNewline
}

function Save-PaxDynamicsIngestTokenFromPrompt {
  $token = Read-Host -Prompt "PaxDynamics ingest token" -AsSecureString
  Save-PaxDynamicsIngestToken -Token $token
}

function Test-PaxDynamicsIngestTokenStored {
  return (Test-Path -LiteralPath $script:PaxDynamicsSecretPath)
}

function Get-PaxDynamicsIngestToken {
  if (-not (Test-PaxDynamicsIngestTokenStored)) {
    return $null
  }

  $protected = Get-Content -LiteralPath $script:PaxDynamicsSecretPath -Raw
  if ([string]::IsNullOrWhiteSpace($protected)) {
    return $null
  }

  $secure = $protected | ConvertTo-SecureString
  $credential = [System.Management.Automation.PSCredential]::new("PAXDYNAMICS_INGEST_TOKEN", $secure)
  return $credential.GetNetworkCredential().Password
}

function Remove-PaxDynamicsIngestToken {
  if (Test-PaxDynamicsIngestTokenStored) {
    Remove-Item -LiteralPath $script:PaxDynamicsSecretPath -Force
  }
}
PS1

cat > "${PACKAGE_DIR}/tools/windows-com4-gateway.ps1" <<PS1
param(
  [string]\$PortName = "${PORT_NAME}",
  [string]\$IngestUrl = "${INGEST_URL}",
  [string]\$Token = \$env:PAXDYNAMICS_INGEST_TOKEN,
  [int]\$BaudRate = ${BAUD_RATE},
  [int]\$PostRetryCount = 3,
  [int]\$PostRetryDelaySeconds = 2,
  [int]\$ReconnectDelaySeconds = 5,
  [string]\$InputPath,
  [switch]\$UseStdin
)

\$ErrorActionPreference = "Stop"

\$tokenStore = Join-Path \$PSScriptRoot "paxdynamics-token-store.ps1"
if (Test-Path -LiteralPath \$tokenStore) {
  . \$tokenStore
}

if ([string]::IsNullOrWhiteSpace(\$Token)) {
  if (Get-Command Get-PaxDynamicsIngestToken -ErrorAction SilentlyContinue) {
    \$Token = Get-PaxDynamicsIngestToken
  }
}

if ([string]::IsNullOrWhiteSpace(\$Token)) {
  throw "Install the gateway first, or run tools\\install-unattended-paxdynamics-com4-gateway.ps1 to store the PaxDynamics ingest token for this Windows user."
}

\$headers = @{
  Authorization = "Bearer \$Token"
}

function Invoke-GatewayPost {
  param([string]\$Body)

  \$attempt = 0
  while (\$true) {
    try {
      Invoke-RestMethod -Method Post -Uri \$IngestUrl -Headers \$headers -ContentType "application/json" -Body \$Body | Out-Null
      return
    } catch {
      \$attempt += 1
      if (\$attempt -ge \$PostRetryCount) {
        throw
      }
      Write-Warning "Post failed; retrying in \$PostRetryDelaySeconds seconds."
      Start-Sleep -Seconds \$PostRetryDelaySeconds
    }
  }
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
  Invoke-GatewayPost -Body \$body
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

\$serial = \$null
while (\$true) {
  try {
    \$serial = [System.IO.Ports.SerialPort]::new(\$PortName, \$BaudRate)
    \$serial.NewLine = "\`n"
    \$serial.ReadTimeout = 1000
    \$serial.Open()
    Write-Host "Reading \$PortName at \$BaudRate baud and forwarding to \$IngestUrl"

    while (\$true) {
      try {
        Send-GatewayLine -Line \$serial.ReadLine()
      } catch [System.TimeoutException] {
        continue
      }
    }
  } catch {
    Write-Warning "Gateway serial loop failed: \$(\$_.Exception.Message)"
    Start-Sleep -Seconds \$ReconnectDelaySeconds
  } finally {
    if (\$serial -and \$serial.IsOpen) {
      \$serial.Close()
    }
    \$serial = \$null
  }
}
PS1

cat > "${PACKAGE_DIR}/tools/install-unattended-paxdynamics-com4-gateway.ps1" <<PS1
param(
  [string]\$TaskName = "PaxDynamics COM4 Gateway",
  [string]\$PortName = "${PORT_NAME}",
  [string]\$IngestUrl = "${INGEST_URL}",
  [int]\$BaudRate = ${BAUD_RATE},
  [int]\$ValidationRetryCount = 3,
  [int]\$ValidationRetryDelaySeconds = 2,
  [switch]\$PromptForToken
)

\$ErrorActionPreference = "Stop"

\$tokenStore = Join-Path \$PSScriptRoot "paxdynamics-token-store.ps1"
. \$tokenStore

if (\$PromptForToken -or -not (Test-PaxDynamicsIngestTokenStored)) {
  Save-PaxDynamicsIngestTokenFromPrompt
}

\$token = Get-PaxDynamicsIngestToken
if ([string]::IsNullOrWhiteSpace(\$token)) {
  throw "PaxDynamics ingest token is not available from the protected per-user store."
}

\$headers = @{
  Authorization = "Bearer \$token"
}

\$validationMeasurement = [ordered]@{
  type = "measurement"
  device_id = "tbeam12-usb-validation"
  boot_id = "installer-validation"
  seq = 0
  uptime_ms = 0
  pax = 0
  wifi = 0
  ble = 0
  fw = "3.7.1"
  source = "windows-com4-gateway-installer-validation"
}
\$validationBody = \$validationMeasurement | ConvertTo-Json -Compress

\$validated = \$false
for (\$attempt = 1; \$attempt -le \$ValidationRetryCount; \$attempt += 1) {
  try {
    Invoke-RestMethod -Method Post -Uri \$IngestUrl -Headers \$headers -ContentType "application/json" -Body \$validationBody | Out-Null
    \$validated = \$true
    break
  } catch {
    if (\$attempt -ge \$ValidationRetryCount) {
      throw
    }
    Write-Warning "Validation POST failed; retrying in \$ValidationRetryDelaySeconds seconds."
    Start-Sleep -Seconds \$ValidationRetryDelaySeconds
  }
}

if (-not \$validated) {
  throw "Validation POST did not complete."
}

\$gatewayScript = Join-Path \$PSScriptRoot "windows-com4-gateway.ps1"
\$powerShell = "\$env:SystemRoot\\System32\\WindowsPowerShell\\v1.0\\powershell.exe"
\$arguments = "-NoProfile -ExecutionPolicy Bypass -File \`"\$gatewayScript\`" -PortName \$PortName -IngestUrl \`"\$IngestUrl\`" -BaudRate \$BaudRate"
\$action = New-ScheduledTaskAction -Execute \$powerShell -Argument \$arguments
\$trigger = New-ScheduledTaskTrigger -AtLogOn -User \$env:USERNAME
\$principal = New-ScheduledTaskPrincipal -UserId "\$env:USERDOMAIN\\\$env:USERNAME" -LogonType Interactive -RunLevel LeastPrivilege
\$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -StartWhenAvailable
Register-ScheduledTask -TaskName \$TaskName -Action \$action -Trigger \$trigger -Principal \$principal -Settings \$settings -Force | Out-Null
Start-ScheduledTask -TaskName \$TaskName

Write-Host "Installed scheduled task '\$TaskName' for \$PortName at \$BaudRate baud."
Write-Host "Protected per-user credential stored."
Write-Host "Validation POST authorized successfully."
PS1

cat > "${PACKAGE_DIR}/tools/start-com4-tbeam-gateway-task.ps1" <<'PS1'
param([string]$TaskName = "PaxDynamics COM4 Gateway")
$ErrorActionPreference = "Stop"
Start-ScheduledTask -TaskName $TaskName
Get-ScheduledTask -TaskName $TaskName | Select-Object TaskName, State
PS1

cat > "${PACKAGE_DIR}/tools/stop-com4-tbeam-gateway-task.ps1" <<'PS1'
param([string]$TaskName = "PaxDynamics COM4 Gateway")
$ErrorActionPreference = "Stop"
Stop-ScheduledTask -TaskName $TaskName
Get-ScheduledTask -TaskName $TaskName | Select-Object TaskName, State
PS1

cat > "${PACKAGE_DIR}/tools/status-com4-tbeam-gateway-task.ps1" <<'PS1'
param([string]$TaskName = "PaxDynamics COM4 Gateway")
$ErrorActionPreference = "Stop"
Get-ScheduledTask -TaskName $TaskName | Select-Object TaskName, State
Get-ScheduledTaskInfo -TaskName $TaskName | Select-Object LastRunTime, LastTaskResult, NextRunTime, NumberOfMissedRuns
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
- Existing production ingest token. The installer asks for it once and stores it for the current Windows user with DPAPI protection under \`%APPDATA%\\PaxDynamics\\com4-gateway-token.dpapi\`.
- Network access to \`${INGEST_URL}\`.

Do not store the ingest token in this package, commit it, or paste it into scripts or logs.

## Flash Firmware

From this extracted directory:

\`\`\`powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\\flash-com4.ps1
\`\`\`

The flash script installs user-local \`esptool==4.5.1\` only when \`py -m esptool version\` is unavailable.

## Start Gateway

Run this one operator installation action from the extracted package directory:

\`\`\`powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\\tools\\install-unattended-paxdynamics-com4-gateway.ps1
\`\`\`

The installer prompts once for the existing PaxDynamics ingest token, stores it in the current user's Windows DPAPI-protected profile, validates an authorized production POST to \`${INGEST_URL}\`, registers the \`PaxDynamics COM4 Gateway\` scheduled task, and starts the task.

Task controls:

\`\`\`powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\\tools\\status-com4-tbeam-gateway-task.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\\tools\\stop-com4-tbeam-gateway-task.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\\tools\\start-com4-tbeam-gateway-task.ps1
\`\`\`

Manual foreground run:

\`\`\`bat
tools\\start-com4-gateway.cmd
\`\`\`

Equivalent PowerShell command:

\`\`\`powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\\tools\\windows-com4-gateway.ps1 -PortName ${PORT_NAME}
\`\`\`

The gateway reads newline-delimited PaxDynamics JSON telemetry at ${BAUD_RATE} baud and posts each valid measurement to \`${INGEST_URL}\`. It reads the token from the current user's DPAPI-protected store, with \`PAXDYNAMICS_INGEST_TOKEN\` still supported for temporary manual tests.

## Replay Test Without Hardware

\`\`\`powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\\tools\\windows-com4-gateway.ps1 -InputPath .\\sample.ndjson -IngestUrl http://127.0.0.1:4173/api/measurements
\`\`\`

## Rollback

Stop the unattended gateway:

\`\`\`powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\\tools\\stop-com4-tbeam-gateway-task.ps1
\`\`\`

Remove the scheduled task:

\`\`\`powershell
Unregister-ScheduledTask -TaskName "PaxDynamics COM4 Gateway" -Confirm:\$false
\`\`\`

Remove the stored per-user token:

\`\`\`powershell
. .\\tools\\paxdynamics-token-store.ps1
Remove-PaxDynamicsIngestToken
\`\`\`

Reflash previous firmware with the previous flash package if needed.
README

(
  cd "${PACKAGE_DIR}"
  sha256sum \
    bootloader.bin \
    partitions.bin \
    boot_app0.bin \
    "$(basename "${FIRMWARE_BIN}")" \
    flash-com4.ps1 \
    tools/paxdynamics-token-store.ps1 \
    tools/windows-com4-gateway.ps1 \
    tools/install-unattended-paxdynamics-com4-gateway.ps1 \
    tools/start-com4-tbeam-gateway-task.ps1 \
    tools/stop-com4-tbeam-gateway-task.ps1 \
    tools/status-com4-tbeam-gateway-task.ps1 \
    tools/start-com4-gateway.cmd \
    sample.ndjson \
    README.md > SHA256SUMS.txt
)

BOOTLOADER_SHA="$(sha256sum "${PACKAGE_DIR}/bootloader.bin" | awk '{print $1}')"
PARTITIONS_SHA="$(sha256sum "${PACKAGE_DIR}/partitions.bin" | awk '{print $1}')"
BOOT_APP0_SHA="$(sha256sum "${PACKAGE_DIR}/boot_app0.bin" | awk '{print $1}')"
FIRMWARE_SHA="$(sha256sum "${PACKAGE_DIR}/$(basename "${FIRMWARE_BIN}")" | awk '{print $1}')"
FLASH_SCRIPT_SHA="$(sha256sum "${PACKAGE_DIR}/flash-com4.ps1" | awk '{print $1}')"
TOKEN_STORE_SCRIPT_SHA="$(sha256sum "${PACKAGE_DIR}/tools/paxdynamics-token-store.ps1" | awk '{print $1}')"
GATEWAY_SCRIPT_SHA="$(sha256sum "${PACKAGE_DIR}/tools/windows-com4-gateway.ps1" | awk '{print $1}')"
INSTALL_SCRIPT_SHA="$(sha256sum "${PACKAGE_DIR}/tools/install-unattended-paxdynamics-com4-gateway.ps1" | awk '{print $1}')"
START_TASK_SCRIPT_SHA="$(sha256sum "${PACKAGE_DIR}/tools/start-com4-tbeam-gateway-task.ps1" | awk '{print $1}')"
STOP_TASK_SCRIPT_SHA="$(sha256sum "${PACKAGE_DIR}/tools/stop-com4-tbeam-gateway-task.ps1" | awk '{print $1}')"
STATUS_TASK_SCRIPT_SHA="$(sha256sum "${PACKAGE_DIR}/tools/status-com4-tbeam-gateway-task.ps1" | awk '{print $1}')"

cat > "${PACKAGE_DIR}/FLASH-MANIFEST.md" <<MANIFEST
# VUT-143 PaxDynamics Windows COM4 Gateway Final Package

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
- Operator install action: \`powershell -NoProfile -ExecutionPolicy Bypass -File .\\tools\\install-unattended-paxdynamics-com4-gateway.ps1\`.
- \`tools/install-unattended-paxdynamics-com4-gateway.ps1\` prompts once for the existing PaxDynamics ingest token when no token is stored, persists it for the current Windows user with DPAPI via \`tools/paxdynamics-token-store.ps1\`, validates an authorized production POST, registers the \`PaxDynamics COM4 Gateway\` scheduled task, and starts it.
- \`tools/windows-com4-gateway.ps1\` reads NDJSON telemetry from \`${PORT_NAME}\` and forwards valid JSON measurements using the current user's DPAPI-protected token store. \`PAXDYNAMICS_INGEST_TOKEN\` remains supported only as an explicit manual override.
- \`tools/start-com4-tbeam-gateway-task.ps1\`, \`tools/stop-com4-tbeam-gateway-task.ps1\`, and \`tools/status-com4-tbeam-gateway-task.ps1\` control the installed scheduled task.
- \`sample.ndjson\` supports replay validation without attached hardware.
- The token value is not embedded in package files, echoed by scripts, or written to package logs.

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
| tools/paxdynamics-token-store.ps1 | ${TOKEN_STORE_SCRIPT_SHA} |
| tools/windows-com4-gateway.ps1 | ${GATEWAY_SCRIPT_SHA} |
| tools/install-unattended-paxdynamics-com4-gateway.ps1 | ${INSTALL_SCRIPT_SHA} |
| tools/start-com4-tbeam-gateway-task.ps1 | ${START_TASK_SCRIPT_SHA} |
| tools/stop-com4-tbeam-gateway-task.ps1 | ${STOP_TASK_SCRIPT_SHA} |
| tools/status-com4-tbeam-gateway-task.ps1 | ${STATUS_TASK_SCRIPT_SHA} |

Rollback:
- Stop the task: \`powershell -NoProfile -ExecutionPolicy Bypass -File .\\tools\\stop-com4-tbeam-gateway-task.ps1\`.
- Remove the task: \`Unregister-ScheduledTask -TaskName "PaxDynamics COM4 Gateway" -Confirm:\$false\`.
- Remove the stored token: dot-source \`tools\\paxdynamics-token-store.ps1\` and run \`Remove-PaxDynamicsIngestToken\`.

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
