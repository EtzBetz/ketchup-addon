# Screenshots for the CurseForge page. The views are staged and shot in-game
# by the dev addon QuestKetchup_Shots (tools\screenshots\, never shipped):
#
#   1. powershell -File tools\screenshots.ps1 -Install
#        copies the dev addon into the game (restart the game the first time)
#   2. in-game: /ketchupshots, then "Reload" when it asks (it brings its own
#      made-up partner, built against the quest log of the character you're on)
#   3. powershell -File tools\screenshots.ps1 [-Margin 48]
#        crops the new screenshots into dist\screenshots\<view>.png, with
#        -Margin pixels of game world around each view (0 = exactly the view).
#        CurseForge takes files under 2 MB: a view whose PNG is bigger than
#        -MaxBytes becomes a JPEG, at the best quality that fits.
param(
    [switch]$Install,
    [string]$WowDir = "D:\Program Files\World of Warcraft\_forever_",
    [string]$OutDir = "",
    [int]$Margin = 48,
    [int]$MaxBytes = 1800000
)
$ErrorActionPreference = "Stop"
if (-not $OutDir) { $OutDir = Join-Path (Split-Path $PSScriptRoot) "dist\screenshots" }
$addonName = "QuestKetchup_Shots"

if ($Install) {
    $src = Join-Path $PSScriptRoot "screenshots\$addonName"
    $dst = Join-Path $WowDir "Interface\AddOns\$addonName"
    if (Test-Path -LiteralPath (Join-Path $dst ".git")) { throw "$dst contains a .git folder - not touching a working copy" }
    $new = -not (Test-Path -LiteralPath $dst)
    New-Item -ItemType Directory -Force $dst | Out-Null
    Get-ChildItem -LiteralPath $dst -File | Remove-Item -Force
    Copy-Item -Path (Join-Path $src "*") -Destination $dst -Force
    Write-Output "Installed $addonName to $dst"
    if ($new) { Write-Output "  -> restart the game (new addon)" } else { Write-Output "  -> /reload in-game" }
    Write-Output "  then type /ketchupshots"
    return
}

# The run's records: when it started and, per view, where it sat on screen.
$sv = Get-ChildItem -LiteralPath (Join-Path $WowDir "WTF\Account") -Recurse -Filter "$addonName.lua" -ErrorAction SilentlyContinue |
    Where-Object { $_.Directory.Name -eq "SavedVariables" } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $sv) { throw "No screenshot run saved yet: /ketchupshots in-game, then reload the UI." }
$text = Get-Content -LiteralPath $sv.FullName -Raw -Encoding UTF8
$started = [regex]::Match($text, '\["started"\]\s*=\s*"(\d{6}_\d{6})"').Groups[1].Value
$screen = [regex]::Match($text, '\["screen"\]\s*=\s*"(\d+)x(\d+)"')
if (-not $started -or -not $screen.Success) { throw "Can't read the run in $($sv.FullName)" }
$screenW, $screenH = [int]$screen.Groups[1].Value, [int]$screen.Groups[2].Value
$shots = @([regex]::Matches($text, '"(\d\d-[a-z0-9-]+)\|(-?\d+)\|(-?\d+)\|(\d+)\|(\d+)"') | ForEach-Object {
    [pscustomobject]@{ Name = $_.Groups[1].Value; X = [int]$_.Groups[2].Value; Y = [int]$_.Groups[3].Value
                       W = [int]$_.Groups[4].Value; H = [int]$_.Groups[5].Value }
})
if ($shots.Count -eq 0) { throw "The saved run has no screenshots." }
# what the run noticed, e.g. a well-known quest ID that names another quest
foreach ($n in [regex]::Matches($text, '"note: ([^"]*)"')) { Write-Output "Note: $($n.Groups[1].Value)" }

# The game names screenshots by local time: WoWScrnShot_MMDDYY_HHMMSS.png.
# Take the first ones written since the run started, in order.
$culture = [Globalization.CultureInfo]::InvariantCulture
$startTime = [datetime]::ParseExact($started, "MMddyy_HHmmss", $culture)
$files = @(Get-ChildItem -LiteralPath (Join-Path $WowDir "Screenshots") -File | ForEach-Object {
    if ($_.Name -match '^WoWScrnShot_(\d{6}_\d{6})\.(png|jpe?g)$') {
        [pscustomobject]@{ File = $_; Time = [datetime]::ParseExact($Matches[1], "MMddyy_HHmmss", $culture) }
    }
} | Where-Object { $_.Time -ge $startTime } | Sort-Object Time | Select-Object -First $shots.Count)
if ($files.Count -lt $shots.Count) {
    throw "Found $($files.Count) of $($shots.Count) screenshots taken since $startTime in $WowDir\Screenshots."
}

Add-Type -AssemblyName System.Drawing
New-Item -ItemType Directory -Force $OutDir | Out-Null
Get-ChildItem -LiteralPath $OutDir -File | Where-Object { $_.Extension -in ".png", ".jpg" } | Remove-Item -Force

# PNG if it fits under $MaxBytes, else JPEG at the highest quality that does.
$jpegCodec = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq "image/jpeg" }
function Save-Fitting($bitmap, $baseName) {
    $ms = New-Object System.IO.MemoryStream
    $bitmap.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    if ($ms.Length -le $MaxBytes) {
        [System.IO.File]::WriteAllBytes("$baseName.png", $ms.ToArray())
        return "$baseName.png"
    }
    foreach ($quality in 95, 92, 90, 87, 84, 80, 75, 70) {
        $ms = New-Object System.IO.MemoryStream
        $params = New-Object System.Drawing.Imaging.EncoderParameters 1
        $params.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter ([System.Drawing.Imaging.Encoder]::Quality, [long]$quality)
        $bitmap.Save($ms, $jpegCodec, $params)
        if ($ms.Length -le $MaxBytes) { break }
    }
    [System.IO.File]::WriteAllBytes("$baseName.jpg", $ms.ToArray())
    return "$baseName.jpg (quality $quality)"
}
for ($i = 0; $i -lt $shots.Count; $i++) {
    $s, $f = $shots[$i], $files[$i].File
    $img = [System.Drawing.Bitmap]::FromFile($f.FullName)
    try {
        # the recorded rectangle is in screen pixels; the image may be scaled.
        # Grow it by the margin, then keep it inside the image.
        $sx = $img.Width / $screenW
        $sy = $img.Height / $screenH
        $left = [math]::Max(0, [math]::Floor(($s.X - $Margin) * $sx))
        $top = [math]::Max(0, [math]::Floor(($s.Y - $Margin) * $sy))
        $right = [math]::Min($img.Width, [math]::Ceiling(($s.X + $s.W + $Margin) * $sx))
        $bottom = [math]::Min($img.Height, [math]::Ceiling(($s.Y + $s.H + $Margin) * $sy))
        $x, $y = $left, $top
        $w = $right - $left
        $h = $bottom - $top
        $crop = $img.Clone((New-Object System.Drawing.Rectangle($x, $y, $w, $h)), $img.PixelFormat)
        $saved = Save-Fitting $crop (Join-Path $OutDir $s.Name)
        $crop.Dispose()
        $size = (Get-Item -LiteralPath ($saved -replace ' \(.*$', '')).Length / 1MB
        Write-Output ("{0,-44} {1,5} x {2,-5} {3,5:N2} MB  from {4}" -f (Split-Path $saved -Leaf), $w, $h, $size, $f.Name)
    } finally { $img.Dispose() }
}
Write-Output "Wrote $($shots.Count) screenshots to $OutDir"
