-- Script 1: passive remote + state logger. It observes only and never calls a remote.
-- Keys: Insert show/hide, PageUp/PageDown scroll, Home copy log, End unload.

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local LocalPlayer = Players.LocalPlayer
local env = getgenv()

if env.HE_Logger then env.HE_Logger.unload() end

-- One namecall hook per session, shared with Script 2. It only forwards to the original.
local function getBus()
    if env.HE_Bus then return env.HE_Bus end
    local bus = { subscribers = {} }
    local function copy(v, depth, seen)
        if type(v) ~= "table" then return v end
        if seen[v] then return "<cycle>" end
        if depth > 5 then return "<depth limit>" end
        seen[v] = true
        local out, n = {}, 0
        for k, item in next, v do
            n = n + 1
            if n > 100 then out["<truncated>"] = true break end
            out[k] = copy(item, depth + 1, seen)
        end
        seen[v] = nil
        return out
    end
    local original
    local function hook(self, ...)
        local method = getnamecallmethod()
        if (method == "FireServer" or method == "fireServer"
            or method == "InvokeServer" or method == "invokeServer")
            and typeof(self) == "Instance" and next(bus.subscribers) then
            local args = table.pack(...)
            for i = 1, args.n do args[i] = copy(args[i], 1, {}) end
            local stamp = os.clock()
            -- Deferred so that no other namecall runs before the original call.
            task.defer(function()
                for _, fn in pairs(bus.subscribers) do
                    local ok, err = pcall(fn, self, method, args, stamp)
                    if not ok then warn("[HE] subscriber error: " .. tostring(err)) end
                end
            end)
        end
        return original(self, ...)
    end
    original = hookmetamethod(game, "__namecall", newcclosure and newcclosure(hook) or hook)
    env.HE_Bus = bus
    return bus
end

local MAX_ENTRIES, VISIBLE, MAX_CHARS = 200, 28, 170
local remoteLog, stateLog = {}, {}
local connections, drawings = {}, {}
local visible, scroll, dirty, alive = true, 0, true, true
local startClock, sequence = os.clock(), 0

local function push(buffer, text)
    sequence = sequence + 1
    table.insert(buffer, { id = sequence, text = string.format("%8.3f  %s", os.clock() - startClock, text) })
    if #buffer > MAX_ENTRIES then table.remove(buffer, 1) end
    dirty = true
end

local function describe(v, depth)
    local t = typeof(v)
    if t == "nil" then return "nil" end
    if t == "number" then return string.format("number %.17g", v) end
    if t == "string" then return string.format("string %q", v) end
    if t == "boolean" then return "boolean " .. tostring(v) end
    if t == "Instance" then return "Instance " .. v:GetFullName() end
    if t == "table" then
        local keys = {}
        for k in pairs(v) do table.insert(keys, k) end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        local parts = {}
        for _, k in ipairs(keys) do
            table.insert(parts, tostring(k) .. "=" .. ((depth or 0) < 5 and describe(v[k], (depth or 0) + 1) or "..."))
        end
        return "table {" .. table.concat(parts, ", ") .. "}"
    end
    return t .. " " .. tostring(v)
end

local bus = getBus()
bus.subscribers.logger = function(remote, method, args)
    if not alive then return end
    local class = remote.ClassName
    if class ~= "RemoteEvent" and class ~= "UnreliableRemoteEvent" and class ~= "RemoteFunction" then return end
    local parts = {}
    for i = 1, args.n do parts[i] = "[" .. i .. "] " .. describe(args[i]) end
    local line = string.format("%s:%s argc=%d  %s", remote:GetFullName(), method, args.n, table.concat(parts, " | "))
    push(remoteLog, line)
    print("[HE remote] " .. line)
end

local function newDrawing(kind, props)
    local d = Drawing.new(kind)
    for k, val in pairs(props) do d[k] = val end
    table.insert(drawings, d)
    return d
end

local background = newDrawing("Square", { Filled = true, Color = Color3.new(0, 0, 0), Transparency = 0.65,
    Position = Vector2.new(8, 90), Size = Vector2.new(1080, (VISIBLE + 2) * 15), Visible = true, ZIndex = 1 })
local rows = {}
for i = 1, VISIBLE + 1 do
    rows[i] = newDrawing("Text", { Size = 13, Font = 2, Outline = true, Color = Color3.new(1, 1, 1),
        Position = Vector2.new(14, 94 + (i - 1) * 15), Visible = true, ZIndex = 2 })
end

