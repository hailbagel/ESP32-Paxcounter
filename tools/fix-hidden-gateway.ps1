param(
  [string]$TaskName = "PaxDynamics COM4 Gateway",
  [string]$PortName = "COM4",
  [string]$IngestUrl = "https://paxdynamics.srv1878172.hstgr.cloud/api/measurements",
  [int]$BaudRate = 115200
)

$ErrorActionPreference = "Stop"

$gatewayScript = Join-Path $PSScriptRoot "windows-com4-gateway.ps1"
$hiddenLauncher = Join-Path $PSScriptRoot "run-hidden-com4-gateway.vbs"

if (-not (Test-Path -LiteralPath $gatewayScript)) {
  throw "Missing gateway script: $gatewayScript"
}

$powerShell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
$gatewayArguments = "-NoProfile -ExecutionPolicy Bypass -File ""$gatewayScript"" -PortName $PortName -IngestUrl ""$IngestUrl"" -BaudRate $BaudRate"
$gatewayCommand = """" + $powerShell + """ " + $gatewayArguments
$vbsCommand = $gatewayCommand.Replace("""", """""")

@"
Set shell = CreateObject("WScript.Shell")
shell.Run "$vbsCommand", 0, True
"@ | Set-Content -LiteralPath $hiddenLauncher -Encoding ASCII

$existingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($existingTask) {
  Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
}

$action = New-ScheduledTaskAction -Execute "wscript.exe" -Argument """$hiddenLauncher"""
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel LeastPrivilege
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -StartWhenAvailable

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName $TaskName
Start-Sleep -Seconds 2

$task = Get-ScheduledTask -TaskName $TaskName
$info = Get-ScheduledTaskInfo -TaskName $TaskName

Write-Output "State=$($task.State)"
Write-Output "LastTaskResult=$($info.LastTaskResult)"
