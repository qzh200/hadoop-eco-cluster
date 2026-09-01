#!/usr/bin/env pwsh
# ============================================================
# upload.ps1 - Upload deploy/ and installer/ to the master node
# Usage (run from the repository root):
#   ./upload.ps1
#   ./upload.ps1 -HostName hadoop01 -User hadooper
# ============================================================
param(
    [string]$HostName = "hadoop01",
    [string]$User = "hadooper",
    [string]$RemoteBase = "/export"
)

$ErrorActionPreference = "Stop"
$target = "${User}@${HostName}:${RemoteBase}/"

Write-Host "Uploading deploy/ -> $target"
& scp -r -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "deploy" "$target"
if ($LASTEXITCODE -ne 0) { throw "Failed to upload deploy/" }

if (Test-Path -LiteralPath "installer") {
    Write-Host "Uploading installer/ -> $target"
    & scp -r -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "installer" "$target"
    if ($LASTEXITCODE -ne 0) { throw "Failed to upload installer/" }
} else {
    Write-Warning "installer/ not found, skipped (scripts will download packages automatically)"
}

Write-Host ""
Write-Host "Upload done. On the master node run:"
Write-Host "  cd ${RemoteBase}/deploy"
Write-Host "  bash main.sh"
