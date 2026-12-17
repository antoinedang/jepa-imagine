# Poll US-NC-1 for a suitable GPU, then bootstrap + run local (non-API) model-compare.
# Does NOT run API backends (kling/wan26_kie/seedance). Tears down the pod when done.
$ErrorActionPreference = "Continue"
$Root = "C:\Users\antoi\Documents\Projects\Git\jepa-imagine"
$Log = Join-Path $Root ".runpod_model_compare_runner.log"
function Log([string]$msg) {
  $line = "$(Get-Date -Format o) $msg"
  Add-Content -Path $Log -Value $line
  # Use Host so pipeline/return values from helpers stay clean
  Write-Host $line
}

Get-Content (Join-Path $Root ".env") | ForEach-Object {
  if ($_ -match '^\s*#' -or $_ -notmatch '=') { return }
  $k, $v = $_ -split '=', 2
  if ($k -and $v) { Set-Item -Path "Env:$k" -Value $v.Trim().Trim('"') }
}

$vol = "h8u94orask"
$dc = "US-NC-1"
$image = if ($env:RUNPOD_IMAGE) { $env:RUNPOD_IMAGE } else { "ghcr.io/antoinedang/jepa-imagine-runpod:cu128" }
$gpus = @(
  "NVIDIA GeForce RTX 4090",
  "NVIDIA A40",
  "NVIDIA RTX A6000",
  "NVIDIA L40S",
  "NVIDIA GeForce RTX 3090"
)
# Local Diffusers screen only (24GB-friendly; skip API + heavy 14B/Hunyuan/A14B)
$profiles = @(
  "wan22_ti2v_5b",
  "wan22_ti2v_5b_quality",
  "ltx_video_098",
  "cogvideox_5b_i2v",
  "cosmos_predict2_2b_480p"
)
$key = "$env:USERPROFILE\.runpod\ssh\runpodctl-ssh-key"
$pollSeconds = 120
$maxHours = 12
$deadline = (Get-Date).AddHours($maxHours)

Log "START volume=$vol dc=$dc profiles=$($profiles -join ',')"

function Try-CreatePod([string]$gpu) {
  # --wait blocks until SSH banner is reachable (better than racing ssh info)
  $out = & runpodctl.exe pod create `
    --name "jepa-imagine-eval" `
    --image $image `
    --gpu-id $gpu `
    --gpu-count 1 `
    --cloud-type SECURE `
    --network-volume-id $vol `
    --volume-mount-path /workspace `
    --container-disk-in-gb 50 `
    --ports "22/tcp" `
    --data-center-ids $dc `
    --ssh `
    --wait `
    --wait-timeout 15m `
    -o json 2>&1
  $code = $LASTEXITCODE
  $outStr = ($out | Out-String)
  if ($code -eq 0) {
    if ($outStr -match '"id"\s*:\s*"([a-z0-9]{8,})"') {
      return $Matches[1]
    }
  }
  Log "create failed gpu=${gpu} exit=${code}: $($outStr.Substring(0, [Math]::Min(240, $outStr.Length)))"
  return $null
}

