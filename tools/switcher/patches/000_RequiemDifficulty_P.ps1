# Patch for "Requiem Difficulty" 1.13 (Nexus 704): the game's difficulty names stay Story / Expeditioner / Expert
# instead of Requiem's Cheater / Coward / Requiem. Called by build.ps1 with the bundle's files (path -> @{ bytes; from }).
#
# The text lives in Requiem's ST_GameUserSettings string table, inside an uncompressed IoStore container. The patch
# rewrites a run of consecutive length-prefixed strings in place, keeping the same total byte count: nothing else in
# the container moves (package header, export sizes, TOC). The strings are located and checked by content; if this
# version of Requiem differs, the build fails instead of writing blind.
param([Parameter(Mandatory = $true)][hashtable]$Files)
$ErrorActionPreference = "Stop"

$base = "Sandfall/Content/Paks/~mods/000_RequiemDifficulty_P"
foreach ($ext in "utoc", "ucas") { if (-not $Files.ContainsKey("$base.$ext")) { throw "Requiem patch: $base.$ext not in the bundle" } }
Add-Type -Path (Join-Path $PSScriptRoot "lib\IoStore.cs") -ErrorAction SilentlyContinue
$reader = [IoStoreReader]::new([byte[]]$Files["$base.utoc"].bytes, [byte[]]$Files["$base.ucas"].bytes)   # patches the ucas array in place
$entry = $reader.Files | Where-Object { $_.Path -like "*/StringTables/ST_GameUserSettings.uasset" }
if (-not $entry) { throw "Requiem patch: ST_GameUserSettings not found" }
$chunk = $reader.Extract($entry)
$latin1 = [Text.Encoding]::GetEncoding(28591)

function Read-FStr([byte[]]$b, [int]$p) {
    $len = [BitConverter]::ToInt32($b, $p)
    if ($len -le 0 -or $p + 4 + $len -gt $b.Length -or $b[$p + 3 + $len] -ne 0) { throw "Requiem patch: no ANSI string at $p" }
    @{ text = $latin1.GetString($b, $p + 4, $len - 1); next = $p + 4 + $len }
}
function Write-FStr([string]$t) { $raw = $latin1.GetBytes($t); $len = [BitConverter]::GetBytes([int]($raw.Length + 1)); $len + $raw + [byte[]]@(0) }

# The run: key "...GameDifficulty_Description", its text, then 4 key/value pairs ending with DifficultyMode_Hard.
$key = $latin1.GetBytes("Setting_Gameplay_GameDifficulty_Description")
$text = $latin1.GetString($chunk)
$k = $text.IndexOf("Setting_Gameplay_GameDifficulty_Description`0")
if ($k -lt 4 -or $text.IndexOf("Setting_Gameplay_GameDifficulty_Description`0", $k + 1) -ge 0) { throw "Requiem patch: description key not found once" }
$start = $k - 4 + 4 + $key.Length + 1          # first byte after the key string = the description's length field
$p = $start
$strings = @()
for ($i = 0; $i -lt 9; $i++) { $s = Read-FStr $chunk $p; $strings += $s.text; $p = $s.next }
$end = $p
$expect = @{ 1 = "Setting_Gameplay_Battle_Locked_Description"; 3 = "Setting_Gameplay_DifficultyMode_Easy"; 4 = "Cheater";
             5 = "Setting_Gameplay_DifficultyMode_Medium"; 6 = "Coward"; 7 = "Setting_Gameplay_DifficultyMode_Hard"; 8 = "Requiem" }
foreach ($i in $expect.Keys) { if ($strings[$i] -ne $expect[$i]) { throw "Requiem patch: string $i is '$($strings[$i])', expected '$($expect[$i])'" } }
$desc = $strings[0]
foreach ($old in "Cheater - ", "Coward - ", "Requiem - ") { if (-not $desc.Contains($old)) { throw "Requiem patch: description has no '$old'" } }

# New text: the game's names, Requiem's descriptions (one phrase shortened to make room), same total size.
$desc = $desc.Replace("Cheater - ", "Story - ").Replace("Coward - ", "Expeditioner - ").Replace("Requiem - ", "Expert - ")
$desc = $desc.Replace("basically like watching a movie", "like watching a movie")
$strings[0] = $desc; $strings[4] = "Story"; $strings[6] = "Expeditioner"; $strings[8] = "Expert"
$tail = @(); for ($i = 1; $i -lt 9; $i++) { $tail += Write-FStr $strings[$i] }
$room = ($end - $start) - $tail.Length - 5      # bytes left for the description's characters (length field + NUL)
if ($desc.Length -gt $room) { throw "Requiem patch: new text is $($desc.Length - $room) bytes too long" }
$desc = $desc + (" " * ($room - $desc.Length))  # pad with trailing spaces (not shown)
[byte[]]$region = (Write-FStr $desc) + $tail
if ($region.Length -ne $end - $start) { throw "Requiem patch: size mismatch $($region.Length) vs $($end - $start)" }
$reader.Patch($entry, $start, $region)

# Check: read it back from the patched container.
$check = $reader.Extract($entry); $p = $start; $got = @()
for ($i = 0; $i -lt 9; $i++) { $s = Read-FStr $check $p; $got += $s.text; $p = $s.next }
if ($got[4] -ne "Story" -or $got[6] -ne "Expeditioner" -or $got[8] -ne "Expert" -or $p -ne $end) { throw "Requiem patch: read-back failed" }
Write-Output "  RequiemDifficulty: difficulty names set back to Story / Expeditioner / Expert"
