-- Script 3: trajectory + aim solver overlay. Read-only. Load Script 2 first (same session).
-- Keys: F6 show/hide, F8 next candidate, F5 pick candidate nearest the mouse aim,
--       - / = preview power for your own aim line, F7 unload.

-- PURE-BEGIN
local atan2 = math.atan2 or math.atan
local TWO_PI = math.pi * 2
local S = {}
local SUBSTEP = 1 / 60

local function len(x, z) return math.sqrt(x * x + z * z) end

local function timeToCircle(px, pz, vx, vz, cx, cz, radius)
    local ox, oz = px - cx, pz - cz
    local a, b = vx * vx + vz * vz, ox * vx + oz * vz
    if a < 1e-12 or b >= 0 then return nil end
    local c = ox * ox + oz * oz - radius * radius
    local disc = b * b - a * c
    if disc < 0 then return nil end
    return math.max(0, (-b - math.sqrt(disc)) / a)
end

local function timeToRail(px, pz, vx, vz, rail, r)
    local vn = vx * rail.nx + vz * rail.nz
    if vn >= -1e-9 then return nil end
    local d = (px - rail.cx) * rail.nx + (pz - rail.cz) * rail.nz
    if d < 0 then return nil end
    local t = math.max(0, (d - r) / -vn)
    local along = (px + vx * t - rail.cx) * -rail.nz + (pz + vz * t - rail.cz) * rail.nx
    if math.abs(along) > rail.half + 0.25 * r then return nil end
    return t
end

local function wallFor(cal, rail)
    return (cal.walls and cal.walls[string.format("n=%.0f,%.0f", rail.nx, rail.nz)]) or cal.pooledWall
end

function S.speedFor(cal, power)
    local k = cal.power
    if not k or #k == 0 then return nil end
    if #k == 1 then return math.abs(power - k[1].p) < 0.026 and k[1].v or nil end
    for i = 2, #k do
        if power >= k[i - 1].p - 1e-9 and power <= k[i].p + 1e-9 then
            return k[i - 1].v + (k[i].v - k[i - 1].v) * (power - k[i - 1].p) / (k[i].p - k[i - 1].p)
        end
    end
    return nil
end

-- Inverse curve. No extrapolation: returns nil plus "low" or "high" outside the measured range.
function S.powerFor(cal, speed)
    local k = cal.power
    if not k or #k < 2 then return nil, "need 2+ power levels" end
    if speed < k[1].v then return nil, "low" end
    for i = 2, #k do
        if speed <= k[i].v and k[i].v > k[i - 1].v then
            return k[i - 1].p + (k[i].p - k[i - 1].p) * (speed - k[i - 1].v) / (k[i].v - k[i - 1].v)
        end
    end
    return nil, "high"
end

function S.gameAngle(cal, dx, dz)
    local a = cal.angle
    if not a then return nil end
    return (a.sign * atan2(dz, dx) + a.offset) % TWO_PI
end

