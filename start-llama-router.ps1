param(
    [string]$ModelDir    = "C:\Models",
    [string]$PresetFile  = "C:\Models\models.ini",
    [int]$Port           = 1111,
    [int]$Context        = 0,
    [int]$Threads        = 6,
    [int]$IdleSeconds    = 300,
    [switch]$Lan
)

$HostIP     = if ($Lan) { "0.0.0.0" } else { "127.0.0.1" }
$DisplayURL = "http://127.0.0.1:${Port}"
$LanIPs     = @()
if ($Lan) {
    $LanIPs = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -ne "127.0.0.1" -and $_.IPAddress -notlike "169.254.*" } |
        Select-Object -ExpandProperty IPAddress)
}
$Host.UI.RawUI.WindowTitle = "llama-router :$Port"

# 1. Verify llama-server & ModelDir
$Server = Get-Command llama-server -ErrorAction SilentlyContinue
if (-not $Server) { throw "llama-server not found. Check PATH." }
if (-not (Test-Path $ModelDir)) { throw "Model directory not found: $ModelDir" }

# 2. Port conflict check
$PortInUse = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
if ($PortInUse) {
    $Proc = Get-Process -Id $PortInUse[0].OwningProcess -ErrorAction SilentlyContinue
    throw "Port $Port is already in use by '$($Proc.ProcessName)' (PID: $($PortInUse[0].OwningProcess))."
}

# 3. Dynamic version parsing
$VersionOutput = (& llama-server --version 2>&1) -join "`n"
if ($VersionOutput -match 'version:\s*([^\s]+)\s*\(build\s*(\d+),\s*commit\s*([a-f0-9]+)\)') {
    $Version = $Matches[1]
    $Build   = "$($Matches[2]) ($($Matches[3]))"
} else {
    $Version = "Unknown"
    $Build   = "Unknown"
}

# 4. GPU snapshot (nvidia-smi)
$GpuInfo = "Unavailable"
if (Get-Command nvidia-smi -ErrorAction SilentlyContinue) {
    $RawGpu = (nvidia-smi --query-gpu=name,memory.used,memory.total,temperature.gpu --format=csv,noheader,nounits 2>$null)
    if ($RawGpu) {
        $Parts = $RawGpu -split ',\s*'
        $GpuInfo = "$($Parts[0]) | VRAM: $($Parts[1]) / $($Parts[2]) MB | Temp: $($Parts[3])C"
    }
}

# 4b. Compute backend & devices (llama-server --list-devices)
$Backends = [System.Collections.Generic.List[string]]::new()
$Devices  = [System.Collections.Generic.List[string]]::new()
$DeviceOutput = & llama-server --list-devices 2>$null
foreach ($line in $DeviceOutput) {
    $trimmed = "$line".Trim()
    if ($trimmed -match '^([A-Za-z]+)\d+:') {
        $Devices.Add($trimmed)
        if (-not $Backends.Contains($Matches[1])) {
            $Backends.Add($Matches[1])
        }
    }
}
$BackendName = if ($Backends.Count -gt 0) { $Backends -join ", " } else { "CPU" }

# 5. Model & mmproj discovery
$AllGguf = Get-ChildItem -Path $ModelDir -Recurse -Filter "*.gguf" -ErrorAction SilentlyContinue
$Models  = $AllGguf | Where-Object { $_.Name -notmatch 'mmproj' }
$Mmprojs = $AllGguf | Where-Object { $_.Name -match 'mmproj' }
$HasPreset = Test-Path $PresetFile

# 6. Banner
Clear-Host
Write-Host "==================================================" -ForegroundColor Cyan
Write-Host "             LLAMA.CPP MODEL ROUTER               " -ForegroundColor Cyan
Write-Host "==================================================" -ForegroundColor Cyan

Write-Host "`n[ VERSION ]" -ForegroundColor Yellow
Write-Host "  llama.cpp  : $Version | Build: $Build"
Write-Host "  Executable : $($Server.Source)"

Write-Host "`n[ HARDWARE & TUNING ]" -ForegroundColor Yellow
Write-Host "  Backend    : $BackendName"
if ($Devices.Count -gt 0) {
    Write-Host "  Devices    : $($Devices[0])"
    for ($i = 1; $i -lt $Devices.Count; $i++) {
        Write-Host "               $($Devices[$i])"
    }
}
Write-Host "  GPU        : $GpuInfo"
if ($HasPreset) {
    Write-Host "  Defaults   : Loaded from preset INI (per-model overrides enabled)"
} else {
    Write-Host "  VRAM Fit   : Auto (-ngl auto, 512 MiB margin) | FlashAttn: On | KV: q8_0"
}
Write-Host "  CPU / RAM  : $Threads threads | RAM Cache: 2048 MiB | Idle Sleep: ${IdleSeconds}s"
Write-Host "  Presets    : $(if ($HasPreset) { $PresetFile } else { 'None (using CLI defaults)' })"

Write-Host "`n[ MODELS IN $ModelDir ] ($($Models.Count) models, $($Mmprojs.Count) mmproj)" -ForegroundColor Yellow
if ($Models.Count -eq 0) {
    Write-Host "  (No .gguf models found)" -ForegroundColor Red
} else {
    foreach ($m in $Models) {
        $SizeGB = [math]::Round($m.Length / 1GB, 2)
        Write-Host ("  - {0,-42} {1,6} GB" -f $m.Name, $SizeGB)
    }
}

Write-Host "`n[ ENDPOINTS ]" -ForegroundColor Yellow
Write-Host "  Web UI     : $DisplayURL"
Write-Host "  OpenAI API : $DisplayURL/v1"
Write-Host "  Chat API   : $DisplayURL/v1/chat/completions"
Write-Host "  Models     : $DisplayURL/v1/models"
if ($Lan) {
    if ($LanIPs.Count -gt 0) {
        foreach ($ip in $LanIPs) {
            Write-Host "  LAN URL    : http://${ip}:${Port}"
        }
    } else {
        Write-Host "  LAN Bind   : 0.0.0.0:$Port"
    }
    Write-Host "  Warning    : LAN mode is exposed without --api-key (trusted networks only)." -ForegroundColor DarkYellow
}

Write-Host "`n[ STATUS ] Starting router (Ctrl+C to stop)..." -ForegroundColor Green
Write-Host "==================================================`n" -ForegroundColor Cyan

# 7. Build args & start router
$ArgsList = @(
    "--models-dir", $ModelDir,
    "--models-max", "1",
    "-t", "$Threads",
    "--cache-ram", "2048",
    "--sleep-idle-seconds", "$IdleSeconds",
    "--host", $HostIP,
    "--port", "$Port"
)

if ($HasPreset) {
    $ArgsList += @("--models-preset", $PresetFile)
} else {
    $ArgsList += @(
        "--fit", "on",
        "--fit-target", "512",
        "--fit-ctx", "4096",
        "-ngl", "auto",
        "-fa", "on",
        "-ctk", "q8_0",
        "-ctv", "q8_0",
        "--parallel", "1"
    )
}

if ($PSBoundParameters.ContainsKey("Context") -and $Context -gt 0) {
    $ArgsList += @("-c", "$Context")
} elseif (-not $HasPreset) {
    $ArgsList += @("-c", "8192")
}

& llama-server @ArgsList
