-- Experimental iOS HTTPS bridge for BalatroSaveSync.
--
-- Balatro's mobile repacks do not ship libcurl, so SMODS.https has no usable
-- backend on iOS. This module talks to Foundation through LuaJIT's FFI using
-- NSURLConnection's synchronous API. It is only used when love.system.getOS()
-- returns "iOS"; the PC path keeps using SMODS.https.
--
-- This code cannot be exercised by the author on real iOS hardware. It is
-- deliberately defensive: any FFI failure is caught and reported as a normal
-- request error instead of propagating into the game loop.

local M = {}

local ffi_ok, ffi = pcall(require, "ffi")
M.ffi_available = ffi_ok and ffi ~= nil
if not ffi_ok then
    M.reason = "LuaJIT FFI 不可用: " .. tostring(ffi)
    return M
end

local initialized = false
local init_error = nil
local objc
local classes = {}
local sels = {}
local msg = {}

local function init_runtime()
    if initialized then
        return init_error == nil, init_error
    end
    initialized = true

    local ok, err = pcall(function()
        local cdef_ok, cdef_err = pcall(ffi.cdef, [[
            typedef void* bss_id;
            typedef void* bss_sel;
            bss_id objc_getClass(const char* name);
            bss_sel sel_registerName(const char* name);
            bss_id objc_msgSend(bss_id receiver, bss_sel op, ...);
        ]])
        if not cdef_ok and not tostring(cdef_err):match("redefin") then
            error(tostring(cdef_err))
        end

        objc = ffi.C
        local symbol_ok, symbol_err = pcall(function()
            return objc.objc_getClass, objc.sel_registerName, objc.objc_msgSend
        end)
        if not symbol_ok then
            objc = ffi.load("/usr/lib/libobjc.A.dylib")
            symbol_ok, symbol_err = pcall(function()
                return objc.objc_getClass, objc.sel_registerName, objc.objc_msgSend
            end)
        end
        if not symbol_ok then
            objc = ffi.load("objc")
            symbol_ok, symbol_err = pcall(function()
                return objc.objc_getClass, objc.sel_registerName, objc.objc_msgSend
            end)
        end
        if not symbol_ok then
            error("无法加载 Objective-C 运行时: " .. tostring(symbol_err))
        end

        local get_class = ffi.cast("bss_id (*)(const char*)", objc.objc_getClass)
        local register_name = ffi.cast("bss_sel (*)(const char*)", objc.sel_registerName)

        msg.id0 = ffi.cast("bss_id (*)(bss_id, bss_sel)", objc.objc_msgSend)
        msg.id1 = ffi.cast("bss_id (*)(bss_id, bss_sel, bss_id)", objc.objc_msgSend)
        msg.id1_str = ffi.cast("bss_id (*)(bss_id, bss_sel, const char*)", objc.objc_msgSend)
        msg.id_data = ffi.cast("bss_id (*)(bss_id, bss_sel, const char*, unsigned long)", objc.objc_msgSend)
        msg.void0 = ffi.cast("void (*)(bss_id, bss_sel)", objc.objc_msgSend)
        msg.void1 = ffi.cast("void (*)(bss_id, bss_sel, bss_id)", objc.objc_msgSend)
        msg.void2 = ffi.cast("void (*)(bss_id, bss_sel, bss_id, bss_id)", objc.objc_msgSend)
        msg.void_double = ffi.cast("void (*)(bss_id, bss_sel, double)", objc.objc_msgSend)
        msg.str0 = ffi.cast("const char* (*)(bss_id, bss_sel)", objc.objc_msgSend)
        msg.ptr0 = ffi.cast("const void* (*)(bss_id, bss_sel)", objc.objc_msgSend)
        msg.ulong0 = ffi.cast("unsigned long (*)(bss_id, bss_sel)", objc.objc_msgSend)
        msg.long0 = ffi.cast("long (*)(bss_id, bss_sel)", objc.objc_msgSend)
        msg.sync = ffi.cast("bss_id (*)(bss_id, bss_sel, bss_id, bss_id*, bss_id*)", objc.objc_msgSend)

        local function class(name)
            local ptr = get_class(name)
            if ptr == nil then
                error("缺少 Objective-C 类 " .. name)
            end
            return ptr
        end

        classes.NSString = class("NSString")
        classes.NSURL = class("NSURL")
        classes.NSMutableURLRequest = class("NSMutableURLRequest")
        classes.NSData = class("NSData")
        classes.NSURLConnection = class("NSURLConnection")
        classes.NSAutoreleasePool = class("NSAutoreleasePool")

        local function sel(name)
            local ptr = register_name(name)
            if ptr == nil then
                error("缺少 Objective-C selector " .. name)
            end
            return ptr
        end

        sels.alloc = sel("alloc")
        sels.init = sel("init")
        sels.drain = sel("drain")
        sels.release = sel("release")
        sels.stringWithUTF8String = sel("stringWithUTF8String:")
        sels.URLWithString = sel("URLWithString:")
        sels.initWithURL = sel("initWithURL:")
        sels.setHTTPMethod = sel("setHTTPMethod:")
        sels.setValueForKey = sel("setValue:forHTTPHeaderField:")
        sels.setHTTPBody = sel("setHTTPBody:")
        sels.setTimeout = sel("setTimeoutInterval:")
        sels.dataWithBytesLength = sel("dataWithBytes:length:")
        sels.sendSync = sel("sendSynchronousRequest:returningResponse:error:")
        sels.length = sel("length")
        sels.bytes = sel("bytes")
        sels.statusCode = sel("statusCode")
        sels.allHeaderFields = sel("allHeaderFields")
        sels.keyEnumerator = sel("keyEnumerator")
        sels.nextObject = sel("nextObject")
        sels.objectForKey = sel("objectForKey:")
        sels.localizedDescription = sel("localizedDescription")
        sels.UTF8String = sel("UTF8String")
    end)

    if not ok then
        init_error = tostring(err)
        return false, init_error
    end
    return true
