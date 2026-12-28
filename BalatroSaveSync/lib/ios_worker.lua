-- LÖVE worker thread for iOS HTTPS.
--
-- Network requests must not block the main thread: iOS can kill an app whose
-- main thread is unresponsive for too long. The main Lua state sends requests
-- through a thread channel; this worker performs the synchronous Foundation
-- request on its own OS thread and sends the result back.

require "love.thread"

local init_channel = love.thread.getChannel("BalatroSaveSync_http_init")
local request_channel = love.thread.getChannel("BalatroSaveSync_http_req")
local response_channel = love.thread.getChannel("BalatroSaveSync_http_res")

local source = init_channel:demand()
local chunk, load_err = loadstring(source, "=BalatroSaveSync_ios_https")
if not chunk then
    response_channel:push({ fatal = "无法加载 ios_https 源码: " .. tostring(load_err) })
    return
end

local ok, bridge = pcall(chunk)
if not ok or type(bridge) ~= "table" or type(bridge.request) ~= "function" then
    response_channel:push({ fatal = "ios_https 初始化失败: " .. tostring(bridge) })
    return
end

while true do
    local request = request_channel:demand()
    if type(request) ~= "table" then
        break
    end
    if request.stop then
        break
    end

    local req_ok, status, body, headers = pcall(bridge.request, request.url, {
        method = request.method,
        headers = request.headers or {},
        data = request.data or "",
        timeout = request.timeout or 60,
    })
    if req_ok then
        response_channel:push({
            id = request.id,
            status = tonumber(status) or 0,
            body = tostring(body or ""),
            headers = headers or {},
        })
    else
        response_channel:push({
            id = request.id,
            status = 0,
            body = "iOS 网络工作线程错误: " .. tostring(status),
            headers = {},
        })
    end
end
