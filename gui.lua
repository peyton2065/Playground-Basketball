--[[
    ╔══════════════════════════════════════════════════════════╗
    ║              Nexual v3.0 | Playground Assist            ║
    ║              Xeno Executor  ·  Verified Build           ║
    ╚══════════════════════════════════════════════════════════╝
    
    CORE FIX:  Replaced checkcaller() guard with _selfFiring flag.
    In Xeno, checkcaller() returns true inside hookfunction for ALL
    callers (game + exploit), which caused v2.1 to skip everything.
]]

-- ════════════════════════════════════════════════════════════
--  SERVICES
-- ════════════════════════════════════════════════════════════
local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService  = game:GetService("UserInputService")
local RunService        = game:GetService("RunService")
local TeleportService   = game:GetService("TeleportService")

local player    = Players.LocalPlayer
local character = player.Character or player.CharacterAdded:Wait()

local connections = {}

local function safeConnect(signal, fn)
    local conn = signal:Connect(fn)
    table.insert(connections, conn)
    return conn
end

safeConnect(player.CharacterAdded, function(c) character = c end)

-- ════════════════════════════════════════════════════════════
--  EXPLOIT CAPABILITY DETECTION  (Xeno-focused)
-- ════════════════════════════════════════════════════════════
local Env = {}

local function probe(name, ...)
    local candidates = { ... }
    for _, fn in ipairs(candidates) do
        if fn and typeof(fn) == "function" then
            Env[name] = fn
            return
        end
    end
    -- try global lookup by name
    pcall(function()
        local g = getfenv(0) or _G or shared
        if g[name] and typeof(g[name]) == "function" then
            Env[name] = g[name]
        end
    end)
end

probe("hookfunction",      hookfunction, replaceclosure, detour_function)
probe("newcclosure",       newcclosure)
probe("checkcaller",       checkcaller)
probe("setreadonly",       setreadonly)
probe("setclipboard",      setclipboard, toclipboard)
probe("getrawmetatable",   getrawmetatable)
probe("hookmetamethod",    hookmetamethod)
probe("getnamecallmethod",  getnamecallmethod)
probe("cloneref",          cloneref)
probe("getgc",             getgc)
probe("iscclosure",        iscclosure)

local function wrap(fn)
    if Env.newcclosure then
        local ok, r = pcall(Env.newcclosure, fn)
        if ok and r then return r end
    end
    return fn
end

-- ════════════════════════════════════════════════════════════
--  REMOTE DISCOVERY
-- ════════════════════════════════════════════════════════════
local Action, remotesLoaded = nil, false

do
    local ok, _ = pcall(function()
        Action = ReplicatedStorage
            :WaitForChild("Remotes", 15)
            :WaitForChild("Server",  15)
            :WaitForChild("Action",  15)
    end)
    remotesLoaded = ok and Action ~= nil
end

-- store original ref for comparison before any cloneref
local ActionOriginal = Action

if not remotesLoaded then
    warn("[NEXUAL] Action remote not found — auto features unavailable")
end

-- ════════════════════════════════════════════════════════════
--  LOAD RAYFIELD
-- ════════════════════════════════════════════════════════════
local Rayfield
do
    local ok, err = pcall(function()
        Rayfield = loadstring(game:HttpGet("https://sirius.menu/rayfield"))()
    end)
    if not ok or not Rayfield then
        warn("[NEXUAL] Rayfield load failed:", tostring(err))
        return
    end
end

-- ════════════════════════════════════════════════════════════
--  STATE
-- ════════════════════════════════════════════════════════════
local S = {
    -- features
    AutoGreen    = false,
    GreenDelay   = 0.25,
    AutoDunk     = false,
    DunkDelay    = 0.20,
    ManualMode   = false,
    RequireBall  = true,
    AntiAFK      = true,
    DebugLog     = false,
    RemoteSpy    = false,

    -- stats
    Greens       = 0,
    Shots        = 0,
    Dunks        = 0,

    -- internal
    Active       = true,
    HookVerified = false,
    T0           = os.clock(),
}

-- ── debounce & recursion guard ──────────────────────────
local shotPending   = false
local dunkPending   = false
local _selfFiring   = false   -- ★ KEY FIX: replaces checkcaller
local lastManualUse = 0
local MANUAL_COOLDOWN = 1.2   -- seconds between manual triggers

