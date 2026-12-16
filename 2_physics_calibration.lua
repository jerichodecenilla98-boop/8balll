-- Script 2: passive physics calibration. Never calls a remote, never writes to game objects.
-- Keys: F2 mark hovered cue ball, F3 mark hovered table (press again to climb one level),
--       F4 print calibration table, Home reset data, Delete unload.
-- Assumes a level table: Y is up and the playing plane is world X/Z (studs, seconds, radians).

-- PURE-BEGIN
local atan2 = math.atan2 or math.atan
local TWO_PI = math.pi * 2
local C = {}

local function len(x, z) return math.sqrt(x * x + z * z) end

function C.median(list)
    if #list == 0 then return nil end
    local s = {}
    for i, v in ipairs(list) do s[i] = v end
    table.sort(s)
    local m = math.floor(#s / 2)
    if #s % 2 == 1 then return s[m + 1] end
    return (s[m] + s[m + 1]) / 2
end

-- Median absolute deviation relative to the median.
function C.spread(list)
    local m = C.median(list)
    if not m or m == 0 then return nil end
    local d = {}
    for i, v in ipairs(list) do d[i] = math.abs(v - m) end
    return C.median(d) / math.abs(m)
end

local function regress(ts, ys)
    local n, st, sy, stt, sty = #ts, 0, 0, 0, 0
    for i = 1, n do
        st, sy = st + ts[i], sy + ys[i]
        stt, sty = stt + ts[i] * ts[i], sty + ts[i] * ys[i]
    end
    local den = n * stt - st * st
    if math.abs(den) < 1e-12 then return nil end
    local slope = (n * sty - st * sy) / den
    return (sy - slope * st) / n, slope
end

-- samples: {t,x,z} recorded only when the position changed. Returns straight runs with speed fits.
function C.segments(samples)
    local steps = {}
    for i = 2, #samples do
        local a, b = samples[i - 1], samples[i]
        local dt, dx, dz = b.t - a.t, b.x - a.x, b.z - a.z
        local dist = len(dx, dz)
        if dt > 1e-4 and dist > 1e-4 and dist / dt < 2000 then
            steps[#steps + 1] = { i = i, t = (a.t + b.t) / 2, speed = dist / dt, ux = dx / dist, uz = dz / dist }
        end
    end
    local runs, run = {}, {}
    local function close()
        -- The first step of a shot starts at an unknown instant, so it is not fitted.
        if run[1] and run[1].i == 2 then table.remove(run, 1) end
        if #run >= 5 then
            local first, final = samples[run[1].i - 1], samples[run[#run].i]
            local d = len(final.x - first.x, final.z - first.z)
            local ts, vs, ls = {}, {}, {}
            for _, s in ipairs(run) do
                if s.speed > 0.5 then
                    ts[#ts + 1], vs[#vs + 1], ls[#ls + 1] = s.t, s.speed, math.log(s.speed)
                end
            end
            if d > 0 and #ts >= 5 and ts[#ts] - ts[1] >= 0.12 then
                local a0, a1 = regress(ts, vs)
                local b0, b1 = regress(ts, ls)
                if a0 and b0 then
                    local sseLin, sseExp = 0, 0
                    for i = 1, #ts do
                        sseLin = sseLin + (vs[i] - (a0 + a1 * ts[i])) ^ 2
                        sseExp = sseExp + (vs[i] - math.exp(b0 + b1 * ts[i])) ^ 2
                    end
                    runs[#runs + 1] = {
                        x0 = first.x, z0 = first.z, x1 = final.x, z1 = final.z,
                        ux = (final.x - first.x) / d, uz = (final.z - first.z) / d,
                        tStart = first.t, tEnd = final.t,
                        a0 = a0, a1 = a1, b0 = b0, b1 = b1, sseLin = sseLin, sseExp = sseExp, n = #ts,
                    }
                end
            end
        end
        run = {}
    end
    for _, s in ipairs(steps) do
        local head = run[1]
        if head and (s.ux * head.ux + s.uz * head.uz < math.cos(math.rad(2.5)) or s.i ~= run[#run].i + 1) then
            close()
        end
        run[#run + 1] = s
    end
    close()
    return runs
end

function C.speedAt(seg, t)
    return seg.a0 + seg.a1 * t
end

function C.launch(samples, seg)
    local v = C.speedAt(seg, seg.tStart)
    if v <= 0 then return nil end
    local t0 = seg.tStart - len(seg.x0 - samples[1].x, seg.z0 - samples[1].z) / v
    return C.speedAt(seg, t0), t0
end

-- Bounce between two consecutive runs against a rail face {cx,cz,nx,nz,half}.
function C.bounce(a, b, rails, r)
    local den = a.ux * b.uz - a.uz * b.ux
    if math.abs(den) < 0.02 then return nil end
    local s = ((b.x0 - a.x1) * b.uz - (b.z0 - a.z1) * b.ux) / den
    local px, pz = a.x1 + a.ux * s, a.z1 + a.uz * s
    for _, rail in ipairs(rails) do
        local d = (px - rail.cx) * rail.nx + (pz - rail.cz) * rail.nz
        local along = (px - rail.cx) * -rail.nz + (pz - rail.cz) * rail.nx
        local inN, outN = a.ux * rail.nx + a.uz * rail.nz, b.ux * rail.nx + b.uz * rail.nz
        if math.abs(d - r) <= 0.6 * r and math.abs(along) <= rail.half + r and inN < 0 and outN > 0 then
            local t = a.tEnd + len(px - a.x1, pz - a.z1) / math.max(C.speedAt(a, a.tEnd), 0.1)
            local vin, vout = C.speedAt(a, t), C.speedAt(b, t)
            if vin > 0 and vout > 0 and -inN * vin > 1 then
                local inT = a.ux * -rail.nz + a.uz * rail.nx
                local outT = b.ux * -rail.nz + b.uz * rail.nx
                return {
                    rail = rail, x = px, z = pz, t = t, contactOffset = d,
                    e = (vout * outN) / (vin * -inN),
                    kt = math.abs(inT * vin) > 1 and (outT * vout) / (inT * vin) or nil,
                }
            end
        end
    end
    return nil
end

-- Fraction of the cue ball's normal speed handed to the struck ball, equal to (1+e)/2.
function C.transfer(cueRuns, objRun, objStart, r)
    local best
    for _, a in ipairs(cueRuns) do
        if a.tStart < objRun.tStart then best = a end
    end
    if not best then return nil end
    local px, pz = best.x0 - objStart.x, best.z0 - objStart.z
    local b = px * best.ux + pz * best.uz
    local disc = b * b - (px * px + pz * pz - 4 * r * r)
    if disc < 0 then return nil end
    local s = -b - math.sqrt(disc)
    if s < 0 then return nil end
    local gx, gz = best.x0 + best.ux * s, best.z0 + best.uz * s
    local nx, nz = (objStart.x - gx) / (2 * r), (objStart.z - gz) / (2 * r)
    local cos = best.ux * nx + best.uz * nz
    if cos < 0.3 then return nil end
    local travelled = (gx - best.x1) * best.ux + (gz - best.z1) * best.uz
    local t = best.tEnd + travelled / math.max(C.speedAt(best, best.tEnd), 0.1)
    local vc, vo = C.speedAt(best, t), C.speedAt(objRun, t)
    if vc <= 0 or vo <= 0 then return nil end
    local q = vo / (vc * cos)
    if q < 0.3 or q > 1.2 then return nil end
    local throw = math.deg(math.acos(math.max(-1, math.min(1, nx * objRun.ux + nz * objRun.uz))))
    return { q = q, throwDeg = throw }
end

-- Fits gameAngle = sign * atan2(vz, vx) + offset.
function C.fitAngle(pairsList)
    if #pairsList < 2 then return nil end
    local spreadOk = false
    for _, p in ipairs(pairsList) do
        local d = (p.world - pairsList[1].world + math.pi) % TWO_PI - math.pi
        if math.abs(d) > math.rad(20) then spreadOk = true end
    end
    if not spreadOk then return nil end
    local best
    for _, sign in ipairs({ 1, -1 }) do
        local s, c = 0, 0
        for _, p in ipairs(pairsList) do
            local o = p.game - sign * p.world
            s, c = s + math.sin(o), c + math.cos(o)
        end
        local offset = atan2(s, c)
        local err = {}
        for i, p in ipairs(pairsList) do
            err[i] = math.abs((p.game - sign * p.world - offset + math.pi) % TWO_PI - math.pi)
        end
        local m = C.median(err)
        if not best or m < best.errorRad then
            best = { sign = sign, offset = offset, errorRad = m, n = #pairsList }
        end
    end
    if best.errorRad > math.rad(3) then return nil end
    return best
end

-- Sorted, monotone {p, v, n} knots from {power, speed} points, binned at 0.05 power.
function C.powerCurve(points)
    local bins = {}
    for _, pt in ipairs(points) do
        local key = math.floor(pt.p / 0.05 + 0.5)
        bins[key] = bins[key] or { p = {}, v = {} }
        table.insert(bins[key].p, pt.p)
        table.insert(bins[key].v, pt.v)
    end
    local knots = {}
    for _, b in pairs(bins) do knots[#knots + 1] = { p = C.median(b.p), v = C.median(b.v), n = #b.v } end
    table.sort(knots, function(a, b) return a.p < b.p end)
    for i = 2, #knots do knots[i].v = math.max(knots[i].v, knots[i - 1].v) end
    local saturation
    if #knots >= 4 then
        local mean = (knots[#knots].v - knots[1].v) / math.max(knots[#knots].p - knots[1].p, 1e-6)
        for i = #knots, 2, -1 do
            local slope = (knots[i].v - knots[i - 1].v) / math.max(knots[i].p - knots[i - 1].p, 1e-6)
            if slope < 0.1 * mean then saturation = knots[i - 1].p else break end
        end
    end
    return knots, saturation
end

-- shot: { balls = { [id] = samples }, cue = id, rails, r, fired = {power, angle, elevation} or nil }
function C.analyze(shot, data)
    local cueSamples = shot.balls[shot.cue]
    if not cueSamples then return "no cue samples" end
    local runs = {}
    for id, samples in pairs(shot.balls) do runs[id] = C.segments(samples) end
    local cueRuns = runs[shot.cue]
    for _, list in pairs(runs) do
        for _, s in ipairs(list) do
            data.sseLin, data.sseExp = data.sseLin + s.sseLin, data.sseExp + s.sseExp
            if s.a1 < 0 then table.insert(data.linear, -s.a1) end
            if s.b1 < 0 then table.insert(data.exp, -s.b1) end
        end
    end
    for i = 2, #cueRuns do
        local b = C.bounce(cueRuns[i - 1], cueRuns[i], shot.rails, shot.r)
        if b then
            local nearBall = false
            for id, samples in pairs(shot.balls) do
                if id ~= shot.cue and len(samples[1].x - b.x, samples[1].z - b.z) < 2.6 * shot.r then nearBall = true end
            end
            if not nearBall and b.e > 0.05 and b.e <= 1.1 then
                local key = string.format("n=%.0f,%.0f", b.rail.nx, b.rail.nz)
                data.walls[key] = data.walls[key] or { e = {}, kt = {}, offset = {} }
                table.insert(data.walls[key].e, b.e)
                if b.kt then table.insert(data.walls[key].kt, b.kt) end
                table.insert(data.walls[key].offset, b.contactOffset)
            end
        end
    end
    local firstId, firstRun
    for id, list in pairs(runs) do
        if id ~= shot.cue and list[1] and (not firstRun or list[1].tStart < firstRun.tStart) then
            firstId, firstRun = id, list[1]
        end
    end
    if firstRun then
        local t = C.transfer(cueRuns, firstRun, shot.balls[firstId][1], shot.r)
        if t then
            table.insert(data.transfer, t.q)
            table.insert(data.throw, t.throwDeg)
        end
    end
    local fired, head = shot.fired, cueRuns[1]
    if not fired then return "shot without own ShotFired (rolling/cushion data only)" end
    if not head then return "first straight run too short" end
    local v0 = C.launch(cueSamples, head)
    if not v0 then return "bad launch fit" end
    -- The run must start at the cue ball's rest position, otherwise it follows a collision.
    if len(head.x0 - cueSamples[1].x, head.z0 - cueSamples[1].z) > 6 * shot.r then
        return "first fitted run starts too far from rest position"
    end
    table.insert(data.power, { p = fired.power, v = v0 })
    table.insert(data.angles, { game = fired.angle, world = atan2(head.uz, head.ux) })
    data.elevations[tostring(fired.elevation)] = true
    return string.format("power %.3f -> %.2f studs/s", fired.power, v0)
end

function C.newData()
    return { linear = {}, exp = {}, sseLin = 0, sseExp = 0, walls = {}, transfer = {}, throw = {},
             power = {}, angles = {}, elevations = {} }
end

function C.summary(data)
    local cal = { walls = {}, counts = {} }
    local model = data.sseExp < data.sseLin and "exp" or "linear"
    local list = model == "exp" and data.exp or data.linear
    if #list > 0 then
        cal.decel = { model = model, value = C.median(list), n = #list, spread = C.spread(list) }
    end
    local allE, allKt = {}, {}
    for key, w in pairs(data.walls) do
        cal.walls[key] = { e = C.median(w.e), kt = C.median(w.kt) or 1, n = #w.e, ktMeasured = #w.kt > 0,
                           spread = C.spread(w.e), offset = C.median(w.offset) }
        for _, v in ipairs(w.e) do allE[#allE + 1] = v end
        for _, v in ipairs(w.kt) do allKt[#allKt + 1] = v end
    end
    if #allE > 0 then
        cal.pooledWall = { e = C.median(allE), kt = C.median(allKt) or 1, n = #allE, ktMeasured = #allKt > 0,
                           spread = C.spread(allE) }
    end
    if #data.transfer > 0 then
        cal.transfer = { q = C.median(data.transfer), n = #data.transfer, spread = C.spread(data.transfer),
                         throwDeg = C.median(data.throw) }
    end
    if #data.power > 0 then
        cal.power, cal.saturation = C.powerCurve(data.power)
        cal.powerShots = #data.power
    end
    cal.angle = C.fitAngle(data.angles)
    return cal
end
-- PURE-END

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local LocalPlayer = Players.LocalPlayer
local env = getgenv()

if env.HE_Calibrator then env.HE_Calibrator.unload() end

-- One namecall hook per session, shared with Script 1. It only forwards to the original.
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

-- Table marks survive a reload of this script.
env.HE_Marks = env.HE_Marks or {}
local marks = env.HE_Marks
local world = { balls = {}, rails = {}, pockets = {} }
local lastScan = 0

local function finite(v) return v == v and v > -1e6 and v < 1e6 end

local function footprint(part)
    local cf, s = part.CFrame, part.Size
    local r, u, l = cf.RightVector, cf.UpVector, cf.LookVector
    return math.abs(r.X) * s.X + math.abs(u.X) * s.Y + math.abs(l.X) * s.Z,
           math.abs(r.Z) * s.X + math.abs(u.Z) * s.Y + math.abs(l.Z) * s.Z
end

local function nameHas(object, words)
    local own, parent = string.lower(object.Name), object.Parent and string.lower(object.Parent.Name) or ""
    for _, w in ipairs(words) do
        if string.find(own, w, 1, true) or string.find(parent, w, 1, true) then return true end
    end
    return false
end

local function resolveCue()
    local cue = marks.cue
    if cue and cue.Parent then return cue end
    if marks.cueName and marks.cueParent and marks.cueParent.Parent then
        marks.cue = marks.cueParent:FindFirstChild(marks.cueName)
        return marks.cue
    end
    return nil
end

local function scan()
    lastScan = os.clock()
    local cue = resolveCue()
    if not cue then world.balls, world.rails, world.pockets, world.r = {}, {}, {}, nil return end
    local r = cue.Size.X / 2
    local center = cue.Position
    local root = (marks.table and marks.table.Parent) and marks.table or workspace
    local rails, pockets = {}, {}
    for _, p in ipairs(root:GetDescendants()) do
        if p:IsA("BasePart") and (root ~= workspace or (p.Position - center).Magnitude < 40) then
            if nameHas(p, { "pocket", "hole" }) then
                local ex, ez = footprint(p)
                pockets[#pockets + 1] = { x = p.Position.X, z = p.Position.Z, r = math.min(ex, ez) / 2, part = p }
            elseif nameHas(p, { "rail", "cushion", "wall" }) and math.abs(p.Position.Y - center.Y) < p.Size.Magnitude / 2 + 2 * r then
                rails[#rails + 1] = p
            end
        end
    end
    local mx, mz = 0, 0
    local pivot = #pockets >= 4 and pockets or nil
    if pivot then
        for _, p in ipairs(pivot) do mx, mz = mx + p.x / #pivot, mz + p.z / #pivot end
    elseif #rails > 0 then
        for _, p in ipairs(rails) do mx, mz = mx + p.Position.X / #rails, mz + p.Position.Z / #rails end
    end
    local faces = {}
    for _, p in ipairs(rails) do
        local cf, s = p.CFrame, p.Size
        -- The two horizontal local axes: the longer one runs along the cushion.
        local axes = {}
        for _, a in ipairs({ { cf.RightVector, s.X }, { cf.UpVector, s.Y }, { cf.LookVector, s.Z } }) do
            if math.abs(a[1].Y) < 0.7 then axes[#axes + 1] = a end
        end
        if #axes == 2 then
            if axes[1][2] < axes[2][2] then axes[1], axes[2] = axes[2], axes[1] end
            local along, thick = axes[1], axes[2]
            local nx, nz = thick[1].X, thick[1].Z
            local n = math.sqrt(nx * nx + nz * nz)
            nx, nz = nx / n, nz / n
            if (mx - p.Position.X) * nx + (mz - p.Position.Z) * nz < 0 then nx, nz = -nx, -nz end
            faces[#faces + 1] = { name = p:GetFullName(), nx = nx, nz = nz, half = along[2] / 2,
                cx = p.Position.X + nx * thick[2] / 2, cz = p.Position.Z + nz * thick[2] / 2 }
        end
    end
    local minX, maxX, minZ, maxZ = math.huge, -math.huge, math.huge, -math.huge
    for _, f in ipairs(faces) do
        minX, maxX = math.min(minX, f.cx), math.max(maxX, f.cx)
        minZ, maxZ = math.min(minZ, f.cz), math.max(maxZ, f.cz)
    end
    local balls = {}
    for _, p in ipairs(workspace:GetDescendants()) do
        if p:IsA("BasePart") and p.Transparency < 0.99 then
            local s = p.Size
            local round = (p:IsA("Part") and p.Shape == Enum.PartType.Ball) or nameHas(p, { "ball" })
            if round and math.abs(s.X - 2 * r) < 0.3 * r and math.abs(s.Y - s.X) < 0.3 * r
                and math.abs(s.Z - s.X) < 0.3 * r and math.abs(p.Position.Y - center.Y) < r
                and (#faces < 2 or (p.Position.X >= minX - r and p.Position.X <= maxX + r
                    and p.Position.Z >= minZ - r and p.Position.Z <= maxZ + r)) then
                balls[#balls + 1] = p
            end
        end
    end
    world.r, world.balls, world.rails, world.pockets = r, balls, faces, pockets
end

-- Read-only view used by Script 3.
local function snapshot()
    local cue = resolveCue()
    if os.clock() - lastScan > 2 then scan() end
    if not cue or not world.r then return nil, "mark the cue ball with F2" end
    local snap = { r = world.r, planeY = cue.Position.Y, balls = {}, rails = world.rails, pockets = world.pockets }
    for _, p in ipairs(world.balls) do
        local pos = p.Position
        if p.Parent and p.Transparency < 0.99 and finite(pos.X) and finite(pos.Z) then
            local b = { id = p, name = p.Name, x = pos.X, z = pos.Z }
            snap.balls[#snap.balls + 1] = b
            if p == cue then snap.cue = b end
        end
    end
    if not snap.cue then return nil, "cue ball is not on the table" end
    return snap
end

local data = C.newData()
local calibration = C.summary(data)
env.HE_Calibration = calibration
env.HE_World = { snapshot = snapshot }

local pending -- last own ShotFired
local shot, rest, stillSince = nil, {}, 0
local alive, connections = true, {}

local bus = getBus()
bus.subscribers.calibrator = function(remote, _, args, stamp)
    if remote.Name ~= "ShotFired" then return end
    local p = args[1]
    if type(p) ~= "table" or type(p.power) ~= "number" or type(p.angle) ~= "number" then
        warn("[HE] ShotFired layout differs from the sample; shot ignored")
        return
    end
    local spin = type(p.spin) == "table" and p.spin or {}
    pending = { power = p.power, angle = p.angle, elevation = p.elevation, time = stamp,
                spinning = math.abs(tonumber(spin.x) or 0) > 1e-3 or math.abs(tonumber(spin.y) or 0) > 1e-3 }
end

local hud = Drawing.new("Text")
hud.Size, hud.Font, hud.Outline, hud.Color = 14, 2, true, Color3.new(1, 1, 0.6)
hud.Position, hud.Visible = Vector2.new(14, 40), true
local lastResult = "none"

local function status()
    local c = calibration
    hud.Text = string.format("CAL balls=%d rails=%d pockets=%d | decel=%d walls=%d transfer=%d power=%d angle=%s\nlast shot: %s",
        #world.balls, #world.rails, #world.pockets, c.decel and c.decel.n or 0,
        c.pooledWall and c.pooledWall.n or 0, c.transfer and c.transfer.n or 0, c.powerShots or 0,
        c.angle and "ok" or "missing", lastResult)
end

local function finish()
    local current = shot
    shot = nil
    if current.fired and current.fired.spinning then
        lastResult = "skipped: spin was not zero"
        return
    end
    lastResult = C.analyze(current, data)
    calibration = C.summary(data)
    env.HE_Calibration = calibration
    print("[HE calibration] " .. lastResult)
end

table.insert(connections, RunService.Heartbeat:Connect(function()
    local now = os.clock()
    if not shot and now - lastScan > 2 then scan() status() end
    local cue = resolveCue()
    if not cue or not world.r then return end
    if not shot then
        local p, old = cue.Position, rest[cue]
        if old and (p - old.p).Magnitude > 0.02 and (p - old.p).Magnitude < 20 * world.r then
            shot = { cue = cue, balls = {}, rails = world.rails, r = world.r, started = now }
            for _, ball in ipairs(world.balls) do
                local r0 = rest[ball]
                if r0 then shot.balls[ball] = { { t = r0.t, x = r0.p.X, z = r0.p.Z } } end
            end
            shot.balls[cue] = shot.balls[cue] or { { t = old.t, x = old.p.X, z = old.p.Z } }
            if pending and now - pending.time < 4 then shot.fired = pending end
            pending, stillSince = nil, now
        else
            for _, ball in ipairs(world.balls) do rest[ball] = { p = ball.Position, t = now } end
            rest[cue] = { p = p, t = now }
            return
        end
    end
    -- A ShotFired that arrives just after the local animation starts still belongs to this shot.
    if not shot.fired and pending and pending.time - shot.started < 1 then shot.fired, pending = pending, nil end
    for ball, samples in pairs(shot.balls) do
        if ball.Parent and ball.Transparency < 0.99 then
            local p, final = ball.Position, samples[#samples]
            if math.abs(p.Y - rest[cue].p.Y) < world.r and finite(p.X) and finite(p.Z)
                and ((p.X - final.x) ^ 2 + (p.Z - final.z) ^ 2) > 1e-6 and #samples < 4000 then
                samples[#samples + 1] = { t = now, x = p.X, z = p.Z }
                stillSince = now
            end
        end
    end
    if now - stillSince > 0.75 or now - shot.started > 30 then
        finish()
        rest = {}
        status()
    end
end))

local function confidence(n, spread)
    if n >= 8 and (spread or 1) < 0.05 then return "HIGH" end
    if n >= 3 and (spread or 1) < 0.15 then return "MEDIUM" end
    return "LOW"
end

local function row(name, value, n, spread)
    print(string.format("%-28s %-22s n=%-3d spread=%-6s %s", name, value, n,
        spread and string.format("%.1f%%", spread * 100) or "-", confidence(n, spread)))
end

local function report()
    local c = calibration
    print("===== HE calibration =====")
    print("ball radius (Size.X/2): " .. tostring(world.r))
    print(string.format("rails=%d pockets=%d balls=%d", #world.rails, #world.pockets, #world.balls))
    for _, f in ipairs(world.rails) do
        print(string.format("  rail %s face=(%.2f, %.2f) normal=(%.2f, %.2f) half=%.2f", f.name, f.cx, f.cz, f.nx, f.nz, f.half))
    end
    for _, p in ipairs(world.pockets) do
        print(string.format("  pocket (%.2f, %.2f) radius=%.3f", p.x, p.z, p.r))
    end
    if c.decel then
        row("decel (" .. c.decel.model .. ")", string.format("%.4f", c.decel.value), c.decel.n, c.decel.spread)
    else print("decel: NOT MEASURED") end
    for key, w in pairs(c.walls) do
        row("restitution " .. key, string.format("e=%.3f kt=%.3f", w.e, w.kt), w.n, w.spread)
        print(string.format("    contact offset %.3f (expected about radius)", w.offset))
    end
    if not c.pooledWall then print("restitution: NOT MEASURED") end
    if c.transfer then
        row("ball transfer q=(1+e)/2", string.format("%.3f", c.transfer.q), c.transfer.n, c.transfer.spread)
        print(string.format("    median throw %.2f deg", c.transfer.throwDeg))
    else print("ball transfer: NOT MEASURED") end
    if c.power then
        for _, k in ipairs(c.power) do row(string.format("speed at power %.3f", k.p), string.format("%.2f studs/s", k.v), k.n) end
        print("saturation power: " .. tostring(c.saturation or "not observed"))
    else print("power curve: NOT MEASURED") end
    if c.angle then
        print(string.format("angle = %+d * atan2(vz,vx) + %.5f rad, median error %.3f deg, n=%d",
            c.angle.sign, c.angle.offset, math.deg(c.angle.errorRad), c.angle.n))
    else print("angle mapping: NOT MEASURED (needs 2+ own shots at least 20 deg apart)") end
    local elevations = {}
    for k in pairs(data.elevations) do elevations[#elevations + 1] = k end
    print("elevation values in power data: " .. table.concat(elevations, ", "))
end

local function unload()
    if not alive then return end
    alive = false
    bus.subscribers.calibrator = nil
    for _, c in ipairs(connections) do c:Disconnect() end
    hud:Remove()
    env.HE_Calibrator = nil
    print("[HE] calibrator unloaded (data stays in getgenv().HE_Calibration)")
end

local mouse = LocalPlayer:GetMouse()
table.insert(connections, UserInputService.InputBegan:Connect(function(input, processed)
    if processed then return end
    local key, target = input.KeyCode, mouse.Target
    if key == Enum.KeyCode.F2 and target then
        marks.cue, marks.cueName, marks.cueParent = target, target.Name, target.Parent
        shot, rest = nil, {}
        scan() status()
        print("[HE] cue ball: " .. target:GetFullName())
    elseif key == Enum.KeyCode.F3 and target then
        local nextRoot = target.Parent
        if marks.lastTarget == target and marks.table and marks.table.Parent ~= workspace then
            nextRoot = marks.table.Parent
        end
        if nextRoot and nextRoot ~= workspace then
            marks.table, marks.lastTarget = nextRoot, target
            scan() status()
            print("[HE] table root: " .. nextRoot:GetFullName())
        end
    elseif key == Enum.KeyCode.F4 then report()
    elseif key == Enum.KeyCode.Home then
        data, shot, rest = C.newData(), nil, {}
        calibration, lastResult = C.summary(data), "data reset"
        env.HE_Calibration = calibration
        status()
    elseif key == Enum.KeyCode.Delete then unload() end
end))

env.HE_Calibrator = { unload = unload }
scan()
status()
print("[HE] calibrator running: hover the cue ball and press F2, hover the table and press F3")
