-- Standalone logic tests for BalatroSaveSync.
-- Run with LuaJIT (or Lua 5.1) from the repository root:
--   luajit test/core_spec.lua
-- The harness mocks LÖVE, the Balatro UI and the GitHub Contents API.

local function find_mod_root()
    local candidates = {
        "BalatroSaveSync/",
        "balatro-save-sync/BalatroSaveSync/",
        "../BalatroSaveSync/",
    }
    for _, root in ipairs(candidates) do
        local f = io.open(root .. "main.lua", "r")
        if f then
            f:close()
            return root
        end
    end
    return candidates[1]
end

local MOD_ROOT = find_mod_root()

local function load_file(path)
    local chunk, err = loadfile(path)
    if not chunk then error(err) end
    return chunk()
end

local JSON = load_file(MOD_ROOT .. "lib/json.lua")
local Core = load_file(MOD_ROOT .. "lib/core.lua")
local ios_https = load_file(MOD_ROOT .. "lib/ios_https.lua")
local UI = load_file(MOD_ROOT .. "lib/ui.lua")

local now = 1766200000
local real_time = os.time
os.time = function(t)
    if t then return real_time(t) end
    return now
end

local store = { files = {}, dirs = {}, mtime = {} }
local clipboard_text = ""
local save_calls = {}
local remote = {
    exists = false,
    content = nil,
    sha = nil,
    token = "tok123",
    probe_content = nil,
    probe_sha = nil,
    fail_network = false,
    fail_put = false,
    etag_disabled = false,
    files = {},
    extra_puts = 0,
    extra_gets = 0,
    extra_heads = 0,
    slot_puts = 0,
    slot_gets = 0,
    commits = 0,
    reject_commit = false,
    head = "head0",
}
local remote_sha_counter = 0

local function parent(path)
    return path:match("^(.*)/[^/]+$")
end

local function ensure_parent(path)
    local p = parent(path)
    if p and p ~= "" and not store.dirs[p] then
        return false
    end
    return true
end

