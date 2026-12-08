# Builds "E33 Coop Switcher.exe" (removes Online Expedition, installs this fork + our extra mods) with the csc.exe that
# ships with Windows (.NET Framework 4): no Visual Studio needed.
#   build.ps1 -PlayerZip <e33coop-player.zip from tools\package\make-player-package.ps1> [-ModsDir <folder of mod zips>] [-NoMods] [-Out <exe>]
# Everything is embedded: the exe is the only file to send over Discord.
# Without -PlayerZip the exe looks for e33coop-player.zip next to itself at run time.
#
# Extra mods: every .zip in -ModsDir (default preExistingMods\) is one mod, as downloaded from Nexus. They are merged
# into one bundle laid out like the game folder:
#   - entries under a "Sandfall/" folder keep their path (UE4SS mods, LogicMods, ASI mods...);
#   - other .pak/.ucas/.utoc files go to Sandfall/Content/Paks/~mods/;
#   - anything else (readme, license, marker files) is left out.
# The switcher installs exactly that bundle on every PC: drop a zip from the folder and rebuild to uninstall a mod.
param(
    [string]$PlayerZip = "",
    [string]$ModsDir = "",
    [switch]$NoMods,
    [string]$Out = ""
)
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$repo = (Resolve-Path "$PSScriptRoot\..\..").Path
if (-not $Out) { $Out = Join-Path $repo ".tools\E33 Coop Switcher.exe" }
if (-not $ModsDir) { $ModsDir = Join-Path $repo "preExistingMods" }

# Hotkeys the coop mod uses (native/: F5 F6 host reassign, F7 invite/join, F8 take the lead, F9 options, F10 host at
# the title screen). Mods that bind these get remapped below, or the build stops.
$coopKeys = "F5", "F6", "F7", "F8", "F9", "F10"
# Enemy Weakness Display (config.lua): icons F1, spoiler toggle F2, text list F3, reload F4; its debug keys go to
# F13/F14, which no keyboard has.
$keyPatches = @{
    "Sandfall/Binaries/Win64/ue4ss/Mods/EnemyWeaknessDisplay/Scripts/config.lua" = [ordered]@{
        ReloadKey = "F4"; WidgetKey = "F1"; ToggleKey = "F2"; TextKey = "F3"; DumpKey = "F13"; VerboseKey = "F14"
    }
}

function Read-ZipText($entry) { $r = New-Object IO.StreamReader($entry.Open()); try { $r.ReadToEnd() } finally { $r.Close() } }

# Add-ons: files that replace a file of another mod (applied after every mod, so they win).
#   Detailed Descriptions (Nexus 859 optional file): Gustave Reimagined's skills.lua with Enhanced-Descriptions-style text.
$addonTargets = @{
    "DetailedDescriptions/skills.lua" = "Sandfall/Binaries/Win64/ue4ss/Mods/OverchargeReimagined/Scripts/skills.lua"
}
# Pak renames (base name -> base name). UE 5.4 mounts paks in descending name order and the last one mounted wins
# an asset both carry, so the alphabetically FIRST pak wins. More Upgrade Materials and Requiem both replace
# DT_LootTable_UpgradeItems_Alpha: "0000_" sorts before "000_RequiemDifficulty_P", so MUM's table wins.
$pakRenames = @{
    "000_UpgradeMats_P" = "0000_UpgradeMats_P"
}
# Patches (patches\<UE4SS mod name>.ps1 or patches\<pak name>.ps1), run when the bundle holds that mod. See docs/MOD-COMPAT.md.
$patchDir = Join-Path $PSScriptRoot "patches"

