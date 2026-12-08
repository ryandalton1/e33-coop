# Coop patch for "Overcharge Reimagined" v4.1 (Gustave Reimagined, Nexus 859, GPLv3: these edits are published with
# this repo). Called by build.ps1 with the mod's files as a hashtable path -> bytes; returns nothing, edits in place.
# Each edit replaces one exact piece of main.lua and fails the build if that piece is missing or not unique, so a new
# version of the mod is caught instead of being patched blindly. Why each edit: docs/MOD-COMPAT.md.
param([Parameter(Mandatory = $true)][hashtable]$Files)
$ErrorActionPreference = "Stop"

$root = "Sandfall/Binaries/Win64/ue4ss/Mods/OverchargeReimagined/Scripts"
$mainPath = "$root/main.lua"
if (-not $Files.ContainsKey($mainPath)) { throw "OverchargeReimagined patch: $mainPath not found in the bundle" }
$text = [Text.Encoding]::UTF8.GetString($Files[$mainPath].bytes).Replace("`r`n", "`n")

function Set-Edit([string]$name, [string]$old, [string]$new) {
    $old = $old.Replace("`r`n", "`n"); $new = $new.Replace("`r`n", "`n")
    $count = ([regex]::Matches($script:text, [regex]::Escape($old))).Count
    if ($count -ne 1) { throw "OverchargeReimagined patch '$name': expected 1 match, found $count (new version of the mod?)" }
    $script:text = $script:text.Replace($old, $new)
}

# 1. Bridge: register Gustave's Lua state with E33Coop so it is synced like the game's own mechanic fields.
#    Inserted after ResetAbilityStates, where every local and helper it uses is already in scope.
Set-Edit "bridge" @'
    -- Set these back to 0.
    consumedChargesFromAbility = 0
    skillHitCounter = 0
    totalChargesOnBreak = 0
end

'@ @'
    -- Set these back to 0.
    consumedChargesFromAbility = 0
    skillHitCounter = 0
    totalChargesOnBreak = 0
end

-- [E33Coop patch] Co-op bridge (docs/MOD-COMPAT.md in the e33-coop fork). Every PC runs this mod on its own; E33Coop
-- copies the host's battle state to the clients at each turn start. These two functions add the Lua-only state below to
-- that copy, so the 100-charge counter and its companions stay identical on every PC. Booleans travel as 0/1.
local coopBridgeOK, CoopBridge = pcall(require, "e33coop_bridge")
if not coopBridgeOK or type(CoopBridge) ~= "table" then
    CoopBridge = { role = function() return "solo" end, is_client = function() return false end,
                   roll100 = function() return math.random(1, 100) end, register = function() return false end }
end

local function CoopRegisterState()
    if not IsValidChargeComponent() then return end
    local ok, ownerClass = pcall(function() return chargeComponent:GetOwner():GetClass():GetFName():ToString() end)
    if not ok or type(ownerClass) ~= "string" then return end
    CoopBridge.register(ownerClass, function()
        return {
            virtualCurrentCharges = virtualCurrentCharges,
            virtualMaxCharges = virtualMaxCharges,
            ascendingAssaultCounter = ascendingAssaultCounter,
            totalConsumedChargesDuringBattle = totalConsumedChargesDuringBattle,
            consumedChargesFromAbility = consumedChargesFromAbility,
            dynamicWeaponElement = dynamicWeaponElement,
            fullChargeBonus = fullChargeBonus,
            usedSteeledStrike = usedSteeledStrike,
            steeledStrikeExecuted = steeledStrikeExecuted,
            disableChargeGeneration = disableChargeGeneration,
            firstTurn = firstTurn,
            restoreMaxCharges = restoreMaxCharges,
        }
    end, function(t)
        local function num(v, old) if type(v) == "number" then return v end return old end
        local function bool(v, old) if type(v) == "number" then return v ~= 0 end if type(v) == "boolean" then return v end return old end
        virtualMaxCharges = num(t.virtualMaxCharges, virtualMaxCharges)
        virtualCurrentCharges = num(t.virtualCurrentCharges, virtualCurrentCharges)
        ascendingAssaultCounter = num(t.ascendingAssaultCounter, ascendingAssaultCounter)
        totalConsumedChargesDuringBattle = num(t.totalConsumedChargesDuringBattle, totalConsumedChargesDuringBattle)
        consumedChargesFromAbility = num(t.consumedChargesFromAbility, consumedChargesFromAbility)
        dynamicWeaponElement = num(t.dynamicWeaponElement, dynamicWeaponElement)
        fullChargeBonus = bool(t.fullChargeBonus, fullChargeBonus)
        usedSteeledStrike = bool(t.usedSteeledStrike, usedSteeledStrike)
        steeledStrikeExecuted = bool(t.steeledStrikeExecuted, steeledStrikeExecuted)
        disableChargeGeneration = bool(t.disableChargeGeneration, disableChargeGeneration)
        firstTurn = bool(t.firstTurn, firstTurn)
        restoreMaxCharges = bool(t.restoreMaxCharges, restoreMaxCharges)
        UpdateChargeMultiplier()
        -- Same write-back as the CHANGE_CHARGE hook: the game's 0-10 counter follows the virtual one.
        if IsValidChargeComponent() then
            updatingNativeCharge = true
            chargeComponent.SetChargeCountInternal(0)
            local charges = math.floor(virtualCurrentCharges * CHARGE_MULTIPLIER)
            if charges < 0 then charges = 0 elseif charges > MAX_INGAME_CHARGES then charges = MAX_INGAME_CHARGES end
            chargeComponent.ChangeCharge(charges)
            updatingNativeCharge = false
        end
        if IsValidChargePortraitProperties() then
            chargePortrait.TextBlock_CurrentValue:SetText(FText(tostring(virtualCurrentCharges)))
            chargePortrait.TextBlock_MaxValue:SetText(FText("/" .. tostring(virtualMaxCharges)))
        end
        if IsValidMiniUIChargePortrait() then
            miniUI_ChargePortrait.TextBlock_CurrentValue:SetText(FText(tostring(virtualCurrentCharges)))
            miniUI_ChargePortrait.TextBlock_MaxValue:SetText(FText("/" .. tostring(virtualMaxCharges)))
        end
        Log("[E33Coop] state set by the host: " .. tostring(virtualCurrentCharges) .. "/" .. tostring(virtualMaxCharges))
    end)
