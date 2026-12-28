-- BalatroSaveSync core: storage, GitHub Contents API, conflict handling, backups.
-- Loaded by main.lua through SMODS.load_file. All file paths are relative to
-- the Balatro save directory (LÖVE's love.filesystem root).

local Core = {}

Core.FILES = { "profile.jkr", "meta.jkr", "save.jkr" }
Core.ALLOWED = {
    ["profile.jkr"] = true,
    ["meta.jkr"] = true,
    ["save.jkr"] = true,
}
Core.EXTRA_DIR = "comfort-run-history"
Core.EXTRA_PREFIX = "comfort-run-history/"
Core.BASE = "save_sync"
Core.CONFIG_PATH = "save_sync/config.json"
Core.CONFIG_TXT_PATH = "save_sync/config.txt"
Core.STATE_PATH = "save_sync/state.json"
Core.LOG_PATH = "save_sync/sync.log"
Core.API = "https://api.github.com"
Core.LOG_LIMIT = 262144

local B64_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64_LOOKUP = {}
for i = 1, #B64_CHARS do
    B64_LOOKUP[B64_CHARS:sub(i, i)] = i - 1
end

local function to_hex(s)
    return (s:gsub(".", function(c)
        return string.format("%02x", string.byte(c))
    end))
end

local function clean_text(s)
    return (tostring(s or ""):gsub("^\239\187\191", ""))
end

function Core:trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

function Core:os_name()
    local ok, name = pcall(function()
        return love.system.getOS()
    end)
    if ok and type(name) == "string" then return name end
    return "Unknown"
end

function Core:default_device()
    local osname = self:os_name()
    if osname == "Windows" then return "WindowsPC" end
    if osname == "iOS" then return "iOS" end
    if osname == "Android" then return "Android" end
    if osname == "OS X" then return "Mac" end
    if osname == "Linux" then return "Linux" end
    return "Device"
end

function Core:default_config()
    return {
        owner = "",
        repo = "",
        branch = "main",
        device = self:default_device(),
        token = "",
        backup_limit = 10,
    }
end

function Core:ensure_dir(path)
    if not path or path == "" then return true end
    local ok, info = pcall(love.filesystem.getInfo, path)
    if ok and info then return true end
    local parent = path:match("^(.*)/[^/]+$")
    if parent and parent ~= "" then
        self:ensure_dir(parent)
    end
    local made, err = pcall(love.filesystem.createDirectory, path)
    if not made then
        return nil, tostring(err)
    end
    return true
end

function Core:list_extra_files()
    local files = {}
    local function walk(dir)
        local ok, items = pcall(love.filesystem.getDirectoryItems, dir)
        if not ok or type(items) ~= "table" then return end
        for _, name in ipairs(items) do
            local path = dir .. "/" .. name
            local info = love.filesystem.getInfo(path)
            if info then
                if info.type == "directory" then
                    walk(path)
                elseif info.type == "file" then
                    files[#files + 1] = path
                end
            end
        end
    end
    walk(self.EXTRA_DIR)
    table.sort(files)
    return files
end

function Core:valid_extra_path(path)
    if type(path) ~= "string" then return false end
    local prefix = self.EXTRA_PREFIX
    if path:sub(1, #prefix) ~= prefix or #path <= #prefix then return false end
    if path:find("\\", 1, true) or path:find("//", 1, true)
        or path:sub(-1) == "/" then return false end
    if path:find("[%z\1-\31]") then return false end
    for part in path:gmatch("[^/]+") do
        if part == "." or part == ".." or part == "" then return false end
    end
    return true
end

function Core:remove_tree(root)
    local ok, items = pcall(love.filesystem.getDirectoryItems, root)
    if not ok or type(items) ~= "table" then return end
    for _, name in ipairs(items) do
        local path = root .. "/" .. name
        local info = love.filesystem.getInfo(path)
        if info and info.type == "directory" then
            self:remove_tree(path)
            pcall(love.filesystem.remove, path)
        else
            pcall(love.filesystem.remove, path)
        end
    end
end

function Core:remove_extra_tree()
    self:remove_tree(self.EXTRA_DIR)
    pcall(love.filesystem.remove, self.EXTRA_DIR)
end

function Core:log(message)
    pcall(function()
        self:ensure_dir(self.BASE)
        local info = love.filesystem.getInfo(self.LOG_PATH)
        if info and info.size and info.size > self.LOG_LIMIT then
            local data = love.filesystem.read(self.LOG_PATH)
            if data then
                love.filesystem.write(self.LOG_PATH, data:sub(-math.floor(self.LOG_LIMIT / 2)))
            end
        end
        love.filesystem.append(self.LOG_PATH,
            "[" .. os.date("%Y-%m-%d %H:%M:%S") .. "] " .. tostring(message) .. "\n")
    end)
end

-- ---------------------------------------------------------------------------
-- Encoding / hashing
-- ---------------------------------------------------------------------------

function Core:encode_base64(data)
    if love and love.data and love.data.encode then
        local ok, out = pcall(love.data.encode, "string", "base64", data)
        if ok and type(out) == "string" then
            return (out:gsub("%s+", ""))
        end
    end
    local out, buf = {}, {}
    local bi = 0
    local n = #data
    local i = 1
    while i <= n do
        local a = data:byte(i)
        local b = data:byte(i + 1)
        local c = data:byte(i + 2)
        local triple = a * 65536 + (b or 0) * 256 + (c or 0)
        local c1 = math.floor(triple / 262144) % 64
        local c2 = math.floor(triple / 4096) % 64
        local c3 = math.floor(triple / 64) % 64
        local c4 = triple % 64
        local piece = B64_CHARS:sub(c1 + 1, c1 + 1) .. B64_CHARS:sub(c2 + 1, c2 + 1)
        if b then
            piece = piece .. B64_CHARS:sub(c3 + 1, c3 + 1)
        else
            piece = piece .. "="
        end
        if c then
            piece = piece .. B64_CHARS:sub(c4 + 1, c4 + 1)
        else
            piece = piece .. "="
        end
        bi = bi + 1
        buf[bi] = piece
        if bi >= 256 then
            out[#out + 1] = table.concat(buf)
            buf = {}
            bi = 0
        end
        i = i + 3
    end
    if bi > 0 then out[#out + 1] = table.concat(buf) end
    return table.concat(out)
end

function Core:decode_base64(s)
    if type(s) ~= "string" then error("base64 输入不是字符串") end
    s = s:gsub("%s+", "")
    if love and love.data and love.data.decode then
        local ok, out = pcall(love.data.decode, "string", "base64", s)
        if ok and type(out) == "string" then return out end
    end
    if #s % 4 ~= 0 then error("base64 长度无效") end
    local out, buf = {}, {}
    local i = 1
    while i <= #s do
        local ch1, ch2 = s:sub(i, i), s:sub(i + 1, i + 1)
        local ch3, ch4 = s:sub(i + 2, i + 2), s:sub(i + 3, i + 3)
        local c1, c2 = B64_LOOKUP[ch1], B64_LOOKUP[ch2]
        if not c1 or not c2 then error("base64 含非法字符") end
        local pad3, pad4 = ch3 == "=", ch4 == "="
        local c3, c4 = 0, 0
        if not pad3 then
            c3 = B64_LOOKUP[ch3]
            if not c3 then error("base64 含非法字符") end
        end
        if not pad4 then
            c4 = B64_LOOKUP[ch4]
            if not c4 then error("base64 含非法字符") end
        end
        if pad3 and not pad4 then error("base64 填充无效") end
        local triple = c1 * 262144 + c2 * 4096 + c3 * 64 + c4
        local a = math.floor(triple / 65536) % 256
        local b = math.floor(triple / 256) % 256
        local c = triple % 256
        if pad3 then
            buf[#buf + 1] = string.char(a)
        elseif pad4 then
            buf[#buf + 1] = string.char(a, b)
        else
            buf[#buf + 1] = string.char(a, b, c)
        end
        if #buf >= 100 then
            out[#out + 1] = table.concat(buf)
            buf = {}
        end
        i = i + 4
    end
    if #buf > 0 then out[#out + 1] = table.concat(buf) end
    return table.concat(out)
end

function Core:fallback_hash(data)
    local h1, h2 = 5381, 2166136261
    for i = 1, #data do
        local b = data:byte(i)
        h1 = (h1 * 131 + b) % 4294967296
        h2 = (h2 * 16777619 + b) % 4294967296
    end
    return tostring(math.floor(h1)) .. "-" .. tostring(math.floor(h2)) .. "-" .. tostring(#data)
end

function Core:hash_hex(data)
    if love and love.data and love.data.hash then
        local ok, digest = pcall(love.data.hash, "sha256", data)
        if ok and type(digest) == "string" then
            if love.data.encode then
                local ok2, hex = pcall(love.data.encode, "string", "hex", digest)
                if ok2 and type(hex) == "string" then return hex end
            end
            return to_hex(digest)
        end
    end
    return self:fallback_hash(data)
end

function Core:compute_signature(hashes)
    local parts = {}
    for _, name in ipairs(self.FILES) do
        parts[#parts + 1] = name .. ":" .. tostring(hashes and hashes[name] or "missing")
    end
    return self:hash_hex(table.concat(parts, "\n"))
end

function Core:compute_extra_signature(hashes)
    local paths = {}
    for path in pairs(hashes or {}) do
        paths[#paths + 1] = tostring(path)
    end
    table.sort(paths)
    local parts = {}
    for _, path in ipairs(paths) do
        parts[#parts + 1] = path .. ":" .. tostring(hashes[path])
    end
    return self:hash_hex(table.concat(parts, "\n"))
end

function Core:remote_extra_signature(manifest)
    if manifest and type(manifest.extra_signature) == "string" then
        return manifest.extra_signature
    end
    return self:compute_extra_signature(self:extra_meta_hashes(manifest))
end

function Core:remote_covers_local_extras(manifest, local_data)
    if not manifest then return false end
    local remote_meta = self:extra_meta_entries(manifest)
    for path, meta in pairs(remote_meta) do
        if type(meta) ~= "table" then return false end
        if not self:valid_extra_path(path) then return false end
    end
    for path, sha in pairs(local_data.extra_hashes or {}) do
        local meta = remote_meta[path]
        if not meta or meta.sha ~= sha then return false end
    end
    return true
end

function Core:remote_needs_extra_migration(manifest)
    return manifest ~= nil and manifest.format == 2
        and type(manifest.extra_files) == "table"
        and next(manifest.extra_files) ~= nil
end

function Core:remote_needs_format_migration(manifest)
    return manifest ~= nil and type(manifest.format) == "number"
        and manifest.format < 4
end

function Core:extra_meta_hashes(manifest)
    if manifest and type(manifest.extra_meta) == "table" then
        local hashes = {}
        for path, meta in pairs(manifest.extra_meta) do
            if type(meta) == "table" and type(meta.sha) == "string" then
                hashes[path] = meta.sha
            end
        end
        return hashes
    end
    return manifest and manifest.extra_hashes or {}
end

function Core:extra_meta_entries(manifest)
    if manifest and type(manifest.extra_meta) == "table" then
        return manifest.extra_meta
    end
    local entries = {}
    for path, encoded in pairs(manifest and manifest.extra_files or {}) do
        entries[path] = {
            sha = manifest.extra_hashes and manifest.extra_hashes[path],
            size = manifest.extra_sizes and manifest.extra_sizes[path],
            inline = encoded,
        }
    end
    return entries
end

function Core:state_extra_signature(entry)
    if entry and type(entry.last_extra) == "string" then
        return entry.last_extra
    end
    return self:compute_extra_signature({})
end

-- ---------------------------------------------------------------------------
-- Config / state
-- ---------------------------------------------------------------------------

function Core:parse_config_text(text)
    text = clean_text(text)
    local trimmed = self:trim(text)
    local cfg = self:default_config()
    if trimmed == "" then
        return nil, "配置为空。请复制 README 中的配置文本。"
    end
    if trimmed:sub(1, 1) == "{" then
        local ok, obj = pcall(self.json.decode, trimmed)
        if not ok or type(obj) ~= "table" then
            return nil, "JSON 配置解析失败"
        end
        for _, key in ipairs({ "owner", "repo", "branch", "device", "token" }) do
            if obj[key] ~= nil then cfg[key] = self:trim(obj[key]) end
        end
        if obj.backup_limit ~= nil then
            local n = tonumber(obj.backup_limit)
            if n and n >= 0 then cfg.backup_limit = math.floor(n) end
        end
    else
        local recognized = 0
        for line in (text .. "\n"):gmatch("(.-)\r?\n") do
            line = self:trim(line)
            if line ~= "" and line:sub(1, 1) ~= "#" then
                local key, value = line:match("^([^=]+)=(.*)$")
                if key then
                    key = self:trim(key):lower()
                    value = self:trim(value)
                    if key == "owner" or key == "repo" or key == "branch"
                        or key == "device" or key == "token" then
                        cfg[key] = value
                        recognized = recognized + 1
                    elseif key == "backup_limit" then
                        local n = tonumber(value)
                        if n and n >= 0 then cfg.backup_limit = math.floor(n) end
                        recognized = recognized + 1
                    end
                end
            end
        end
        if recognized == 0 then
            return nil, "没有识别到配置项（需要 owner=... / repo=... / token=...）"
        end
    end
    if cfg.branch == "" then cfg.branch = "main" end
    if cfg.device == "" then cfg.device = self:default_device() end
    return cfg
end

function Core:load_config()
    local cfg = self:default_config()
    local text
    local info = love.filesystem.getInfo(self.CONFIG_PATH)
    if info then
        text = love.filesystem.read(self.CONFIG_PATH)
    elseif love.filesystem.getInfo(self.CONFIG_TXT_PATH) then
        text = love.filesystem.read(self.CONFIG_TXT_PATH)
    end
    if text and text ~= "" then
        local parsed, err = self:parse_config_text(text)
        if parsed then
            cfg = parsed
        else
            self:log("WARN config parse failed: " .. tostring(err))
        end
    end
    self.config = cfg
    return cfg
end

function Core:config_valid()
    local c = self.config or {}
    if type(c.owner) ~= "string" or c.owner == "" then
        return false, "缺少 GitHub 用户名或组织名（owner）"
    end
    if type(c.repo) ~= "string" or c.repo == "" then
        return false, "缺少仓库名（repo）"
    end
    if c.owner:find("[/%s%?#]") or c.repo:find("[/%s%?#]") then
        return false, "owner 或 repo 含非法字符"
    end
    if type(c.branch) ~= "string" or c.branch == "" then
        return false, "缺少分支名（branch）"
    end
    if type(c.token) ~= "string" or c.token == "" then
        return false, "缺少 GitHub 令牌（token）"
    end
    if c.device ~= nil and (type(c.device) ~= "string" or c.device == "") then
        return false, "设备名（device）不能为空"
    end
    return true
end

function Core:save_config()
    self:ensure_dir(self.BASE)
    local ok, err = love.filesystem.write(self.CONFIG_PATH, self.json.encode(self.config))
    if not ok then
        self:log("WARN failed to save config: " .. tostring(err))
    end
    return ok, err
end

function Core:load_state()
    local state = { version = 1, slots = {} }
    local text = love.filesystem.read(self.STATE_PATH)
    if text and text ~= "" then
        local ok, parsed = pcall(self.json.decode, text)
        if ok and type(parsed) == "table" then
            state = parsed
            if type(state.slots) ~= "table" then state.slots = {} end
        else
            self:log("WARN state parse failed; starting with empty state")
        end
    end
    self.state = state
    return state
end

function Core:save_state()
    self:ensure_dir(self.BASE)
    local ok, err = love.filesystem.write(self.STATE_PATH, self.json.encode(self.state))
    if not ok then
        self:log("WARN failed to save state: " .. tostring(err))
    end
    return ok, err
end

function Core:current_slot()
    if G and G.SETTINGS and G.SETTINGS.profile ~= nil then
        return tostring(G.SETTINGS.profile)
    end
    return "1"
end

function Core:in_main_menu()
    if G and G.STAGE ~= nil and G.STAGES and G.STAGES.MAIN_MENU ~= nil then
        return G.STAGE == G.STAGES.MAIN_MENU
    end
    return true
end

function Core:require_config()
    local ok, msg = self:config_valid()
    if not ok then
        self:fail("配置不完整", msg, "请检查 save_sync/config.txt")
        return false
    end
    return true
end

function Core:require_ready()
    if self.locked then
        self:fail("需要重启游戏",
            "已下载云端存档，请点「退出」并重新打开游戏",
            "本次运行已禁止写入存档")
        return false
    end
    if not self:in_main_menu() then
        self:fail("请先返回主菜单",
            "同步和覆盖操作只允许在主菜单进行",
            "进行中的游戏可能还有尚未写入磁盘的进度")
        return false
    end
    return true
end

-- ---------------------------------------------------------------------------
-- Local save files / backups
-- ---------------------------------------------------------------------------

function Core:local_summary(slot)
    slot = tostring(slot or self:current_slot())
    local files = {}
    local total, latest = 0, 0
    for _, name in ipairs(self.FILES) do
        local info = love.filesystem.getInfo(slot .. "/" .. name)
        if info then
            local size = tonumber(info.size) or 0
            local modtime = tonumber(info.modtime) or 0
            files[#files + 1] = { name = name, size = size, modtime = modtime }
            total = total + size
            if modtime > latest then latest = modtime end
        end
    end
    local extra_count, extra_total, extra_latest = 0, 0, 0
    for _, path in ipairs(self:list_extra_files()) do
        local info = love.filesystem.getInfo(path)
        if info then
            local size = tonumber(info.size) or 0
            local modtime = tonumber(info.modtime) or 0
            extra_count = extra_count + 1
            extra_total = extra_total + size
            if modtime > extra_latest then extra_latest = modtime end
        end
    end
    local slot_count = #files
    return {
        slot = slot,
        files = files,
        slot_file_count = slot_count,
        extra_file_count = extra_count,
        file_count = slot_count + extra_count,
        slot_size_total = total,
        extra_size_total = extra_total,
        size_total = total + extra_total,
        saved_at = math.max(latest, extra_latest),
        has_files = slot_count > 0,
    }
end

function Core:read_local_slot(slot)
    slot = tostring(slot or self:current_slot())
    local summary = self:local_summary(slot)
    local files, hashes, sizes = {}, {}, {}
    for _, entry in ipairs(summary.files) do
        local data, err = love.filesystem.read(slot .. "/" .. entry.name)
        if not data then
            error("读取本机存档失败: " .. entry.name .. " (" .. tostring(err) .. ")")
        end
        files[entry.name] = data
        sizes[entry.name] = #data
        hashes[entry.name] = self:hash_hex(data)
    end
    local extra_files, extra_hashes, extra_sizes = {}, {}, {}
    local extra_count, extra_total, extra_latest = 0, 0, 0
    for _, path in ipairs(self:list_extra_files()) do
        local data, err = love.filesystem.read(path)
        if not data then
            error("读取扩展存档失败: " .. path .. " (" .. tostring(err) .. ")")
        end
        local info = love.filesystem.getInfo(path)
        local modtime = info and tonumber(info.modtime) or 0
        extra_files[path] = data
        extra_hashes[path] = self:hash_hex(data)
        extra_sizes[path] = #data
        extra_count = extra_count + 1
        extra_total = extra_total + #data
        if modtime > extra_latest then extra_latest = modtime end
    end
    summary.files = files
    summary.hashes = hashes
    summary.sizes = sizes
    summary.signature = self:compute_signature(hashes)
    summary.extra_files = extra_files
    summary.extra_hashes = extra_hashes
    summary.extra_sizes = extra_sizes
    summary.extra_signature = self:compute_extra_signature(extra_hashes)
    summary.extra_file_count = extra_count
    summary.extra_size_total = extra_total
    summary.file_count = (summary.slot_file_count or #self.FILES) + summary.extra_file_count
    summary.size_total = (summary.slot_size_total or 0) + extra_total
    summary.saved_at = math.max(summary.saved_at or 0, extra_latest)
    return summary
end

function Core:restore_backup(slot, backup_dir)
    -- Best-effort rollback for a failed apply.
    for _, name in ipairs(self.FILES) do
        local path = slot .. "/" .. name
        local data = love.filesystem.read(backup_dir .. "/" .. name)
        if data then
            love.filesystem.write(path, data)
        else
            love.filesystem.remove(path)
        end
    end
    local meta
    local raw = love.filesystem.read(backup_dir .. "/backup.json")
    if raw then
        local ok, parsed = pcall(self.json.decode, raw)
        if ok and type(parsed) == "table" then meta = parsed end
    end
    if meta and type(meta.extra_files) == "table" then
        self:remove_extra_tree()
        for path in pairs(meta.extra_files) do
            if self:valid_extra_path(path) then
                local data = love.filesystem.read(backup_dir .. "/" .. path)
                if data then
                    local parent = path:match("^(.*)/[^/]+$")
                    if parent then self:ensure_dir(parent) end
                    love.filesystem.write(path, data)
                end
            end
        end
    end
end

function Core:get_backup_limit()
    local n = tonumber(self.config and self.config.backup_limit)
    if not n then n = 10 end
    n = math.floor(n)
    if n < 0 then n = 10 end
    return n
end

function Core:list_backup_dirs(slot)
    slot = tostring(slot)
    local dir = self.BASE .. "/backups/" .. slot
    local ok, items = pcall(love.filesystem.getDirectoryItems, dir)
    if not ok or type(items) ~= "table" then return {} end
    local backups = {}
    for _, name in ipairs(items) do
        local is_backup = name:match("^%d+%-%d+$") or name:match("^%d+%-%d+%-%d+$")
        if is_backup then
            local path = dir .. "/" .. name
            local info = love.filesystem.getInfo(path)
            if info and info.type == "directory" then
                backups[#backups + 1] = { name = name, path = path }
            end
        end
    end
    local function sort_key(name)
        local stamp, suffix = name:match("^(%d+%-%d+)%-(%d+)$")
        if not stamp then
            stamp = name
            suffix = "0"
        end
        local digits = stamp:gsub("%D", "")
        return tonumber(digits) or 0, tonumber(suffix) or 0
    end
    table.sort(backups, function(a, b)
        local a1, a2 = sort_key(a.name)
        local b1, b2 = sort_key(b.name)
        if a1 == b1 then return a2 < b2 end
        return a1 < b1
    end)
    return backups
end

function Core:prune_backups(slot, keep_path)
    local limit = self:get_backup_limit()
    if limit <= 0 then return 0 end
    local backups = self:list_backup_dirs(slot)
    local removed = 0
    local allowed = limit
    if keep_path then
        local found = false
        for i, item in ipairs(backups) do
            if item.path == keep_path then
                table.remove(backups, i)
                found = true
                break
            end
        end
        if not found then return 0 end
        allowed = limit - 1
    end
    while #backups > allowed do
        local oldest = table.remove(backups, 1)
        self:remove_tree(oldest.path)
        pcall(love.filesystem.remove, oldest.path)
        self:log("pruned backup " .. oldest.path)
        removed = removed + 1
    end
    return removed
end

function Core:backup_slot(slot, reason)
    slot = tostring(slot)
    self:ensure_dir(self.BASE .. "/backups/" .. slot)
    local base = string.format("%s/backups/%s/%s", self.BASE, slot,
        os.date("%Y%m%d-%H%M%S"))
    local dir = base
    local suffix = 2
    while love.filesystem.getInfo(dir) do
        dir = base .. "-" .. tostring(suffix)
        suffix = suffix + 1
    end
    local ok, err = self:ensure_dir(dir)
    if not ok then error("创建备份目录失败: " .. tostring(err)) end
    local local_data = self:read_local_slot(slot)
    local meta = {
        slot = slot,
        reason = reason or "download",
        created_at = os.time(),
        local_signature = local_data.signature,
        extra_signature = local_data.extra_signature,
        files = {},
        extra_files = {},
    }
    for _, name in ipairs(self.FILES) do
        local data = local_data.files[name]
        if data then
            local wrote, werr = love.filesystem.write(dir .. "/" .. name, data)
            if not wrote then
                error("备份写入失败: " .. name .. " (" .. tostring(werr) .. ")")
            end
            meta.files[name] = {
                sha = local_data.hashes[name],
                size = #data,
            }
        end
    end
    for path, data in pairs(local_data.extra_files or {}) do
        local parent = path:match("^(.*)/[^/]+$")
        if parent then
            local ok_dir, dir_err = self:ensure_dir(dir .. "/" .. parent)
            if not ok_dir then
                error("备份目录创建失败: " .. tostring(dir_err))
            end
        end
        local wrote, werr = love.filesystem.write(dir .. "/" .. path, data)
        if not wrote then
            error("备份写入失败: " .. path .. " (" .. tostring(werr) .. ")")
        end
        meta.extra_files[path] = {
            sha = local_data.extra_hashes[path],
            size = #data,
        }
    end
    love.filesystem.write(dir .. "/backup.json", self.json.encode(meta))
    self:log("backup slot " .. slot .. " -> " .. dir)
    local prune_ok, prune_err = pcall(self.prune_backups, self, slot, dir)
    if not prune_ok then
        self:log("WARN prune backups failed: " .. tostring(prune_err))
    end
    return dir
end

-- ---------------------------------------------------------------------------
-- Remote format / GitHub API
-- ---------------------------------------------------------------------------

function Core:url_encode(s)
    return (tostring(s):gsub("([^%w%-%._~])", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end

function Core:api_repo()
    local c = self.config
    return "/repos/" .. self:url_encode(c.owner) .. "/" .. self:url_encode(c.repo)
end

function Core:content_api_get(slot, ref)
    return self:api_repo() .. "/contents/saves/slot" .. self:url_encode(slot)
        .. ".json?ref=" .. self:url_encode(ref or self.config.branch)
end

function Core:content_api_put(slot)
    return self:api_repo() .. "/contents/saves/slot" .. self:url_encode(slot) .. ".json"
end

function Core:url_path(path)
    local parts = {}
    for part in tostring(path):gmatch("[^/]+") do
        parts[#parts + 1] = self:url_encode(part)
    end
    return table.concat(parts, "/")
end

function Core:repo_file_api_path(remote_path, with_ref, ref)
    local path = self:api_repo() .. "/contents/" .. self:url_path(remote_path)
    if with_ref then
        path = path .. "?ref=" .. self:url_encode(ref or self.config.branch)
    end
    return path
end

function Core:slot_file_remote_path(slot, name)
    return "saves/slots/" .. tostring(slot) .. "/" .. tostring(name)
end

function Core:slot_file_api_path(slot, name, with_ref, ref)
    return self:repo_file_api_path(self:slot_file_remote_path(slot, name), with_ref, ref)
end

function Core:extra_api_path(extra_key, with_ref, ref)
    return self:repo_file_api_path("saves/" .. tostring(extra_key), with_ref, ref)
end

function Core:github_error(status, data, raw)
    local message
    if type(data) == "table" and data.message then
        message = tostring(data.message)
    elseif raw and raw ~= "" and #raw < 500 then
        message = tostring(raw)
    end
    if status == 0 then
        return message or "网络请求失败"
    elseif status == 401 then
        return "GitHub 令牌无效或已过期（401）" .. (message and (": " .. message) or "")
    elseif status == 403 then
        return "GitHub 拒绝请求（403）：令牌权限不足或触发限流"
            .. (message and (": " .. message) or "")
    elseif status == 404 then
        return "仓库、分支或文件不存在，或令牌无权访问私有仓库（404）"
            .. (message and (": " .. message) or "")
    elseif status == 409 or status == 422 then
        return "云端文件已被其他设备修改（" .. tostring(status) .. "），请重新同步"
    elseif status == 429 then
        return "GitHub 请求过于频繁（429），请稍后再试"
    end
    return "GitHub 请求失败（" .. tostring(status) .. "）"
        .. (message and (": " .. message) or "")
end

function Core:_ios_http_yield(method, url, headers, body)
    local response = coroutine.yield({
        __bss_http = true,
        method = method,
        url = url,
        headers = headers or {},
        data = body or "",
        timeout = 180,
    })
    if type(response) ~= "table" then
        return 0, "异步 HTTP 响应无效", {}
    end
    return tonumber(response.status) or 0, tostring(response.body or ""),
        response.headers or {}
end

function Core:http(method, url, headers, body)
    local osname = self:os_name()
    if osname == "iOS" then
        if self.busy and self.action_co and coroutine.running() == self.action_co then
            return self:_ios_http_yield(method, url, headers, body)
        end
        local bridge, bridge_err = self:get_ios_https()
        if not bridge or type(bridge.request) ~= "function" then
            return 0, "iOS 网络桥接模块未加载: " .. tostring(bridge_err or "未知错误"), {}
        end
        local ok, status, response, response_headers = pcall(bridge.request, url, {
            method = method,
            headers = headers or {},
            data = body or "",
            timeout = 60,
        })
        if not ok then
            return 0, "iOS 网络桥接错误: " .. tostring(status), {}
        end
        status = tonumber(status) or 0
        return status, tostring(response or ""), response_headers or {}
    end
    if osname == "Windows" and self.busy and self.action_co
        and coroutine.running() == self.action_co then
        local response = coroutine.yield({
            __bss_pc_http = true,
            method = method,
            url = url,
            headers = headers or {},
            data = body or "",
        })
        if type(response) ~= "table" then
            return 0, "PC 异步 HTTP 响应无效", {}
        end
        return tonumber(response.status) or 0, tostring(response.body or ""),
            response.headers or {}
    end

    local ok, https = pcall(require, "SMODS.https")
    local smods_err = https
    if not ok or type(https) ~= "table" or type(https.request) ~= "function" then
        -- Steamodded normally supplies SMODS.https on Windows. If that wrapper
        -- is missing (older/partial installations), Balatro's built-in https
        -- module is still available on Windows and has the same request API.
        local native_ok, native = pcall(require, "https")
        if native_ok and type(native) == "table"
            and type(native.request) == "function" then
            https = native
        else
            return 0, "无法加载 SMODS.https 或内置 https: "
                .. tostring(smods_err) .. " / " .. tostring(native), {}
        end
    end
    local ok2, status, response, response_headers = pcall(https.request, url, {
        method = method,
        headers = headers or {},
        data = body or "",
    })
    if not ok2 then
        return 0, "网络请求错误: " .. tostring(status), {}
    end
    status = tonumber(status) or 0
    return status, tostring(response or ""), response_headers or {}
end

function Core:github_request(method, api_path, body_table)
    local headers = {
        ["Authorization"] = "Bearer " .. tostring(self.config.token),
        ["Accept"] = "application/vnd.github+json",
        ["X-GitHub-Api-Version"] = "2022-11-28",
        ["User-Agent"] = "BalatroSaveSync/" .. tostring(self.version),
    }
    local body
    if body_table ~= nil then
        body = self.json.encode(body_table)
        headers["Content-Type"] = "application/json"
    end
    local status, raw = self:http(method, self.API .. api_path, headers, body)
    local data
    if raw and raw ~= "" then
        local ok, parsed = pcall(self.json.decode, raw)
        if ok then data = parsed end
    end
    return status, data, raw
end

function Core:github_branch_head()
    local status, data, raw = self:github_request("GET",
        self:api_repo() .. "/branches/" .. self:url_encode(self.config.branch))
    if status ~= 200 then
        return nil, self:github_error(status, data, raw)
    end
    local head = type(data) == "table" and data.commit and data.commit.sha
    if type(head) ~= "string" then
        return nil, "云端分支没有可用的最新提交"
    end
    return head
end

function Core:github_graphql(query, variables)
    local headers = {
        ["Authorization"] = "Bearer " .. tostring(self.config.token),
        ["Accept"] = "application/vnd.github+json",
        ["Content-Type"] = "application/json",
        ["User-Agent"] = "BalatroSaveSync/" .. tostring(self.version),
    }
    local body = self.json.encode({
        query = query,
        variables = variables or {},
    })
    local status, raw = self:http("POST", "https://api.github.com/graphql", headers, body)
    local parsed
    if raw and raw ~= "" then
        local ok, value = pcall(self.json.decode, raw)
        if ok then parsed = value end
    end
    if status ~= 200 then
        return nil, self:github_error(status, parsed, raw)
    end
    if type(parsed) ~= "table" then
        return nil, "GitHub GraphQL 响应解析失败"
    end
    if type(parsed.errors) == "table" and #parsed.errors > 0 then
        local messages = {}
        for _, item in ipairs(parsed.errors) do
            if type(item) == "table" and item.message then
                messages[#messages + 1] = tostring(item.message)
            end
        end
        local message = table.concat(messages, "; ")
        if message:find("expectedHeadOid", 1, true) then
            message = "云端在同步期间被其他设备更新，请重试"
        end
        return nil, message ~= "" and message or "GitHub GraphQL 返回错误"
    end
    if type(parsed.data) ~= "table" then
        return nil, "GitHub GraphQL 没有返回数据"
    end
    return parsed.data
end

function Core:github_commit_files(head, additions, deletions, message)
    local input = {
        branch = {
            repositoryNameWithOwner = tostring(self.config.owner) .. "/" .. tostring(self.config.repo),
            branchName = self.config.branch,
        },
        expectedHeadOid = head,
        message = { headline = message,
            body = "BalatroSaveSync " .. tostring(self.version) },
        fileChanges = {
            additions = additions or {},
            deletions = deletions or {},
        },
    }
    local query = [[
mutation($input: CreateCommitOnBranchInput!) {
  createCommitOnBranch(input: $input) {
    commit { oid }
  }
}]]
    local data, err = self:github_graphql(query, { input = input })
    if not data then return nil, err end
    local commit = data.createCommitOnBranch and data.createCommitOnBranch.commit
    local oid = commit and commit.oid
    if type(oid) ~= "string" then
        return nil, "GitHub 没有返回提交 ID"
    end
    return oid
end

function Core:header_value(headers, name)
    local target = tostring(name):lower()
    for key, value in pairs(headers or {}) do
        if tostring(key):lower() == target then
            return tostring(value)
        end
    end
    return nil
end

function Core:etag_sha(headers)
    local etag = self:header_value(headers, "etag")
    if not etag then return nil end
    etag = etag:gsub("^W/", ""):gsub('^"', ""):gsub('"$', "")
    if etag == "" then return nil end
    return etag
end

function Core:raw_request_headers(accept)
    return {
        ["Authorization"] = "Bearer " .. tostring(self.config.token),
        ["Accept"] = accept or "application/vnd.github+json",
        ["X-GitHub-Api-Version"] = "2022-11-28",
        ["User-Agent"] = "BalatroSaveSync/" .. tostring(self.version),
    }
end

function Core:raw_request_spec(api_path, accept)
    return {
        method = "GET",
        url = self.API .. api_path,
        headers = self:raw_request_headers(accept),
        data = "",
    }
end

function Core:github_raw_request(method, api_path, accept, body_table)
    local headers = self:raw_request_headers(accept)
    local body
    if body_table ~= nil then
        body = self.json.encode(body_table)
        headers["Content-Type"] = "application/json"
    end
    local status, raw, response_headers = self:http(method, self.API .. api_path, headers, body)
    return tonumber(status) or 0, tostring(raw or ""), response_headers or {}
end

--- Fetch several URLs at once on Windows so network latency overlaps. On
--- iOS and on the blocking fallback the requests run sequentially through
--- http(); only the Windows async transport gets a real parallel batch.
function Core:parallel_requests(specs)
    local results = {}
    local can_batch = self:os_name() == "Windows" and self.busy and self.action_co
        and coroutine.running() == self.action_co
    if not can_batch then
        for i, spec in ipairs(specs) do
            local status, body, headers = self:http(spec.method, spec.url,
                spec.headers, spec.data)
            results[i] = { status = status, body = body, headers = headers }
        end
        return results
    end
    local response = coroutine.yield({
        __bss_pc_batch = true,
        requests = specs,
    })
    if type(response) == "table" and type(response.results) == "table" then
        return response.results
    end
    for i = 1, #specs do
        results[i] = { status = 0, body = "PC 批量 HTTP 响应无效", headers = {} }
    end
    return results
end

function Core:head_extra_git_sha(extra_key)
    local status, _, headers = self:github_raw_request("HEAD",
        self:extra_api_path(extra_key, true), "application/vnd.github+json")
    if status == 200 then
        return self:etag_sha(headers), 200
    end
    return nil, status
end

function Core:upload_extra_file(extra_key, data, known_sha)
    local message = string.format("save sync: comfort %s (%s, %s)",
        tostring(extra_key), tostring(self.config.device), os.date("%Y-%m-%d %H:%M:%S"))
    local function attempt(sha)
        local body = {
            message = message,
            content = self:encode_base64(data),
            branch = self.config.branch,
        }
        if sha and sha ~= "" then body.sha = sha end
        local status, raw, headers = self:github_raw_request("PUT",
            self:extra_api_path(extra_key, false), "application/vnd.github+json", body)
        return status, raw, self:etag_sha(headers)
    end

    local status, raw, new_sha = attempt(known_sha)
    if status ~= 200 and status ~= 201 and (status == 409 or status == 422) then
        local current, head_status = self:head_extra_git_sha(extra_key)
        if head_status == 200 or head_status == 404 then
            if current ~= known_sha then
                status, raw, new_sha = attempt(current)
            end
        end
    end
    if status ~= 200 and status ~= 201 then
        local data
        if raw ~= "" and #raw < 10000 then
            local ok, parsed = pcall(self.json.decode, raw)
            if ok then data = parsed end
        end
        return nil, self:github_error(status, data, raw)
    end
    if not new_sha or new_sha == "" then
        local sha = self:head_extra_git_sha(extra_key)
        new_sha = sha or ""
    end
    self:log("extra file PUT " .. tostring(extra_key) .. " status " .. tostring(status))
    return new_sha
end

function Core:upload_extra_files(local_data, remote_manifest)
    local desired = {}
    local remote_meta = {}
    local skipped = 0
    local local_extras = local_data.extra_files or {}
    local local_hashes = local_data.extra_hashes or {}

    if remote_manifest then
        if remote_manifest.format == 3 then
            if type(remote_manifest.extra_meta) ~= "table" then
                return nil, "云端扩展元数据无效"
            end
            for path, meta in pairs(remote_manifest.extra_meta) do
                if not self:valid_extra_path(path) then
                    return nil, "云端扩展存档包含不允许的路径: " .. tostring(path)
                end
                if type(meta) ~= "table" or type(meta.sha) ~= "string" then
                    return nil, "云端扩展文件元数据无效: " .. tostring(path)
                end
                remote_meta[path] = {
                    sha = meta.sha,
                    size = tonumber(meta.size),
                    git_sha = type(meta.git_sha) == "string" and meta.git_sha or "",
                }
            end
            for path, data in pairs(local_extras) do
                local sha = local_hashes[path]
                local rm = remote_meta[path]
                if rm and rm.sha == sha then
                    skipped = skipped + 1
                else
                    desired[path] = data
                end
            end
        elseif remote_manifest.format == 2 then
            local inline = remote_manifest.extra_files or {}
            local inline_hashes = remote_manifest.extra_hashes or {}
            local inline_sizes = remote_manifest.extra_sizes or {}
            if type(inline) ~= "table" then
                return nil, "云端扩展存档数据无效"
            end
            for path, encoded in pairs(inline) do
                if not self:valid_extra_path(path) then
                    return nil, "云端扩展存档包含不允许的路径: " .. tostring(path)
                end
                if type(encoded) ~= "string" then
                    return nil, "云端扩展文件数据无效: " .. tostring(path)
                end
                if local_extras[path] ~= nil then
                    desired[path] = local_extras[path]
                else
                    local data = self:decode_base64(encoded)
                    local expected_hash = inline_hashes[path]
                    if expected_hash and self:hash_hex(data) ~= expected_hash then
                        return nil, "云端扩展文件校验失败: " .. path
                    end
                    local expected_size = inline_sizes[path]
                    if expected_size ~= nil and tonumber(expected_size) ~= #data then
                        return nil, "云端扩展文件大小不符: " .. path
                    end
                    desired[path] = data
                end
            end
            for path, data in pairs(local_extras) do
                if inline[path] == nil then
                    desired[path] = data
                end
            end
        elseif remote_manifest.format == 1 then
            for path, data in pairs(local_extras) do
                desired[path] = data
            end
        else
            return nil, "不支持的云端快照格式"
        end
    else
        for path, data in pairs(local_extras) do
            desired[path] = data
        end
    end

    local uploaded = 0
    for path, data in pairs(desired) do
        local known_sha
        local rm = remote_meta[path]
        if rm and rm.git_sha ~= "" then known_sha = rm.git_sha end
        local new_sha, err = self:upload_extra_file(path, data, known_sha)
        if not new_sha then
            return nil, err or ("上传扩展文件失败: " .. tostring(path))
        end
        remote_meta[path] = {
            sha = self:hash_hex(data),
            size = #data,
            git_sha = new_sha,
        }
        uploaded = uploaded + 1
    end
    return remote_meta, uploaded, skipped
end

--- Prepare comfort files for one batched commit. Returns the complete remote
--- metadata (union of remote and local files), the files that must be added
--- to the commit, and upload/skip counts. It does not perform network writes.
function Core:prepare_extra_uploads(local_data, remote_manifest)
    local additions = {}
    local remote_meta = {}
    local skipped = 0
    local local_extras = local_data.extra_files or {}
    local local_hashes = local_data.extra_hashes or {}
    local format = remote_manifest and remote_manifest.format or nil

    if remote_manifest then
        if format == 4 or format == 3 then
            if type(remote_manifest.extra_meta) ~= "table" then
                return nil, "云端扩展元数据无效"
            end
            for path, meta in pairs(remote_manifest.extra_meta) do
                if not self:valid_extra_path(path) then
                    return nil, "云端扩展存档包含不允许的路径: " .. tostring(path)
                end
                if type(meta) ~= "table" or type(meta.sha) ~= "string" then
                    return nil, "云端扩展文件元数据无效: " .. tostring(path)
                end
                remote_meta[path] = {
                    sha = meta.sha,
                    size = tonumber(meta.size),
                }
            end
            for path, data in pairs(local_extras) do
                if remote_meta[path] and remote_meta[path].sha == local_hashes[path] then
                    skipped = skipped + 1
                else
                    additions[path] = data
                end
            end
        elseif format == 2 then
            local inline = remote_manifest.extra_files or {}
            local inline_hashes = remote_manifest.extra_hashes or {}
            local inline_sizes = remote_manifest.extra_sizes or {}
            if type(inline) ~= "table" then
                return nil, "云端扩展存档数据无效"
            end
            for path, encoded in pairs(inline) do
                if not self:valid_extra_path(path) then
                    return nil, "云端扩展存档包含不允许的路径: " .. tostring(path)
                end
                if type(encoded) ~= "string" then
                    return nil, "云端扩展文件数据无效: " .. tostring(path)
                end
                if local_extras[path] ~= nil then
                    additions[path] = local_extras[path]
                else
                    local data = self:decode_base64(encoded)
                    local expected = inline_hashes[path]
                    if expected and self:hash_hex(data) ~= expected then
                        return nil, "云端扩展文件校验失败: " .. path
                    end
                    local expected_size = inline_sizes[path]
                    if expected_size ~= nil and tonumber(expected_size) ~= #data then
                        return nil, "云端扩展文件大小不符: " .. path
                    end
                    additions[path] = data
                end
            end
            for path, data in pairs(local_extras) do
                if inline[path] == nil then additions[path] = data end
            end
        elseif format == 1 then
            for path, data in pairs(local_extras) do additions[path] = data end
        else
            return nil, "不支持的云端快照格式"
        end
    else
        for path, data in pairs(local_extras) do additions[path] = data end
    end

    for path, data in pairs(additions) do
        remote_meta[path] = {
            sha = self:hash_hex(data),
            size = #data,
        }
    end
    local uploaded = 0
    for _ in pairs(additions) do uploaded = uploaded + 1 end
    return remote_meta, additions, uploaded, skipped
end

function Core:fetch_remote_extra_file(extra_key, meta, ref)
    local status, raw, _ = self:github_raw_request("GET",
        self:extra_api_path(extra_key, true, ref), "application/vnd.github.raw+json")
    if status ~= 200 then
        local data
        if raw ~= "" and #raw < 10000 then
            local ok, parsed = pcall(self.json.decode, raw)
            if ok then data = parsed end
        end
        return nil, self:github_error(status, data, raw)
    end
    local actual = self:hash_hex(raw)
    if type(meta) ~= "table" or actual ~= meta.sha then
        return nil, "云端扩展文件校验失败: " .. tostring(extra_key)
    end
    if meta.size ~= nil and tonumber(meta.size) ~= #raw then
        return nil, "云端扩展文件大小不符: " .. tostring(extra_key)
    end
    return raw
end

function Core:fetch_remote_slot_file(slot, name, expected_hash, expected_size, ref)
    local status, raw = self:github_raw_request("GET",
        self:slot_file_api_path(slot, name, true, ref), "application/vnd.github.raw+json")
    if status ~= 200 then
        local data
        if raw ~= "" and #raw < 10000 then
            local ok, parsed = pcall(self.json.decode, raw)
            if ok then data = parsed end
        end
        return nil, self:github_error(status, data, raw)
    end
    local actual = self:hash_hex(raw)
    if type(expected_hash) ~= "string" or actual ~= expected_hash then
        return nil, "云端槽位文件校验失败: " .. tostring(name)
    end
    if expected_size ~= nil and tonumber(expected_size) ~= #raw then
        return nil, "云端槽位文件大小不符: " .. tostring(name)
    end
    return raw
end

function Core:download_remote_extras(manifest, inline_extras, local_data, ref)
    local writes = {}
    local remote_meta = self:extra_meta_entries(manifest)
    local local_hashes = local_data.extra_hashes or {}
    local fetched, skipped = 0, 0
    if manifest.format >= 3 then
        for path, meta in pairs(remote_meta) do
            if local_hashes[path] == meta.sha then
                skipped = skipped + 1
            else
        local data, err = self:fetch_remote_extra_file(path, meta, ref)
                if not data then
                    return nil, err
                end
                writes[path] = data
                fetched = fetched + 1
            end
        end
    else
        for path, data in pairs(inline_extras or {}) do
            local sha = self:hash_hex(data)
            if local_hashes[path] == sha then
                skipped = skipped + 1
            else
                writes[path] = data
                fetched = fetched + 1
            end
        end
    end
    return writes, fetched, skipped
end

function Core:remote_info(manifest, git_sha)
    local count, total = 0, 0
    for _, size in pairs(manifest.sizes or {}) do
        count = count + 1
        total = total + (tonumber(size) or 0)
    end
    local extra_count, extra_total = 0, 0
    for _, meta in pairs(self:extra_meta_entries(manifest)) do
        extra_count = extra_count + 1
        extra_total = extra_total + (tonumber(meta.size) or 0)
    end
    return {
        signature = manifest.signature,
        extra_signature = self:remote_extra_signature(manifest),
        saved_at = tonumber(manifest.saved_at) or 0,
        uploaded_at = tonumber(manifest.uploaded_at) or 0,
        device = tostring(manifest.device or "?"),
        git_sha = git_sha or "",
        slot_file_count = count,
        extra_file_count = extra_count,
        file_count = count + extra_count,
        slot_size_total = total,
        extra_size_total = extra_total,
        size_total = total + extra_total,
    }
end

function Core:fetch_remote(slot, ref)
    -- Use the raw media type: the regular Contents API response embeds the
    -- file as base64 with newline escapes, which can take tens of seconds to
    -- parse on iOS for a ~1 MB save snapshot. The raw body is the manifest
    -- itself (~800 KB) and parses linearly.
    local status, raw, response_headers = self:github_raw_request("GET",
        self:content_api_get(slot, ref), "application/vnd.github.raw+json")
    if status == 404 then
        return nil, nil, nil
    end
    if status ~= 200 then
        local data
        if raw ~= "" and #raw < 10000 then
            local ok, parsed = pcall(self.json.decode, raw)
            if ok then data = parsed end
        end
        return nil, nil, self:github_error(status, data, raw)
    end
    local ok, manifest = pcall(self.json.decode, raw)
    if not ok or type(manifest) ~= "table" then
        return nil, nil, "云端存档 JSON 解析失败"
    end
    if (manifest.format ~= 1 and manifest.format ~= 2
            and manifest.format ~= 3 and manifest.format ~= 4)
        or manifest.app ~= "BalatroSaveSync" then
        return nil, nil, "云端存档不是 BalatroSaveSync 格式"
    end
    if tostring(manifest.slot) ~= tostring(slot) then
        return nil, nil, "云端存档槽位与当前档位不一致"
    end
    if type(manifest.signature) ~= "string"
        or type(manifest.hashes) ~= "table" then
        return nil, nil, "云端存档缺少必要字段"
    end
    if manifest.format ~= 4 and type(manifest.files) ~= "table" then
        return nil, nil, "云端存档缺少必要字段"
    end
    if (manifest.format == 3 or manifest.format == 4)
        and (type(manifest.extra_meta) ~= "table"
            or type(manifest.extra_signature) ~= "string") then
        return nil, nil, "云端扩展存档缺少必要字段"
    end
    local git_sha = self:etag_sha(response_headers)
    if not git_sha then
        local hstatus, _, hheaders = self:github_raw_request("HEAD",
            self:content_api_get(slot, ref), "application/vnd.github+json")
        if hstatus == 200 then git_sha = self:etag_sha(hheaders) end
    end
    if not git_sha then
        local tstatus, tdata = self:github_request("GET",
            self:api_repo() .. "/git/trees/" .. self:url_encode(self.config.branch)
            .. "?recursive=1")
        if tstatus == 200 and type(tdata) == "table" and type(tdata.tree) == "table" then
            local wanted = "saves/slot" .. tostring(slot) .. ".json"
            for _, entry in ipairs(tdata.tree) do
                if entry.path == wanted and type(entry.sha) == "string" then
                    git_sha = entry.sha
                    break
                end
            end
        end
    end
    return manifest, git_sha
end

function Core:validate_remote_metadata(manifest)
    local hashes = {}
    for name, hash in pairs(manifest.hashes or {}) do
        if not self.ALLOWED[name] then
            error("云端存档包含不允许的文件: " .. tostring(name))
        end
        if type(hash) ~= "string" then
            error("云端文件哈希无效: " .. tostring(name))
        end
        local size = manifest.sizes and manifest.sizes[name]
        if size ~= nil and tonumber(size) == nil then
            error("云端文件大小无效: " .. tostring(name))
        end
        hashes[name] = hash
    end
    if not hashes["profile.jkr"] then
        error("云端存档缺少 profile.jkr")
    end
    if self:compute_signature(hashes) ~= manifest.signature then
        error("云端存档签名不一致")
    end
    if type(manifest.extra_meta) ~= "table" then
        error("云端扩展存档元数据无效")
    end
    local extra_hashes = {}
    for path, meta in pairs(manifest.extra_meta) do
        if not self:valid_extra_path(path) then
            error("云端扩展存档包含不允许的路径: " .. tostring(path))
        end
        if type(meta) ~= "table" or type(meta.sha) ~= "string" then
            error("云端扩展文件元数据无效: " .. tostring(path))
        end
        if meta.size ~= nil and tonumber(meta.size) == nil then
            error("云端扩展文件大小无效: " .. tostring(path))
        end
        extra_hashes[path] = meta.sha
    end
    if manifest.extra_signature ~= self:compute_extra_signature(extra_hashes) then
        error("云端扩展存档签名不一致")
    end
    return true
end

function Core:decode_remote_files(manifest)
    if manifest.format == 4 then
        error("云端快照使用独立槽位文件，需单独读取")
    end
    local files, hashes = {}, {}
    for name, encoded in pairs(manifest.files) do
        if not self.ALLOWED[name] then
            error("云端存档包含不允许的文件: " .. tostring(name))
        end
        if type(encoded) ~= "string" then
            error("云端文件数据无效: " .. tostring(name))
        end
        local data = self:decode_base64(encoded)
        local expected = manifest.hashes[name]
        local actual = self:hash_hex(data)
        if expected ~= actual then
            error("云端文件校验失败: " .. name)
        end
        local expected_size = manifest.sizes and manifest.sizes[name]
        if expected_size ~= nil and tonumber(expected_size) ~= #data then
            error("云端文件大小不符: " .. name)
        end
        files[name] = data
        hashes[name] = actual
    end
    if not files["profile.jkr"] then
        error("云端存档缺少 profile.jkr")
    end
    if self:compute_signature(hashes) ~= manifest.signature then
        error("云端存档签名不一致")
    end
    if manifest.format == 3 then
        if type(manifest.extra_meta) ~= "table" then
            error("云端扩展存档元数据无效")
        end
        local extra_hashes = {}
        for path, meta in pairs(manifest.extra_meta) do
            if not self:valid_extra_path(path) then
                error("云端扩展存档包含不允许的路径: " .. tostring(path))
            end
            if type(meta) ~= "table" or type(meta.sha) ~= "string" then
                error("云端扩展文件元数据无效: " .. tostring(path))
            end
            if meta.size ~= nil and tonumber(meta.size) == nil then
                error("云端扩展文件大小无效: " .. tostring(path))
            end
            extra_hashes[path] = meta.sha
        end
        local actual_extra_signature = self:compute_extra_signature(extra_hashes)
        if manifest.extra_signature ~= actual_extra_signature then
            error("云端扩展存档签名不一致")
        end
        return files, {}
    end
    local extra_files, extra_hashes = {}, {}
    local extra_encoded = manifest.extra_files or {}
    if type(extra_encoded) ~= "table" then
        error("云端扩展存档数据无效")
    end
    for path, encoded in pairs(extra_encoded) do
        if not self:valid_extra_path(path) then
            error("云端扩展存档包含不允许的路径: " .. tostring(path))
        end
        if type(encoded) ~= "string" then
            error("云端扩展文件数据无效: " .. tostring(path))
        end
        local data = self:decode_base64(encoded)
        local expected = manifest.extra_hashes and manifest.extra_hashes[path]
        local actual = self:hash_hex(data)
        if expected ~= actual then
            error("云端扩展文件校验失败: " .. path)
        end
        local expected_size = manifest.extra_sizes and manifest.extra_sizes[path]
        if expected_size ~= nil and tonumber(expected_size) ~= #data then
            error("云端扩展文件大小不符: " .. path)
        end
        extra_files[path] = data
        extra_hashes[path] = actual
    end
    local actual_extra_signature = self:compute_extra_signature(extra_hashes)
    if manifest.extra_signature ~= nil then
        if type(manifest.extra_signature) ~= "string"
            or manifest.extra_signature ~= actual_extra_signature then
            error("云端扩展存档签名不一致")
        end
    elseif next(extra_hashes) ~= nil then
        error("云端扩展存档缺少签名")
    end
    return files, extra_files
end

function Core:build_remote_manifest(local_data, extra_meta)
    local files, hashes, sizes = {}, {}, {}
    for _, name in ipairs(self.FILES) do
        local data = local_data.files[name]
        if data then
            files[name] = self:encode_base64(data)
            hashes[name] = local_data.hashes[name]
            sizes[name] = #data
        end
    end
    local extra_hashes = {}
    extra_meta = extra_meta or {}
    for path, meta in pairs(extra_meta) do
        extra_hashes[path] = meta.sha
    end
    return {
        format = 3,
        app = "BalatroSaveSync",
        slot = tostring(local_data.slot),
        signature = local_data.signature,
        saved_at = local_data.saved_at,
        uploaded_at = os.time(),
        device = self.config.device,
        mod_version = self.version,
        files = files,
        hashes = hashes,
        sizes = sizes,
        extra_meta = extra_meta,
        extra_signature = self:compute_extra_signature(extra_hashes),
    }
end

function Core:build_remote_metadata(local_data, extra_meta)
    local hashes, sizes = {}, {}
    for _, name in ipairs(self.FILES) do
        if local_data.files[name] then
            hashes[name] = local_data.hashes[name]
            sizes[name] = local_data.sizes[name] or #local_data.files[name]
        end
    end
    local clean_meta, extra_hashes = {}, {}
    for path, meta in pairs(extra_meta or {}) do
        clean_meta[path] = {
            sha = meta.sha,
            size = tonumber(meta.size),
        }
        extra_hashes[path] = meta.sha
    end
    return {
        format = 4,
        app = "BalatroSaveSync",
        slot = tostring(local_data.slot),
        signature = local_data.signature,
        saved_at = local_data.saved_at,
        uploaded_at = os.time(),
        device = self.config.device,
        mod_version = self.version,
        hashes = hashes,
        sizes = sizes,
        extra_meta = clean_meta,
        extra_signature = self:compute_extra_signature(extra_hashes),
    }
end

function Core:prepare_slot_uploads(slot, local_data, remote_manifest)
    local additions, deletions = {}, {}
    local skipped = 0
    local format = remote_manifest and remote_manifest.format or nil
    if format == 4 and type(remote_manifest.hashes) == "table" then
        for _, name in ipairs(self.FILES) do
            if local_data.files[name] then
                if remote_manifest.hashes[name] ~= local_data.hashes[name] then
                    additions[name] = local_data.files[name]
                else
                    skipped = skipped + 1
                end
            end
        end
        for name in pairs(remote_manifest.hashes) do
            if self.ALLOWED[name] and not local_data.files[name] then
                deletions[name] = true
            end
        end
    else
        -- Format 1-3 stored slot files inside slotN.json. A format 4 upload
        -- has to seed saves/slots/<slot>/ before the small metadata can point
        -- at them. This also covers a brand new remote repository.
        for _, name in ipairs(self.FILES) do
            if local_data.files[name] then
                additions[name] = local_data.files[name]
            end
        end
    end
    return additions, deletions, skipped
end

function Core:record_sync(slot, signature, extra_signature, action, remote)
    self.state.slots[slot] = {
        last_hash = signature,
        last_extra = extra_signature,
        last_action = action,
        last_sync_at = os.time(),
        remote_key = self:remote_key(),
        remote = remote,
    }
    self:save_state()
end

function Core:remote_key()
    return tostring(self.config.owner) .. "/" .. tostring(self.config.repo)
        .. "@" .. tostring(self.config.branch)
end

-- ---------------------------------------------------------------------------
-- Status / display
-- ---------------------------------------------------------------------------

function Core:set_status(kind, title, detail, hint)
    if not self.display then self.display = {} end
    self.display.kind = kind
    self.display.title = title
    self.display.detail = detail or ""
    self.display.hint = hint or ""
end

function Core:success(title, detail, hint)
    self:set_status("ok", title, detail, hint)
    self:log("OK " .. tostring(title) .. " | " .. tostring(detail))
end

function Core:info(title, detail, hint)
    self:set_status("info", title, detail, hint)
    self:log("INFO " .. tostring(title) .. " | " .. tostring(detail))
end

function Core:warn(title, detail, hint)
    self:set_status("warn", title, detail, hint)
    self:log("WARN " .. tostring(title) .. " | " .. tostring(detail))
end

function Core:fail(title, detail, hint)
    self:set_status("error", title, detail, hint)
    self:log("FAIL " .. tostring(title) .. " | " .. tostring(detail))
end

function Core:refresh_display()
    local slot = self:current_slot()
    local summary = self:local_summary(slot)
    local st = self.state and self.state.slots and self.state.slots[slot] or nil
    if st and st.remote_key ~= self:remote_key() then
        st = nil
    end
    local remote = nil
    if self.pending and tostring(self.pending.slot) == slot then
        remote = self.pending.remote_info
    elseif st and st.remote then
        remote = st.remote
    end
    self.display = self.display or {}
    self.display.slot = slot
    self.display.local_info = summary
    self.display.remote = remote
    self.display.locked = self.locked == true
    self.display.pending = self.pending ~= nil and tostring(self.pending.slot) == slot
    self.display.busy = self.busy == true
    self.display.state = st
    self.display.config = {
        owner = self.config.owner,
        repo = self.config.repo,
        branch = self.config.branch,
        device = self.config.device,
        token_set = self.config.token ~= nil and self.config.token ~= "",
    }
    self.display.repo = ""
    if self.config.owner ~= "" or self.config.repo ~= "" then
        self.display.repo = (self.config.owner ~= "" and self.config.owner or "?")
            .. "/" .. (self.config.repo ~= "" and self.config.repo or "?")
        if self.config.branch ~= "" then
            self.display.repo = self.display.repo .. " @" .. self.config.branch
        end
        if #self.display.repo > 48 then
            self.display.repo = self.display.repo:sub(1, 48) .. "..."
        end
    end
    self.display.os = self:os_name()
    return self.display
end

function Core:describe_time(ts)
    ts = tonumber(ts)
    if not ts or ts <= 0 then return "未知" end
    local ok, text = pcall(os.date, "%Y-%m-%d %H:%M:%S", ts)
    return ok and text or "未知"
end

function Core:short_sig(sig)
    if type(sig) ~= "string" then return "?" end
    if #sig <= 12 then return sig end
    return sig:sub(1, 12) .. "..."
end

function Core:size_str(bytes)
    bytes = tonumber(bytes) or 0
    if bytes >= 1048576 then
        return string.format("%.2f MB", bytes / 1048576)
    end
    return string.format("%.1f KB", bytes / 1024)
end

-- ---------------------------------------------------------------------------
-- Save guards after applying a remote save
-- ---------------------------------------------------------------------------

function Core:install_save_guards()
    if self._guards_installed then return true end
    local core = self
    local installed = false
    if type(Game) == "table" then
        local methods = { "save_progress", "save_settings", "save_metrics", "save_notify" }
        for _, name in ipairs(methods) do
            local method_name = name
            local original = Game[method_name]
            if type(original) == "function" then
                Game[method_name] = function(g, ...)
                    if core.locked then
                        core:log("blocked Game." .. method_name .. " while restart is required")
                        return
                    end
                    return original(g, ...)
                end
                installed = true
            end
        end
    end
    if type(save_run) == "function" then
        local original_run = save_run
        save_run = function(...)
            if core.locked then
                core:log("blocked save_run while restart is required")
                return
            end
            return original_run(...)
        end
        installed = true
    end
    if not installed then
        self:log("WARN save guards could not be installed (Game functions not available)")
    end
    self._guards_installed = installed
    return installed
end

function Core:lock_saves()
    self:install_save_guards()
    self.locked = true
    if love.timer and love.timer.sleep then
        pcall(love.timer.sleep, 0.05)
    end
    if G then
        if G.SAVE_MANAGER and G.SAVE_MANAGER.channel then
            pcall(function() G.SAVE_MANAGER.channel:clear() end)
        end
        if type(G.FILE_HANDLER) == "table" then
            G.FILE_HANDLER.run = nil
            G.FILE_HANDLER.progress = nil
            G.FILE_HANDLER.settings = nil
            G.FILE_HANDLER.metrics = nil
            G.FILE_HANDLER.update_queued = false
            G.FILE_HANDLER.force = false
        end
    end
    if G then G.F_NO_SAVING = true end
end

function Core:unlock_saves()
    self.locked = false
    if G then G.F_NO_SAVING = false end
end

-- ---------------------------------------------------------------------------
-- Actions
-- ---------------------------------------------------------------------------

function Core:_sync_ui_action(name, fn)
    local ok, result = pcall(fn, self)
    if not ok then
        self:log("ERROR [" .. tostring(name) .. "] " .. tostring(result))
        self:fail("操作失败", tostring(result), "详情见 save_sync/sync.log")
    end
    local ok2, err2 = pcall(self.refresh_display, self)
    if not ok2 then
        self:log("ERROR refresh_display: " .. tostring(err2))
    end
    return result
end

function Core:_install_async_update()
    if self._async_update_installed then return true end
    if type(Game) ~= "table" or type(Game.update) ~= "function" then
        return nil, "Game.update 不可用"
    end
    local core = self
    local original = Game.update
    Game.update = function(game, dt, ...)
        local result = original(game, dt, ...)
        local ok, err = pcall(core.update_async, core)
        if not ok then
            core:log("ERROR update_async: " .. tostring(err))
        end
        return result
    end
    self._async_update_installed = true
    return true
end

function Core:_notify_update()
    if type(self.on_update) == "function" then
        local ok, err = pcall(self.on_update)
        if not ok then
            self:log("ERROR on_update: " .. tostring(err))
        end
    end
end

function Core:_ensure_ios_worker()
    if self.worker then
        local running = true
        if type(self.worker.isRunning) == "function" then
            local ok, value = pcall(self.worker.isRunning, self.worker)
            if ok then running = value ~= false end
        end
        if running then
            local hooked, hook_err = self:_install_async_update()
            if not hooked then return nil, hook_err end
            return true
        end
        self.worker = nil
        self.worker_req = nil
        self.worker_res = nil
        self.worker_init = nil
    end

    if type(love.thread) ~= "table" or type(love.thread.getChannel) ~= "function"
        or type(love.thread.newThread) ~= "function" then
        return nil, "love.thread 不可用"
    end
    if not (love.filesystem and type(love.filesystem.newFileData) == "function") then
        return nil, "love.filesystem.newFileData 不可用"
    end
    local mod_path = self.mod and self.mod.path
    if type(mod_path) ~= "string" then
        return nil, "模组路径不可用"
    end
    local nfs = SMODS and SMODS.NFS
    if not nfs or type(nfs.read) ~= "function" then
        return nil, "SMODS.NFS 不可用"
    end
    local worker_src, worker_err = nfs.read(mod_path .. "lib/ios_worker.lua")
    if not worker_src then
        return nil, "读取 ios_worker.lua 失败: " .. tostring(worker_err)
    end
    local bridge_src, bridge_err = nfs.read(mod_path .. "lib/ios_https.lua")
    if not bridge_src then
        return nil, "读取 ios_https.lua 失败: " .. tostring(bridge_err)
    end

    local started, start_err = pcall(function()
        local req_ch = love.thread.getChannel("BalatroSaveSync_http_req")
        local res_ch = love.thread.getChannel("BalatroSaveSync_http_res")
        local init_ch = love.thread.getChannel("BalatroSaveSync_http_init")
        pcall(function() req_ch:clear() end)
        pcall(function() res_ch:clear() end)
        pcall(function() init_ch:clear() end)
        init_ch:push(bridge_src)
        local filedata = love.filesystem.newFileData(worker_src, "BalatroSaveSync_ios_worker.lua")
        local thread = love.thread.newThread(filedata)
        thread:start()
        self.worker_req = req_ch
        self.worker_res = res_ch
        self.worker_init = init_ch
        self.worker = thread
    end)
    if not started then
        return nil, tostring(start_err)
    end
    local hooked, hook_err = self:_install_async_update()
    if not hooked then return nil, hook_err end
    self:log("iOS HTTPS worker started")
    return true
end

function Core:_can_async()
    local osname = self:os_name()
    if osname == "Windows" then
        local ok, https = pcall(require, "SMODS.https")
        if not (ok and type(https) == "table"
            and type(https.asyncRequest) == "function") then
            return false
        end
        local hooked, hook_err = self:_install_async_update()
        if not hooked then
            if not self._async_warned then
                self._async_warned = true
                self:log("WARN Windows async update hook unavailable, using blocking transport: "
                    .. tostring(hook_err))
            end
            return false
        end
        return true
    end
    if osname ~= "iOS" then return false end
    local ok, err = self:_ensure_ios_worker()
    if not ok then
        if not self._async_warned then
            self._async_warned = true
            self:log("WARN iOS async transport unavailable, using blocking bridge: "
                .. tostring(err))
        end
        return false
    end
    return true
end

function Core:_start_ios_worker_request(request, from_update)
    local ok, err = self:_ensure_ios_worker()
    if not ok then
        self:log("ERROR iOS worker unavailable: " .. tostring(err))
        self:fail("iOS 网络线程不可用", tostring(err), "详情见 save_sync/sync.log")
        self.busy = false
        self.action_co = nil
        self.current_request_id = nil
        self.request_started_at = nil
        self:refresh_display()
        if from_update then self:_notify_update() end
        return false
    end

    local id = (self.req_seq or 0) + 1
    self.req_seq = id
    request.id = id
    request.__bss_http = nil
    self.current_request_id = id
    self.request_started_at = os.time()
    self:log(string.format("iOS HTTPS request %d: %s %s body=%d", id,
        tostring(request.method), tostring(request.url),
        type(request.data) == "string" and #request.data or 0))
    local pushed, push_err = pcall(function()
        self.worker_req:push(request)
    end)
    if not pushed then
        self:log("ERROR pushing iOS request: " .. tostring(push_err))
        self:fail("iOS 网络请求排队失败", tostring(push_err), "详情见 save_sync/sync.log")
        self.busy = false
        self.action_co = nil
        self.current_request_id = nil
        self.request_started_at = nil
        self:refresh_display()
        if from_update then self:_notify_update() end
        return false
    end
    return true
end

function Core:_start_pc_async_request(request, from_update)
    local ok, https = pcall(require, "SMODS.https")
    if not ok or type(https) ~= "table"
        or type(https.asyncRequest) ~= "function" then
        self:log("ERROR Windows async transport unavailable: " .. tostring(https))
        self:fail("Windows 网络接口不可用", "SMODS.https.asyncRequest 不可用",
            "详情见 save_sync/sync.log")
        self.busy = false
        self.action_co = nil
        self.action_name = nil
        self.current_request_id = nil
        self.request_started_at = nil
        self:refresh_display()
        if from_update then self:_notify_update() end
        return false
    end

    local id = (self.req_seq or 0) + 1
    self.req_seq = id
    request.__bss_pc_http = nil
    self.current_request_id = id
    self.request_started_at = os.time()
    self:log(string.format("Windows HTTPS request %d: %s %s body=%d", id,
        tostring(request.method), tostring(request.url),
        type(request.data) == "string" and #request.data or 0))

    local callback = function(status, body, headers)
        if self.current_request_id ~= id then return end
        if not self.busy or not self.action_co then return end
        self.current_request_id = nil
        self:_resume_async_action({
            status = tonumber(status) or 0,
            body = tostring(body or ""),
            headers = headers or {},
        })
    end

    local started, err = pcall(https.asyncRequest, request.url, {
        method = request.method,
        headers = request.headers or {},
        data = request.data or "",
    }, callback)
    if not started then
        self:log("ERROR starting Windows async request: " .. tostring(err))
        self:fail("Windows 网络请求启动失败", tostring(err), "详情见 save_sync/sync.log")
        self.busy = false
        self.action_co = nil
        self.action_name = nil
        self.current_request_id = nil
        self.request_started_at = nil
        self:refresh_display()
        if from_update then self:_notify_update() end
        return false
    end
    return true
end

function Core:_start_pc_async_batch(batch, from_update)
    local ok, https = pcall(require, "SMODS.https")
    if not ok or type(https) ~= "table"
        or type(https.asyncRequest) ~= "function" then
        self:log("ERROR Windows async transport unavailable: " .. tostring(https))
        self:fail("Windows 网络接口不可用", "SMODS.https.asyncRequest 不可用",
            "详情见 save_sync/sync.log")
        self.busy = false
        self.action_co = nil
        self.action_name = nil
        self.current_request_id = nil
        self.request_started_at = nil
        self.pending_batch = nil
        self:refresh_display()
        if from_update then self:_notify_update() end
        return false
    end

    local requests = type(batch.requests) == "table" and batch.requests or {}
    local batch_id = (self.batch_seq or 0) + 1
    self.batch_seq = batch_id
    local state = {
        id = batch_id,
        remaining = #requests,
        results = {},
        started_at = os.time(),
    }
    self.pending_batch = state
    self:log(string.format("Windows HTTPS batch %d: %d requests",
        batch_id, #requests))
    if #requests == 0 then
        self.pending_batch = nil
        self:_resume_async_action({ results = {} })
        return true
    end
    for i, request in ipairs(requests) do
        self:log(string.format("Windows HTTPS request b%d.%d: %s %s body=%d",
            batch_id, i, tostring(request.method), tostring(request.url),
            type(request.data) == "string" and #request.data or 0))
    end

    for i, request in ipairs(requests) do
        local callback = function(status, body, headers)
            local current = self.pending_batch
            if not current or current.id ~= batch_id then return end
            if not self.busy or not self.action_co then return end
            if current.results[i] ~= nil then return end
            current.results[i] = {
                status = tonumber(status) or 0,
                body = tostring(body or ""),
                headers = headers or {},
            }
            current.remaining = current.remaining - 1
            if current.remaining <= 0 then
                self.pending_batch = nil
                self:_resume_async_action({ results = current.results })
            end
        end
        local started, err = pcall(https.asyncRequest, request.url, {
            method = request.method,
            headers = request.headers or {},
            data = request.data or "",
        }, callback)
        if not started then
            self:log("ERROR starting Windows async batch request: " .. tostring(err))
            self.pending_batch = nil
            self:fail("Windows 网络请求启动失败", tostring(err),
                "详情见 save_sync/sync.log")
            self.busy = false
            self.action_co = nil
            self.action_name = nil
            self.current_request_id = nil
            self.request_started_at = nil
            self:refresh_display()
            if from_update then self:_notify_update() end
            return false
        end
    end
    return true
end

function Core:_start_async_action(name, fn)
    if self.busy then
        self:info("正在处理", "请等待上一个操作结束", "")
        self:refresh_display()
        return false
    end
    self.busy = true
    self.action_name = name
    self.pending_batch = nil
    self:log("async action start: " .. tostring(name))
    self:refresh_display()
    local co = coroutine.create(function()
        local ok, result = pcall(fn, self)
        if not ok then
            self:log("ERROR [" .. tostring(name) .. "] " .. tostring(result))
            self:fail("操作失败", tostring(result), "详情见 save_sync/sync.log")
        end
        self.busy = false
        self.action_co = nil
        self.action_name = nil
        self.current_request_id = nil
        self.request_started_at = nil
        self:log("async action end: " .. tostring(name))
        local ok2, err2 = pcall(self.refresh_display, self)
        if not ok2 then self:log("ERROR refresh_display: " .. tostring(err2)) end
        return result
    end)
    self.action_co = co
    local ok, yielded = coroutine.resume(co)
    if not ok then
        self:log("ERROR async action " .. tostring(name) .. ": " .. tostring(yielded))
        self:fail("操作失败", tostring(yielded), "详情见 save_sync/sync.log")
        self.busy = false
        self.action_co = nil
        self.action_name = nil
        self.current_request_id = nil
        self.request_started_at = nil
        self:refresh_display()
        return false
    end
    if coroutine.status(co) ~= "dead" then
        if type(yielded) == "table" and yielded.__bss_http then
            self:_start_ios_worker_request(yielded, false)
        elseif type(yielded) == "table" and yielded.__bss_pc_http then
            self:_start_pc_async_request(yielded, false)
        elseif type(yielded) == "table" and yielded.__bss_pc_batch then
            self:_start_pc_async_batch(yielded, false)
        else
            self:log("ERROR async action " .. tostring(name) .. " yielded unknown value")
            self:fail("操作失败", "异步流程返回了无效请求", "详情见 save_sync/sync.log")
            self.busy = false
            self.action_co = nil
            self.action_name = nil
            self.current_request_id = nil
            self.request_started_at = nil
            self:refresh_display()
            return false
        end
    end
    return true
end

function Core:_resume_async_action(response)
    local co = self.action_co
    if not co then return false end
    local ok, yielded = coroutine.resume(co, response)
    if not ok then
        self:log("ERROR async resume: " .. tostring(yielded))
        self:fail("操作失败", tostring(yielded), "详情见 save_sync/sync.log")
        self.busy = false
        self.action_co = nil
        self.action_name = nil
        self.current_request_id = nil
        self.request_started_at = nil
        self:refresh_display()
        self:_notify_update()
        return false
    end
    if coroutine.status(co) == "dead" then
        self:refresh_display()
        self:_notify_update()
        return true
    end
    if type(yielded) == "table" and yielded.__bss_http then
        self:_start_ios_worker_request(yielded, true)
        return true
    end
    if type(yielded) == "table" and yielded.__bss_pc_http then
        self:_start_pc_async_request(yielded, true)
        return true
    end
    if type(yielded) == "table" and yielded.__bss_pc_batch then
        self:_start_pc_async_batch(yielded, true)
        return true
    end
    self:log("ERROR async resume yielded unknown value")
    self:fail("操作失败", "异步流程返回了无效请求", "详情见 save_sync/sync.log")
    self.busy = false
    self.action_co = nil
    self.action_name = nil
    self.current_request_id = nil
    self.request_started_at = nil
    self:refresh_display()
    self:_notify_update()
    return false
end

function Core:update_async()
    if not self.busy or not self.action_co then return end
    if self:os_name() == "Windows" then
        if self.current_request_id and self.request_started_at
            and (os.time() - self.request_started_at) > 210 then
            self:log("ERROR Windows HTTPS request timed out after 210 seconds")
            self:fail("Windows 网络请求超时", "210 秒内没有返回结果", "请检查网络后重试")
            self.busy = false
            self.action_co = nil
            self.action_name = nil
            self.current_request_id = nil
            self.request_started_at = nil
            self:refresh_display()
            self:_notify_update()
        elseif self.pending_batch and self.pending_batch.started_at
            and (os.time() - self.pending_batch.started_at) > 210 then
            self:log("ERROR Windows HTTPS batch timed out after 210 seconds")
            self:fail("Windows 网络请求超时", "210 秒内没有返回结果", "请检查网络后重试")
            self.pending_batch = nil
            self.busy = false
            self.action_co = nil
            self.action_name = nil
            self.current_request_id = nil
            self.request_started_at = nil
            self:refresh_display()
            self:_notify_update()
        end
        return
    end
    if not self.worker_res then return end
    local response
    while true do
        local item = self.worker_res:pop()
        if not item then break end
        if type(item) == "table" and item.fatal then
            self:log("ERROR iOS worker fatal: " .. tostring(item.fatal))
            self:fail("iOS 网络线程失败", tostring(item.fatal), "详情见 save_sync/sync.log")
            self.busy = false
            self.action_co = nil
            self.action_name = nil
            self.current_request_id = nil
            self.request_started_at = nil
            self:refresh_display()
            self:_notify_update()
            return
        end
        if type(item) == "table" and item.id == self.current_request_id then
            response = item
            break
        end
    end

    if not response then
        local running = true
        if self.worker and type(self.worker.isRunning) == "function" then
            local ok, value = pcall(self.worker.isRunning, self.worker)
            if ok then running = value ~= false end
        end
        if not running then
            self:log("ERROR iOS worker exited while a request was pending")
            self:fail("iOS 网络线程已退出", "请求没有返回结果", "详情见 save_sync/sync.log")
            self.busy = false
            self.action_co = nil
            self.action_name = nil
            self.current_request_id = nil
            self.request_started_at = nil
            self:refresh_display()
            self:_notify_update()
            return
        end
        if self.request_started_at
            and (os.time() - self.request_started_at) > 210 then
            self:log("ERROR iOS HTTPS request timed out after 210 seconds")
            self:fail("iOS 网络请求超时", "210 秒内没有返回结果", "请检查网络后重试")
            self.busy = false
            self.action_co = nil
            self.action_name = nil
            self.current_request_id = nil
            self.request_started_at = nil
            self:refresh_display()
            self:_notify_update()
        end
        return
    end

    self.current_request_id = nil
    self.request_started_at = nil
    local status = tonumber(response.status) or 0
    local body = type(response.body) == "string" and response.body or ""
    self:log(string.format("iOS HTTPS response %d: status=%s bytes=%d",
        tonumber(response.id) or 0, tostring(status), #body))
    self:_resume_async_action(response)
end

function Core:_ui_action(name, fn)
    if self:_can_async() then
        return self:_start_async_action(name, fn)
    end
    return self:_sync_ui_action(name, fn)
end

function Core:do_upload(slot, local_data, remote_manifest, git_sha, reason, head)
    if not local_data.has_files then
        self:fail("本机没有可上传的存档", "当前档位 " .. tostring(slot) .. " 找不到 profile.jkr/meta.jkr/save.jkr", "先进入游戏创建存档")
        return false
    end
    -- Pin the upload to one immutable commit. The remote manifest is read at
    -- exactly the commit we later pass as expectedHeadOid, so another device
    -- can never have its changes silently overwritten by a stale merge.
    if not head or head == "" then
        local head_err
        head, head_err = self:github_branch_head()
        if not head then
            self:fail("读取云端分支失败", tostring(head_err), "检查网络、仓库和分支")
            return false
        end
        local remote_at_head, _, fetch_err = self:fetch_remote(slot, head)
        if fetch_err then
            self:fail("读取云端失败", tostring(fetch_err), "检查网络、仓库和令牌")
            return false
        end
        remote_manifest = remote_at_head
    end
    local ok_prep, extra_meta, extra_additions, extra_uploaded, extra_skipped =
        pcall(self.prepare_extra_uploads, self, local_data, remote_manifest)
    if not ok_prep then
        self:fail("准备上传失败", tostring(extra_meta), "详情见 save_sync/sync.log")
        return false
    end
    if not extra_meta then
        self:fail("准备上传失败", tostring(extra_additions), "详情见 save_sync/sync.log")
        return false
    end
    extra_uploaded = tonumber(extra_uploaded) or 0
    extra_skipped = tonumber(extra_skipped) or 0

    local slot_uploads, slot_deletions, slot_skipped =
        self:prepare_slot_uploads(slot, local_data, remote_manifest)
    local slot_upload_count, slot_delete_count = 0, 0
    for _ in pairs(slot_uploads) do slot_upload_count = slot_upload_count + 1 end
    for _ in pairs(slot_deletions) do slot_delete_count = slot_delete_count + 1 end

    local metadata = self:build_remote_metadata(local_data, extra_meta)
    local metadata_json = self.json.encode(metadata)
    local migrating = not remote_manifest or remote_manifest.format ~= 4

    local additions = {
        {
            path = "saves/slot" .. tostring(slot) .. ".json",
            contents = self:encode_base64(metadata_json),
        },
    }
    for name, data in pairs(slot_uploads) do
        additions[#additions + 1] = {
            path = self:slot_file_remote_path(slot, name),
            contents = self:encode_base64(data),
        }
    end
    for path, data in pairs(extra_additions or {}) do
        additions[#additions + 1] = {
            path = "saves/" .. tostring(path),
            contents = self:encode_base64(data),
        }
    end
    local deletions = {}
    for name in pairs(slot_deletions) do
        deletions[#deletions + 1] = {
            path = self:slot_file_remote_path(slot, name),
        }
    end

    self:log(string.format(
        "upload format4 commit: slot=%s metadata=%d slot_add=%d slot_del=%d extra_add=%d extra_skip=%d migrating=%s",
        tostring(slot), #metadata_json, slot_upload_count, slot_delete_count,
        extra_uploaded, extra_skipped, tostring(migrating)))
    local message = string.format("save sync: slot %s (%s, %s)",
        tostring(slot), tostring(self.config.device), os.date("%Y-%m-%d %H:%M:%S"))
    if migrating then message = message .. " [format 4]" end
    local oid, commit_err = self:github_commit_files(head, additions, deletions, message)
    if not oid then
        self:log("upload commit failed: " .. tostring(commit_err))
        self:fail("上传失败", tostring(commit_err),
            "若提示云端已变化，请重新点「上传」")
        return false
    end

    local info = self:remote_info(metadata, oid)
    self.pending = nil
    self:record_sync(slot, local_data.signature, self:remote_extra_signature(metadata), "upload", info)
    local hint = migrating
        and "已切换到新快照格式；旧版模组需更新后再同步"
        or "远端: 一次提交"
    self:success("上传成功", string.format("%s｜%d 个文件，%s",
        reason or "上传本机", local_data.file_count, self:size_str(local_data.size_total)),
        hint)
    self:log("upload slot " .. tostring(slot) .. " sig "
        .. self:short_sig(local_data.signature) .. " commit " .. self:short_sig(oid)
        .. " extra_uploaded=" .. tostring(extra_uploaded)
        .. " extra_skipped=" .. tostring(extra_skipped))
    return true
end

function Core:do_pull(slot, manifest, git_sha, reason, head)
    local local_data = self:read_local_slot(slot)
    local files, inline_extras = {}, {}
    local extras_to_write = {}
    local local_hashes = local_data.hashes or {}
    local local_extra_hashes = local_data.extra_hashes or {}
    local slot_fetched, slot_removed = 0, 0
    local extra_fetched, extra_skipped = 0, 0
    local remote_extra_meta = self:extra_meta_entries(manifest)
    local slot_jobs, extra_jobs = {}, {}

    if manifest.format == 4 then
        local meta_ok, meta_err = pcall(self.validate_remote_metadata, self, manifest)
        if not meta_ok then
            self:fail("云端存档校验失败", tostring(meta_err), "未改动本机文件")
            return false
        end
        for _, name in ipairs(self.FILES) do
            local wanted = manifest.hashes[name]
            if wanted then
                if local_hashes[name] ~= wanted then
                    slot_jobs[#slot_jobs + 1] = {
                        name = name,
                        hash = wanted,
                        size = manifest.sizes and manifest.sizes[name],
                    }
                end
            elseif local_hashes[name] ~= nil then
                slot_removed = slot_removed + 1
            end
        end
    else
        local ok_decode, decoded_files, decoded_extras = pcall(self.decode_remote_files, self, manifest)
        if not ok_decode then
            self:fail("云端存档校验失败", tostring(decoded_files), "未改动本机文件")
            return false
        end
        files = decoded_files or {}
        inline_extras = decoded_extras or {}
        for _, name in ipairs(self.FILES) do
            if files[name] then
                if local_hashes[name] ~= manifest.hashes[name] then
                    slot_fetched = slot_fetched + 1
                end
            elseif local_hashes[name] ~= nil then
                slot_removed = slot_removed + 1
            end
        end
    end

    if manifest.format >= 3 then
        for path, meta in pairs(remote_extra_meta) do
            if local_extra_hashes[path] == meta.sha then
                extra_skipped = extra_skipped + 1
            else
                extra_jobs[#extra_jobs + 1] = { path = path, meta = meta }
            end
        end
    else
        for path, data in pairs(inline_extras or {}) do
            local sha = self:hash_hex(data)
            if local_extra_hashes[path] == sha then
                extra_skipped = extra_skipped + 1
            else
                extras_to_write[path] = data
                extra_fetched = extra_fetched + 1
            end
        end
    end

    local expected_extra = self:remote_extra_signature(manifest)
    local has_changes = #slot_jobs > 0 or slot_fetched > 0 or slot_removed > 0
        or #extra_jobs > 0 or extra_fetched > 0 or next(extras_to_write) ~= nil
    if not has_changes then
        local info = self:remote_info(manifest, git_sha)
        self.pending = nil
        self:record_sync(slot, manifest.signature, expected_extra, "same", info)
        self:success("已是最新", "本机与云端内容一致", "无需下载或覆盖")
        self:log("pull slot " .. tostring(slot) .. " no changes sig "
            .. self:short_sig(manifest.signature))
        self:log(string.format(
            "pull files: downloaded=0 removed=0 skipped_extra=%d", extra_skipped))
        return true
    end

    -- Fetch only the files that differ. On Windows all of them are issued in
    -- one batch; each result is still verified against the pinned commit.
    local specs, jobs = {}, {}
    for _, job in ipairs(slot_jobs) do
        specs[#specs + 1] = self:raw_request_spec(
            self:slot_file_api_path(slot, job.name, true, head),
            "application/vnd.github.raw+json")
        jobs[#jobs + 1] = { kind = "slot", job = job }
    end
    for _, job in ipairs(extra_jobs) do
        specs[#specs + 1] = self:raw_request_spec(
            self:extra_api_path(job.path, true, head),
            "application/vnd.github.raw+json")
        jobs[#jobs + 1] = { kind = "extra", job = job }
    end
    local responses = {}
    if #specs > 0 then
        responses = self:parallel_requests(specs)
    end
    for i, job in ipairs(jobs) do
        local response = responses[i] or { status = 0, body = "", headers = {} }
        local status = tonumber(response.status) or 0
        local raw = tostring(response.body or "")
        local label = job.kind == "slot" and job.job.name or job.job.path
        local title = job.kind == "slot" and "下载槽位文件失败"
            or "下载 comfort 历史失败"
        if status ~= 200 then
            local data
            if raw ~= "" and #raw < 10000 then
                local ok, parsed = pcall(self.json.decode, raw)
                if ok then data = parsed end
            end
            self:fail(title, label .. ": " .. self:github_error(status, data, raw),
                "未改动本机文件")
            return false
        end
        local actual = self:hash_hex(raw)
        if job.kind == "slot" then
            if actual ~= job.job.hash then
                self:fail(title, "云端槽位文件校验失败: " .. label, "未改动本机文件")
                return false
            end
            if job.job.size ~= nil and tonumber(job.job.size) ~= #raw then
                self:fail(title, "云端槽位文件大小不符: " .. label, "未改动本机文件")
                return false
            end
            files[label] = raw
            slot_fetched = slot_fetched + 1
        else
            local meta = job.job.meta
            if actual ~= meta.sha then
                self:fail(title, "云端扩展文件校验失败: " .. label, "未改动本机文件")
                return false
            end
            if meta.size ~= nil and tonumber(meta.size) ~= #raw then
                self:fail(title, "云端扩展文件大小不符: " .. label, "未改动本机文件")
                return false
            end
            extras_to_write[label] = raw
            extra_fetched = extra_fetched + 1
        end
    end
    local backup_dir
    local ok, err = pcall(self.backup_slot, self, slot, reason or "download")
    if not ok then
        self:fail("备份本机存档失败", tostring(err), "为安全起见未覆盖本机")
        return false
    end
    backup_dir = err
    self:lock_saves()
    local write_ok, write_err = pcall(function()
        if manifest.format == 4 then
            for _, name in ipairs(self.FILES) do
                local path = slot .. "/" .. name
                if manifest.hashes[name] then
                    if files[name] then
                        local wrote, msg = love.filesystem.write(path, files[name])
                        if not wrote then
                            error("写入 " .. name .. " 失败: " .. tostring(msg))
                        end
                    end
                else
                    love.filesystem.remove(path)
                end
            end
        else
            for _, name in ipairs(self.FILES) do
                local path = slot .. "/" .. name
                if files[name] then
                    local wrote, msg = love.filesystem.write(path, files[name])
                    if not wrote then
                        error("写入 " .. name .. " 失败: " .. tostring(msg))
                    end
                else
                    love.filesystem.remove(path)
                end
            end
        end
        for path, data in pairs(extras_to_write) do
            local parent = path:match("^(.*)/[^/]+$")
            if parent then
                local made, dir_err = self:ensure_dir(parent)
                if not made then
                    error("创建扩展目录失败: " .. tostring(dir_err))
                end
            end
            local wrote, msg = love.filesystem.write(path, data)
            if not wrote then
                error("写入 " .. path .. " 失败: " .. tostring(msg))
            end
        end
        local after = self:read_local_slot(slot)
        if after.signature ~= manifest.signature then
            error("写入后校验不一致")
        end
        for path, meta in pairs(remote_extra_meta) do
            if after.extra_hashes[path] ~= meta.sha then
                error("写入后扩展文件校验不一致: " .. tostring(path))
            end
        end
    end)
    if not write_ok then
        pcall(self.restore_backup, self, slot, backup_dir)
        self:unlock_saves()
        self:fail("应用云端存档失败", tostring(write_err),
            "已尝试恢复备份: " .. tostring(backup_dir))
        return false
    end
    local info = self:remote_info(manifest, git_sha)
    self.pending = nil
    self:record_sync(slot, manifest.signature, expected_extra, "download", info)
    local backup_name = tostring(backup_dir):match("([^/]+)$") or tostring(backup_dir)
    self:success("已下载并覆盖本机",
        string.format("请点「退出」并重新打开游戏｜备份: %s", backup_name),
        "本次运行已锁定存档写入")
    self:log("pull slot " .. slot .. " sig " .. self:short_sig(manifest.signature)
        .. " extra " .. self:short_sig(expected_extra))
    self:log(string.format("pull slot files: downloaded=%d removed=%d",
        slot_fetched, slot_removed))
    self:log(string.format("pull extra files: downloaded=%d skipped=%d",
        extra_fetched, extra_skipped))
    return true
end

function Core:fetch_or_fail(slot)
    local head, head_err = self:github_branch_head()
    if not head then
        self:fail("读取云端失败", tostring(head_err), "检查网络、仓库和令牌")
        return nil, nil, false
    end
    local manifest, git_sha, err = self:fetch_remote(slot, head)
    if err then
        self:fail("读取云端失败", tostring(err), "检查网络、仓库和令牌")
        return nil, nil, false
    end
    return manifest, git_sha, true, head
end

function Core:_test_connection()
    if not self:require_config() then return false end
    local c = self.config
    local path = self:api_repo() .. "/branches/" .. self:url_encode(c.branch)
    local status, data, raw = self:github_request("GET", path)
    if status == 200 then
        self:success("连接成功", c.owner .. "/" .. c.repo .. " @" .. c.branch,
            "现在可以点「上传」或「下载」")
        return true
    end
    local msg = self:github_error(status, data, raw)
    self:fail("连接失败", msg, status == 404
        and "检查仓库名、分支以及令牌是否有 Contents 权限"
        or "详情见 save_sync/sync.log")
    return false
end

function Core:test_connection()
    return self:_ui_action("test_connection", self._test_connection)
end

function Core:_test_write()
    if not self:require_ready() then return false end
    if not self:require_config() then return false end
    local probe_path = self:api_repo() .. "/contents/saves/.probe"
    local get_path = probe_path .. "?ref=" .. self:url_encode(self.config.branch)
    self:log("write probe begin")
    local status, data, raw = self:github_request("GET", get_path)
    local sha
    if status == 200 then
        if type(data) == "table" then sha = data.sha end
    elseif status ~= 404 then
        self:fail("写入测试失败", self:github_error(status, data, raw),
            "详情见 save_sync/sync.log")
        return false
    end
    local probe = self.json.encode({
        probe = true,
        device = self.config.device,
        at = os.time(),
    })
    local body = {
        message = "BalatroSaveSync write probe",
        content = self:encode_base64(probe),
        branch = self.config.branch,
    }
    if sha then body.sha = sha end
    self:log("write probe sending PUT saves/.probe")
    local status2, data2, raw2 = self:github_request("PUT", probe_path, body)
    if status2 ~= 200 and status2 ~= 201 then
        self:fail("写入测试失败", self:github_error(status2, data2, raw2),
            "详情见 save_sync/sync.log")
        return false
    end
    self:success("写入测试成功", "已写入 saves/.probe", "说明小请求和 PUT 正常")
    self:log("write probe OK")
    return true
end

function Core:test_write()
    return self:_ui_action("test_write", self._test_write)
end

function Core:_paste_config()
    local text
    local ok, value = pcall(function()
        if G and G.F_LOCAL_CLIPBOARD then
            return G.CLIPBOARD
        end
        return love.system.getClipboardText()
    end)
    if ok then text = value end
    if type(text) ~= "string" or text == "" then
        self:fail("剪贴板为空", "先复制配置文本或新的 token，再点「从剪贴板导入配置」",
            "也可以手动放置 save_sync/config.txt")
        return false
    end
    local trimmed = self:trim(text)
    local token_candidate = trimmed
    token_candidate = token_candidate:gsub("^token%s*=%s*", "")
    token_candidate = token_candidate:gsub('^"(.*)"$', "%1")
    token_candidate = token_candidate:gsub("^'(.*)'$", "%1")
    if token_candidate:match("^github_pat_[%w_%-]+$")
        or token_candidate:match("^ghp_[%w_%-]+$") then
        local cfg = self.config or self:default_config()
        cfg.token = token_candidate
        self.config = cfg
        self:save_config()
        local valid, msg = self:config_valid()
        if valid then
            self:success("令牌已更新", cfg.owner .. "/" .. cfg.repo .. " @" .. cfg.branch,
                "设备: " .. tostring(cfg.device) .. "；可回主菜单上传或下载")
        else
            self:fail("令牌已保存，但配置不完整", tostring(msg),
                "请再导入完整配置文本")
        end
        self:log("config token updated from clipboard")
        return true
    end
    local limit_text = trimmed:match("^backup_limit%s*=%s*(.+)$")
    if limit_text then
        local value = limit_text:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
        local n = tonumber(value)
        if not n or n < 0 then
            self:fail("备份上限无效", "backup_limit 需要是非负整数",
                "例如 backup_limit=10；0 表示不自动清理")
            return false
        end
        n = math.floor(n)
        local cfg = self.config or self:default_config()
        cfg.backup_limit = n
        self.config = cfg
        self:save_config()
        if n == 0 then
            self:success("备份上限已关闭", "不会自动删除旧备份", "可回主菜单继续")
        else
            self:success("备份上限已更新",
                "每个档位最多保留 " .. tostring(n) .. " 个备份", "可回主菜单继续")
        end
        self:log("config backup_limit updated from clipboard")
        return true
    end
    local cfg, err = self:parse_config_text(text)
    if not cfg then
        self:fail("配置解析失败", tostring(err), "格式: owner=... repo=... branch=main device=... token=...")
        return false
    end
    self.config = cfg
    self:save_config()
    local valid, msg = self:config_valid()
    if valid then
        self:success("配置已保存", cfg.owner .. "/" .. cfg.repo .. " @" .. cfg.branch,
            "设备名: " .. cfg.device .. "；可回主菜单上传或下载")
    else
        self:warn("配置已保存，但还不完整", tostring(msg),
            "再次复制完整配置后点「从剪贴板导入配置」")
    end
    self:log("config updated from clipboard (owner=" .. cfg.owner .. ", repo=" .. cfg.repo
        .. ", branch=" .. cfg.branch .. ", device=" .. cfg.device .. ")")
    return true
end

function Core:paste_config()
    return self:_ui_action("paste_config", self._paste_config)
end

function Core:_start_sync()
    if not self:require_ready() then return false end
    if not self:require_config() then return false end
    local slot = self:current_slot()
    self:log("sync begin slot " .. tostring(slot))
    local local_data = self:read_local_slot(slot)
    self:log(string.format(
        "local read complete slot=%s files=%d bytes=%d sig=%s extra_files=%d extra_sig=%s",
        tostring(slot), local_data.file_count, local_data.size_total,
        self:short_sig(local_data.signature), local_data.extra_file_count,
        self:short_sig(local_data.extra_signature)))
    local remote, git_sha, fetched, head = self:fetch_or_fail(slot)
    if not fetched then return false end
    if remote == nil then
        if not local_data.has_files then
            self:info("没有可同步的存档", "本机与云端都没有档位 " .. slot .. " 的存档", "先进入游戏创建存档")
            return false
        end
        return self:do_upload(slot, local_data, nil, nil, "首次上传", head)
    end
    local remote_extra = self:remote_extra_signature(remote)
    if remote.signature == local_data.signature
        and remote_extra == local_data.extra_signature then
        if self:remote_needs_format_migration(remote) then
            return self:do_upload(slot, local_data, remote, git_sha, "迁移快照格式", head)
        end
        self.pending = nil
        self:record_sync(slot, local_data.signature, local_data.extra_signature,
            "same", self:remote_info(remote, git_sha))
        self:success("已是最新", "本机与云端内容一致｜签名 " .. self:short_sig(local_data.signature),
            "无需上传或下载")
        return true
    end
    local st = self.state.slots[slot]
    if st and st.remote_key ~= self:remote_key() then
        st = nil
    end
    local last = st and st.last_hash
    local last_extra = self:state_extra_signature(st)
    if not local_data.has_files then
        return self:do_pull(slot, remote, git_sha, "本机没有存档，下载云端", head)
    elseif last == local_data.signature and last_extra == local_data.extra_signature then
        return self:do_pull(slot, remote, git_sha, "自动同步：云端有更新", head)
    elseif last == remote.signature and last_extra == remote_extra then
        return self:do_upload(slot, local_data, remote, git_sha, "自动同步：本机有更新", head)
    else
        self.pending = {
            slot = slot,
            local_signature = local_data.signature,
            local_extra_signature = local_data.extra_signature,
            local_saved_at = local_data.saved_at,
            remote_signature = remote.signature,
            remote_extra_signature = remote_extra,
            remote_saved_at = tonumber(remote.saved_at) or 0,
            remote_info = self:remote_info(remote, git_sha),
        }
        self:fail("同步冲突",
            string.format("请点「上传」或「下载」选择一边｜本机: %s；云端: %s（%s）",
                self:describe_time(local_data.saved_at),
                self:describe_time(remote.saved_at), tostring(remote.device or "?")),
            "下载覆盖本机前会自动备份")
        self:log("conflict slot " .. slot .. " local " .. self:short_sig(local_data.signature)
            .. " remote " .. self:short_sig(remote.signature))
        return false
    end
end

function Core:start_sync()
    return self:_ui_action("sync", self._start_sync)
end

function Core:_check_sync()
    if not self:require_ready() then return false end
    if not self:require_config() then return false end
    local slot = self:current_slot()
    local local_data = self:read_local_slot(slot)
    local remote, git_sha, fetched, head = self:fetch_or_fail(slot)
    if not fetched then return false end

    if remote == nil then
        self.pending = nil
        if not local_data.has_files then
            self:info("没有可同步的存档", "本机与云端都没有档位 " .. slot .. " 的存档", "")
        else
            self:info("云端没有存档", "点「上传」创建云端存档", "当前槽位和扩展文件夹尚未上传")
            self:log("check slot " .. slot .. " remote missing")
        end
        return true
    end

    local remote_extra = self:remote_extra_signature(remote)
    if remote.signature == local_data.signature
        and remote_extra == local_data.extra_signature then
        self.pending = nil
        self:record_sync(slot, local_data.signature, local_data.extra_signature,
            "same", self:remote_info(remote, git_sha))
        self:success("已是最新", "本机与云端内容一致", "无需上传或下载")
        self:log("check slot " .. slot .. " up to date")
        return true
    end

    if not local_data.has_files then
        self.pending = nil
        self:info("本机没有存档", "点「下载」获取云端存档",
            "云端有档位 " .. slot .. " 的存档")
        self:log("check slot " .. slot .. " local missing")
        return true
    end

    local st = self.state.slots[slot]
    if st and st.remote_key ~= self:remote_key() then
        st = nil
    end
    local last = st and st.last_hash
    local last_extra = self:state_extra_signature(st)
    if last == local_data.signature and last_extra == local_data.extra_signature then
        self.pending = nil
        self:info("云端有更新", "点「下载」获取云端存档", "上次同步后云端发生了变化")
        self:log("check slot " .. slot .. " remote changed")
        return true
    elseif last == remote.signature and last_extra == remote_extra then
        self.pending = nil
        self:info("本机有更新", "点「上传」把本机同步到云端", "上次同步后本机发生了变化")
        self:log("check slot " .. slot .. " local changed")
        return true
    end

    self.pending = {
        slot = slot,
        local_signature = local_data.signature,
        local_extra_signature = local_data.extra_signature,
        local_saved_at = local_data.saved_at,
        remote_signature = remote.signature,
        remote_extra_signature = remote_extra,
        remote_saved_at = tonumber(remote.saved_at) or 0,
        remote_info = self:remote_info(remote, git_sha),
    }
    self:fail("同步冲突",
        string.format("请点「上传」或「下载」选择一边｜本机: %s；云端: %s（%s）",
            self:describe_time(local_data.saved_at),
            self:describe_time(remote.saved_at), tostring(remote.device or "?")),
        "覆盖前会自动备份")
    self:log("check slot " .. slot .. " conflict")
    return false
end

function Core:check_sync()
    return self:_ui_action("check_sync", self._check_sync)
end

function Core:_start_push()
    if not self:require_ready() then return false end
    if not self:require_config() then return false end
    local slot = self:current_slot()
    local local_data = self:read_local_slot(slot)
    if not local_data.has_files then
        self:fail("本机没有可上传的存档", "当前档位 " .. slot .. " 为空", "先进入游戏创建存档")
        return false
    end
    local remote, git_sha, fetched, head = self:fetch_or_fail(slot)
    if not fetched then return false end
    local remote_extra = remote and self:remote_extra_signature(remote) or nil
    local local_extras_covered = remote
        and self:remote_covers_local_extras(remote, local_data)
    if remote and remote.signature == local_data.signature
        and not self:remote_needs_format_migration(remote)
        and (remote_extra == local_data.extra_signature or local_extras_covered) then
        self.pending = nil
        self:record_sync(slot, local_data.signature, local_data.extra_signature,
            "same", self:remote_info(remote, git_sha))
        self:success("云端与本机一致", "无需上传", "签名 " .. self:short_sig(local_data.signature))
        return true
    end
    return self:do_upload(slot, local_data, remote, git_sha, "强制上传", head)
end

function Core:start_push()
    return self:_ui_action("push", self._start_push)
end

function Core:_start_pull()
    if not self:require_ready() then return false end
    if not self:require_config() then return false end
    local slot = self:current_slot()
    local remote, git_sha, fetched, head = self:fetch_or_fail(slot)
    if not fetched then return false end
    if not remote then
        self:fail("云端没有该档位存档", "saves/slot" .. slot .. ".json 不存在", "先在一台设备上传")
        return false
    end
    return self:do_pull(slot, remote, git_sha, "强制下载", head)
end

function Core:start_pull()
    return self:_ui_action("pull", self._start_pull)
end

function Core:_start_latest()
    if not self:require_ready() then return false end
    if not self:require_config() then return false end
    local slot = self:current_slot()
    local local_data = self:read_local_slot(slot)
    local remote, git_sha, fetched, head = self:fetch_or_fail(slot)
    if not fetched then return false end
    if not remote then
        if not local_data.has_files then
            self:info("没有可同步的存档", "本机与云端都为空", "")
            return false
        end
        return self:do_upload(slot, local_data, nil, nil, "最新为准：首次上传", head)
    end
    if remote.signature == local_data.signature
        and self:remote_extra_signature(remote) == local_data.extra_signature then
        if self:remote_needs_format_migration(remote) then
            return self:do_upload(slot, local_data, remote, git_sha, "最新为准：迁移快照格式", head)
        end
        self.pending = nil
        self:record_sync(slot, local_data.signature, local_data.extra_signature,
            "same", self:remote_info(remote, git_sha))
        self:success("已是最新", "本机与云端内容一致", "无需操作")
        return true
    end
    local local_time = tonumber(local_data.saved_at) or 0
    local remote_time = tonumber(remote.saved_at) or 0
    if local_time == remote_time then
        self:fail("无法判断哪边更新", "本机与云端的存档时间相同，但内容不同",
            "请手动选择「上传本机」或「下载云端」")
        return false
    end
    if remote_time > local_time then
        return self:do_pull(slot, remote, git_sha, "最新为准：云端较新", head)
    else
        return self:do_upload(slot, local_data, remote, git_sha, "最新为准：本机较新", head)
    end
end

function Core:start_latest()
    return self:_ui_action("latest", self._start_latest)
end

function Core:_resolve_conflict(side)
    local pending = self.pending
    if not pending then
        self:info("没有待处理的冲突", "请点「上传」或「下载」", "")
        return false
    end
    if not self:require_ready() then return false end
    if not self:require_config() then return false end
    local slot = self:current_slot()
    if tostring(pending.slot) ~= slot then
        self.pending = nil
        self:info("冲突针对的是其他档位", "当前档位已切换，请重新同步", "")
        return false
    end
    local local_data = self:read_local_slot(slot)
    local pending_local_extra = pending.local_extra_signature
        or self:compute_extra_signature({})
    if local_data.signature ~= pending.local_signature
        or local_data.extra_signature ~= pending_local_extra then
        self.pending = nil
        self:fail("本机存档已变化", "冲突产生后本机存档又发生了改动",
            "请重新点「上传」或「下载」")
        return false
    end
    local remote, git_sha, fetched, head = self:fetch_or_fail(slot)
    if not fetched then return false end
    local pending_remote_extra = pending.remote_extra_signature
        or self:compute_extra_signature({})
    if not remote or remote.signature ~= pending.remote_signature
        or self:remote_extra_signature(remote) ~= pending_remote_extra then
        self.pending = nil
        self:fail("云端存档已变化", "冲突产生后云端存档又发生了改动",
            "请重新点「上传」或「下载」")
        return false
    end
    if side == "local" then
        return self:do_upload(slot, local_data, remote, git_sha, "冲突选择：采用本机", head)
    elseif side == "remote" then
        return self:do_pull(slot, remote, git_sha, "冲突选择：采用云端", head)
    end
    self:fail("未知的冲突选择", tostring(side), "")
    return false
end

function Core:resolve_conflict(side)
    return self:_ui_action("resolve_" .. tostring(side), function()
        return self:_resolve_conflict(side)
    end)
end

function Core:refresh()
    return self:_ui_action("refresh", function() return true end)
end

function Core:get_ios_https()
    if self.ios_https then return self.ios_https end
    if type(self.ios_loader) ~= "function" then
        return nil, "未提供 iOS 网络桥接加载器"
    end
    local ok, bridge = pcall(self.ios_loader)
    if not ok or type(bridge) ~= "table" then
        self:log("ERROR loading lib/ios_https.lua: " .. tostring(bridge))
        return nil, "加载 lib/ios_https.lua 失败: " .. tostring(bridge)
    end
    self.ios_https = bridge
    return bridge
end

function Core:init(mod, version, json, ios_https)
    self.mod = mod
    self.version = version or "0.0.0"
    self.json = json or JSON
    if type(ios_https) == "function" then
        self.ios_loader = ios_https
        self.ios_https = nil
    else
        self.ios_https = ios_https
        self.ios_loader = nil
    end
    self.locked = false
    self.pending = nil
    self.busy = false
    self.action_co = nil
    self.action_name = nil
    self.worker = nil
    self.worker_req = nil
    self.worker_res = nil
    self.worker_init = nil
    self.req_seq = 0
    self.current_request_id = nil
    self.request_started_at = nil
    self._async_warned = false
    self.state = { version = 1, slots = {} }
    self.display = {}
    self:ensure_dir(self.BASE)
    self:load_config()
    self:load_state()
    self:refresh_display()
    local ok, msg = self:config_valid()
    if ok then
        self:info("就绪", "点「上传」或「下载」同步存档", "下载后请点「退出」并重新打开游戏")
    else
        self:info("尚未配置", tostring(msg), "请检查 save_sync/config.txt")
    end
    self:log("BalatroSaveSync " .. tostring(self.version) .. " loaded on " .. self:os_name()
        .. " (iOS bridge: " .. (self.ios_https and "preloaded" or "lazy") .. ")")
end

return Core