$bundle = $null
if (-not $NoMods -and (Test-Path $ModsDir)) {
    $files = @{}      # target path -> @{ bytes; from }
    $names = @()
    $addons = @()
    $renamed = @{}
    foreach ($zipFile in Get-ChildItem $ModsDir -Filter *.zip | Sort-Object Name) {
        # Display name: the file name up to the Nexus id/version ("More Upgrade Materials-31-1-0-..." -> "More Upgrade Materials").
        $name = if ($zipFile.BaseName -match '^(.+?)[\s_-]+\d') { $Matches[1] } else { $zipFile.BaseName }
        $names += $name
        $z = [IO.Compression.ZipFile]::OpenRead($zipFile.FullName)
        try {
            $paths = @($z.Entries | ForEach-Object { $_.FullName.Replace('\', '/') })
            # The coop mod is compiled against its own UE4SS build: a second UE4SS would replace it and crash the coop mod.
            if ($paths | Where-Object { $_ -match '(^|/)(ue4ss/)?UE4SS\.dll$' }) { throw "$($zipFile.Name) ships its own UE4SS: remove it (the coop package brings the right one)" }
            # Top folders that are a UE4SS mod as is (OverchargeReimagined/Scripts/..., <Name>/enabled.txt, <Name>/dlls/...).
            $ue4ssTops = @($paths | Where-Object { $_ -match '^([^/]+)/(Scripts/|dlls/|enabled\.txt$)' -and $_ -notmatch '^Sandfall/' } | ForEach-Object { ($_ -split '/')[0] } | Select-Object -Unique)
            foreach ($e in $z.Entries) {
                $p = $e.FullName.Replace('\', '/')
                if ($p.EndsWith('/')) { continue }
                $override = $false
                $i = $p.IndexOf('Sandfall/', [StringComparison]::OrdinalIgnoreCase)
                if ($addonTargets.ContainsKey($p)) { $target = $addonTargets[$p]; $override = $true }
                elseif ($i -ge 0 -and ($i -eq 0 -or $p[$i - 1] -eq '/')) { $target = $p.Substring($i) }
                elseif ($ue4ssTops -contains ($p -split '/')[0]) { $target = "Sandfall/Binaries/Win64/ue4ss/Mods/" + $p }
                elseif ($e.Name -match '\.(pak|ucas|utoc)$') { $target = "Sandfall/Content/Paks/~mods/" + $e.Name }
                else { Write-Output "  ($name) skipped: $p"; continue }
                if ($target -match '^(Sandfall/Content/Paks/(?:[^/]+/)*)([^/]+)(\.(?:pak|ucas|utoc))$' -and $pakRenames.ContainsKey($Matches[2])) {
                    $target = $Matches[1] + $pakRenames[$Matches[2]] + $Matches[3]; $renamed[$Matches[2]] = $true
                }
                $ms = New-Object IO.MemoryStream; $s = $e.Open(); $s.CopyTo($ms); $s.Close()
                if ($override) { $addons += , @($target, $ms.ToArray(), $name); continue }
                if ($files.ContainsKey($target)) { throw "$target is in both $($files[$target].from) and $name" }
                $files[$target] = @{ bytes = $ms.ToArray(); from = $name }
            }
        } finally { $z.Dispose() }
    }
    foreach ($k in $pakRenames.Keys) { if ($renamed[$k]) { Write-Output "  pak $k renamed to $($pakRenames[$k]) (load priority)" } else { Write-Warning "pak rename: $k is not in the bundle (mod removed, or it renamed its pak?)" } }
    foreach ($a in $addons) {
        if (-not $files.ContainsKey($a[0])) { throw "$($a[2]) replaces $($a[0]), but the mod it belongs to is not in $ModsDir" }
        $files[$a[0]] = @{ bytes = $a[1]; from = $a[2] }
        Write-Output "  ($($a[2])) replaces $($a[0])"
    }
    # Coop patches, after the add-ons (Detailed Descriptions only touches skills.lua; the patches touch main.lua).
    foreach ($ps in Get-ChildItem $patchDir -Filter *.ps1 -ErrorAction SilentlyContinue) {
        $hit = $files.Keys | Where-Object { $_.StartsWith("Sandfall/Binaries/Win64/ue4ss/Mods/$($ps.BaseName)/") -or $_ -match ("^Sandfall/Content/Paks/[^/]+/" + [regex]::Escape($ps.BaseName) + "\.ucas$") }
        if ($hit) { & $ps.FullName -Files $files }
    }
    # Hotkey remaps.
    foreach ($target in $keyPatches.Keys) {
        if (-not $files.ContainsKey($target)) { continue }
        $text = [Text.Encoding]::UTF8.GetString($files[$target].bytes)
        foreach ($k in $keyPatches[$target].Keys) {
            $re = "(?m)^(\s*$k\s*=\s*)""[^""]*"""
            if ($text -notmatch $re) { throw "$target : $k not found (did the mod change its config?)" }
            $text = [regex]::Replace($text, $re, "`${1}""$($keyPatches[$target][$k])""")
        }
        $files[$target].bytes = [Text.Encoding]::UTF8.GetBytes($text)
    }
    # Any other UE4SS Lua mod still binding a coop key stops the build. Mods whose config we remap are skipped: their
    # config is merged over the defaults in their main.lua (EnemyWeaknessDisplay main.lua line 27).
    $remapped = @($keyPatches.Keys | ForEach-Object { ($_ -split '/')[0..5] -join '/' })   # Sandfall/Binaries/Win64/ue4ss/Mods/<Name>
    foreach ($target in $files.Keys) {
        if ($target -notmatch '/ue4ss/Mods/.+\.lua$') { continue }
        if ($remapped | Where-Object { $target.StartsWith($_ + '/') }) { continue }
        $text = [Text.Encoding]::UTF8.GetString($files[$target].bytes)
        foreach ($k in $coopKeys) {
            if ($text -match "(?m)^\s*\w*Key\s*=\s*""$k""" -or $text -match "Key\.$k\b") { throw "$target binds $k, which the coop mod uses: add a remap in build.ps1" }
        }
    }
    if ($files.Count -gt 0) {
        $bundle = Join-Path ([IO.Path]::GetTempPath()) ("e33coop-mods-" + [guid]::NewGuid().ToString("N") + ".zip")
        $fs = [IO.File]::Create($bundle)
        $zw = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
        $w = New-Object IO.StreamWriter($zw.CreateEntry("switcher-mods.txt").Open()); $w.Write(($names -join "`n")); $w.Close()
        foreach ($target in ($files.Keys | Sort-Object)) {
            $s = $zw.CreateEntry($target, [IO.Compression.CompressionLevel]::Optimal).Open(); $s.Write($files[$target].bytes, 0, $files[$target].bytes.Length); $s.Close()
        }
        $zw.Dispose(); $fs.Close()
        Write-Output "Mods bundled: $($names -join ', ') ($($files.Count) files)"
    }
}

$csc = Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$fw = Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319"
$cscArgs = @("/nologo", "/target:winexe", "/optimize+", "/platform:anycpu",
    "/out:$Out",
    "/r:System.Windows.Forms.dll", "/r:$fw\System.IO.Compression.dll", "/r:$fw\System.IO.Compression.FileSystem.dll")
$slim = $null
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
if ($PlayerZip) {
    # Embedded copy without debug symbols (.pdb, ~8 MB compressed): players don't need them, and Discord's free upload
    # limit is 10 MB. Keep the full player zip for reading crash dumps.
    $slim = Join-Path ([IO.Path]::GetTempPath()) ("e33coop-player-slim-" + [guid]::NewGuid().ToString("N") + ".zip")
    Copy-Item (Resolve-Path $PlayerZip).Path $slim
    $sz = [IO.Compression.ZipFile]::Open($slim, [IO.Compression.ZipArchiveMode]::Update)
    try { @($sz.Entries | Where-Object { $_.Name -like "*.pdb" }) | ForEach-Object { $_.Delete() } } finally { $sz.Dispose() }
    $cscArgs += "/resource:$slim,player.zip"
}
if ($bundle) { $cscArgs += "/resource:$bundle,mods.zip" }
$cscArgs += (Join-Path $PSScriptRoot "Switcher.cs")
New-Item -ItemType Directory -Force (Split-Path -Parent ([IO.Path]::GetFullPath($Out))) | Out-Null
try {
    & $csc @cscArgs
    if ($LASTEXITCODE -ne 0) { throw "csc failed ($LASTEXITCODE)" }
} finally {
    if ($bundle) { Remove-Item $bundle -Force }
    if ($slim) { Remove-Item $slim -Force }
}
Write-Output ("Built: $Out" + $(if ($PlayerZip) { " (coop mod embedded)" } else { " (no coop mod embedded: needs e33coop-player.zip next to it)" }))
