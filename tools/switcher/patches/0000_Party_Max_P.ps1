# Merge for PartyMax 3 (Nexus 918) + Requiem Difficulty 1.13 (Nexus 704): both replace BP_jRPG_Character_Battle_Base.
# The alphabetically first pak wins (UE 5.4: paks mount in descending name order and the last mounted wins a tie), so
# PartyMax's copy ("0000_...") is the one the game loads and Requiem's edits to this blueprint would be lost.
#
# The two copies are the same blueprint with small edits (byte diff of the export data, 2026-12-08):
#   - PartyMax: 20 extra bytes of EX_IntConst at +263094 (spot indices for the 4th hero) and the jumps after it.
#   - Requiem: two double constants (0.40 -> 0.22 and 0.65 -> 0.40) at +27378/+27442 and two local-variable
#     references (Temp_real_Variable_5/_2 -> K2Node_Select_Default_1/_0) at +75814/+75933.
# This patch writes Requiem's 4 edits into PartyMax's copy (same sizes: nothing moves). Which mod made which edit is
# inferred (PartyMax is a party-size mod; the game's original asset could not be read to confirm), see docs/MOD-COMPAT.md.
# If either mod changes, the exact checks below fail the build instead of producing a broken blueprint.
param([Parameter(Mandatory = $true)][hashtable]$Files)
$ErrorActionPreference = "Stop"

$pmBase = "Sandfall/Content/Paks/~mods/0000_Party_Max_P"
$rqBase = "Sandfall/Content/Paks/~mods/000_RequiemDifficulty_P"
if (-not $Files.ContainsKey("$rqBase.ucas")) { Write-Output "  PartyMax: Requiem not bundled, no merge needed"; return }
foreach ($k in "$pmBase.utoc", "$pmBase.ucas", "$rqBase.utoc") { if (-not $Files.ContainsKey($k)) { throw "PartyMax merge: $k not in the bundle" } }
Add-Type -Path (Join-Path $PSScriptRoot "lib\IoStore.cs") -ErrorAction SilentlyContinue
$pmR = [IoStoreReader]::new([byte[]]$Files["$pmBase.utoc"].bytes, [byte[]]$Files["$pmBase.ucas"].bytes)
$rqR = [IoStoreReader]::new([byte[]]$Files["$rqBase.utoc"].bytes, [byte[]]$Files["$rqBase.ucas"].bytes)
$leaf = "*/BP_jRPG_Character_Battle_Base.uasset"
$pmE = $pmR.Files | Where-Object { $_.Path -like $leaf }; $rqE = $rqR.Files | Where-Object { $_.Path -like $leaf }
if (-not $pmE -or -not $rqE) { throw "PartyMax merge: BP_jRPG_Character_Battle_Base missing from one of the paks" }
if ($pmE.ChunkId -ne $rqE.ChunkId) { throw "PartyMax merge: the two copies are different packages" }
$pm = $pmR.Extract($pmE); $rq = $rqR.Extract($rqE)

$h = [BitConverter]::ToUInt32($pm, 4)                 # zen HeaderSize: export data starts here
if ($pm.Length -ne 665603 -or $rq.Length -ne 665588 -or $h -ne 170397 -or [BitConverter]::ToUInt32($rq, 4) -ne $h) {
    throw "PartyMax merge: unexpected sizes (pm $($pm.Length), rq $($rq.Length), header $h): new version of PartyMax or Requiem?"
}
# Requiem's edits: export-data offset and length (identical offsets in both copies: they come before PartyMax's insertion).
$edits = @(@(27378, 8), @(27442, 8), @(75814, 8), @(75933, 8))
# Everything else in the export data must be identical (Requiem's copy shifted by 15 bytes after +263094), except
# PartyMax's own bytes: +263058..263062 (jump), +263085 (1 byte vs 6), +263094 (20 bytes), and 3 jump bytes after.
$same = @(
    @(0, 0, 27378), @(27386, 27386, (27442 - 27386)), @(27450, 27450, (75814 - 27450)), @(75822, 75822, (75933 - 75822)),
    @(75941, 75941, (263058 - 75941)), @(263063, 263063, (263085 - 263063)), @(263086, 263091, 8), @(263114, 263099, (263242 - 263114)),
    @(263243, 263228, (263264 - 263243)), @(263265, 263250, (263286 - 263265))
)
foreach ($s in $same) { if (-not [IoStoreReader]::RangeEqual($pm, $h + $s[0], $rq, $h + $s[1], $s[2])) { throw "PartyMax merge: copies differ outside the known edits (at +$($s[0])): new version?" } }
$tail = $pm.Length - ($h + 263287)
if (-not [IoStoreReader]::RangeEqual($pm, $h + 263287, $rq, $h + 263272, $tail)) { throw "PartyMax merge: copies differ in the tail: new version?" }

foreach ($e in $edits) {
    $off = $h + $e[0]; $data = New-Object byte[] $e[1]; [Array]::Copy($rq, $off, $data, 0, $e[1])
    $pmR.Patch($pmE, $off, $data)
}
$check = $pmR.Extract($pmE)
foreach ($e in $edits) { if (-not [IoStoreReader]::RangeEqual($check, $h + $e[0], $rq, $h + $e[0], $e[1])) { throw "PartyMax merge: read-back failed" } }
Write-Output "  PartyMax: Requiem's 4 edits to BP_jRPG_Character_Battle_Base merged into PartyMax's copy"
