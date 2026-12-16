-- HE loader: fetches the scripts from GitHub, compiles all of them, then runs them in order.
local CONFIG = {
    owner = "jerichodecenilla98-boop",
    repo = "8balll",
    ref = "main", -- branch, tag or commit SHA
    files = { -- paths inside the repository; Script 2 must run before Script 3
        "1_remote_state_logger.lua",
        "2_physics_calibration.lua",
        "3_trajectory_aim_solver.lua",
    },
}

assert(CONFIG.owner ~= "" and CONFIG.repo ~= "", "[HE] CONFIG.owner and CONFIG.repo must be set")

local function fetch(path)
    local url = string.format("https://raw.githubusercontent.com/%s/%s/%s/%s",
        CONFIG.owner, CONFIG.repo, CONFIG.ref, path)
    local headers = {}
    -- Private repository only: set this in your executor session, never commit it.
    local token = getgenv().HE_GitHubToken
    if token then headers.Authorization = "token " .. token end
    local response = request({ Url = url, Method = "GET", Headers = headers })
    assert(response and response.StatusCode == 200,
        string.format("[HE] %s: HTTP %s", path, tostring(response and response.StatusCode)))
    return response.Body
end

local chunks = {}
for i, path in ipairs(CONFIG.files) do
    local chunk, err = loadstring(fetch(path), "=" .. path)
    assert(chunk, "[HE] compile error: " .. tostring(err))
    chunks[i] = chunk
end

for i, chunk in ipairs(chunks) do
    local ok, err = pcall(chunk)
    assert(ok, string.format("[HE] %s failed: %s", CONFIG.files[i], tostring(err)))
    print("[HE] loaded " .. CONFIG.files[i])
end