function Resolve-Ssh([string]$podId) {
  # GraphQL runtime ports (most reliable), then runpodctl ssh info
  for ($i = 0; $i -lt 30; $i++) {
    try {
      $q = "{ pod(input:{podId:`"$podId`"}) { id desiredStatus runtime { ports { ip isIpPublic privatePort publicPort type } } } }"
      $body = @{ query = "query $q" } | ConvertTo-Json
      $r = Invoke-RestMethod -Uri "https://api.runpod.io/graphql?api_key=$($env:RUNPOD_API_KEY)" -Method Post -ContentType "application/json" -Body $body
      $ports = @($r.data.pod.runtime.ports)
      $sshPort = $ports | Where-Object { $_.privatePort -eq 22 -and $_.type -eq 'tcp' } | Select-Object -First 1
      if (-not $sshPort) { $sshPort = $ports | Where-Object { $_.privatePort -eq 22 } | Select-Object -First 1 }
      if ($sshPort -and $sshPort.ip -and $sshPort.publicPort) {
        return @{ Host = [string]$sshPort.ip; Port = [string]$sshPort.publicPort }
      }
    } catch {}
    $info = & runpodctl.exe ssh info $podId 2>&1 | Out-String
    if ($info -match '-p\s+(\d+)\s+root@([0-9.]+)') {
      return @{ Port = $Matches[1]; Host = $Matches[2] }
    }
    if ($info -match 'root@([0-9.]+)' -and $info -match '-p\s+(\d+)') {
      return @{ Host = $Matches[1]; Port = $Matches[2] }
    }
    Start-Sleep -Seconds 10
  }
  return $null
}

$podId = $null
$gpuUsed = $null
$hostAddr = $null
$port = $null
while ((Get-Date) -lt $deadline) {
  $podId = $null
  $gpuUsed = $null
  foreach ($gpu in $gpus) {
    Log "POLL try $gpu @ $dc"
    $podId = Try-CreatePod $gpu | Select-Object -Last 1
    if ($podId -and ($podId -match '^[a-z0-9]{8,}$')) { $gpuUsed = $gpu; break }
    $podId = $null
  }
  if (-not $podId) {
    Log "No stock yet; sleep ${pollSeconds}s"
    Start-Sleep -Seconds $pollSeconds
    continue
  }

  Log "POD=$podId GPU=$gpuUsed — resolving SSH"
  $ssh = Resolve-Ssh $podId
  if (-not $ssh) {
    Log "SSH never came up; terminating $podId and continuing to poll"
    & runpodctl.exe pod delete $podId 2>&1 | Out-Null
    Start-Sleep -Seconds $pollSeconds
    continue
  }
  $hostAddr = $ssh.Host
  $port = $ssh.Port
  Log "SSH root@${hostAddr}:${port}"
  break
}

if (-not $podId -or -not $hostAddr -or -not $port) {
  Log "TIMEOUT: no usable GPU/SSH in $dc within ${maxHours}h"
  exit 2
}

@"
VOLUME_ID=$vol
DATACENTER=$dc
TARGET_GPU=$gpuUsed
POD_ID=$podId
HOST=$hostAddr
PORT=$port
"@ | Set-Content (Join-Path $Root ".runpod_active_pod.env")

# Upload fixed bootstrap + pyproject + runner script
$remoteBoot = @'
#!/usr/bin/env bash
set -euo pipefail
export GH_TOKEN='__GH__'
export HF_TOKEN='__HF__'
export HUGGING_FACE_HUB_TOKEN='__HF__'
export PATH="/root/.local/bin:/workspace/miniconda3/bin:$PATH"

cd /workspace
if [[ ! -d /workspace/jepa-imagine/.git ]]; then
  git clone --recurse-submodules "https://x-access-token:${GH_TOKEN}@github.com/antoinedang/jepa-imagine.git" /workspace/jepa-imagine
fi
cd /workspace/jepa-imagine
git remote set-url origin "https://x-access-token:${GH_TOKEN}@github.com/antoinedang/jepa-imagine.git"
git fetch --all --prune || true
git checkout main
git pull --ff-only || true
git submodule update --init --recursive

# Apply local patches already scp'd (bootstrap + metaworld pin) if present in /tmp
if [[ -f /tmp/runpod_bootstrap.sh ]]; then
  cp /tmp/runpod_bootstrap.sh scripts/runpod_bootstrap.sh
fi
if [[ -f /tmp/pyproject.toml ]]; then
  cp /tmp/pyproject.toml jepa-wms/pyproject.toml
fi

# Accept conda ToS if miniconda already present
if [[ -f /workspace/miniconda3/etc/profile.d/conda.sh ]]; then
  # shellcheck disable=SC1091
  source /workspace/miniconda3/etc/profile.d/conda.sh
  conda tos accept --override-channels --channel https://repo.anaconda.com/pkgs/main || true
  conda tos accept --override-channels --channel https://repo.anaconda.com/pkgs/r || true
fi

# Full smoke first (bootstrap + preflight + 1-ep SVD) before any long compare.
bash scripts/runpod_smoke.sh
echo SMOKE_OK

# shellcheck disable=SC1091
source scripts/runpod_env.sh
cd /workspace/jepa-imagine/jepa-wms
mkdir -p /workspace/logs

PROFILES=(__PROFILES__)
fail=0
for p in "${PROFILES[@]}"; do
  echo "==== MODEL_COMPARE_START $p ===="
  if bash /workspace/jepa-imagine/scripts/runpod_run_eval.sh model-compare --video-model-profile "$p" \
    2>&1 | tee "/workspace/logs/model_compare_${p}.console.log"; then
    echo "==== MODEL_COMPARE_DONE $p ===="
  else
    echo "==== MODEL_COMPARE_FAIL $p ===="
    fail=1
  fi
done
echo ALL_MODEL_COMPARES_DONE
exit "$fail"
'@
$remoteBoot = $remoteBoot.Replace('__GH__', $env:GH_TOKEN).Replace('__HF__', $env:HF_TOKEN)
$remoteBoot = $remoteBoot.Replace('__PROFILES__', (($profiles | ForEach-Object { "'$_'" }) -join ' '))
$localBoot = "$env:TEMP\jepa_model_compare_boot.sh"
[System.IO.File]::WriteAllText($localBoot, ($remoteBoot -replace "`r`n", "`n" -replace "`r", "`n"), (New-Object System.Text.UTF8Encoding $false))

$scpBase = @("-i", $key, "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null", "-P", $port)
& scp @scpBase $localBoot "root@${hostAddr}:/tmp/jepa_model_compare_boot.sh"
& scp @scpBase (Join-Path $Root "scripts\runpod_bootstrap.sh") "root@${hostAddr}:/tmp/runpod_bootstrap.sh"
& scp @scpBase (Join-Path $Root "jepa-wms\pyproject.toml") "root@${hostAddr}:/tmp/pyproject.toml"

Log "Starting remote bootstrap+model-compare (long-running)..."
$sshArgs = @("-i", $key, "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null", "-p", $port, "root@$hostAddr", "bash /tmp/jepa_model_compare_boot.sh")
& ssh @sshArgs 2>&1 | Tee-Object -FilePath (Join-Path $Root ".runpod_model_compare_remote.log")
$exit = $LASTEXITCODE
Log "REMOTE_EXIT=$exit"

Log "Terminating pod $podId to stop GPU billing"
& runpodctl.exe pod delete $podId -o json 2>&1 | Tee-Object -FilePath (Join-Path $Root ".runpod_model_compare_cleanup.log")
@"
VOLUME_ID=$vol
DATACENTER=$dc
TARGET_GPU=$gpuUsed
POD_ID=
HOST=
PORT=
"@ | Set-Content (Join-Path $Root ".runpod_active_pod.env")
Log "DONE"
exit $exit