end

local function nsstring(value)
    local obj = msg.id1_str(classes.NSString, sels.stringWithUTF8String, tostring(value))
    if obj == nil then error("NSString 创建失败") end
    return obj
end

local function nsurl(value)
    local url_obj = msg.id1(classes.NSURL, sels.URLWithString, nsstring(value))
    if url_obj == nil then error("无效 URL") end
    return url_obj
end

local function request_impl(url, options)
    options = options or {}
    local pool = msg.id0(classes.NSAutoreleasePool, sels.alloc)
    pool = msg.id0(pool, sels.init)

    local request
    local response = ffi.new("bss_id[1]")
    local error_obj = ffi.new("bss_id[1]")

    local ok, status, body, response_headers = pcall(function()
        request = msg.id0(classes.NSMutableURLRequest, sels.alloc)
        request = msg.id1(request, sels.initWithURL, nsurl(url))
        if request == nil then error("NSMutableURLRequest 创建失败") end

        msg.void1(request, sels.setHTTPMethod, nsstring(options.method or "GET"))
        local timeout = tonumber(options.timeout) or 60
        msg.void_double(request, sels.setTimeout, timeout)

        for key, value in pairs(options.headers or {}) do
            msg.void2(request, sels.setValueForKey,
                nsstring(value), nsstring(key))
        end
        local data = options.data
        if type(data) == "string" and #data > 0 then
            local nsdata = msg.id_data(classes.NSData, sels.dataWithBytesLength, data, #data)
            if nsdata == nil then error("NSData 创建失败") end
            msg.void1(request, sels.setHTTPBody, nsdata)
        end

        local response_data = msg.sync(classes.NSURLConnection, sels.sendSync,
            request, response, error_obj)
        if response_data == nil and error_obj[0] ~= nil then
            local description = msg.id0(error_obj[0], sels.localizedDescription)
            local text = "请求失败"
            if description ~= nil then
                local cstr = msg.str0(description, sels.UTF8String)
                if cstr ~= nil then text = ffi.string(cstr) end
            end
            error(text)
        end
        if response_data == nil then
            error("请求失败")
        end

        local status_code = 0
        if response[0] ~= nil then
            status_code = tonumber(msg.long0(response[0], sels.statusCode)) or 0
        end
        local out = ""
        local len = tonumber(msg.ulong0(response_data, sels.length)) or 0
        if len > 0 then
            local ptr = msg.ptr0(response_data, sels.bytes)
            if ptr ~= nil then out = ffi.string(ptr, len) end
        end

        local headers = {}
        local headers_ok = pcall(function()
            if response[0] ~= nil then
                local header_dict = msg.id0(response[0], sels.allHeaderFields)
                if header_dict ~= nil then
                    local enumerator = msg.id0(header_dict, sels.keyEnumerator)
                    if enumerator ~= nil then
                        while true do
                            local key_obj = msg.id0(enumerator, sels.nextObject)
                            if key_obj == nil then break end
                            local value_obj = msg.id1(header_dict, sels.objectForKey, key_obj)
                            if value_obj ~= nil then
                                local key_ptr = msg.str0(key_obj, sels.UTF8String)
                                local value_ptr = msg.str0(value_obj, sels.UTF8String)
                                if key_ptr ~= nil and value_ptr ~= nil then
                                    headers[ffi.string(key_ptr)] = ffi.string(value_ptr)
                                end
                            end
                        end
                    end
                end
            end
        end)
        if not headers_ok then headers = {} end
        return status_code, out, headers
    end)

    if request ~= nil and request ~= ffi.NULL then
        pcall(msg.void0, request, sels.release)
    end
    if pool ~= nil and pool ~= ffi.NULL then
        pcall(msg.void0, pool, sels.drain)
    end

    if not ok then
        return 0, tostring(status), {}
    end
    return status, body, response_headers or {}
end

--- Synchronous request. Returns the same (status, body, headers) shape as
--- SMODS.https.request. On any bridge failure status is 0 and body is an error.
function M.request(url, options)
    local ready, err = init_runtime()
    if not ready then
        return 0, "iOS 网络层不可用: " .. tostring(err), {}
    end
    local normalized = {
        method = options and options.method or "GET",
        data = options and options.data or "",
        timeout = options and options.timeout or 60,
        headers = {},
    }
    if options and options.headers then
        for key, value in pairs(options.headers) do
            normalized.headers[tostring(key)] = tostring(value)
        end
    end
    local ok, status, body, headers = pcall(request_impl, url, normalized)
    if not ok then
        return 0, "iOS 网络桥接错误: " .. tostring(status), {}
    end
    return status, body, headers or {}
end

return M
