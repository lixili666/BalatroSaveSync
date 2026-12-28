-- BalatroSaveSync UI: upload, download and quick-exit shown on the main menu.
-- The mod page has one config tab with clipboard import.

local UI = {}
local M

local MAX_STATUS_CHARS = 42

UI.status = { text = "存档同步", kind = "info" }
UI.config_info = { repo = "仓库: 未配置", device = "设备: 未设置", backup = "备份上限: 10 个/档位" }

local function utf8_chunks(s)
    local chars = {}
    local i, n = 1, #s
    while i <= n do
        local b = s:byte(i)
        local len = 1
        if b >= 240 then
            len = 4
        elseif b >= 224 then
            len = 3
        elseif b >= 192 then
            len = 2
        end
        if i + len - 1 > n then len = 1 end
        chars[#chars + 1] = s:sub(i, i + len - 1)
        i = i + len
    end
    return chars
end

local function truncate(text, max_chars)
    local chars = utf8_chunks(tostring(text or ""))
    if #chars <= max_chars then
        return table.concat(chars)
    end
    return table.concat(chars, "", 1, max_chars) .. "..."
end

local function describe_status()
    local d = M and M.display
    if not d then return "存档同步" end
    if d.busy then return "存档同步：正在处理，请稍候……" end
    local title = tostring(d.title or "")
    local detail = tostring(d.detail or "")
    if detail == "" and d.hint ~= nil and d.hint ~= "" then
        detail = tostring(d.hint)
    end
    local text = title
    if detail ~= "" then
        text = (text ~= "" and (text .. "：") or "") .. detail
    end
    if text == "" then
        text = "就绪"
    end
    text = text:gsub("[%z\1-\31]+", " ")
    return truncate("存档同步：" .. text, MAX_STATUS_CHARS)
end

function UI.status_colour()
    local kind = M and M.display and M.display.kind
    if kind == "ok" then return G.C.GREEN end
    if kind == "warn" then return G.C.ORANGE end
    if kind == "error" then return G.C.RED end
    if kind == "info" then return G.C.BLUE end
    return G.C.UI.TEXT_LIGHT
end

function UI.uses_official_exit()
    local osname = "Unknown"
    if M and type(M.os_name) == "function" then
        local ok, value = pcall(M.os_name, M)
        if ok and type(value) == "string" then osname = value end
    elseif love and love.system and type(love.system.getOS) == "function" then
        local ok, value = pcall(love.system.getOS)
        if ok and type(value) == "string" then osname = value end
    end
    return osname ~= "iOS"
end

function UI.update_status()
    UI.status.text = describe_status()
    local d = M and M.display
    UI.status.kind = (d and d.busy) and "info" or (d and d.kind or "info")
    local c = d and d.config or {}
    local repo = (d and d.repo and d.repo ~= "") and d.repo or "未配置"
    UI.config_info.repo = "仓库: " .. repo
    UI.config_info.device = string.format("设备: %s  |  令牌: %s  |  平台: %s",
        (c.device and c.device ~= "" and c.device or "未设置"),
        (c.token_set and "已设置" or "未设置"),
        tostring(d and d.os or "?"))
    local limit = (M and type(M.get_backup_limit) == "function") and M:get_backup_limit() or 10
    if limit > 0 then
        UI.config_info.backup = string.format("备份上限: %d 个/档位", limit)
    else
        UI.config_info.backup = "备份上限: 不自动清理"
    end
end

local function contains_id(node, target)
    if type(node) ~= "table" then return false end
    if node.config and node.config.id == target then return true end
    if type(node.nodes) == "table" then
        for _, child in ipairs(node.nodes) do
            if contains_id(child, target) then return true end
        end
    end
    return false
end

local function make_button(label, colour, callback, minw)
    return UIBox_button({
        id = callback,
        label = { label },
        button = callback,
        colour = colour,
        col = true,
        minw = minw or 2.4,
        minh = 0.85,
        scale = 0.38,
    })
end

local function build_sync_row()
    local buttons = {
        make_button("上传", G.C.BLUE, "bss_main_upload", 2.6),
        { n = G.UIT.B, config = { w = 0.1, h = 0.1 } },
        make_button("下载", G.C.ORANGE, "bss_main_download", 2.6),
    }
    if not UI.uses_official_exit() then
        buttons[#buttons + 1] = { n = G.UIT.B, config = { w = 0.1, h = 0.1 } }
        buttons[#buttons + 1] = make_button("退出", G.C.RED, "bss_main_quit", 2.6)
    end
    return {
        n = G.UIT.R,
        config = {
            align = "cm",
            padding = 0.04,
            id = "bss_main_row",
        },
        nodes = {
            {
                n = G.UIT.R,
                config = { align = "cm", padding = 0.01 },
                nodes = {
                    {
                        n = G.UIT.T,
                        config = {
                            id = "bss_main_status",
                            text = UI.status.text,
                            scale = 0.34,
                            colour = UI.status_colour(),
                            shadow = true,
                            ref_table = UI.status,
                            ref_value = "text",
                            func = "bss_main_status",
                        },
                    },
                },
            },
            {
                n = G.UIT.R,
                config = { align = "cm", padding = 0.02 },
                nodes = buttons,
            },
        },
    }
end

UI.build_sync_row = build_sync_row

local function build_config_tab_impl()
    return {
        n = G.UIT.ROOT,
        config = { align = "cm", padding = 0.05, colour = G.C.CLEAR },
        nodes = {
            {
                n = G.UIT.R,
                config = { align = "cm", padding = 0.03 },
                nodes = {
                    {
                        n = G.UIT.T,
                        config = {
                            text = "存档同步配置",
                            scale = 0.45,
                            colour = G.C.WHITE,
                            shadow = true,
                        },
                    },
                },
            },
            {
                n = G.UIT.R,
                config = { align = "cm", padding = 0.02 },
                nodes = {
                    {
                        n = G.UIT.T,
                        config = {
                            text = UI.config_info.repo,
                            scale = 0.34,
                            colour = G.C.UI.TEXT_LIGHT,
                            shadow = true,
                            ref_table = UI.config_info,
                            ref_value = "repo",
                        },
                    },
                },
            },
            {
                n = G.UIT.R,
                config = { align = "cm", padding = 0.02 },
                nodes = {
                    {
                        n = G.UIT.T,
                        config = {
                            text = UI.config_info.device,
                            scale = 0.34,
                            colour = G.C.UI.TEXT_LIGHT,
                            shadow = true,
                            ref_table = UI.config_info,
                            ref_value = "device",
                        },
                    },
                },
            },
            {
                n = G.UIT.R,
                config = { align = "cm", padding = 0.02 },
                nodes = {
                    {
                        n = G.UIT.T,
                        config = {
                            text = UI.config_info.backup,
                            scale = 0.34,
                            colour = G.C.UI.TEXT_LIGHT,
                            shadow = true,
                            ref_table = UI.config_info,
                            ref_value = "backup",
                        },
                    },
                },
            },
            {
                n = G.UIT.R,
                config = { align = "cm", padding = 0.03 },
                nodes = {
                    {
                        n = G.UIT.T,
                        config = {
                            text = UI.status.text,
                            scale = 0.34,
                            colour = UI.status_colour(),
                            shadow = true,
                            ref_table = UI.status,
                            ref_value = "text",
                            func = "bss_main_status",
                        },
                    },
                },
            },
            {
                n = G.UIT.R,
                config = { align = "cm", padding = 0.04 },
                nodes = {
                    UIBox_button({
                        id = "bss_mod_import_config",
                        label = { "从剪贴板导入配置" },
                        button = "bss_mod_import_config",
                        colour = G.C.BLUE,
                        col = true,
                        minw = 4.7,
                        minh = 0.8,
                        scale = 0.38,
                    }),
                },
            },
            {
                n = G.UIT.R,
                config = { align = "cm", padding = 0.01 },
                nodes = {
                    {
                        n = G.UIT.T,
                        config = {
                            text = "复制完整配置文本/JSON、新 token 或 token=... 行后导入。",
                            scale = 0.24,
                            colour = G.C.UI.TEXT_INACTIVE,
                        },
                    },
                },
            },
            {
                n = G.UIT.R,
                config = { align = "cm", padding = 0.01 },
                nodes = {
                    {
                        n = G.UIT.T,
                        config = {
                            text = "只改备份数：复制 backup_limit=10 这一行导入（0 为不自动清理）。",
                            scale = 0.24,
                            colour = G.C.UI.TEXT_INACTIVE,
                        },
                    },
                },
            },
            {
                n = G.UIT.R,
                config = { align = "cm", padding = 0.01 },
                nodes = {
                    {
                        n = G.UIT.T,
                        config = {
                            text = "导入后回主菜单上传或下载；下载过存档后仍请退出并重新打开。",
                            scale = 0.24,
                            colour = G.C.UI.TEXT_INACTIVE,
                        },
                    },
                },
            },
        },
    }
end

function UI.build_config_tab()
    local ok, result = pcall(build_config_tab_impl)
    if ok then return result end
    if M and M.log then
        M:log("ERROR config tab build: " .. tostring(result))
    end
    return {
        n = G.UIT.ROOT,
        config = { align = "cm", padding = 0.05, colour = G.C.CLEAR },
        nodes = {
            {
                n = G.UIT.R,
                config = { align = "cm", padding = 0.03 },
                nodes = {
                    {
                        n = G.UIT.T,
                        config = {
                            text = "配置界面构建失败，请查看 save_sync/sync.log",
                            scale = 0.34,
                            colour = G.C.RED,
                            shadow = true,
                        },
                    },
                },
            },
        },
    }
end

function UI.install_main_menu_hook()
    if UI._main_menu_hooked then return true end
    if type(create_UIBox_main_menu_buttons) ~= "function" then return false end

    local original = create_UIBox_main_menu_buttons
    create_UIBox_main_menu_buttons = function()
        local menu = original()
        if type(menu) == "table" and not contains_id(menu, "bss_main_row") then
            local ok, err = pcall(function()
                local column = menu.nodes and menu.nodes[1]
                local nodes = column and column.nodes
                if type(nodes) == "table" then
                    table.insert(nodes, 1, build_sync_row())
                end
            end)
            if not ok and M and M.log then
                M:log("ERROR main menu hook: " .. tostring(err))
            end
        end
        return menu
    end
    UI._main_menu_hooked = true
    return true
end

local function install_official_exit_guard()
    if not (G and G.FUNCS) or not UI.uses_official_exit() then return end
    if UI._official_quit_wrapped then return end
    local original = G.FUNCS.quit
    if type(original) ~= "function" then return end
    G.FUNCS.quit = function(...)
        if M and M.busy then
            M:info("正在处理，请稍候", "完成后再退出", "")
            UI.update_status()
            return
        end
        return original(...)
    end
    UI._official_quit_wrapped = true
end

function UI.install(core, mod)
    M = core
    if mod then
        mod.extra_tabs = function()
            return {
                {
                    label = "配置",
                    tab_definition_function = function()
                        UI.update_status()
                        return UI.build_config_tab()
                    end,
                },
            }
        end
    end

    M.on_update = function()
        UI.update_status()
    end

    local function register(name, fn)
        G.FUNCS[name] = function()
            local ok, err = pcall(fn)
            if not ok and M and M.log then
                M:log("ERROR UI callback " .. tostring(name) .. ": " .. tostring(err))
            end
            UI.update_status()
        end
    end

    register("bss_main_upload", function() M:start_push() end)
    register("bss_main_download", function() M:start_pull() end)
    register("bss_mod_import_config", function()
        if M.busy then
            M:info("正在处理，请稍候", "完成后再导入配置", "")
            return
        end
        local ok, err = pcall(M._paste_config, M)
        if not ok then
            M:fail("配置导入失败", tostring(err), "请检查剪贴板内容")
        end
        M:refresh_display()
    end)
    register("bss_main_quit", function()
        if M.busy then
            M:info("正在处理，请稍候", "完成后再退出", "")
            return
        end
        -- On the iOS repack love.event.quit() can leave the app on a black
        -- screen instead of closing it. Exit the process directly there.
        if M:os_name() == "iOS" then
            M:log("iOS quick exit")
            local ok, err = pcall(os.exit, 0)
            if ok then return end
            if M and M.log then
                M:log("ERROR os.exit: " .. tostring(err))
            end
        end
        if G and G.FUNCS and type(G.FUNCS.quit) == "function" then
            G.FUNCS.quit()
        else
            love.event.quit()
        end
    end)
    G.FUNCS["bss_main_status"] = function(node)
        node.config.colour = UI.status_colour()
    end

    install_official_exit_guard()
    UI.update_status()
    UI.install_main_menu_hook()
    if not UI._main_menu_hooked and G and G.E_MANAGER and type(Event) == "function" then
        G.E_MANAGER:add_event(Event({
            trigger = "immediate",
            blocking = false,
            blockable = false,
            func = function()
                return UI.install_main_menu_hook()
            end,
        }))
    end
end

return UI