-- Needs cal.decel. A missing wall or transfer value ends the affected path at that contact.
function S.simulate(snap, cal, dirX, dirZ, speed, maxBanks)
    local r = snap.r
    local balls, cue = {}, nil
    for _, b in ipairs(snap.balls) do
        local s = { id = b.id, x = b.x, z = b.z, vx = 0, vz = 0, banks = 0, path = { { x = b.x, z = b.z } } }
        balls[#balls + 1] = s
        if b.id == snap.cue.id then cue = s end
    end
    cue.vx, cue.vz = dirX * speed, dirZ * speed
    local result = { cuePath = cue.path, notes = {} }
    local object

    local function mark(b) b.path[#b.path + 1] = { x = b.x, z = b.z } end
    local function stop(b) b.vx, b.vz, b.stopped = 0, 0, true mark(b) end

    for _ = 1, 60 * 15 do
        local active = false
        for _, b in ipairs(balls) do
            local s = len(b.vx, b.vz)
            b.decay = 1
            if s > 0 then
                local d, new = cal.decel, nil
                if d.model == "exp" then new = s * math.exp(-d.value * SUBSTEP)
                else new = math.max(0, s - d.value * SUBSTEP) end
                if new < 0.2 then stop(b)
                else
                    local mean = (s + new) / 2
                    b.vx, b.vz = b.vx * mean / s, b.vz * mean / s
                    b.decay = new / mean
                    active = true
                end
            end
        end
        if not active then break end

        local remaining = SUBSTEP
        for _ = 1, 12 do
            local best, bt = nil, remaining
            for i, a in ipairs(balls) do
                if not a.gone and (a.vx ~= 0 or a.vz ~= 0) then
                    for _, p in ipairs(snap.pockets) do
                        local t = timeToCircle(a.x, a.z, a.vx, a.vz, p.x, p.z, p.r)
                        if t and t <= bt then best, bt = { kind = "pocket", a = a }, t end
                    end
                    for _, rail in ipairs(snap.rails) do
                        local t = timeToRail(a.x, a.z, a.vx, a.vz, rail, r)
                        if t and t < bt then best, bt = { kind = "rail", a = a, rail = rail }, t end
                    end
                    for j, b in ipairs(balls) do
                        if i ~= j and not b.gone then
                            local t = timeToCircle(a.x - b.x, a.z - b.z, a.vx - b.vx, a.vz - b.vz, 0, 0, 2 * r)
                            if t and t < bt then best, bt = { kind = "ball", a = a, b = b }, t end
                        end
                    end
                end
            end
            for _, b in ipairs(balls) do b.x, b.z = b.x + b.vx * bt, b.z + b.vz * bt end
            remaining = remaining - bt
            if not best then break end
            local a = best.a
            if best.kind == "pocket" then
                stop(a)
                a.gone = true
                if a == cue then result.scratch = true end
                if a == object then result.objectPocketed = true end
            elseif best.kind == "rail" then
                local wall = wallFor(cal, best.rail)
                a.banks = a.banks + 1
                if not wall then
                    stop(a)
                    result.notes.noRestitution = true
                elseif a.banks > maxBanks then stop(a)
                else
                    local nx, nz = best.rail.nx, best.rail.nz
                    local vn, vt = a.vx * nx + a.vz * nz, a.vx * -nz + a.vz * nx
                    vn, vt = -vn * wall.e, vt * wall.kt
                    a.vx, a.vz = vn * nx - vt * nz, vn * nz + vt * nx
                    mark(a)
                end
            else
                local b = best.b
                local nx, nz = b.x - a.x, b.z - a.z
                local n = len(nx, nz)
                nx, nz = nx / n, nz / n
                if not result.ghost and (a == cue or b == cue) then
                    object = a == cue and b or a
                    result.ghost = { x = cue.x, z = cue.z }
                    result.objectId, result.objectPath = object.id, object.path
                    result.objectStart = { x = object.x, z = object.z }
                end
                mark(a) mark(b)
                if not cal.transfer then
                    stop(a) stop(b)
                    result.notes.noTransfer = true
                else
                    local u = (a.vx - b.vx) * nx + (a.vz - b.vz) * nz
                    local j = cal.transfer.q * u
                    a.vx, a.vz = a.vx - j * nx, a.vz - j * nz
                    b.vx, b.vz = b.vx + j * nx, b.vz + j * nz
                end
            end
            if remaining <= 1e-9 then break end
        end
        for _, b in ipairs(balls) do b.vx, b.vz = b.vx * b.decay, b.vz * b.decay end
    end
    for _, b in ipairs(balls) do mark(b) end
    return result
end

-- Smallest gap between a straight centre path and other balls (negative means blocked).
local function clearance(snap, x0, z0, x1, z1, skipA, skipB)
    local dx, dz = x1 - x0, z1 - z0
    local l2 = dx * dx + dz * dz
    local worst = math.huge
    for _, b in ipairs(snap.balls) do
        if b.id ~= skipA and b.id ~= skipB then
            local t = l2 > 0 and math.max(0, math.min(1, ((b.x - x0) * dx + (b.z - z0) * dz) / l2)) or 0
            worst = math.min(worst, len(b.x - x0 - dx * t, b.z - z0 - dz * t) - 2 * snap.r)
        end
    end
    return worst
end

local function railBlocks(snap, x0, z0, x1, z1)
    for _, rail in ipairs(snap.rails) do
        local t = timeToRail(x0, z0, x1 - x0, z1 - z0, rail, snap.r)
        if t and t < 0.98 then return true end
    end
    return false
end

-- Direct pots only: every object ball against every pocket. Geometry needs no calibration.
function S.candidates(snap, maxCutDeg)
    local out, r, cue = {}, snap.r, snap.cue
    for _, ball in ipairs(snap.balls) do
        if ball.id ~= cue.id then
            for index, p in ipairs(snap.pockets) do
                local ox, oz = p.x - ball.x, p.z - ball.z
                local d2 = len(ox, oz)
                if d2 > 1e-6 then
                    local ux, uz = ox / d2, oz / d2
                    local gx, gz = ball.x - ux * 2 * r, ball.z - uz * 2 * r
                    local d1 = len(gx - cue.x, gz - cue.z)
                    if d1 > 1e-6 then
                        local dx, dz = (gx - cue.x) / d1, (gz - cue.z) / d1
                        local cos = math.max(-1, math.min(1, dx * ux + dz * uz))
                        local cut = math.deg(math.acos(cos))
                        if cut <= maxCutDeg then
                            local clear = math.min(clearance(snap, cue.x, cue.z, gx, gz, cue.id, ball.id),
                                clearance(snap, ball.x, ball.z, p.x, p.z, cue.id, ball.id))
                            -- The object ball only has to reach the pocket mouth.
                            local k = math.max(0, d2 - p.r) / d2
                            if clear > 0 and not railBlocks(snap, cue.x, cue.z, gx, gz)
                                and not railBlocks(snap, ball.x, ball.z, ball.x + ox * k, ball.z + oz * k) then
                                out[#out + 1] = {
                                    ball = ball, pocket = p, pocketIndex = index, gx = gx, gz = gz,
                                    dx = dx, dz = dz, cos = cos, cut = cut, d1 = d1, d2 = d2, clear = clear,
                                    score = cos * (0.5 + 0.5 * math.min(1, clear / (2 * r)))
                                        / (1 + (d1 + d2) / (100 * r)),
                                }
                            end
                        end
                    end
                end
            end
        end
    end
    table.sort(out, function(a, b) return a.score > b.score end)
    return out
end

-- Launch speed so the object ball arrives able to roll about 4 more radii (design margin).
function S.requiredSpeed(cal, cand, r)
    local d, t = cal.decel, cal.transfer
    if not d or not t then return nil end
    local margin = 4 * r
    local function before(v, dist)
        if d.model == "exp" then return v + d.value * dist end
        return math.sqrt(v * v + 2 * d.value * dist)
    end
    local objectStart = before(before(0, margin), cand.d2)
    return before(objectStart / (t.q * cand.cos), cand.d1)
end
-- PURE-END

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local env = getgenv()
local LocalPlayer = Players.LocalPlayer

if env.HE_Solver then env.HE_Solver.unload() end
assert(env.HE_World and env.HE_Calibration, "[HE] run Script 2 first")

local CONFIG = { maxBanks = 3, maxCutDeg = 82, minInterval = 0.1, aimEpsilon = 0.05, settleTime = 0.4 }

local lines, used, alive, visible = {}, 0, true, true
local hud = Drawing.new("Text")
hud.Size, hud.Font, hud.Outline, hud.Color = 15, 2, true, Color3.new(1, 1, 1)
hud.Position = Vector2.new(14, 80)

local shapes = {} -- world-space polylines, reprojected every frame
local text = ""
local selected, followMouse, previewPower = 1, false, nil
local lastCompute, lastAim, lastHash, layoutChanged, force = 0, nil, nil, 0, true

local function line(a, b, color, thickness)
    used = used + 1
    local l = lines[used]
    if not l then l = Drawing.new("Line") lines[used] = l end
    l.From, l.To, l.Color, l.Thickness, l.Visible = a, b, color, thickness, true
end

local function draw()
    used = 0
    local camera = workspace.CurrentCamera
    if visible and camera then
        local cf, near = camera.CFrame, -0.1
        for _, shape in ipairs(shapes) do
            for i = 2, #shape.points do
                local a, b = cf:PointToObjectSpace(shape.points[i - 1]), cf:PointToObjectSpace(shape.points[i])
                if a.Z < near or b.Z < near then
                    -- Clip the part behind the camera.
                    if a.Z >= near then a = a:Lerp(b, (near - a.Z) / (b.Z - a.Z)) end
                    if b.Z >= near then b = b:Lerp(a, (near - b.Z) / (a.Z - b.Z)) end
                    local pa = camera:WorldToViewportPoint(cf:PointToWorldSpace(a))
                    local pb = camera:WorldToViewportPoint(cf:PointToWorldSpace(b))
                    line(Vector2.new(pa.X, pa.Y), Vector2.new(pb.X, pb.Y), shape.color, shape.thickness)
                end
            end
        end
    end
    for i = used + 1, #lines do lines[i].Visible = false end
    hud.Text, hud.Visible = text, visible
end

local function addPath(path, y, color, thickness)
    local points = {}
    for i, p in ipairs(path) do points[i] = Vector3.new(p.x, y, p.z) end
    shapes[#shapes + 1] = { points = points, color = color, thickness = thickness or 2 }
end

local function addCircle(x, y, z, radius, color)
    local path = {}
    for i = 0, 24 do
        local a = i / 24 * TWO_PI
        path[#path + 1] = { x = x + math.cos(a) * radius, z = z + math.sin(a) * radius }
    end
    addPath(path, y, color, 2)
end

local mouse = LocalPlayer:GetMouse()

local function aimPoint(planeY)
    local camera = workspace.CurrentCamera
    local m = UserInputService:GetMouseLocation()
    local ray = camera:ViewportPointToRay(m.X, m.Y)
    if math.abs(ray.Direction.Y) > 1e-4 then
        local t = (planeY - ray.Origin.Y) / ray.Direction.Y
        if t > 0 then return ray.Origin + ray.Direction * t end
    end
    return mouse.Hit.Position
end

local function describeAim(cal, dx, dz)
    local a = S.gameAngle(cal, dx, dz)
    if a then return string.format("angle %.2f deg (%.6f rad)", math.deg(a), a) end
    return string.format("world heading %.2f deg (game angle mapping not measured)", math.deg(atan2(dz, dx)) % 360)
end

local function missingValues(cal)
    local m = {}
    if not cal.decel then m[#m + 1] = "deceleration" end
    if not cal.pooledWall then m[#m + 1] = "cushion restitution" end
    if not cal.transfer then m[#m + 1] = "ball transfer" end
    if not cal.power or #cal.power < 2 then m[#m + 1] = "power curve (2+ levels)" end
    if not cal.angle then m[#m + 1] = "angle mapping" end
    return #m > 0 and ("MISSING: " .. table.concat(m, ", ")) or "all calibration values present"
end

local function compute(snap, aim)
    local cal, y, r = env.HE_Calibration, snap.planeY, snap.r
    shapes = {}
    local out = { missingValues(cal) }

    local mx, mz = aim.X - snap.cue.x, aim.Z - snap.cue.z
    local ml = math.sqrt(mx * mx + mz * mz)
    if ml > 1e-3 then mx, mz = mx / ml, mz / ml else mx, mz = 1, 0 end

    local maxPower = cal.power and cal.power[#cal.power].p
    local power = previewPower or maxPower
    local speed = power and S.speedFor(cal, power)
    if cal.decel and speed then
        local own = S.simulate(snap, cal, mx, mz, speed, CONFIG.maxBanks)
        addPath(own.cuePath, y, Color3.new(1, 1, 1), 1)
        if own.ghost then addCircle(own.ghost.x, y, own.ghost.z, r, Color3.new(1, 1, 1)) end
        if own.objectPath then addPath(own.objectPath, y, Color3.new(0.7, 0.7, 0.7), 1) end
        out[#out + 1] = string.format("your aim (white): %s, preview power %.2f%s",
            describeAim(cal, mx, mz), power, own.scratch and " SCRATCH" or "")
    else
        addPath({ snap.cue, { x = snap.cue.x + mx * 20 * r, z = snap.cue.z + mz * 20 * r } }, y, Color3.new(1, 1, 1), 1)
        out[#out + 1] = "your aim (white, direction only): " .. describeAim(cal, mx, mz)
    end

    local list = S.candidates(snap, CONFIG.maxCutDeg)
    if #snap.pockets == 0 then out[#out + 1] = "no pockets found: mark the table (F3 in Script 2)" end
    if #list == 0 then
        out[#out + 1] = "no clear direct pot"
    else
        if followMouse then
            local best = -2
            for i, c in ipairs(list) do
                local dot = c.dx * mx + c.dz * mz
                if dot > best then best, selected = dot, i end
            end
        end
        selected = (selected - 1) % #list + 1
        local c = list[selected]
        local need = S.requiredSpeed(cal, c, r)
        local recommended, why
        if need then recommended, why = S.powerFor(cal, need) end
        if why == "low" then recommended, why = cal.power[1].p, "below measured range, lowest used" end

        addPath({ snap.cue, { x = c.gx, z = c.gz } }, y, Color3.new(0.2, 1, 0.3), 2)
        addCircle(c.gx, y, c.gz, r, Color3.new(0.2, 1, 0.3))
        addPath({ c.ball, c.pocket }, y, Color3.new(1, 0.8, 0.1), 2)
        addCircle(c.pocket.x, y, c.pocket.z, c.pocket.r, Color3.new(1, 0.3, 0.2))

        local verdict = "not simulated"
        if recommended and cal.decel then
            local sim = S.simulate(snap, cal, c.dx, c.dz, S.speedFor(cal, recommended), CONFIG.maxBanks)
            addPath(sim.cuePath, y, Color3.new(0.3, 0.7, 1), 1)
            verdict = (sim.objectPocketed and sim.objectId == c.ball.id) and "sim: pots" or "sim: does NOT pot"
            if sim.scratch then verdict = verdict .. ", SCRATCH" end
        end
        out[#out + 1] = string.format("#%d/%d %s -> pocket %d, cut %.1f deg: %s", selected, #list,
            c.ball.name, c.pocketIndex, c.cut, describeAim(cal, c.dx, c.dz))
        out[#out + 1] = string.format("power %s | %s",
            recommended and string.format("%.3f", recommended)
                or (why == "high" and "above measured max, shoot harder calibration shots" or "unavailable"),
            why and why ~= "high" and (why .. "; " .. verdict) or verdict)
    end
    text = table.concat(out, "\n")
end

local function layoutHash(snap)
    local parts, step = {}, snap.r * 0.05
    for i, b in ipairs(snap.balls) do
        parts[i] = math.floor(b.x / step + 0.5) .. ":" .. math.floor(b.z / step + 0.5)
    end
    return table.concat(parts, ";")
end

local connections = {}
table.insert(connections, RunService.RenderStepped:Connect(function()
    local now = os.clock()
    local snap, reason = env.HE_World.snapshot()
    if not snap then
        shapes, text, force = {}, "solver: " .. tostring(reason), true
    elseif visible then
        local hash = layoutHash(snap)
        if hash ~= lastHash then lastHash, layoutChanged, force = hash, now, true end
        if now - layoutChanged < CONFIG.settleTime then
            shapes, text = {}, "solver: balls moving"
        elseif now - lastCompute >= CONFIG.minInterval then
            local aim = aimPoint(snap.planeY)
            if force or not lastAim or (aim - lastAim).Magnitude > CONFIG.aimEpsilon then
                lastCompute, lastAim, force = now, aim, false
                compute(snap, aim)
            end
        end
    end
    draw()
end))

local function unload()
    if not alive then return end
    alive = false
    for _, c in ipairs(connections) do c:Disconnect() end
    for _, l in ipairs(lines) do l:Remove() end
    hud:Remove()
    env.HE_Solver = nil
    print("[HE] solver unloaded")
end

local function adjustPower(step)
    local k = env.HE_Calibration.power
    if not k then return end
    previewPower = math.max(k[1].p, math.min(k[#k].p, (previewPower or k[#k].p) + step))
end

table.insert(connections, UserInputService.InputBegan:Connect(function(input, processed)
    if processed then return end
    local key = input.KeyCode
    if key == Enum.KeyCode.F6 then visible = not visible
    elseif key == Enum.KeyCode.F8 then selected, followMouse = selected + 1, false
    elseif key == Enum.KeyCode.F5 then followMouse = not followMouse
    elseif key == Enum.KeyCode.Minus then adjustPower(-0.05)
    elseif key == Enum.KeyCode.Equals then adjustPower(0.05)
    elseif key == Enum.KeyCode.F7 then unload() return
    else return end
    force = true
end))

env.HE_Solver = { unload = unload }
print("[HE] solver running")