-- ════════════════════════════════════════════════════════════
--  UTILITY FUNCTIONS
-- ════════════════════════════════════════════════════════════
local function dbg(...)
    if S.DebugLog then print("[NEXUAL DBG]", ...) end
end

local function uptime()
    local t = math.floor(os.clock() - S.T0)
    return ("%02d:%02d:%02d"):format(
        math.floor(t / 3600),
        math.floor(t % 3600 / 60),
        t % 60)
end

local function acc()
    if S.Shots == 0 then return "—" end
    return ("%.1f%%"):format(S.Greens / S.Shots * 100)
end

local function tblStr(t, depth)
    depth = depth or 0
    if depth > 3 then return "…" end
    if type(t) ~= "table" then return tostring(t) end
    local p = {}
    for k, v in pairs(t) do
        local ks = type(k) == "string" and k or ("[" .. tostring(k) .. "]")
        local vs = type(v) == "table" and tblStr(v, depth + 1) or tostring(v)
        p[#p + 1] = ks .. "=" .. vs
    end
    return "{" .. table.concat(p, ", ") .. "}"
end

-- ════════════════════════════════════════════════════════════
--  BALL / TOOL DETECTION
-- ════════════════════════════════════════════════════════════
local function hasBall()
    local char = player.Character
    if not char then return false end
    -- Method 1: any Tool equipped on character
    for _, v in ipairs(char:GetChildren()) do
        if v:IsA("Tool") then return true end
    end
    -- Method 2: common basketball child objects
    for _, v in ipairs(char:GetChildren()) do
        local n = v.Name:lower()
        if n:find("ball") or n:find("basketball") then return true end
    end
    -- Method 3: check Backpack for held ball
    local bp = player:FindFirstChild("Backpack")
    if bp then
        for _, v in ipairs(bp:GetChildren()) do
            if v:IsA("Tool") then
                local n = v.Name:lower()
                if n:find("ball") or n:find("basketball") then return true end
            end
        end
    end
    return false
end

-- ════════════════════════════════════════════════════════════
--  SAFE FIRE  (sets _selfFiring so hook ignores our calls)
-- ════════════════════════════════════════════════════════════
local function safeFire(data)
    if not remotesLoaded or not Action then return false end
    _selfFiring = true
    local ok, err = pcall(Action.FireServer, Action, data)
    _selfFiring = false
    if S.RemoteSpy then
        print("[NEXUAL SPY] [SCRIPT→SERVER] " .. tblStr(data))
    end
    if not ok then dbg("safeFire error:", tostring(err)) end
    return ok
end

-- ════════════════════════════════════════════════════════════
--  INTERCEPT HANDLER  (called by the hook for game → server)
-- ════════════════════════════════════════════════════════════
local function onIntercept(rawArgs)
    -- spy logging
    if S.RemoteSpy then
        local parts = {}
        for i, a in ipairs(rawArgs) do parts[i] = tblStr(a) end
        print("[NEXUAL SPY] [GAME→SERVER] Action:FireServer(" .. table.concat(parts, ", ") .. ")")
    end

    -- normalise: get the first table argument
    local tbl = nil
    for _, a in ipairs(rawArgs) do
        if type(a) == "table" then tbl = a; break end
    end

    -- also handle positional string args  ("Shoot", true)
    if not tbl and #rawArgs >= 2 and type(rawArgs[1]) == "string" then
        local act = rawArgs[1]
        if act == "Shoot" or act == "shoot" then
            tbl = { Type = "Shoot", Shoot = rawArgs[2] }
        elseif act == "Jump" or act == "jump" or act == "Dunk" or act == "dunk" then
            tbl = { Action = "Jump", Jump = rawArgs[2] }
        end
    end

    if type(tbl) ~= "table" then return end

    -- ── AUTO GREEN ──────────────────────────────────────
    if S.AutoGreen and not shotPending then
        local shootStart = false
        if tbl.Type == "Shoot" and tbl.Shoot == true      then shootStart = true end
        if tbl.type == "Shoot" and tbl.shoot == true       then shootStart = true end
        if tbl.Action == "Shoot" and tbl.Value == true     then shootStart = true end
        if tbl.Action == "Shoot" and tbl.Shoot == true     then shootStart = true end

        if shootStart then
            S.Shots = S.Shots + 1
            shotPending = true
            dbg("SHOT START intercepted → green release in", S.GreenDelay, "s")

            task.delay(S.GreenDelay, function()
                if not S.Active then shotPending = false; return end
                local ok = safeFire({ Shoot = false, Type = "Shoot" })
                if ok then
                    S.Greens = S.Greens + 1
                    dbg("GREEN RELEASED ✓")
                else
                    S.Shots = S.Shots - 1  -- undo stat on failure
                end
                shotPending = false
            end)
        end
    end

    -- ── AUTO DUNK (mobile remote) ───────────────────────
    if S.AutoDunk and not dunkPending then
        local dunkStart = false
        if tbl.Action == "Jump" and tbl.Jump == true   then dunkStart = true end
        if tbl.Type   == "Jump" and tbl.Jump == true   then dunkStart = true end
        if tbl.Action == "Dunk" and (tbl.Dunk == true or tbl.Value == true) then dunkStart = true end

        if dunkStart then
            dunkPending = true
            dbg("DUNK START intercepted → release in", S.DunkDelay, "s")

            task.delay(S.DunkDelay, function()
                if not S.Active then dunkPending = false; return end
                safeFire({ Action = "Jump", Jump = false })
                S.Dunks = S.Dunks + 1
                dbg("DUNK RELEASED ✓")
                dunkPending = false
            end)
        end
    end
end

-- ════════════════════════════════════════════════════════════
--  HOOK INSTALLATION  (★ core fix for Xeno)
-- ════════════════════════════════════════════════════════════
local hookInstalled  = false
local hookMethod     = "None"
local hookTestPassed = false

-- ── Strategy A : hookfunction  (Xeno's primary path) ────
if Env.hookfunction and remotesLoaded and not hookInstalled then
    local ok, err = pcall(function()
        local origFS
        origFS = Env.hookfunction(Action.FireServer, wrap(function(self, ...)
            --[[
                ★ KEY FIX:  We do NOT use checkcaller() here.
                In Xeno, checkcaller() returns true for ALL callers
                inside a hookfunction callback, which caused v2.1
                to skip every game call.
                
                Instead we use _selfFiring — a flag we set to true
                right before our own safeFire() calls and unset
                immediately after.  This reliably distinguishes
                "our release" from "game's shot start".
            ]]
            if _selfFiring then
                return origFS(self, ...)
            end

            -- Match both the original ref and any cloneref'd copy
            if self == Action or self == ActionOriginal then
                local args = { ... }

                -- hook verification probe
                if type(args[1]) == "table" and args[1]._nxTest then
                    hookTestPassed = true
                    return  -- swallow test; never reaches server
                end

                -- process real game call
                task.spawn(onIntercept, args)
            end

            return origFS(self, ...)
        end))
    end)

    if ok then
        hookInstalled = true
        hookMethod    = "hookfunction"
        print("[NEXUAL] hookfunction installed ✓")
    else
        warn("[NEXUAL] hookfunction error:", tostring(err))
    end
end

-- ── Strategy B : hookmetamethod (if available) ──────────
if Env.hookmetamethod and Env.getnamecallmethod and remotesLoaded and not hookInstalled then
    local ok, err = pcall(function()
        local old
        old = Env.hookmetamethod(game, "__namecall", wrap(function(self, ...)
            if _selfFiring then return old(self, ...) end
            local method = Env.getnamecallmethod()
            if (self == Action or self == ActionOriginal) and method == "FireServer" then
                local args = { ... }
                if type(args[1]) == "table" and args[1]._nxTest then
                    hookTestPassed = true
                    return
                end
                task.spawn(onIntercept, args)
            end
            return old(self, ...)
        end))
    end)
    if ok then hookInstalled, hookMethod = true, "hookmetamethod"
    else warn("[NEXUAL] hookmetamethod error:", tostring(err)) end
end

-- ── Strategy C : raw metatable (if available) ───────────
if Env.getrawmetatable and Env.getnamecallmethod and remotesLoaded and not hookInstalled then
    local ok, err = pcall(function()
        local mt  = Env.getrawmetatable(game)
        local old = mt.__namecall
        if Env.setreadonly then pcall(Env.setreadonly, mt, false) end
        mt.__namecall = wrap(function(self, ...)
            if _selfFiring then return old(self, ...) end
            local method = Env.getnamecallmethod()
            if (self == Action or self == ActionOriginal) and method == "FireServer" then
                local args = { ... }
                if type(args[1]) == "table" and args[1]._nxTest then
                    hookTestPassed = true
                    return
                end
                task.spawn(onIntercept, args)
            end
            return old(self, ...)
        end)
        if Env.setreadonly then pcall(Env.setreadonly, mt, true) end
    end)
    if ok then hookInstalled, hookMethod = true, "rawmetatable"
    else warn("[NEXUAL] rawmetatable error:", tostring(err)) end
end

-- ── Hook verification ───────────────────────────────────
if hookInstalled and remotesLoaded then
    task.spawn(function()
        task.wait(1.5)
        -- fire a dummy payload that the hook will swallow
        pcall(Action.FireServer, Action, { _nxTest = true })
        task.wait(1.0)
        if hookTestPassed then
            S.HookVerified = true
            hookMethod = hookMethod .. " (verified ✓)"
            print("[NEXUAL] Hook verification PASSED ✓")
        else
            S.HookVerified = false
            hookMethod = hookMethod .. " (UNVERIFIED ✗)"
            warn("[NEXUAL] Hook verification FAILED — the hook may not intercept C closures")
        end
    end)
end

-- ════════════════════════════════════════════════════════════
--  DIAGNOSTICS  (console)
-- ════════════════════════════════════════════════════════════
print("╔════════════════════════════════════════════╗")
print("║         NEXUAL v3.0  ·  DIAGNOSTICS       ║")
print("╠════════════════════════════════════════════╣")
print("║  Remotes          : " .. (remotesLoaded and "Connected ✓" or "NOT FOUND ✗"))
print("║  Hook strategy    : " .. hookMethod)
print("╠════════════════════════════════════════════╣")

local fnChecks = {
    {"hookfunction",       Env.hookfunction},
    {"newcclosure",        Env.newcclosure},
    {"checkcaller",        Env.checkcaller},
    {"setreadonly",         Env.setreadonly},
    {"setclipboard",       Env.setclipboard},
    {"getrawmetatable",    Env.getrawmetatable},
    {"hookmetamethod",     Env.hookmetamethod},
    {"getnamecallmethod",  Env.getnamecallmethod},
    {"cloneref",           Env.cloneref},
    {"getgc",              Env.getgc},
}

for _, v in ipairs(fnChecks) do
    local status = v[2] and "YES" or " no"
    print(("║  %-20s: %s"):format(v[1], status))
end
print("╚════════════════════════════════════════════╝")

-- ════════════════════════════════════════════════════════════
--  UI  ·  WINDOW
-- ════════════════════════════════════════════════════════════
local Window = Rayfield:CreateWindow({
    Name                = "Nexual v3.0  ·  Playground Assist",
    LoadingTitle        = "Nexual v3.0",
    LoadingSubtitle     = "Xeno-optimised build…",
    ConfigurationSaving = {
        Enabled    = true,
        FolderName = "Nexual",
        FileName   = "Playground_v30",
    },
    KeySystem = false,
})

-- ════════════════════════════════════════════════════════════
--  TAB  ·  SHOOTING
-- ════════════════════════════════════════════════════════════
local TabShoot = Window:CreateTab("Shooting", 4483362458)

-- ── auto green ──────────────────────────────────────────
TabShoot:CreateSection("Auto Green")

TabShoot:CreateToggle({
    Name         = "Enable Auto Green",
    CurrentValue = false,
    Flag         = "AG_Toggle",
    Callback     = function(v)
        S.AutoGreen = v
        if v then
            local note = hookInstalled
                and ("Active via " .. hookMethod .. "\nDelay: " .. S.GreenDelay .. " s")
                or  "Hook unavailable — enable Manual Mode below"
            Rayfield:Notify({ Title = "Auto Green " .. (v and "ON" or "OFF"), Content = note, Duration = 4 })
        end
    end,
})

local sliderGreen = TabShoot:CreateSlider({
    Name         = "Release Delay",
    Range        = { 0.01, 1.00 },
    Increment    = 0.01,
    Suffix       = " s",
    CurrentValue = 0.25,
    Flag         = "AG_Delay",
    Callback     = function(v) S.GreenDelay = v end,
})

TabShoot:CreateDropdown({
    Name            = "Quick Presets",
    Options         = {
        "Very Early  (0.10 s)",
        "Early       (0.18 s)",
        "Perfect     (0.25 s)",
        "Late        (0.35 s)",
        "Very Late   (0.50 s)",
    },
    CurrentOption   = { "Perfect     (0.25 s)" },
    MultipleOptions = false,
    Flag            = "AG_Preset",
    Callback        = function(o)
        local k = type(o) == "table" and o[1] or o
        local val = tonumber(k:match("%((.-)%s"))
        if val then
            S.GreenDelay = val
            pcall(function() sliderGreen:Set(val) end)
        end
    end,
})

-- ── manual trigger fallback ─────────────────────────────
TabShoot:CreateSection("Manual Mode  (Fallback)")

TabShoot:CreateParagraph({
    Title   = "When to use Manual Mode",
    Content = "If Auto Green does not auto-detect your shots\n"
            .. "(check Diagnostics → Hook status), enable this.\n\n"
            .. "Press your trigger key THE MOMENT you start a\n"
            .. "shot.  The script will send a perfectly-timed\n"
            .. "release after your configured delay.\n\n"
            .. "\"Require Ball\" prevents mis-fires when you\n"
            .. "don't have the basketball.",
})

TabShoot:CreateToggle({
    Name         = "Enable Manual Mode",
    CurrentValue = false,
    Flag         = "AG_Manual",
    Callback     = function(v)
        S.ManualMode = v
        if v then
            Rayfield:Notify({
                Title   = "Manual Mode ON",
                Content = "Press trigger key when you shoot.\n"
                        .. "Ball check: " .. (S.RequireBall and "ON" or "OFF"),
                Duration = 4,
            })
        end
    end,
})

TabShoot:CreateToggle({
    Name         = "Require Ball in Hand",
    CurrentValue = true,
    Flag         = "AG_BallCheck",
    Callback     = function(v) S.RequireBall = v end,
})

TabShoot:CreateKeybind({
    Name           = "Trigger Key",
    CurrentKeybind = "E",
    HoldToInteract = false,
    Flag           = "AG_Key",
    Callback       = function()
        if not S.Active then return end
        if not S.ManualMode then return end
        if not S.AutoGreen then return end
        if not remotesLoaded then return end
        if shotPending then return end

        -- cooldown
        if os.clock() - lastManualUse < MANUAL_COOLDOWN then
            dbg("Manual trigger: cooldown active, ignoring")
            return
        end

        -- ball check
        if S.RequireBall and not hasBall() then
            dbg("Manual trigger: no ball detected, ignoring")
            return
        end

        lastManualUse = os.clock()
        S.Shots = S.Shots + 1
        shotPending = true
        dbg("Manual trigger → green in", S.GreenDelay, "s")

        task.delay(S.GreenDelay, function()
            if not S.Active then shotPending = false; return end
            local ok = safeFire({ Shoot = false, Type = "Shoot" })
            if ok then
                S.Greens = S.Greens + 1
                dbg("Manual green released ✓")
            else
                S.Shots = S.Shots - 1  -- undo on failure
                dbg("Manual green FAILED")
            end
            shotPending = false
        end)
    end,
})

TabShoot:CreateButton({
    Name     = "Test Ball Detection",
    Callback = function()
        local has = hasBall()
        Rayfield:Notify({
            Title    = "Ball Detection",
            Content  = has and "Ball DETECTED ✓\nYou are holding a tool/ball." or "No ball found ✗\nYou don't appear to have a ball.\nTry picking one up and testing again.",
            Duration = 4,
        })
    end,
})

-- ── stats ───────────────────────────────────────────────
TabShoot:CreateSection("Shot Statistics")

local lblGreens = TabShoot:CreateLabel("Greens    →  0")
local lblShots  = TabShoot:CreateLabel("Shots     →  0")
local lblAcc    = TabShoot:CreateLabel("Accuracy  →  —")

TabShoot:CreateButton({
    Name     = "Reset Shot Stats",
    Callback = function()
        S.Greens, S.Shots = 0, 0
        Rayfield:Notify({ Title = "Reset", Content = "Shot statistics cleared.", Duration = 2 })
    end,
})

-- ════════════════════════════════════════════════════════════
--  TAB  ·  DUNKING
-- ════════════════════════════════════════════════════════════
local TabDunk = Window:CreateTab("Dunking", 4483362458)

TabDunk:CreateSection("Auto Dunk")

TabDunk:CreateToggle({
    Name         = "Enable Auto Dunk",
    CurrentValue = false,
    Flag         = "AD_Toggle",
    Callback     = function(v)
        S.AutoDunk = v
        if v then
            Rayfield:Notify({ Title = "Auto Dunk ON", Content = "Delay: " .. S.DunkDelay .. " s\nPress Space near the basket.", Duration = 3 })
        end
    end,
})

local sliderDunk = TabDunk:CreateSlider({
    Name         = "Release Delay",
    Range        = { 0.01, 1.00 },
    Increment    = 0.01,
    Suffix       = " s",
    CurrentValue = 0.20,
    Flag         = "AD_Delay",
    Callback     = function(v) S.DunkDelay = v end,
})

TabDunk:CreateDropdown({
    Name            = "Quick Presets",
    Options         = { "Fast  (0.10 s)", "Normal  (0.20 s)", "Slow  (0.35 s)" },
    CurrentOption   = { "Normal  (0.20 s)" },
    MultipleOptions = false,
    Flag            = "AD_Preset",
    Callback        = function(o)
        local k = type(o) == "table" and o[1] or o
        local val = tonumber(k:match("%((.-)%s"))
        if val then
            S.DunkDelay = val
            pcall(function() sliderDunk:Set(val) end)
        end
    end,
})

TabDunk:CreateSection("Dunk Statistics")

local lblDunks = TabDunk:CreateLabel("Dunks  →  0")

TabDunk:CreateButton({
    Name     = "Reset Dunk Count",
    Callback = function()
        S.Dunks = 0
        Rayfield:Notify({ Title = "Reset", Content = "Dunk count cleared.", Duration = 2 })
    end,
})

-- ════════════════════════════════════════════════════════════
--  TAB  ·  UTILITY
-- ════════════════════════════════════════════════════════════
local TabUtil = Window:CreateTab("Utility", 4483362458)

TabUtil:CreateSection("Quality of Life")

TabUtil:CreateToggle({
    Name         = "Anti-AFK",
    CurrentValue = true,
    Flag         = "U_AFK",
    Callback     = function(v) S.AntiAFK = v end,
})

TabUtil:CreateSection("Debug")

TabUtil:CreateToggle({
    Name         = "Debug Log  (console output)",
    CurrentValue = false,
    Flag         = "U_Debug",
    Callback     = function(v) S.DebugLog = v end,
})

TabUtil:CreateToggle({
    Name         = "Remote Spy  (log all Action calls)",
    CurrentValue = false,
    Flag         = "U_Spy",
    Callback     = function(v)
        S.RemoteSpy = v
        if v then
            Rayfield:Notify({
                Title    = "Remote Spy ON",
                Content  = "All Action:FireServer() calls will be\nprinted to the console (F9).\n\nTake a shot to see the exact format\nthe game uses.",
                Duration = 5,
            })
        end
    end,
})

TabUtil:CreateSection("Server")

TabUtil:CreateButton({
    Name = "Rejoin Server",
    Callback = function()
        Rayfield:Notify({ Title = "Rejoining…", Content = "Returning to this server.", Duration = 2 })
        task.wait(1)
        pcall(TeleportService.TeleportToPlaceInstance, TeleportService, game.PlaceId, game.JobId, player)
    end,
})

TabUtil:CreateButton({
    Name = "Server Hop",
    Callback = function()
        Rayfield:Notify({ Title = "Hopping…", Content = "Finding a new server.", Duration = 2 })
        task.wait(1)
        pcall(TeleportService.Teleport, TeleportService, game.PlaceId, player)
    end,
})

if Env.setclipboard then
    TabUtil:CreateButton({
        Name = "Copy Place ID",
        Callback = function()
            pcall(Env.setclipboard, tostring(game.PlaceId))
            Rayfield:Notify({ Title = "Copied", Content = "Place ID → clipboard", Duration = 2 })
        end,
    })
    TabUtil:CreateButton({
        Name = "Copy Job ID",
        Callback = function()
            pcall(Env.setclipboard, tostring(game.JobId))
            Rayfield:Notify({ Title = "Copied", Content = "Job ID → clipboard", Duration = 2 })
        end,
    })
end

TabUtil:CreateSection("Script Control")

TabUtil:CreateButton({
    Name = "Destroy Nexual",
    Callback = function()
        S.Active = false
        for _, c in ipairs(connections) do pcall(function() c:Disconnect() end) end
        Rayfield:Notify({ Title = "Shutting Down", Content = "Goodbye.", Duration = 2 })
        task.wait(2)
        pcall(function() Rayfield:Destroy() end)
    end,
})

-- ════════════════════════════════════════════════════════════
--  TAB  ·  DIAGNOSTICS
-- ════════════════════════════════════════════════════════════
local TabDiag = Window:CreateTab("Diagnostics", 4483362458)

TabDiag:CreateSection("Session")
TabDiag:CreateLabel("Player   →  " .. player.Name)
TabDiag:CreateLabel("Display  →  " .. player.DisplayName)
TabDiag:CreateLabel("Place    →  " .. tostring(game.PlaceId))
local lblUptime = TabDiag:CreateLabel("Uptime   →  00:00:00")

TabDiag:CreateSection("Hook Status")

local hookStatusText
if hookInstalled then
    hookStatusText = "Hook installed via: " .. hookMethod
        .. "\n\nVerification runs ~2.5 s after load."
        .. "\nCheck console (F9) for result."
        .. "\n\n★ FIX applied in v3.0:"
        .. "\nReplaced checkcaller() with _selfFiring flag."
        .. "\ncheckcaller() returned true for ALL callers"
        .. "\ninside hookfunction on Xeno, blocking everything."
else
    hookStatusText = "No hook could be installed."
        .. "\n\nUse Manual Mode in the Shooting tab."
        .. "\nAlso enable Remote Spy in Utility tab"
        .. "\nto see what the game sends when you shoot."
end

TabDiag:CreateParagraph({ Title = "Hook Info", Content = hookStatusText })

TabDiag:CreateLabel("Remotes  →  " .. (remotesLoaded and "Connected ✓" or "Not Found ✗"))

-- dynamic label updated after verification
local lblHookStatus = TabDiag:CreateLabel("Hook     →  " .. hookMethod .. "  (verifying…)")

TabDiag:CreateSection("Executor Capabilities")

local capLines = {}
for _, v in ipairs(fnChecks) do
    capLines[#capLines + 1] = (v[2] and "YES" or " no") .. "   " .. v[1]
end
TabDiag:CreateParagraph({ Title = "Available Functions", Content = table.concat(capLines, "\n") })

TabDiag:CreateSection("Troubleshooting")

TabDiag:CreateParagraph({
    Title   = "Remote Spy  ·  How to use",
    Content = "1. Go to Utility tab → enable Remote Spy\n"
            .. "2. Open the console (press F9)\n"
            .. "3. Take a shot in-game (start & release)\n"
            .. "4. Look at the console for lines starting\n"
            .. "   with [NEXUAL SPY]\n"
            .. "5. These show the EXACT data the game sends\n\n"
            .. "This helps verify Auto Green is matching\n"
            .. "the correct remote format.",
})

TabDiag:CreateButton({
    Name = "Run Hook Test Now",
    Callback = function()
        if not hookInstalled then
            Rayfield:Notify({ Title = "No Hook", Content = "Cannot test — no hook is installed.", Duration = 3 })
            return
        end
        hookTestPassed = false
        Rayfield:Notify({ Title = "Testing…", Content = "Firing test payload…", Duration = 2 })
        task.spawn(function()
            pcall(Action.FireServer, Action, { _nxTest = true })
            task.wait(1)
            if hookTestPassed then
                S.HookVerified = true
                Rayfield:Notify({ Title = "Hook Test PASSED ✓", Content = "The hook is intercepting remote calls.", Duration = 4 })
                pcall(function() lblHookStatus:Set("Hook     →  " .. hookMethod:gsub(" %b()", "") .. "  (verified ✓)") end)
            else
                S.HookVerified = false
                Rayfield:Notify({ Title = "Hook Test FAILED ✗", Content = "The hook is NOT intercepting calls.\nUse Manual Mode instead.\nEnable Remote Spy to debug.", Duration = 6 })
                pcall(function() lblHookStatus:Set("Hook     →  FAILED ✗  (use Manual Mode)") end)
            end
        end)
    end,
})

TabDiag:CreateSection("About")
TabDiag:CreateParagraph({
    Title   = "Nexual v3.0  ·  Xeno Build",
    Content = "Built specifically for Xeno executor.\n\n"
            .. "Core fix:  checkcaller() inside hookfunction\n"
            .. "returns true for ALL callers on Xeno.  v3.0\n"
            .. "uses a _selfFiring flag instead, which correctly\n"
            .. "distinguishes game calls from script calls.\n\n"
            .. "Use responsibly.",
})

-- ════════════════════════════════════════════════════════════
--  INPUT  ·  PC SPACEBAR → AUTO DUNK
-- ════════════════════════════════════════════════════════════
safeConnect(UserInputService.InputBegan, function(input, gpe)
    if gpe then return end
    if not S.Active or not S.AutoDunk or not remotesLoaded then return end
    if dunkPending then return end

    if input.KeyCode == Enum.KeyCode.Space then
        dunkPending = true
        dbg("Spacebar → auto-dunk in", S.DunkDelay, "s")

        task.delay(S.DunkDelay, function()
            if S.AutoDunk and S.Active then
                safeFire({ Action = "Jump", Jump = false })
                S.Dunks = S.Dunks + 1
                dbg("PC dunk released ✓")
            end
            dunkPending = false
        end)
    end
end)

-- ════════════════════════════════════════════════════════════
--  ANTI-AFK
-- ════════════════════════════════════════════════════════════
do
    local VirtualUser
    pcall(function() VirtualUser = game:GetService("VirtualUser") end)

    if VirtualUser then
        pcall(function()
            safeConnect(player.Idled, function()
                if S.AntiAFK and S.Active then
                    pcall(function()
                        VirtualUser:CaptureController()
                        VirtualUser:ClickButton2(Vector2.new())
                    end)
                    dbg("Anti-AFK: idle nudge")
                end
            end)
        end)

        task.spawn(function()
            while S.Active do
                task.wait(120)
                if S.AntiAFK and S.Active then
                    pcall(function()
                        VirtualUser:CaptureController()
                        VirtualUser:ClickButton2(Vector2.new())
                    end)
                end
            end
        end)
    end
end

-- ════════════════════════════════════════════════════════════
--  LIVE UI UPDATES  (1 Hz)
-- ════════════════════════════════════════════════════════════
task.spawn(function()
    -- wait for hook verification to finish before first UI update
    task.wait(3)
    if S.HookVerified then
        pcall(function()
            lblHookStatus:Set("Hook     →  " .. hookMethod)
        end)
    elseif hookInstalled then
        pcall(function()
            lblHookStatus:Set("Hook     →  " .. hookMethod)
        end)
    end

    while S.Active do
        pcall(function()
            lblGreens:Set("Greens    →  " .. S.Greens)
            lblShots:Set("Shots     →  " .. S.Shots)
            lblAcc:Set("Accuracy  →  " .. acc())
            lblDunks:Set("Dunks     →  " .. S.Dunks)
            lblUptime:Set("Uptime    →  " .. uptime())
        end)
        task.wait(1)
    end
end)

-- ════════════════════════════════════════════════════════════
--  STARTUP
-- ════════════════════════════════════════════════════════════
local startMsg = {
    "Remotes: " .. (remotesLoaded and "Connected ✓" or "Not Found"),
    "Hook:    " .. hookMethod,
    "",
}

if hookInstalled then
    table.insert(startMsg, "★ checkcaller fix applied")
    table.insert(startMsg, "Hook is verifying… check console (F9)")
    table.insert(startMsg, "")
    table.insert(startMsg, "Enable Remote Spy in Utility tab to")
    table.insert(startMsg, "watch all remote traffic in console.")
else
    table.insert(startMsg, "No hook available.")
    table.insert(startMsg, "Use Manual Mode in Shooting tab.")
end

Rayfield:Notify({
    Title    = "Nexual v3.0 · Loaded",
    Content  = table.concat(startMsg, "\n"),
    Duration = 8,
})

print("[NEXUAL v3.0] Loaded · " .. os.date("%X"))
print("[NEXUAL v3.0] Hook: " .. hookMethod)
print("[NEXUAL v3.0] Awaiting hook verification…")