love = {
    filesystem = {
        getInfo = function(path)
            if store.files[path] ~= nil then
                return {
                    type = "file",
                    size = #store.files[path],
                    modtime = store.mtime[path] or now,
                }
            end
            if store.dirs[path] then return { type = "directory" } end
            return nil
        end,
        read = function(path)
            local data = store.files[path]
            if data == nil then return nil, "not found" end
            return data, #data
        end,
        write = function(path, data)
            if not ensure_parent(path) then return nil, "parent directory missing" end
            store.files[path] = data
            store.mtime[path] = now
            return true
        end,
        append = function(path, data)
            if not ensure_parent(path) then return nil, "parent directory missing" end
            store.files[path] = (store.files[path] or "") .. data
            store.mtime[path] = now
            return true
        end,
        remove = function(path)
            if store.dirs[path] then
                local prefix = path .. "/"
                for p in pairs(store.files) do
                    if p:sub(1, #prefix) == prefix then return false end
                end
                for p in pairs(store.dirs) do
                    if p ~= path and p:sub(1, #prefix) == prefix then return false end
                end
                store.dirs[path] = nil
                return true
            end
            store.files[path] = nil
            store.mtime[path] = nil
            return true
        end,
        createDirectory = function(path)
            local p = parent(path)
            if p and p ~= "" and not store.dirs[p] then return false end
            store.dirs[path] = true
            return true
        end,
        getDirectoryItems = function(path)
            local prefix = path == "" and "" or (path .. "/")
            local seen, items = {}, {}
            local function add_from(map)
                for p in pairs(map) do
                    if p:sub(1, #prefix) == prefix then
                        local rest = p:sub(#prefix + 1)
                        local name = rest:match("^([^/]+)")
                        if name and not seen[name] then
                            seen[name] = true
                            items[#items + 1] = name
                        end
                    end
                end
            end
            add_from(store.files)
            add_from(store.dirs)
            table.sort(items)
            return items
        end,
    },
    system = {
        getOS = function() return "Windows" end,
        getClipboardText = function() return clipboard_text end,
    },
    timer = {
        sleep = function() end,
    },
}

G = {
    SETTINGS = { profile = 1 },
    STAGES = { MAIN_MENU = 1 },
    STAGE = 1,
    FILE_HANDLER = {},
    SAVE_MANAGER = {
        channel = {
            clear = function() save_calls.channel_cleared = true end,
        },
    },
    F_NO_SAVING = false,
    FUNCS = {},
}

local function fresh_game()
    G.SETTINGS = { profile = 1 }
    G.STAGES = { MAIN_MENU = 1 }
    G.STAGE = G.STAGES.MAIN_MENU
    G.FILE_HANDLER = { update_queued = false }
    G.SAVE_MANAGER = {
        channel = { clear = function() save_calls.channel_cleared = true end },
    }
    G.F_NO_SAVING = false
    G.OVERLAY_MENU = nil
    G.ACTIVE_MOD_UI = nil
    setmetatable(G, { __index = Game })
end

Game = {
    update = function() end,
    save_progress = function() save_calls.progress = (save_calls.progress or 0) + 1 end,
    save_settings = function() save_calls.settings = (save_calls.settings or 0) + 1 end,
    save_metrics = function() save_calls.metrics = (save_calls.metrics or 0) + 1 end,
    save_notify = function() save_calls.notify = (save_calls.notify or 0) + 1 end,
}
save_run = function() save_calls.run = (save_calls.run or 0) + 1 end

local function reset()
    now = 1766200000
    store.files = {}
    store.dirs = { ["1"] = true, ["save_sync"] = true }
    store.mtime = {}
    save_calls = {}
    clipboard_text = ""
    remote.exists = false
    remote.content = nil
    remote.sha = nil
    remote.token = "tok123"
    remote.fail_network = false
    remote.fail_put = false
    remote.etag_disabled = false
    remote.files = {}
    remote.extra_puts = 0
    remote.extra_gets = 0
    remote.extra_heads = 0
    remote.slot_puts = 0
    remote.slot_gets = 0
    remote.commits = 0
    remote.reject_commit = false
    remote.head = "head0"
    remote.probe_content = nil
    remote.probe_sha = nil
    remote_sha_counter = 0
    fresh_game()
end

local function put_local(name, data, mtime)
    local path = "1/" .. name
    store.files[path] = data
    store.mtime[path] = mtime or now
end

local function put_extra(relative, data, mtime)
    local path = "comfort-run-history/" .. relative
    local parts = {}
    for part in path:gmatch("[^/]+") do
        parts[#parts + 1] = part
    end
    local prefix = ""
    for i = 1, #parts - 1 do
        prefix = prefix == "" and parts[i] or (prefix .. "/" .. parts[i])
        store.dirs[prefix] = true
    end
    store.files[path] = data
    store.mtime[path] = mtime or now
end

local function local_fixture()
    put_local("profile.jkr", "PROFILE_V1", now - 300)
    put_local("meta.jkr", "META_V1", now - 300)
    put_local("save.jkr", "SAVE_V1", now - 300)
end

local function config_text(token)
    return table.concat({
        "owner=testuser",
        "repo=testrepo",
        "branch=main",
        "device=TestPC",
        "token=" .. (token or "tok123"),
    }, "\n")
end

local function paste(token)
    clipboard_text = config_text(token)
    return Core:paste_config()
end

local function init_core()
    Core:init({ id = "BalatroSaveSync" }, "0.5.1", JSON, ios_https)
end

local function set_remote(manifest, sha)
    remote.exists = true
    remote.content = JSON.encode(manifest)
    remote.sha = sha or ("sha" .. tostring(#remote.content))
end

local function get_remote_manifest()
    if not remote.exists then return nil end
    return JSON.decode(remote.content)
end

local function make_manifest(slot, contents, opts)
    opts = opts or {}
    local m = {
        format = opts.format or (opts.extra_contents and 2 or 1),
        app = "BalatroSaveSync",
        slot = tostring(slot),
        saved_at = opts.saved_at or now,
        uploaded_at = opts.uploaded_at or opts.saved_at or now,
        device = opts.device or "OtherDevice",
        mod_version = "0.5.1",
        files = {},
        hashes = {},
        sizes = {},
    }
    for name, data in pairs(contents) do
        m.files[name] = Core:encode_base64(data)
        m.hashes[name] = Core:hash_hex(data)
        m.sizes[name] = #data
    end
    m.signature = Core:compute_signature(m.hashes)
    if opts.extra_contents then
        m.extra_files, m.extra_hashes, m.extra_sizes = {}, {}, {}
        for path, data in pairs(opts.extra_contents) do
            m.extra_files[path] = Core:encode_base64(data)
            m.extra_hashes[path] = Core:hash_hex(data)
            m.extra_sizes[path] = #data
        end
        m.extra_signature = Core:compute_extra_signature(m.extra_hashes)
    end
    return m
end

-- Fake SMODS.https backend for the GitHub Contents API.
local function split_url(url)
    local path = url:gsub("^https://api%.github%.com", "")
    local base, query = path:match("^(.-)%?ref=(.*)$")
    if not base then base = path end
    return base, query
end

local function fake_graphql(options)
    if remote.fail_put then
        return 500, JSON.encode({ message = "simulated upload failure" }), {}
    end
    local body = JSON.decode(options.data or "{}")
    local variables = body.variables or {}
    local input = variables.input or {}
    local branch = input.branch or {}
    if branch.repositoryNameWithOwner ~= "testuser/testrepo" or branch.branchName ~= "main" then
        return 200, JSON.encode({ errors = { { message = "repository/branch mismatch" } } }), {}
    end
    if input.expectedHeadOid ~= remote.head then
        return 200, JSON.encode({
            errors = { { message = "expectedHeadOid does not match current branch head" } },
        }), {}
    end
    if remote.reject_commit then
        return 200, JSON.encode({
            errors = { { message = "expectedHeadOid does not match current branch head" } },
        }), {}
    end
    local changes = input.fileChanges or {}
    for _, addition in ipairs(changes.additions or {}) do
        local path = tostring(addition.path or "")
        local data = Core:decode_base64(addition.contents or "")
        if path:match("^saves/slot[^/]+%.json$") then
            remote_sha_counter = remote_sha_counter + 1
            remote.exists = true
            remote.content = data
            remote.sha = "sha" .. tostring(remote_sha_counter)
        elseif path:match("^saves/slots/") then
            local slot, name = path:match("^saves/slots/([^/]+)/(.+)$")
            if not slot or not name then
                return 200, JSON.encode({ errors = { { message = "invalid slot path" } } }), {}
            end
            remote_sha_counter = remote_sha_counter + 1
            remote.files["slots/" .. slot .. "/" .. name] = {
                content = data,
                sha = "sfile" .. tostring(remote_sha_counter),
            }
            remote.slot_puts = remote.slot_puts + 1
        elseif path:match("^saves/comfort%-run%-history/") then
            local extra_key = path:match("^saves/(.+)$")
            remote_sha_counter = remote_sha_counter + 1
            remote.files[extra_key] = {
                content = data,
                sha = "efile" .. tostring(remote_sha_counter),
            }
            remote.extra_puts = remote.extra_puts + 1
        else
            return 200, JSON.encode({ errors = { { message = "unsupported path " .. path } } }), {}
        end
    end
    for _, deletion in ipairs(changes.deletions or {}) do
        local path = tostring(deletion.path or "")
        local slot, name = path:match("^saves/slots/([^/]+)/(.+)$")
        if slot and name then
            remote.files["slots/" .. slot .. "/" .. name] = nil
        else
            local extra_key = path:match("^saves/(comfort%-run%-history/.+)$")
            if extra_key then remote.files[extra_key] = nil end
        end
    end
    remote.head = "commit" .. tostring(remote_sha_counter)
    remote.commits = remote.commits + 1
    return 200, JSON.encode({
        data = { createCommitOnBranch = { commit = { oid = remote.head } } },
    }), {}
end

local function fake_http(url, options)
    if remote.fail_network then
        return 0, "simulated network failure", {}
    end
    local headers = options.headers or {}
    if headers["Authorization"] ~= "Bearer " .. remote.token then
        return 401, JSON.encode({ message = "Bad credentials" }), {}
    end
    local method = options.method or "GET"
    local accept = headers["Accept"] or ""
    local is_raw = accept:find("raw", 1, true) ~= nil
    local path, query = split_url(url)
    if method == "POST" and path == "/graphql" then
        return fake_graphql(options)
    end
    local branch = path:match("/branches/(.+)$")
    if method == "GET" and branch then
        if branch == "main" then
            return 200, JSON.encode({
                name = branch,
                commit = { sha = remote.head },
            }), {}
        end
        return 404, JSON.encode({ message = "Branch not found" }), {}
    end
    local tree_branch = path:match("/git/trees/([^?]+)")
    if method == "GET" and tree_branch then
        if tree_branch == "main" and remote.exists then
            return 200, JSON.encode({
                tree = {
                    { path = "saves/slot1.json", type = "blob", sha = remote.sha },
                },
            }), {}
        end
        return 404, JSON.encode({ message = "Not Found" }), {}
    end
    if path:match("/contents/saves/%.probe$") then
        if method == "GET" then
            if query ~= "main" or not remote.probe_content then
                return 404, JSON.encode({ message = "Not Found" }), {}
            end
            if is_raw then
                local extra_headers = { ETag = '"' .. remote.probe_sha .. '"' }
                if remote.etag_disabled then extra_headers = {} end
                return 200, remote.probe_content, extra_headers
            end
            return 200, JSON.encode({
                content = Core:encode_base64(remote.probe_content),
                encoding = "base64",
                sha = remote.probe_sha,
            }), {}
        elseif method == "PUT" then
            if remote.fail_put then
                return 500, JSON.encode({ message = "simulated upload failure" }), {}
            end
            local body = JSON.decode(options.data)
            if body.branch ~= "main" then
                return 422, JSON.encode({ message = "branch mismatch" }), {}
            end
            if remote.probe_content then
                if body.sha ~= remote.probe_sha then
                    return 409, JSON.encode({ message = "sha mismatch" }), {}
                end
            elseif body.sha then
                return 422, JSON.encode({ message = "sha supplied for missing file" }), {}
            end
            remote.probe_content = Core:decode_base64(body.content)
            remote_sha_counter = remote_sha_counter + 1
            remote.probe_sha = "probe" .. tostring(remote_sha_counter)
            return 201, JSON.encode({ content = { sha = remote.probe_sha } }), {}
        end
    end
    local slot_name, slot_file = path:match("/contents/saves/slots/([^/]+)/(.+)$")
    if slot_name then
        local key = "slots/" .. slot_name .. "/" .. slot_file
        local existing = remote.files[key]
        if method == "GET" then
            if not existing then
                return 404, JSON.encode({ message = "Not Found" }), {}
            end
            remote.slot_gets = remote.slot_gets + 1
            local extra_headers = { ETag = '"' .. existing.sha .. '"' }
            if is_raw then
                return 200, existing.content, extra_headers
            end
            return 200, JSON.encode({
                content = Core:encode_base64(existing.content),
                encoding = "base64",
                sha = existing.sha,
            }), extra_headers
        elseif method == "HEAD" then
            if not existing then
                return 404, "", {}
            end
            return 200, "", { ETag = '"' .. existing.sha .. '"' }
        end
        return 405, JSON.encode({ message = "Method Not Allowed" }), {}
    end
    local extra_key = path:match("/contents/saves/(comfort%-run%-history/.+)$")
    if extra_key then
        local existing = remote.files[extra_key]
        if method == "GET" then
            if not existing then
                return 404, JSON.encode({ message = "Not Found" }), {}
            end
            remote.extra_gets = remote.extra_gets + 1
            local extra_headers = { ETag = '"' .. existing.sha .. '"' }
            if remote.etag_disabled then extra_headers = {} end
            if is_raw then
                return 200, existing.content, extra_headers
            end
            return 200, JSON.encode({
                content = Core:encode_base64(existing.content),
                encoding = "base64",
                sha = existing.sha,
            }), extra_headers
        elseif method == "HEAD" then
            remote.extra_heads = remote.extra_heads + 1
            if not existing then
                return 404, "", {}
            end
            return 200, "", { ETag = '"' .. existing.sha .. '"' }
        elseif method == "PUT" then
            if remote.fail_put then
                return 500, JSON.encode({ message = "simulated upload failure" }), {}
            end
            local body = JSON.decode(options.data)
            if body.branch ~= "main" then
                return 422, JSON.encode({ message = "branch mismatch" }), {}
            end
            if existing then
                if body.sha ~= existing.sha then
                    return 409, JSON.encode({ message = "sha mismatch" }), {}
                end
            elseif body.sha then
                return 422, JSON.encode({ message = "sha supplied for missing file" }), {}
            end
            remote_sha_counter = remote_sha_counter + 1
            local new_sha = "efile" .. tostring(remote_sha_counter)
            remote.files[extra_key] = {
                content = Core:decode_base64(body.content),
                sha = new_sha,
            }
            remote.extra_puts = remote.extra_puts + 1
            if existing == nil then
                return 201, JSON.encode({ content = { sha = new_sha } }),
                    { ETag = '"' .. new_sha .. '"' }
            end
            return 200, JSON.encode({ content = { sha = new_sha } }),
                { ETag = '"' .. new_sha .. '"' }
        end
        return 405, JSON.encode({ message = "Method Not Allowed" }), {}
    end
    local slot = path:match("/contents/saves/slot([^/]+)%.json$")
    if not slot then
        return 404, JSON.encode({ message = "Not Found" }), {}
    end
    if method == "GET" then
        if not remote.exists then
            return 404, JSON.encode({ message = "Not Found" }), {}
        end
        if is_raw then
            local extra_headers = { ETag = '"' .. remote.sha .. '"' }
            if remote.etag_disabled then extra_headers = {} end
            return 200, remote.content, extra_headers
        end
        return 200, JSON.encode({
            content = Core:encode_base64(remote.content),
            encoding = "base64",
            sha = remote.sha,
        }), {}
    elseif method == "HEAD" then
        if not remote.exists then
            return 404, "", {}
        end
        return 200, "", {}
    elseif method == "PUT" then
        if remote.fail_put then
            return 500, JSON.encode({ message = "simulated upload failure" }), {}
        end
        local body = JSON.decode(options.data)
        if body.branch ~= "main" then
            return 422, JSON.encode({ message = "branch mismatch" }), {}
        end
        if remote.exists then
            if body.sha ~= remote.sha then
                return 409, JSON.encode({ message = "sha mismatch" }), {}
            end
        elseif body.sha then
            return 422, JSON.encode({ message = "sha supplied for missing file" }), {}
        end
        local decoded = Core:decode_base64(body.content)
        remote.exists = true
        remote.content = decoded
        remote_sha_counter = remote_sha_counter + 1
        remote.sha = "sha" .. tostring(remote_sha_counter)
        return 201, JSON.encode({ content = { sha = remote.sha } }), {}
    end
    return 405, JSON.encode({ message = "Method Not Allowed" }), {}
end

package.loaded["SMODS.https"] = {
    request = fake_http,
}

-- ---------------------------------------------------------------------------
-- tiny test framework
-- ---------------------------------------------------------------------------

local tests = {}
local function test(name, fn)
    tests[#tests + 1] = { name = name, fn = fn }
end

local function assert_true(value, message)
    if not value then error(message or "expected truthy value", 2) end
end

local function assert_eq(actual, expected, message)
    if actual ~= expected then
        error((message or "values differ") .. ": expected " .. tostring(expected)
            .. ", got " .. tostring(actual), 2)
    end
end

local function assert_contains(haystack, needle, message)
    if not tostring(haystack):find(needle, 1, true) then
        error((message or "missing substring") .. ": " .. tostring(needle)
            .. " in " .. tostring(haystack), 2)
    end
end

local function copy_table(t)
    local out = {}
    for k, v in pairs(t) do out[k] = v end
    return out
end

local function backup_profile_data()
    for path, data in pairs(store.files) do
        if path:match("^save_sync/backups/1/") and path:match("/profile%.jkr$") then
            return data, path
        end
    end
    return nil
end

local function backup_extra_data(relative)
    for path, data in pairs(store.files) do
        if path:match("^save_sync/backups/1/")
            and path:sub(-(#relative + 1)) == "/" .. relative then
            return data
        end
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- tests
-- ---------------------------------------------------------------------------

test("base64 roundtrip with binary data", function()
    local data = "\0\1\2\3\254\255ABC" .. string.rep("\n\255", 1000) .. "小丑牌"
    local encoded = Core:encode_base64(data)
    assert_eq(Core:decode_base64(encoded), data, "roundtrip")
    assert_eq(Core:decode_base64(encoded:sub(1, 8) .. "\r\n" .. encoded:sub(9)), data,
        "roundtrip with whitespace")
end)

test("json and url encoding", function()
    local value = { a = "中文/空格?", list = { 1, 2, 3 } }
    local decoded = JSON.decode(JSON.encode(value))
    assert_eq(decoded.a, value.a)
    assert_eq(decoded.list[3], 3)
    assert_eq(Core:url_encode("a b/c?d"), "a%20b%2Fc%3Fd")
end)

test("HTTP header lookup and weak ETag parsing", function()
    assert_eq(Core:header_value({ ["ETag"] = '"abc"' }, "etag"), '"abc"')
    assert_eq(Core:etag_sha({ etag = '"abcdef"' }), "abcdef")
    assert_eq(Core:etag_sha({ ["ETag"] = 'W/"abcdef"' }), "abcdef")
end)

test("config paste validates and connection test works", function()
    reset()
    init_core()
    assert_eq(Core.display.title, "尚未配置")
    assert_true(paste("tok123"))
    assert_eq(Core.config.owner, "testuser")
    assert_eq(Core.config.repo, "testrepo")
    assert_eq(Core.config.branch, "main")
    assert_eq(Core.config.device, "TestPC")
    assert_eq(Core.config.backup_limit, 10)
    assert_true(store.files["save_sync/config.json"] ~= nil)
    clipboard_text = config_text() .. "\nbackup_limit=3"
    assert_true(Core:paste_config())
    assert_eq(Core.config.backup_limit, 3)
    clipboard_text = JSON.encode({
        owner = "testuser", repo = "testrepo", branch = "main",
        device = "TestPC", token = "tok123", backup_limit = 4,
    })
    assert_true(Core:paste_config())
    assert_eq(Core.config.backup_limit, 4)
    assert_true(Core:test_connection())
    assert_eq(Core.display.kind, "ok")
    assert_true(paste("wrong-token"))
    assert_true(not Core:test_connection())
    assert_eq(Core.display.kind, "error")
    assert_contains(Core.display.detail, "401")
    local log = store.files["save_sync/sync.log"] or ""
    assert_true(not log:find("tok123", 1, true), "token must not be logged")
    assert_true(not log:find("wrong-token", 1, true), "token must not be logged")
end)

test("Windows falls back to native https when SMODS.https is missing", function()
    reset()
    local_fixture()
    init_core()
    paste()
    local saved_smods = package.loaded["SMODS.https"]
    local saved_native = package.loaded["https"]
    package.loaded["SMODS.https"] = nil
    package.loaded["https"] = { request = fake_http }
    local ok, status, body = pcall(function()
        return Core:http("GET",
            "https://api.github.com/repos/testuser/testrepo/branches/main", {
                ["Authorization"] = "Bearer " .. remote.token,
                ["Accept"] = "application/vnd.github+json",
            })
    end)
    package.loaded["SMODS.https"] = saved_smods
    package.loaded["https"] = saved_native
    assert_true(ok, tostring(status))
    assert_eq(status, 200)
    assert_true(type(body) == "string" and body:find("main", 1, true) ~= nil)
end)

test("first sync uploads, second reports up to date, local change uploads again", function()
    reset()
    local_fixture()
    init_core()
    paste()
    assert_true(Core:start_sync())
    assert_eq(Core.display.title, "上传成功")
    assert_true(remote.exists)
    local m = get_remote_manifest()
    assert_eq(m.slot, "1")
    assert_eq(m.format, 4)
    assert_eq(m.device, "TestPC")
    assert_true(m.files == nil)
    assert_true(m.hashes["meta.jkr"] ~= nil)
    assert_eq(remote.files["slots/1/profile.jkr"].content, "PROFILE_V1")
    assert_eq(remote.commits, 1)
    assert_eq(remote.slot_puts, 3)
    assert_eq(m.signature, Core:read_local_slot("1").signature)
    assert_true(Core:start_sync())
    assert_eq(Core.display.title, "已是最新")
    assert_eq(remote.commits, 1, "no extra upload")
    now = now + 100
    put_local("profile.jkr", "PROFILE_V2", now)
    assert_true(Core:start_sync())
    assert_eq(Core.display.title, "上传成功")
    m = get_remote_manifest()
    assert_eq(remote.files["slots/1/profile.jkr"].content, "PROFILE_V2")
    assert_eq(remote.commits, 2)
    assert_eq(remote.slot_puts, 4, "only the changed slot file uploads")
    assert_eq(remote.files["slots/1/meta.jkr"].content, "META_V1")
    assert_eq(remote.files["slots/1/save.jkr"].content, "SAVE_V1")
    assert_eq(Core.state.slots["1"].last_hash, Core:read_local_slot("1").signature)
end)

test("format 3 remote migrates to split slot files without re-uploading comfort files", function()
    reset()
    local_fixture()
    init_core()
    paste()
    put_extra("p1/index.lua", "INDEX", now)
    local legacy = make_manifest("1", {
        ["profile.jkr"] = "PROFILE_V1",
        ["meta.jkr"] = "META_V1",
        ["save.jkr"] = "SAVE_V1",
    }, { device = "Other", saved_at = now })
    legacy.format = 3
    local extra_sha = Core:hash_hex("INDEX")
    legacy.extra_meta = {
        ["comfort-run-history/p1/index.lua"] = {
            sha = extra_sha,
            size = 5,
            git_sha = "old-git-sha",
        },
    }
    legacy.extra_signature = Core:compute_extra_signature({
        ["comfort-run-history/p1/index.lua"] = extra_sha,
    })
    set_remote(legacy, "sha-f3")
    remote.files["comfort-run-history/p1/index.lua"] = {
        content = "INDEX",
        sha = "efile-old",
    }
    assert_true(Core:start_sync())
    assert_eq(Core.display.title, "上传成功")
    local uploaded = get_remote_manifest()
    assert_eq(uploaded.format, 4)
    assert_true(uploaded.files == nil)
    assert_eq(uploaded.extra_meta["comfort-run-history/p1/index.lua"].sha, extra_sha)
    assert_true(uploaded.extra_meta["comfort-run-history/p1/index.lua"].git_sha == nil)
    assert_eq(remote.extra_puts, 0, "comfort file already exists remotely")
    assert_eq(remote.slot_puts, 3)
    assert_eq(remote.commits, 1)
    assert_eq(remote.files["comfort-run-history/p1/index.lua"].content, "INDEX")
end)

test("format 4 downloads only changed slot files", function()
    reset()
    local_fixture()
    init_core()
    paste()
    assert_true(Core:start_sync())
    now = now + 100
    put_local("profile.jkr", "PROFILE_V2", now)
    assert_true(Core:start_push())
    assert_eq(remote.files["slots/1/profile.jkr"].content, "PROFILE_V2")

    put_local("profile.jkr", "PROFILE_V1", now - 300)
    remote.slot_gets = 0
    assert_true(Core:start_pull())
    assert_eq(Core.display.title, "已下载并覆盖本机")
    assert_eq(store.files["1/profile.jkr"], "PROFILE_V2")
    assert_eq(remote.slot_gets, 1, "only the changed slot file downloads")
    assert_eq(store.files["1/meta.jkr"], "META_V1")
    assert_eq(store.files["1/save.jkr"], "SAVE_V1")
end)

test("format 4 upload deletes a slot file that no longer exists locally", function()
    reset()
    local_fixture()
    init_core()
    paste()
    assert_true(Core:start_sync())
    love.filesystem.remove("1/save.jkr")
    now = now + 100
    assert_true(Core:start_push())
    assert_eq(Core.display.title, "上传成功")
    local uploaded = get_remote_manifest()
    assert_true(uploaded.hashes["save.jkr"] == nil)
    assert_true(remote.files["slots/1/save.jkr"] == nil)
    assert_eq(remote.files["slots/1/profile.jkr"].content, "PROFILE_V1")
end)

test("download with no changes skips backup and save lock", function()
    reset()
    local_fixture()
    init_core()
    paste()
    assert_true(Core:start_sync())
    local before_profile = store.files["1/profile.jkr"]
    assert_true(Core:start_pull())
    assert_eq(Core.display.title, "已是最新")
    assert_true(not Core.locked)
    assert_eq(#Core:list_backup_dirs("1"), 0, "no backup for a no-op download")
    assert_eq(store.files["1/profile.jkr"], before_profile)
    local log = store.files["save_sync/sync.log"] or ""
    assert_contains(log, "no changes")
end)

test("Windows download fetches all changed files in one parallel batch", function()
    reset()
    local_fixture()
    init_core()
    paste()
    put_extra("p1/index.lua", "INDEX_V1", now - 10)
    put_extra("p1/runs/1.lua", "RUN_V1", now - 10)
    assert_true(Core:start_sync())
    put_local("profile.jkr", "OLD_PROFILE", now - 500)
    put_local("save.jkr", "OLD_SAVE", now - 500)
    put_extra("p1/index.lua", "OLD_INDEX", now - 500)
    put_extra("p1/runs/1.lua", "OLD_RUN", now - 500)

    local saved = package.loaded["SMODS.https"]
    local queue = {}
    package.loaded["SMODS.https"] = {
        request = fake_http,
        asyncRequest = function(url, options, cb)
            queue[#queue + 1] = { url = url, options = options, cb = cb }
        end,
    }
    assert_true(Core:start_pull())
    assert_true(Core.busy, "Windows async action should be in progress")
    local steps, peak = 0, 0
    while Core.busy and #queue > 0 and steps < 40 do
        steps = steps + 1
        if #queue > peak then peak = #queue end
        local item = table.remove(queue, 1)
        local status, body, headers = fake_http(item.url, item.options)
        item.cb(status, body, headers)
    end
    package.loaded["SMODS.https"] = saved
    assert_true(not Core.busy, "Windows async action should finish")
    assert_eq(Core.display.title, "已下载并覆盖本机")
    assert_true(peak >= 4, "changed files should be queued together, peak=" .. peak)
    assert_eq(store.files["1/profile.jkr"], "PROFILE_V1")
    assert_eq(store.files["1/save.jkr"], "SAVE_V1")
    assert_eq(store.files["comfort-run-history/p1/index.lua"], "INDEX_V1")
    assert_eq(store.files["comfort-run-history/p1/runs/1.lua"], "RUN_V1")
    local log = store.files["save_sync/sync.log"] or ""
    assert_contains(log, "Windows HTTPS batch")
end)

test("Windows actions use SMODS.https.asyncRequest without blocking", function()
    reset()
    local_fixture()
    init_core()
    paste()
    local saved = package.loaded["SMODS.https"]
    local queue = {}
    package.loaded["SMODS.https"] = {
        request = fake_http,
        asyncRequest = function(url, options, cb)
            queue[#queue + 1] = { url = url, options = options, cb = cb }
        end,
    }
    assert_true(Core:start_sync())
    assert_true(Core.busy, "Windows async action should be in progress")
    local steps = 0
    while Core.busy and #queue > 0 and steps < 20 do
        steps = steps + 1
        local item = table.remove(queue, 1)
        local status, body, headers = fake_http(item.url, item.options)
        item.cb(status, body, headers)
    end
    package.loaded["SMODS.https"] = saved
    assert_true(not Core.busy, "Windows async action should finish")
    assert_eq(Core.display.title, "上传成功")
    assert_true(remote.exists)
    assert_true(steps >= 1)
end)

test("check sync only reports and never changes either side", function()
    reset()
    local_fixture()
    init_core()
    paste()
    assert_true(Core:check_sync())
    assert_eq(Core.display.title, "云端没有存档")
    assert_true(not remote.exists)

    assert_true(Core:start_sync())
    local uploaded = get_remote_manifest()
    local uploaded_sha = remote.sha
    assert_true(Core:check_sync())
    assert_eq(Core.display.title, "已是最新")
    assert_eq(remote.sha, uploaded_sha)

    local remote_changed = make_manifest("1", {
        ["profile.jkr"] = "PROFILE_REMOTE",
        ["meta.jkr"] = "META_V1",
        ["save.jkr"] = "SAVE_V1",
    }, { device = "Other", saved_at = now + 300 })
    set_remote(remote_changed, "sha-remote-changed")
    assert_true(Core:check_sync())
    assert_eq(Core.display.title, "云端有更新")
    assert_eq(store.files["1/profile.jkr"], "PROFILE_V1")
    assert_eq(remote.sha, "sha-remote-changed")

    set_remote(uploaded, uploaded_sha)
    put_local("profile.jkr", "PROFILE_LOCAL_V2", now + 400)
    assert_true(Core:check_sync())
    assert_eq(Core.display.title, "本机有更新")
    assert_eq(get_remote_manifest().signature, uploaded.signature)
    assert_eq(remote.sha, uploaded_sha)
    assert_true(not Core.locked)

    set_remote(remote_changed, "sha-conflict")
    assert_true(not Core:check_sync())
    assert_eq(Core.display.title, "同步冲突")
    assert_true(Core.pending ~= nil)
end)

test("remote change downloads, backs up, locks saves and blocks actions", function()
    reset()
    local_fixture()
    init_core()
    paste()
    assert_true(Core:start_sync())
    local remote_m = make_manifest("1", {
        ["profile.jkr"] = "REMOTE_PROFILE",
        ["meta.jkr"] = "REMOTE_META",
        ["save.jkr"] = "REMOTE_SAVE",
    }, { device = "Other", saved_at = now + 500 })
    set_remote(remote_m, "sha-remote")
    assert_true(Core:start_sync())
    assert_eq(Core.display.title, "已下载并覆盖本机")
    assert_eq(store.files["1/profile.jkr"], "REMOTE_PROFILE")
    assert_eq(store.files["1/meta.jkr"], "REMOTE_META")
    assert_eq(store.files["1/save.jkr"], "REMOTE_SAVE")
    assert_eq(backup_profile_data(), "PROFILE_V1", "backup of old local save")
    assert_true(Core.locked)
    assert_true(G.F_NO_SAVING)
    assert_eq(G.FILE_HANDLER.update_queued, false)
    assert_true(save_calls.channel_cleared)

    local before = copy_table(save_calls)
    G:save_progress()
    G:save_settings()
    G:save_metrics()
    G:save_notify("x")
    save_run()
    assert_eq(save_calls.progress or 0, before.progress or 0)
    assert_eq(save_calls.settings or 0, before.settings or 0)
    assert_eq(save_calls.metrics or 0, before.metrics or 0)
    assert_eq(save_calls.notify or 0, before.notify or 0)
    assert_eq(save_calls.run or 0, before.run or 0)
    assert_true(not Core:start_push())
    assert_contains(Core.display.title, "需要重启")

    -- Simulate a restart: same files, new in-memory state.
    fresh_game()
    init_core()
    assert_true(not Core.locked)
    assert_true(Core:start_sync())
    assert_eq(Core.display.title, "上传成功")
    assert_eq(get_remote_manifest().format, 4)
    G:save_settings()
    assert_eq(save_calls.settings or 0, (before.settings or 0) + 1)
end)

test("comfort-run-history uploads incrementally and migrates legacy inline data", function()
    reset()
    local_fixture()
    init_core()
    paste()
    put_extra("p1/index.lua", "LOCAL_INDEX", now - 50)
    put_extra("p1/runs/1.lua", "LOCAL_RUN", now - 40)
    put_extra("p1/old.lua", "OLD_LOCAL", now - 30)

    local legacy = make_manifest("1", {
        ["profile.jkr"] = "PROFILE_V1",
        ["meta.jkr"] = "META_V1",
        ["save.jkr"] = "SAVE_V1",
    }, {
        device = "TestPC",
        extra_contents = {
            ["comfort-run-history/p1/index.lua"] = "LOCAL_INDEX",
            ["comfort-run-history/p1/runs/1.lua"] = "LOCAL_RUN",
            ["comfort-run-history/p1/old.lua"] = "OLD_LOCAL",
        },
    })
    legacy.format = 2
    set_remote(legacy, "sha-legacy-comfort")
    remote.files["comfort-run-history/p1/index.lua"] = {
        content = "PARTIAL",
        sha = "partial-sha",
    }
    assert_true(Core:start_push())
    assert_eq(Core.display.title, "上传成功")
    local uploaded = get_remote_manifest()
    assert_eq(uploaded.format, 4)
    assert_true(uploaded.extra_files == nil)
    assert_true(uploaded.extra_meta["comfort-run-history/p1/index.lua"] ~= nil)
    assert_true(uploaded.extra_meta["comfort-run-history/p1/runs/1.lua"] ~= nil)
    assert_eq(type(uploaded.extra_signature), "string")
    assert_eq(remote.extra_puts, 3)
    assert_eq(remote.slot_puts, 3)
    assert_eq(remote.commits, 1, "slot files, metadata and new extras share one commit")
    assert_eq(remote.extra_heads, 0, "batched commits do not need per-file HEAD retries")
    assert_eq(remote.files["comfort-run-history/p1/index.lua"].content, "LOCAL_INDEX")
    assert_eq(remote.files["comfort-run-history/p1/runs/1.lua"].content, "LOCAL_RUN")
    assert_eq(remote.files["comfort-run-history/p1/old.lua"].content, "OLD_LOCAL")

    assert_true(Core:start_push())
    assert_eq(Core.display.title, "云端与本机一致")
    assert_eq(remote.extra_puts, 3, "unchanged comfort files must not upload again")
    assert_eq(remote.commits, 1)

    now = now + 100
    put_extra("p1/index.lua", "LOCAL_INDEX_V2", now)
    put_extra("p1/new.lua", "NEW_LOCAL", now)
    assert_true(Core:start_push())
    assert_eq(Core.display.title, "上传成功")
    assert_eq(remote.extra_puts, 5, "only changed and new comfort files upload")
    assert_eq(remote.commits, 2)
    assert_eq(remote.slot_puts, 3, "unchanged slot files are not re-uploaded")
    assert_eq(remote.files["comfort-run-history/p1/index.lua"].content, "LOCAL_INDEX_V2")
    assert_eq(remote.files["comfort-run-history/p1/new.lua"].content, "NEW_LOCAL")
    assert_eq(remote.files["comfort-run-history/p1/old.lua"].content, "OLD_LOCAL")
    local uploaded = get_remote_manifest()
    assert_eq(uploaded.extra_meta["comfort-run-history/p1/index.lua"].sha,
        Core:hash_hex("LOCAL_INDEX_V2"))
    assert_eq(uploaded.extra_meta["comfort-run-history/p1/new.lua"].sha,
        Core:hash_hex("NEW_LOCAL"))
    assert_eq(uploaded.extra_meta["comfort-run-history/p1/old.lua"].sha,
        Core:hash_hex("OLD_LOCAL"))
    assert_eq(Core.state.slots["1"].last_extra, uploaded.extra_signature)
end)

test("legacy format 2 migration preserves remote-only comfort files", function()
    reset()
    local_fixture()
    init_core()
    paste()
    local legacy = make_manifest("1", {
        ["profile.jkr"] = "PROFILE_V1",
        ["meta.jkr"] = "META_V1",
        ["save.jkr"] = "SAVE_V1",
    }, {
        device = "TestPC",
        extra_contents = {
            ["comfort-run-history/p2/remote-only.lua"] = "REMOTE_ONLY",
        },
    })
    legacy.format = 2
    set_remote(legacy, "sha-legacy-remote-only")
    assert_true(Core:start_push())
    assert_eq(Core.display.title, "上传成功")
    assert_eq(remote.extra_puts, 1)
    assert_eq(remote.files["comfort-run-history/p2/remote-only.lua"].content, "REMOTE_ONLY")
    local uploaded = get_remote_manifest()
    assert_eq(uploaded.format, 4)
    assert_eq(uploaded.extra_meta["comfort-run-history/p2/remote-only.lua"].sha,
        Core:hash_hex("REMOTE_ONLY"))
    assert_true(store.files["comfort-run-history/p2/remote-only.lua"] == nil,
        "upload must not download remote-only files")
    assert_true(Core:start_push())
    assert_eq(Core.display.title, "云端与本机一致")
    assert_eq(remote.extra_puts, 1, "remote-only file must not be uploaded again")
    assert_eq(remote.commits, 1, "a covered local snapshot needs no new commit")
    uploaded = get_remote_manifest()
    assert_true(uploaded.extra_meta["comfort-run-history/p2/remote-only.lua"] ~= nil)
end)

test("comfort-run-history downloads incrementally and keeps local-only files", function()
    reset()
    local_fixture()
    init_core()
    paste()
    put_extra("p1/index.lua", "REMOTE_INDEX", now - 50)
    put_extra("p1/runs/1.lua", "REMOTE_RUN", now - 40)
    put_extra("p1/old.lua", "OLD_LOCAL", now - 30)
    assert_true(Core:start_push())

    store.files["comfort-run-history/p1/index.lua"] = "LOCAL_STALE"
    store.files["comfort-run-history/p1/runs/1.lua"] = nil
    put_extra("p1/localonly.lua", "LOCAL_ONLY", now)
    remote.extra_gets = 0
    assert_true(Core:start_pull())
    assert_eq(Core.display.title, "已下载并覆盖本机")
    assert_eq(remote.extra_gets, 2, "only missing and changed comfort files download")
    assert_eq(store.files["comfort-run-history/p1/index.lua"], "REMOTE_INDEX")
    assert_eq(store.files["comfort-run-history/p1/runs/1.lua"], "REMOTE_RUN")
    assert_eq(store.files["comfort-run-history/p1/old.lua"], "OLD_LOCAL")
    assert_eq(store.files["comfort-run-history/p1/localonly.lua"], "LOCAL_ONLY")
    local uploaded = get_remote_manifest()
    assert_eq(Core.state.slots["1"].last_extra, uploaded.extra_signature)
end)

test("legacy format 2 comfort history downloads without deleting local extras", function()
    reset()
    local_fixture()
    init_core()
    paste()
    put_extra("p1/index.lua", "LOCAL_INDEX", now - 50)
    put_extra("p1/runs/1.lua", "LOCAL_RUN", now - 40)
    put_extra("p1/old.lua", "OLD_LOCAL", now - 30)

    local remote_manifest = make_manifest("1", {
        ["profile.jkr"] = "REMOTE_PROFILE",
        ["meta.jkr"] = "REMOTE_META",
        ["save.jkr"] = "REMOTE_SAVE",
    }, {
        device = "Other",
        saved_at = now + 500,
        extra_contents = {
            ["comfort-run-history/p1/index.lua"] = "REMOTE_INDEX",
            ["comfort-run-history/p2/runs/9.lua"] = "REMOTE_RUN",
        },
    })
    set_remote(remote_manifest, "sha-extra-remote")

    assert_true(Core:start_pull())
    assert_eq(store.files["1/profile.jkr"], "REMOTE_PROFILE")
    assert_eq(store.files["comfort-run-history/p1/index.lua"], "REMOTE_INDEX")
    assert_eq(store.files["comfort-run-history/p2/runs/9.lua"], "REMOTE_RUN")
    assert_eq(store.files["comfort-run-history/p1/runs/1.lua"], "LOCAL_RUN")
    assert_eq(store.files["comfort-run-history/p1/old.lua"], "OLD_LOCAL")
    assert_eq(backup_extra_data("comfort-run-history/p1/old.lua"), "OLD_LOCAL")
    assert_eq(Core.state.slots["1"].last_extra,
       Core:remote_extra_signature(remote_manifest))
end)

test("remote extra paths cannot escape the comfort folder", function()
    reset()
    local_fixture()
    init_core()
    paste()
    assert_true(Core:start_sync())
    local bad = make_manifest("1", {
        ["profile.jkr"] = "PROFILE_V1",
        ["meta.jkr"] = "META_V1",
        ["save.jkr"] = "SAVE_V1",
    }, {
        extra_contents = { ["../outside.lua"] = "bad" },
    })
    set_remote(bad, "sha-bad-extra")
    assert_true(not Core:start_pull())
    assert_true(store.files["../outside.lua"] == nil)
    assert_true(store.files["outside.lua"] == nil)
end)

test("backup and restore include comfort history files", function()
    reset()
    local_fixture()
    init_core()
    paste()
    put_extra("p1/index.lua", "INDEX", now - 10)
    local dir = Core:backup_slot("1", "test")
    assert_true(dir ~= nil)
    assert_eq(store.files[dir .. "/comfort-run-history/p1/index.lua"], "INDEX")
    put_extra("p1/other.lua", "OTHER", now)
    Core:remove_extra_tree()
    Core:restore_backup("1", dir)
    assert_eq(store.files["comfort-run-history/p1/index.lua"], "INDEX")
    assert_true(store.files["comfort-run-history/p1/other.lua"] == nil)
    assert_eq(store.files["1/profile.jkr"], "PROFILE_V1")
end)

test("backup limit deletes the oldest backups", function()
    reset()
    local_fixture()
    init_core()
    paste()
    assert_eq(Core.config.backup_limit, 10)
    Core.config.backup_limit = 2
    local d1 = Core:backup_slot("1", "first")
    local d2 = Core:backup_slot("1", "second")
    local d3 = Core:backup_slot("1", "third")
    local backups = Core:list_backup_dirs("1")
    assert_eq(#backups, 2)
    assert_eq(backups[1].path, d2)
    assert_eq(backups[2].path, d3)
    assert_true(store.files[d1 .. "/profile.jkr"] == nil)
    assert_true(store.files[d2 .. "/profile.jkr"] ~= nil)
    assert_true(store.files[d3 .. "/profile.jkr"] ~= nil)

    Core.config.backup_limit = 0
    Core:backup_slot("1", "fourth")
    assert_eq(#Core:list_backup_dirs("1"), 3, "backup_limit=0 disables cleanup")
end)

test("old slot-only state auto-uploads newly tracked comfort history", function()
    reset()
    local_fixture()
    init_core()
    paste()
    local local_data = Core:read_local_slot("1")
    local old_remote = make_manifest("1", {
        ["profile.jkr"] = "PROFILE_V1",
        ["meta.jkr"] = "META_V1",
        ["save.jkr"] = "SAVE_V1",
    }, { device = "iPhone" })
    set_remote(old_remote, "sha-old-remote")
    Core.state.slots["1"] = {
        last_hash = local_data.signature,
        last_action = "same",
        last_sync_at = now,
        remote_key = Core:remote_key(),
        remote = {
            signature = local_data.signature,
            extra_signature = Core:compute_extra_signature({}),
            saved_at = now,
            uploaded_at = now,
            device = "iPhone",
        },
    }
    put_extra("p1/index.lua", "NEW_INDEX", now)
    assert_true(Core:start_sync())
    assert_eq(Core.display.title, "上传成功")
    local uploaded = get_remote_manifest()
    assert_eq(uploaded.format, 4)
    assert_true(uploaded.extra_meta["comfort-run-history/p1/index.lua"] ~= nil)
    assert_eq(remote.files["comfort-run-history/p1/index.lua"].content, "NEW_INDEX")
    assert_eq(Core.state.slots["1"].last_extra,
        uploaded.extra_signature)
end)

test("remote without save.jkr removes the local run save", function()
    reset()
    local_fixture()
    init_core()
    paste()
    assert_true(Core:start_sync())
    local remote_m = make_manifest("1", {
        ["profile.jkr"] = "REMOTE_PROFILE",
        ["meta.jkr"] = "REMOTE_META",
    }, { device = "Other", saved_at = now + 500 })
    set_remote(remote_m, "sha-remote-no-run")
    assert_true(Core:start_sync())
    assert_eq(store.files["1/profile.jkr"], "REMOTE_PROFILE")
    assert_eq(store.files["1/save.jkr"], nil)
    assert_eq(backup_profile_data(), "PROFILE_V1")
end)

test("conflict detection and choosing the local side", function()
    reset()
    local_fixture()
    init_core()
    paste()
    assert_true(Core:start_sync())
    now = now + 100
    put_local("profile.jkr", "LOCAL_NEW", now)
    local remote_m = make_manifest("1", {
        ["profile.jkr"] = "REMOTE_NEW",
        ["meta.jkr"] = "META_V1",
        ["save.jkr"] = "SAVE_V1",
    }, { device = "Other", saved_at = now + 50 })
    set_remote(remote_m, "sha-conflict")
    assert_true(not Core:start_sync())
    assert_eq(Core.display.title, "同步冲突")
    assert_true(Core.pending ~= nil)
    assert_eq(store.files["1/profile.jkr"], "LOCAL_NEW", "sync does not overwrite on conflict")
    assert_true(Core:resolve_conflict("local"))
    assert_eq(Core.display.title, "上传成功")
    assert_eq(remote.files["slots/1/profile.jkr"].content, "LOCAL_NEW")
    assert_true(Core.pending == nil)
    assert_true(not Core.locked)
end)

test("conflict detection and choosing the remote side", function()
    reset()
    local_fixture()
    init_core()
    paste()
    assert_true(Core:start_sync())
    now = now + 100
    put_local("profile.jkr", "LOCAL_NEW", now)
    local remote_m = make_manifest("1", {
        ["profile.jkr"] = "REMOTE_NEW",
        ["meta.jkr"] = "META_V1",
        ["save.jkr"] = "SAVE_V1",
    }, { device = "Other", saved_at = now + 50 })
    set_remote(remote_m, "sha-conflict")
    assert_true(not Core:start_sync())
    assert_true(Core:resolve_conflict("remote"))
    assert_eq(Core.display.title, "已下载并覆盖本机")
    assert_eq(store.files["1/profile.jkr"], "REMOTE_NEW")
    assert_true(Core.locked)
    assert_eq(backup_profile_data(), "LOCAL_NEW")
    fresh_game()
    init_core()
    assert_true(not Core.locked)
end)

test("stale conflict choice is refused", function()
    reset()
    local_fixture()
    init_core()
    paste()
    assert_true(Core:start_sync())
    now = now + 100
    put_local("profile.jkr", "LOCAL_A", now)
    set_remote(make_manifest("1", {
        ["profile.jkr"] = "REMOTE_A",
    }, { device = "Other", saved_at = now + 60 }), "sha-a")
    assert_true(not Core:start_sync())
    assert_true(Core.pending ~= nil)
    put_local("profile.jkr", "LOCAL_B", now + 10)
    assert_true(not Core:resolve_conflict("remote"))
    assert_contains(Core.display.title, "本机存档已变化")
    assert_eq(store.files["1/profile.jkr"], "LOCAL_B")
    assert_true(Core.pending == nil)
end)

test("force pull, force push and latest policy", function()
    reset()
    local_fixture()
    init_core()
    paste()
    assert_true(Core:start_sync())

    local remote_m = make_manifest("1", {
        ["profile.jkr"] = "REMOTE_V2",
        ["meta.jkr"] = "META_V1",
        ["save.jkr"] = "SAVE_V1",
    }, { device = "Other", saved_at = now + 100 })
    set_remote(remote_m, "sha-v2")
    assert_true(Core:start_pull())
    assert_eq(Core.display.title, "已下载并覆盖本机")
    assert_eq(store.files["1/profile.jkr"], "REMOTE_V2")
    fresh_game()
    init_core()

    now = now + 100
    put_local("profile.jkr", "LOCAL_V3", now)
    assert_true(Core:start_push())
    assert_eq(Core.display.title, "上传成功")
    assert_eq(remote.files["slots/1/profile.jkr"].content, "LOCAL_V3")
    assert_true(Core:start_push())
    assert_eq(Core.display.title, "云端与本机一致")

    -- Latest: local is older than a different remote.
    now = now + 100
    put_local("profile.jkr", "LOCAL_V4_OLD", now - 500)
    local newer = make_manifest("1", {
        ["profile.jkr"] = "REMOTE_V5_NEWER",
        ["meta.jkr"] = "META_V1",
        ["save.jkr"] = "SAVE_V1",
    }, { device = "Other", saved_at = now + 100 })
    set_remote(newer, "sha-v5")
    assert_true(Core:start_latest())
    assert_eq(Core.display.title, "已下载并覆盖本机")
    assert_eq(store.files["1/profile.jkr"], "REMOTE_V5_NEWER")
    fresh_game()
    init_core()

    -- Latest: local is newer than remote.
    now = now + 100
    put_local("profile.jkr", "LOCAL_V6_NEWER", now + 100)
    local older = make_manifest("1", {
        ["profile.jkr"] = "REMOTE_V5_OLDER",
        ["meta.jkr"] = "META_V1",
        ["save.jkr"] = "SAVE_V1",
    }, { device = "Other", saved_at = now - 100 })
    set_remote(older, "sha-v6")
    assert_true(Core:start_latest())
    assert_eq(Core.display.title, "上传成功")
    assert_eq(remote.files["slots/1/profile.jkr"].content, "LOCAL_V6_NEWER")
end)

test("corrupted remote content is rejected without overwriting", function()
    reset()
    local_fixture()
    init_core()
    paste()
    assert_true(Core:start_sync())
    local m = get_remote_manifest()
    local remote_slot = remote.files["slots/1/profile.jkr"]
    local original = remote_slot.content
    remote_slot.content = "TAMPERED"
    m.hashes["profile.jkr"] = Core:hash_hex("TAMPERED")
    -- Leave the old signature in place on purpose.
    set_remote(m, "sha-corrupt")
    assert_true(not Core:start_pull())
    assert_contains(Core.display.title, "校验失败")
    assert_eq(store.files["1/profile.jkr"], "PROFILE_V1")
    assert_true(not Core.locked)

    -- Restore the slot, then corrupt the extra metadata signature.
    remote_slot.content = original
    m.hashes["profile.jkr"] = Core:hash_hex(original)
    m.signature = Core:compute_signature(m.hashes)
    m.extra_meta["comfort-run-history/evil.lua"] = {
        sha = Core:hash_hex("EVIL"),
        size = 4,
    }
    set_remote(m, "sha-corrupt2")
    assert_true(not Core:start_pull())
    assert_contains(Core.display.title, "校验失败")
    assert_eq(store.files["1/profile.jkr"], "PROFILE_V1")

    -- Legacy format 3 corruption still fails cleanly.
    local legacy = make_manifest("1", {
        ["profile.jkr"] = "TAMPERED",
        ["meta.jkr"] = "META_V1",
        ["save.jkr"] = "SAVE_V1",
    }, { device = "Other", saved_at = now + 100 })
    legacy.files["profile.jkr"] = Core:encode_base64("TAMPERED")
    legacy.hashes["profile.jkr"] = Core:hash_hex("PROFILE_V1")
    set_remote(legacy, "sha-corrupt3")
    assert_true(not Core:start_pull())
    assert_contains(Core.display.title, "校验失败")
    assert_eq(store.files["1/profile.jkr"], "PROFILE_V1")
end)

test("network and upload failures keep state intact", function()
    reset()
    local_fixture()
    init_core()
    paste()
    remote.fail_network = true
    assert_true(not Core:start_sync())
    assert_contains(Core.display.title, "读取云端失败")
    assert_true(not remote.exists)
    assert_true(not Core.locked)
    remote.fail_network = false
    assert_true(Core:start_sync())
    now = now + 100
    put_local("profile.jkr", "PROFILE_UPLOAD_FAIL", now)
    remote.fail_put = true
    assert_true(not Core:start_push())
    assert_contains(Core.display.title, "上传失败")
    assert_eq(store.files["1/profile.jkr"], "PROFILE_UPLOAD_FAIL")
    assert_eq(get_remote_manifest().hashes["profile.jkr"],
        Core:hash_hex("PROFILE_V1"))
    remote.fail_put = false
    assert_true(Core:start_push())
end)

test("concurrent branch change aborts the upload without overwriting remote", function()
    reset()
    local_fixture()
    init_core()
    paste()
    assert_true(Core:start_sync())
    now = now + 100
    put_local("profile.jkr", "PROFILE_CONFLICT", now)
    remote.reject_commit = true
    assert_true(not Core:start_push())
    assert_eq(Core.display.title, "上传失败")
    assert_contains(Core.display.detail, "云端在同步期间")
    assert_eq(remote.files["slots/1/profile.jkr"].content, "PROFILE_V1")
    remote.reject_commit = false
    assert_true(Core:start_push())
    assert_eq(remote.files["slots/1/profile.jkr"].content, "PROFILE_CONFLICT")
end)

test("state loss yields a conflict instead of silent overwrite", function()
    reset()
    local_fixture()
    init_core()
    paste()
    set_remote(make_manifest("1", {
        ["profile.jkr"] = "REMOTE_ONLY",
        ["meta.jkr"] = "REMOTE_META",
    }, { device = "Other", saved_at = now + 50 }), "sha-first")
    assert_true(not Core:start_sync())
    assert_eq(Core.display.title, "同步冲突")
    assert_eq(store.files["1/profile.jkr"], "PROFILE_V1")
    assert_true(not Core.locked)
end)

test("changing repository ignores stale sync state", function()
    reset()
    local_fixture()
    init_core()
    paste()
    assert_true(Core:start_sync())
    set_remote(make_manifest("1", {
        ["profile.jkr"] = "OTHER_REPO_PROFILE",
        ["meta.jkr"] = "META_V1",
        ["save.jkr"] = "SAVE_V1",
    }, { device = "Other", saved_at = now + 100 }), "sha-other-repo")
    clipboard_text = "owner=testuser\nrepo=otherrepo\nbranch=main\ndevice=TestPC\ntoken=tok123"
    assert_true(Core:paste_config())
    assert_true(Core.display.remote == nil, "stale state from another repository is hidden")
    assert_true(not Core:start_sync())
    assert_eq(Core.display.title, "同步冲突")
    assert_eq(store.files["1/profile.jkr"], "PROFILE_V1")
end)

test("connection test reports bad credentials", function()
    reset()
    init_core()
    paste("wrong")
    assert_true(not Core:test_connection())
    assert_contains(Core.display.detail, "401")
end)

test("small write probe uses the GitHub write path", function()
    reset()
    init_core()
    paste()
    assert_true(Core:test_write())
    assert_eq(Core.display.title, "写入测试成功")
    assert_true(remote.probe_content ~= nil)
    local probe = JSON.decode(remote.probe_content)
    assert_eq(probe.probe, true)
    -- Second probe must update the existing file using its current sha.
    assert_true(Core:test_write())
end)

test("remote SHA falls back to the tree API when ETag is missing", function()
    reset()
    local_fixture()
    init_core()
    paste()
    assert_true(Core:start_sync())
    remote.etag_disabled = true
    assert_true(Core:start_sync())
    assert_eq(Core.display.title, "已是最新")
    assert_eq(Core.state.slots["1"].remote.git_sha, remote.sha)
end)

-- ---------------------------------------------------------------------------
-- UI tests
-- ---------------------------------------------------------------------------

local function collect(node, out, key)
    out = out or {}
    if type(node) ~= "table" then return out end
    if key and node[key] ~= nil then out[#out + 1] = node[key] end
    for _, child in pairs(node) do
        if type(child) == "table" then collect(child, out, key) end
    end
    return out
end

local function collect_text(node)
    local out = {}
    local function walk(n)
        if type(n) ~= "table" then return end
        if n.n == "T" and n.config and type(n.config.text) == "string" then
            out[#out + 1] = n.config.text
        end
        if n.config and type(n.config.object) == "table" then
            walk(n.config.object)
        end
        if n.nodes then
            for _, c in ipairs(n.nodes) do walk(c) end
        end
    end
    walk(node)
    return table.concat(out, "\n")
end

local function find_node(node, target_id)
    if type(node) ~= "table" then return nil end
    if node.config and node.config.id == target_id then return node end
    if type(node.nodes) == "table" then
        for _, child in ipairs(node.nodes) do
            local found = find_node(child, target_id)
            if found then return found end
        end
    end
    return nil
end

test("desktop main menu shows upload and download, iOS keeps the exit button", function()
    reset()
    local_fixture()
    init_core()
    paste()
    G.UIT = { ROOT = "ROOT", T = "T", R = "R", C = "C", O = "O", B = "B" }
    G.C = {
        GREEN = {}, ORANGE = {}, RED = {}, BLUE = {}, WHITE = {}, BLACK = {},
        GREY = {}, CLEAR = {}, L_BLACK = {},
        UI = { TEXT_LIGHT = {}, TEXT_INACTIVE = {} },
    }
    local official_quit_called = 0
    G.FUNCS = {
        quit = function() official_quit_called = official_quit_called + 1 end,
    }
    UIBox_button = function(args)
        return {
            n = "C",
            config = { button = args.button, id = args.id, colour = args.colour },
            nodes = {{ n = "T", config = { text = args.label[1] } }},
        }
    end
    create_UIBox_main_menu_buttons = function()
        return {
            n = "ROOT",
            nodes = {
                {
                    n = "C",
                    config = { align = "bm" },
                    nodes = {
                        {
                            n = "R",
                            config = { align = "cm" },
                            nodes = {},
                        },
                    },
                },
            },
        }
    end
    local mod = { id = "BalatroSaveSync" }
    UI.install(Core, mod)
    assert_eq(type(mod.extra_tabs), "function")
    assert_eq(type(Core.on_update), "function")
    local tabs = mod.extra_tabs()
    assert_eq(#tabs, 1)
    assert_eq(tabs[1].label, "配置")
    local config_tree = tabs[1].tab_definition_function()
    local config_buttons = collect(config_tree, {}, "button")
    assert_eq(#config_buttons, 1)
    assert_eq(config_buttons[1], "bss_mod_import_config")
    assert_eq(type(G.FUNCS.bss_mod_import_config), "function")
    assert_true(UI.config_info.backup:find("备份上限", 1, true) ~= nil)

    local tree = create_UIBox_main_menu_buttons()
    local buttons = collect(tree, {}, "button")
    assert_eq(#buttons, 2)
    local function has_button(name)
        for _, b in ipairs(buttons) do if b == name then return true end end
        return false
    end
    local expected = {
        "bss_main_upload", "bss_main_download",
    }
    for _, name in ipairs(expected) do
        assert_true(has_button(name), "missing button " .. name)
        assert_eq(type(G.FUNCS[name]), "function")
    end
    assert_true(not has_button("bss_main_quit"),
        "desktop should use the official main-menu exit button")
    assert_eq(type(G.FUNCS.bss_main_quit), "function")
    local saved_os_name = Core.os_name
    assert_true(UI.uses_official_exit(), "desktop should keep the official exit")
    assert_eq(#collect(UI.build_sync_row(), {}, "button"), 2)
    Core.os_name = function() return "iOS" end
    assert_true(not UI.uses_official_exit())
    local ios_buttons = collect(UI.build_sync_row(), {}, "button")
    assert_eq(#ios_buttons, 3)
    assert_true(ios_buttons[3] == "bss_main_quit")
    Core.os_name = saved_os_name
    Core.busy = true
    G.FUNCS.quit()
    assert_eq(official_quit_called, 0, "official exit must wait while syncing")
    Core.busy = false
    G.FUNCS.quit()
    assert_eq(official_quit_called, 1)
    for _, name in ipairs({
        "bss_main_sync", "bss_main_test",
        "save_sync_sync", "save_sync_test", "save_sync_push", "save_sync_pull",
        "save_sync_latest", "save_sync_paste", "save_sync_use_local",
        "save_sync_use_remote", "save_sync_write_test",
    }) do
        assert_true(G.FUNCS[name] == nil, "old callback should be gone: " .. name)
    end

    local status_node = find_node(tree, "bss_main_status")
    assert_true(status_node ~= nil)
    assert_true(status_node.config.ref_table == UI.status)
    assert_eq(status_node.config.ref_value, "text")
    assert_true(status_node.config.text:find("存档同步", 1, true) ~= nil)
    local row = find_node(tree, "bss_main_row")
    assert_true(row ~= nil)
    assert_true(row.config.colour == nil, "button row should have no dark panel")
    assert_true(row.config.emboss == nil, "button row should have no panel emboss")
    assert_true(type(G.FUNCS.bss_main_status) == "function")
    local colour_node = { config = {} }
    G.FUNCS.bss_main_status(colour_node)
    assert_true(colour_node.config.colour ~= nil)

    -- Core status changes update the main menu text.
    Core:success("上传成功", "首次上传｜6 个文件", "")
    Core.on_update()
    assert_true(UI.status.text:find("上传成功", 1, true) ~= nil)
    assert_true(status_node.config.ref_table.text:find("上传成功", 1, true) ~= nil)

    -- The mod-page import button accepts a full config or a bare token.
    clipboard_text = "github_pat_testtoken123"
    G.FUNCS.bss_mod_import_config()
    assert_eq(Core.config.token, "github_pat_testtoken123")
    assert_true(UI.status.text:find("令牌已更新", 1, true) ~= nil)
    assert_true(UI.config_info.device:find("令牌: 已设置", 1, true) ~= nil)
    clipboard_text = 'token="github_pat_testtoken456"'
    G.FUNCS.bss_mod_import_config()
    assert_eq(Core.config.token, "github_pat_testtoken456")
    clipboard_text = "backup_limit=2"
    G.FUNCS.bss_mod_import_config()
    assert_eq(Core.config.backup_limit, 2)
    assert_eq(Core.config.token, "github_pat_testtoken456")
    assert_eq(Core.config.owner, "testuser")
    assert_true(UI.status.text:find("备份上限已更新", 1, true) ~= nil)
    assert_true(UI.config_info.backup:find("备份上限: 2", 1, true) ~= nil)

    -- The status line reports progress while an async action is running.
    Core.busy = true
    Core:refresh_display()
    UI.update_status()
    assert_true(UI.status.text:find("正在处理", 1, true) ~= nil)
    Core.busy = false
    Core:refresh_display()

    -- Callback wrapper calls the core action and updates the status line.
    local downloaded = false
    local old_pull = Core.start_pull
    Core.start_pull = function(self)
        downloaded = true
        self:info("下载中", "test", "")
    end
    G.FUNCS.bss_main_download()
    Core.start_pull = old_pull
    assert_true(downloaded)
    assert_true(UI.status.text:find("下载中", 1, true) ~= nil)

    -- The exit button quits only when no operation is running.
    local quit_called = false
    local old_quit = G.FUNCS.quit
    G.FUNCS.quit = function() quit_called = true end
    G.FUNCS.bss_main_quit()
    assert_true(quit_called)
    Core.busy = true
    Core:refresh_display()
    quit_called = false
    G.FUNCS.bss_main_quit()
    assert_true(not quit_called)
    assert_true(UI.status.text:find("正在处理", 1, true) ~= nil)
    Core.busy = false
    Core:refresh_display()

    -- iOS must terminate the process directly; love.event.quit() can leave
    -- the repacked app on a black screen.
    local old_os_name = Core.os_name
    local old_exit = os.exit
    local ios_exit_code
    Core.os_name = function() return "iOS" end
    os.exit = function(code) ios_exit_code = code end
    quit_called = false
    G.FUNCS.bss_main_quit()
    assert_eq(ios_exit_code, 0)
    assert_true(not quit_called)
    Core.os_name = old_os_name
    os.exit = old_exit
    G.FUNCS.quit = old_quit

    -- At real mod-load time the UI definitions do not exist yet; the hook
    -- must wait in the event queue and install itself later.
    UI._main_menu_hooked = false
    create_UIBox_main_menu_buttons = nil
    local scheduled
    G.E_MANAGER = {
        add_event = function(_, event)
            scheduled = event
        end,
    }
    Event = function(config) return config end
    UI.install(Core, mod)
    assert_true(scheduled ~= nil, "menu hook should be scheduled")
    assert_true(not UI._main_menu_hooked)
    create_UIBox_main_menu_buttons = function()
        return {
            n = "ROOT",
            nodes = { { n = "C", nodes = { { n = "R", nodes = {} } } } },
        }
    end
    assert_true(scheduled.func())
    assert_true(UI._main_menu_hooked)
    local later_tree = create_UIBox_main_menu_buttons()
    assert_eq(#collect(later_tree, {}, "button"), 2)
    G.E_MANAGER = nil
    Event = nil
end)

test("iOS module fails safely off iOS", function()
    local status, err = ios_https.request("https://example.com", { method = "GET" })
    assert_eq(type(status), "number")
    assert_eq(status, 0)
    assert_eq(type(err), "string")
    assert_true(#err > 0)
end)

test("iOS bridge loads lazily on first use", function()
    reset()
    local loaded = false
    Core:init({ id = "BalatroSaveSync" }, "0.5.1", JSON, function()
        loaded = true
        return ios_https
    end)
    assert_true(not loaded, "bridge must not load at startup")
    assert_eq(Core:get_ios_https(), ios_https)
    assert_true(loaded)
end)

test("iOS action runs through async worker and resumes with response", function()
    reset()
    init_core()
    Core.config = {
        owner = "testuser", repo = "testrepo", branch = "main",
        device = "TestPC", token = "tok123",
    }
    local requests, responses = {}, {}
    Core.worker_req = {
        push = function(_, request)
            requests[#requests + 1] = request
            return true
        end,
    }
    Core.worker_res = {
        pop = function() return table.remove(responses, 1) end,
    }
    local old_os = love.system.getOS
    local old_ensure = Core._ensure_ios_worker
    local old_on_update = Core.on_update
    local updated = false
    Core.on_update = function() updated = true end
    Core._ensure_ios_worker = function() return true end
    love.system.getOS = function() return "iOS" end

    Core:test_connection()
    assert_true(Core.busy, "async action should be pending")
    assert_eq(#requests, 1)
    assert_eq(requests[1].method, "GET")
    assert_true(requests[1].url:find("/branches/main", 1, true) ~= nil)
    assert_true(Core.current_request_id ~= nil)

    responses[1] = {
        id = Core.current_request_id,
        status = 200,
        body = JSON.encode({ name = "main" }),
        headers = {},
    }
    Core:update_async()
    assert_true(not Core.busy, "async action should finish")
    assert_eq(Core.display.title, "连接成功")
    assert_true(updated, "completion should notify the UI")

    Core._ensure_ios_worker = old_ensure
    Core.on_update = old_on_update
    Core.worker_req = nil
    Core.worker_res = nil
    Core.worker_init = nil
    Core.current_request_id = nil
    Core.request_started_at = nil
    love.system.getOS = old_os
end)

test("manifest is valid and main.lua installs the mod", function()
    reset()
    local_fixture()
    local f = assert(io.open(MOD_ROOT .. "manifest.json", "rb"))
    local manifest = JSON.decode(f:read("*a"))
    f:close()
    assert_eq(manifest.id, "BalatroSaveSync")
    assert_eq(manifest.main_file, "main.lua")
    assert_eq(manifest.prefix, "bss")
    assert_eq(manifest.version, "0.5.1")
    assert_true(type(manifest.dependencies) == "table")

    store.files["save_sync/config.json"] = JSON.encode({
        owner = "testuser",
        repo = "testrepo",
        branch = "main",
        device = "TestPC",
        token = "tok123",
    })
    local lazy_loads = {}
    SMODS = {
        current_mod = { id = "BalatroSaveSync" },
        load_file = function(path, id)
            if not SMODS.current_mod and not id then
                error("No ID was provided")
            end
            if path == "lib/ios_https.lua" then
                lazy_loads[#lazy_loads + 1] = id
            end
            return loadfile(MOD_ROOT .. path)
        end,
    }
    G.UIT = { ROOT = "ROOT", T = "T", R = "R", C = "C", O = "O", B = "B" }
    G.C = {
        GREEN = {}, ORANGE = {}, RED = {}, BLUE = {}, WHITE = {}, BLACK = {},
        GREY = {}, CLEAR = {}, L_BLACK = {},
        UI = { TEXT_LIGHT = {}, TEXT_INACTIVE = {} },
    }
    G.FUNCS = {}
    UIBox_button = function(args)
        return {
            n = "C",
            config = { button = args.button, id = args.id, colour = args.colour },
            nodes = {{ n = "T", config = { text = args.label[1] } }},
        }
    end
    create_UIBox_main_menu_buttons = function()
        return {
            n = "ROOT",
            nodes = { { n = "C", config = { align = "bm" }, nodes = { { n = "R", nodes = {} } } } },
        }
    end
    local main_chunk, err = loadfile(MOD_ROOT .. "main.lua")
    assert_true(main_chunk ~= nil, err)
    main_chunk()
    assert_eq(type(SMODS.current_mod.extra_tabs), "function")
    for _, name in ipairs({
        "bss_main_upload", "bss_main_download",
        "bss_main_quit",
    }) do
        assert_eq(type(G.FUNCS[name]), "function")
    end
    assert_true(G.FUNCS.bss_main_sync == nil)
    assert_true(G.FUNCS.bss_main_test == nil)
    assert_eq(type(G.FUNCS.bss_mod_import_config), "function")

    -- Simulate a runtime call after SMODS.current_mod has been cleared.
    SMODS.current_mod = nil
    local old_os = love.system.getOS
    love.system.getOS = function() return "iOS" end
    local called, call_err = pcall(G.FUNCS.bss_main_upload)
    love.system.getOS = old_os
    assert_true(called, tostring(call_err))
    assert_eq(#lazy_loads, 1, "lazy bridge load should happen exactly once")
    assert_eq(lazy_loads[1], "BalatroSaveSync", "runtime loader must pass the mod id")
end)

-- ---------------------------------------------------------------------------
-- run
-- ---------------------------------------------------------------------------

local failures = 0
for _, case in ipairs(tests) do
    local ok, err = pcall(case.fn)
    if ok then
        print("PASS " .. case.name)
    else
        failures = failures + 1
        print("FAIL " .. case.name .. "\n  " .. tostring(err))
    end
end
print(string.format("\n%d tests, %d failures", #tests, failures))
if failures > 0 then error("test suite failed") end