local function render()
    if not dirty then return end
    dirty = false
    background.Visible = visible
    local half = math.floor(VISIBLE / 2)
    local function column(buffer, firstRow, title, color)
        local header = rows[firstRow]
        header.Text = string.format("%s (%d/%d, scroll %d)", title, #buffer, MAX_ENTRIES, scroll)
        header.Color, header.Visible = Color3.new(1, 0.85, 0.3), visible
        local newest = math.max(#buffer - scroll, math.min(#buffer, half - 1))
        for i = 1, half - 1 do
            local row, entry = rows[firstRow + i], buffer[newest - (half - 1) + i]
            row.Text = entry and string.sub(entry.text, 1, MAX_CHARS) or ""
            row.Color, row.Visible = color, visible
        end
    end
    column(remoteLog, 1, "REMOTES", Color3.new(0.6, 1, 0.6))
    column(stateLog, half + 1, "STATE", Color3.new(0.7, 0.85, 1))
    for i = 2 * half + 1, #rows do rows[i].Visible = false end
end

local mouse = LocalPlayer:GetMouse()
local last, lastSample = {}, {}

local function logChange(key, text, minInterval)
    if last[key] == text then return end
    local now = os.clock()
    if minInterval and now - (lastSample[key] or 0) < minInterval then return end
    last[key], lastSample[key] = text, now
    push(stateLog, key .. " = " .. text)
end

local function vec(v) return string.format("(%.3f, %.3f, %.3f)", v.X, v.Y, v.Z) end

local previousMouse = Vector2.new(mouse.X, mouse.Y)
local valueTimer, knownKeys = 0, {}

table.insert(connections, RunService.RenderStepped:Connect(function(dt)
    -- Sampled every frame, logged only on change (continuous values at most 10 Hz).
    local hit = mouse.Hit
    if hit then logChange("mouse.Hit", vec(hit.Position), 0.1) end
    local position = Vector2.new(mouse.X, mouse.Y)
    local screenDelta, rawDelta = position - previousMouse, UserInputService:GetMouseDelta()
    previousMouse = position
    if screenDelta.Magnitude > 0 or rawDelta.Magnitude > 0 then
        logChange("mouse.Delta", string.format("screen(%.1f, %.1f) locked(%.1f, %.1f)",
            screenDelta.X, screenDelta.Y, rawDelta.X, rawDelta.Y), 0.1)
    end
    local camera = workspace.CurrentCamera
    if camera then logChange("camera.Look", vec(camera.CFrame.LookVector), 0.1) end
    local character = LocalPlayer.Character
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")
    local tool = character and character:FindFirstChildOfClass("Tool")
    logChange("humanoid.State", humanoid and humanoid:GetState().Name or "none")
    logChange("tool", tool and tool.Name or "none")

    valueTimer = valueTimer + dt
    if valueTimer >= 0.1 then
        valueTimer = 0
        local current = {}
        for name, value in pairs(LocalPlayer:GetAttributes()) do current["attr " .. name] = tostring(value) end
        for _, object in ipairs(LocalPlayer:GetDescendants()) do
            if object:IsA("ValueBase") then current["value " .. object:GetFullName()] = tostring(object.Value) end
        end
        for key, value in pairs(current) do logChange(key, value) end
        for key in pairs(knownKeys) do
            if current[key] == nil then logChange(key, "<removed>") end
        end
        knownKeys = current
    end
    render()
end))

local function unload()
    if not alive then return end
    alive = false
    bus.subscribers.logger = nil
    for _, c in ipairs(connections) do c:Disconnect() end
    for _, d in ipairs(drawings) do d:Remove() end
    env.HE_Logger = nil
    print("[HE] logger unloaded (the shared namecall hook stays as a passthrough)")
end

local function dump()
    local out = { "== REMOTES ==" }
    for _, e in ipairs(remoteLog) do table.insert(out, e.text) end
    table.insert(out, "== STATE ==")
    for _, e in ipairs(stateLog) do table.insert(out, e.text) end
    local text = table.concat(out, "\n")
    if setclipboard then setclipboard(text) print("[HE] log copied") else print(text) end
end

table.insert(connections, UserInputService.InputBegan:Connect(function(input, processed)
    if processed then return end
    local key = input.KeyCode
    if key == Enum.KeyCode.Insert then visible, dirty = not visible, true
    elseif key == Enum.KeyCode.PageUp then scroll, dirty = math.min(scroll + 5, MAX_ENTRIES), true
    elseif key == Enum.KeyCode.PageDown then scroll, dirty = math.max(scroll - 5, 0), true
    elseif key == Enum.KeyCode.Home then dump()
    elseif key == Enum.KeyCode.End then unload() end
end))

env.HE_Logger = { unload = unload }
print("[HE] logger running")