end

'@

# 2. Register every battle, as soon as the charge component is cached (it is a new object each battle).
Set-Edit "register" @'
                    -- Cache the charge component during the fight for easy access in our other hooks.
                    chargeComponent = self

'@ @'
                    -- Cache the charge component during the fight for easy access in our other hooks.
                    chargeComponent = self
                    CoopRegisterState()   -- [E33Coop patch]

'@

# 3. The max-cap changes (Seeram growth, cap luminas) used to need both charge widgets: on a PC where the widgets
#    weren't built yet they were skipped, and every %-of-max formula drifted. Change the cap always, the UI if present.
Set-Edit "maxcap-gate" @'
    if not IsValidChargeComponent() or not IsValidChargePortraitProperties() or not IsValidMiniUIChargePortrait() then
        return
    end
'@ @'
    if not IsValidChargeComponent() then   -- [E33Coop patch] widgets optional (see below)
        return
    end
'@
Set-Edit "maxcap-ui" @'
    chargePortrait.TextBlock_MaxValue:SetText(FText("/" .. tostring(virtualMaxCharges)))
    miniUI_ChargePortrait.TextBlock_MaxValue:SetText(FText("/" .. tostring(virtualMaxCharges)))
    chargeComponent.ChangeCharge(0)
'@ @'
    if IsValidChargePortraitProperties() then chargePortrait.TextBlock_MaxValue:SetText(FText("/" .. tostring(virtualMaxCharges))) end
    if IsValidMiniUIChargePortrait() then miniUI_ChargePortrait.TextBlock_MaxValue:SetText(FText("/" .. tostring(virtualMaxCharges))) end
    chargeComponent.ChangeCharge(0)
'@

# 4. Gameplay rolls: Lua's math.random is different on every PC. Use the coop battle seed (solo: math.random).
Set-Edit "roll-markingshot" @'
                            local random = math.random(1, 100)
                            local chance = ( (consumedChargesFromAbility
'@ @'
                            local random = CoopBridge.roll100("OverchargeReimagined:MarkingShotStun")   -- [E33Coop patch]
                            local chance = ( (consumedChargesFromAbility
'@
Set-Edit "roll-virtuose" @'
if equippedCustomPassives["Stance_VirtuoseDoubleBurn"] and math.random(1, 100) <=
'@ @'
if equippedCustomPassives["Stance_VirtuoseDoubleBurn"] and CoopBridge.roll100("OverchargeReimagined:VirtuoseFreeze") <=
'@

# 5. Battle-start charges and cap luminas run on a 3 s wall-clock timer, which fires at a different moment on each PC.
#    In coop only the host runs it, and on the game thread: UE4SS runs delayed callbacks on its async thread without
#    any lock, while the coop sync reads and writes this state from the game thread. Clients get the host's result
#    with the turn-start state sync.
Set-Edit "start-timer" @'
                    ExecuteWithDelay(3000, function()
                        -- This is another safety check to see if self still exists, since we are exceuting delayed code here.
'@ @'
                    ExecuteWithDelay(3000, function() ExecuteInGameThread(function()   -- [E33Coop patch] game thread
                        if CoopBridge.is_client() then return end   -- [E33Coop patch] the host's result comes with the state sync
                        -- This is another safety check to see if self still exists, since we are exceuting delayed code here.
'@
Set-Edit "start-timer-end" @'
                            WeaponHelper.DisplayCustomLuminaNotification(characterPortrait, currentWeaponDefinitionInBattle, equippedCustomPassives["Perfection_StartRankC"])
                        end
                    end)
'@ @'
                            WeaponHelper.DisplayCustomLuminaNotification(characterPortrait, currentWeaponDefinitionInBattle, equippedCustomPassives["Perfection_StartRankC"])
                        end
                    end) end)   -- [E33Coop patch] closes ExecuteInGameThread
'@

$Files[$mainPath].bytes = [Text.Encoding]::UTF8.GetBytes($text)
$bridge = Join-Path $PSScriptRoot "OverchargeReimagined\e33coop_bridge.lua"
$Files["$root/e33coop_bridge.lua"] = @{ bytes = [IO.File]::ReadAllBytes($bridge); from = "e33-coop patch" }
Write-Output "  OverchargeReimagined: coop patch applied (8 edits + e33coop_bridge.lua)"
