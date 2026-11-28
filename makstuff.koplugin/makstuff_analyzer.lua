--[[--
Per-picture luminance analyzer and selective compositor for KOReader BlitBuffers.

Given two renders of the same page:
  - `buf_norm`: rendered with `invert_images = false` (original image pixels;
    will appear INVERTED on screen once KOReader applies dark mode inversion).
  - `buf_inv`:  rendered with `invert_images = true` (pre-inverted image pixels;
    will appear AS-IS on screen once KOReader applies dark mode inversion).

Because text, backgrounds, margins, and CSS elements are identical in both
buffers while every image pixel differs (no 8-bit value v satisfies v == 255-v),
the pixel difference mask isolates every picture on the page with pixel-level
precision.

We group differing pixels into connected components on a coarse grid (one
component per picture), compute each picture's average luminance in `buf_norm`,
and for any picture that is primarily dark (`mean_luminance < threshold`), we
copy its differing pixels from `buf_inv` into `buf_norm` so it renders as-is in
dark mode. Primarily light pictures stay as `buf_norm` so dark mode inverts
them cleanly.
--]]

local ffi = require("ffi")

local Analyzer = {}

-- Coarse grid cell size in pixels for connected-component segmentation.
local CELL_SIZE = 8
-- Sampling stride during the discovery pass (2 = check every 2nd pixel in x/y).
local SAMPLE_STEP = 2
-- Ultra-thin images (e.g. horizontal divider rules) stay inverted in dark mode.
local MIN_THIN_SIDE = 12
-- Luminance >= this in buf_norm on outer borders is treated as white pillarbox/letterbox margin
-- (e.g. SVG cover sidebars) and left in buf_norm so it turns black in dark mode.
local WHITE_MARGIN_LUM = 248

local function shouldAnalyzeSize(bw, bh, min_dim)
    if min_dim <= 0 then
        return true
    end
    local thin_limit = math.min(MIN_THIN_SIDE, min_dim)
    return (bw >= min_dim or bh >= min_dim) and bw >= thin_limit and bh >= thin_limit
end

local function trimWhiteMarginsBB8(data_n, data_i, stride_n, stride_i, x0, y0, x1, y1)
    local function colIsWhite(x)
        for y = y0, y1, 2 do
            local vn = data_n[y * stride_n + x]
            if vn ~= data_i[y * stride_i + x] and vn < WHITE_MARGIN_LUM then
                return false
            end
        end
        return true
    end
    while x0 <= x1 and colIsWhite(x0) do x0 = x0 + 1 end
    while x1 >= x0 and colIsWhite(x1) do x1 = x1 - 1 end
    if x0 > x1 then return x0, y0, x1, y1 end

    local function rowIsWhite(y)
        local rn = y * stride_n
        local ri = y * stride_i
        for x = x0, x1, 2 do
            local vn = data_n[rn + x]
            if vn ~= data_i[ri + x] and vn < WHITE_MARGIN_LUM then
                return false
            end
        end
        return true
    end
    while y0 <= y1 and rowIsWhite(y0) do y0 = y0 + 1 end
    while y1 >= y0 and rowIsWhite(y1) do y1 = y1 - 1 end
    return x0, y0, x1, y1
end

local function trimWhiteMarginsRGB32(data_n, data_i, stride_n, stride_i, x0, y0, x1, y1)
    local function colIsWhite(x)
        local xoff = x * 4
        for y = y0, y1, 2 do
            local on = y * stride_n + xoff
            local oi = y * stride_i + xoff
            local rn, gn, bn = data_n[on], data_n[on + 1], data_n[on + 2]
            if rn ~= data_i[oi] or gn ~= data_i[oi + 1] or bn ~= data_i[oi + 2] then
                if (77 * rn + 150 * gn + 29 * bn) < WHITE_MARGIN_LUM * 256 then
                    return false
                end
            end
        end
        return true
    end
    while x0 <= x1 and colIsWhite(x0) do x0 = x0 + 1 end
    while x1 >= x0 and colIsWhite(x1) do x1 = x1 - 1 end
    if x0 > x1 then return x0, y0, x1, y1 end

    local function rowIsWhite(y)
        local rn_row = y * stride_n
        local ri_row = y * stride_i
        for x = x0, x1, 2 do
            local on = rn_row + x * 4
            local oi = ri_row + x * 4
            local rn, gn, bn = data_n[on], data_n[on + 1], data_n[on + 2]
            if rn ~= data_i[oi] or gn ~= data_i[oi + 1] or bn ~= data_i[oi + 2] then
                if (77 * rn + 150 * gn + 29 * bn) < WHITE_MARGIN_LUM * 256 then
                    return false
                end
            end
        end
        return true
    end
    while y0 <= y1 and rowIsWhite(y0) do y0 = y0 + 1 end
    while y1 >= y0 and rowIsWhite(y1) do y1 = y1 - 1 end
    return x0, y0, x1, y1
end

local function trimWhiteMarginsGeneric(buf_norm, buf_inv, x0, y0, x1, y1)
    local function colIsWhite(x)
        for y = y0, y1, 2 do
            local vn = buf_norm:getPixel(x, y):getColor8().v
            if vn ~= buf_inv:getPixel(x, y):getColor8().v and vn < WHITE_MARGIN_LUM then
                return false
            end
        end
        return true
    end
    while x0 <= x1 and colIsWhite(x0) do x0 = x0 + 1 end
    while x1 >= x0 and colIsWhite(x1) do x1 = x1 - 1 end
    if x0 > x1 then return x0, y0, x1, y1 end

    local function rowIsWhite(y)
        for x = x0, x1, 2 do
            local vn = buf_norm:getPixel(x, y):getColor8().v
            if vn ~= buf_inv:getPixel(x, y):getColor8().v and vn < WHITE_MARGIN_LUM then
                return false
            end
        end
        return true
    end
    while y0 <= y1 and rowIsWhite(y0) do y0 = y0 + 1 end
    while y1 >= y0 and rowIsWhite(y1) do y1 = y1 - 1 end
    return x0, y0, x1, y1
end

local TYPE_BB8 = 1
local TYPE_BBRGB32 = 5

local function resolveBufferTypes(Blitbuffer)
    if Blitbuffer then
        if Blitbuffer.TYPE_BB8 then TYPE_BB8 = Blitbuffer.TYPE_BB8 end
        if Blitbuffer.TYPE_BBRGB32 then TYPE_BBRGB32 = Blitbuffer.TYPE_BBRGB32 end
    end
end

--- Fast path for TYPE_BB8 (8-bit grayscale, 1 byte per pixel, 0=black, 255=white).
local function processBB8(buf_norm, buf_inv, threshold, min_dim)
    local w = tonumber(buf_norm.w)
    local h = tonumber(buf_norm.h)
    local stride_n = tonumber(buf_norm.stride)
    local stride_i = tonumber(buf_inv.stride)
    local data_n = ffi.cast("uint8_t *", buf_norm.data)
    local data_i = ffi.cast("uint8_t *", buf_inv.data)

    local gw = math.ceil(w / CELL_SIZE)
    local gh = math.ceil(h / CELL_SIZE)
    local grid_n = gw * gh

    -- Flat arrays (1-indexed) for coarse grid stats.
    local cell_cnt = {}
    local cell_lum = {}

    -- Pass 1: Sample differing pixels into coarse grid cells.
    local any_diff = false
    for y = 0, h - 1, SAMPLE_STEP do
        local row_n = y * stride_n
        local row_i = y * stride_i
        local cy = math.floor(y / CELL_SIZE)
        local cy_off = cy * gw
        for x = 0, w - 1, SAMPLE_STEP do
            local vn = data_n[row_n + x]
            if vn ~= data_i[row_i + x] then
                local idx = cy_off + math.floor(x / CELL_SIZE) + 1
                cell_cnt[idx] = (cell_cnt[idx] or 0) + 1
                cell_lum[idx] = (cell_lum[idx] or 0) + vn
                any_diff = true
            end
        end
    end

    if not any_diff then
        return 0, 0
    end

    -- Pass 2: 4-connected components on active coarse cells (BFS).
    local visited = {}
    local queue = {}
    local pictures_total = 0
    local pictures_kept_as_is = 0

    for start_idx = 1, grid_n do
        if cell_cnt[start_idx] and not visited[start_idx] then
            visited[start_idx] = true
            local q_head, q_tail = 1, 1
            queue[1] = start_idx

            local min_cx, max_cx = gw, 0
            local min_cy, max_cy = gh, 0
            local comp_cnt = 0
            local comp_lum = 0

            while q_head <= q_tail do
                local cur = queue[q_head]
                q_head = q_head + 1

                local zero_idx = cur - 1
                local cx = zero_idx % gw
                local cy = math.floor(zero_idx / gw)

                if cx < min_cx then min_cx = cx end
                if cx > max_cx then max_cx = cx end
                if cy < min_cy then min_cy = cy end
                if cy > max_cy then max_cy = cy end

                comp_cnt = comp_cnt + cell_cnt[cur]
                comp_lum = comp_lum + cell_lum[cur]

                -- 4-connected neighbors
                if cx > 0 then
                    local nb = cur - 1
                    if cell_cnt[nb] and not visited[nb] then
                        visited[nb] = true
                        q_tail = q_tail + 1
                        queue[q_tail] = nb
                    end
                end
                if cx + 1 < gw then
                    local nb = cur + 1
                    if cell_cnt[nb] and not visited[nb] then
                        visited[nb] = true
                        q_tail = q_tail + 1
                        queue[q_tail] = nb
                    end
                end
                if cy > 0 then
                    local nb = cur - gw
                    if cell_cnt[nb] and not visited[nb] then
                        visited[nb] = true
                        q_tail = q_tail + 1
                        queue[q_tail] = nb
                    end
                end
                if cy + 1 < gh then
                    local nb = cur + gw
                    if cell_cnt[nb] and not visited[nb] then
                        visited[nb] = true
                        q_tail = q_tail + 1
                        queue[q_tail] = nb
                    end
                end
            end

            pictures_total = pictures_total + 1

            local x0 = min_cx * CELL_SIZE
            local y0 = min_cy * CELL_SIZE
            local x1 = math.min(w - 1, (max_cx + 1) * CELL_SIZE - 1)
            local y1 = math.min(h - 1, (max_cy + 1) * CELL_SIZE - 1)
            local bw = x1 - x0 + 1
            local bh = y1 - y0 + 1

            -- Only keep dark pictures as-is if they meet the minimum size.
            -- Tiny inline icons/math (smaller than min_dim) stay inverted so
            -- black-on-transparent glyphs remain visible on dark pages.
            local mean_lum = comp_lum / comp_cnt
            if shouldAnalyzeSize(bw, bh, min_dim) and mean_lum < threshold then
                pictures_kept_as_is = pictures_kept_as_is + 1
                -- Trim pure-white outer pillarbox/letterbox bars (e.g. SVG cover sidebars)
                -- so they stay in buf_norm and render black in dark mode.
                local tx0, ty0, tx1, ty1 = trimWhiteMarginsBB8(data_n, data_i, stride_n, stride_i, x0, y0, x1, y1)
                -- Pass 3: Copy only differing pixels from buf_inv into buf_norm.
                for y = ty0, ty1 do
                    local row_n = y * stride_n
                    local row_i = y * stride_i
                    for x = tx0, tx1 do
                        local vn = data_n[row_n + x]
                        local vi = data_i[row_i + x]
                        if vn ~= vi then
                            data_n[row_n + x] = vi
                        end
                    end
                end
            end
        end
    end

    return pictures_total, pictures_kept_as_is
end

--- Fast path for TYPE_BBRGB32 (32-bit RGBA, 4 bytes per pixel: r, g, b, alpha).
local function processBBRGB32(buf_norm, buf_inv, threshold, min_dim)
    local w = tonumber(buf_norm.w)
    local h = tonumber(buf_norm.h)
    local stride_n = tonumber(buf_norm.stride)
    local stride_i = tonumber(buf_inv.stride)
    local data_n = ffi.cast("uint8_t *", buf_norm.data)
    local data_i = ffi.cast("uint8_t *", buf_inv.data)

    local gw = math.ceil(w / CELL_SIZE)
    local gh = math.ceil(h / CELL_SIZE)
    local grid_n = gw * gh

    local cell_cnt = {}
    local cell_lum = {}

    local any_diff = false
    for y = 0, h - 1, SAMPLE_STEP do
        local row_n = y * stride_n
        local row_i = y * stride_i
        local cy = math.floor(y / CELL_SIZE)
        local cy_off = cy * gw
        for x = 0, w - 1, SAMPLE_STEP do
            local off_n = row_n + x * 4
            local off_i = row_i + x * 4
            local rn = data_n[off_n]
            local gn = data_n[off_n + 1]
            local bn = data_n[off_n + 2]
            if rn ~= data_i[off_i] or gn ~= data_i[off_i + 1] or bn ~= data_i[off_i + 2] then
                -- ITU-R BT.601 luminance in [0, 255]
                local lum = math.floor((77 * rn + 150 * gn + 29 * bn) / 256)
                local idx = cy_off + math.floor(x / CELL_SIZE) + 1
                cell_cnt[idx] = (cell_cnt[idx] or 0) + 1
                cell_lum[idx] = (cell_lum[idx] or 0) + lum
                any_diff = true
            end
        end
    end

    if not any_diff then
        return 0, 0
    end

    local visited = {}
    local queue = {}
    local pictures_total = 0
    local pictures_kept_as_is = 0

    for start_idx = 1, grid_n do
        if cell_cnt[start_idx] and not visited[start_idx] then
            visited[start_idx] = true
            local q_head, q_tail = 1, 1
            queue[1] = start_idx

            local min_cx, max_cx = gw, 0
            local min_cy, max_cy = gh, 0
            local comp_cnt = 0
            local comp_lum = 0

            while q_head <= q_tail do
                local cur = queue[q_head]
                q_head = q_head + 1

                local zero_idx = cur - 1
                local cx = zero_idx % gw
                local cy = math.floor(zero_idx / gw)

                if cx < min_cx then min_cx = cx end
                if cx > max_cx then max_cx = cx end
                if cy < min_cy then min_cy = cy end
                if cy > max_cy then max_cy = cy end

                comp_cnt = comp_cnt + cell_cnt[cur]
                comp_lum = comp_lum + cell_lum[cur]

                if cx > 0 then
                    local nb = cur - 1
                    if cell_cnt[nb] and not visited[nb] then
                        visited[nb] = true
                        q_tail = q_tail + 1
                        queue[q_tail] = nb
                    end
                end
                if cx + 1 < gw then
                    local nb = cur + 1
                    if cell_cnt[nb] and not visited[nb] then
                        visited[nb] = true
                        q_tail = q_tail + 1
                        queue[q_tail] = nb
                    end
                end
                if cy > 0 then
                    local nb = cur - gw
                    if cell_cnt[nb] and not visited[nb] then
                        visited[nb] = true
                        q_tail = q_tail + 1
                        queue[q_tail] = nb
                    end
                end
                if cy + 1 < gh then
                    local nb = cur + gw
                    if cell_cnt[nb] and not visited[nb] then
                        visited[nb] = true
                        q_tail = q_tail + 1
                        queue[q_tail] = nb
                    end
                end
            end

            pictures_total = pictures_total + 1

            local x0 = min_cx * CELL_SIZE
            local y0 = min_cy * CELL_SIZE
            local x1 = math.min(w - 1, (max_cx + 1) * CELL_SIZE - 1)
            local y1 = math.min(h - 1, (max_cy + 1) * CELL_SIZE - 1)
            local bw = x1 - x0 + 1
            local bh = y1 - y0 + 1

            local mean_lum = comp_lum / comp_cnt
            if shouldAnalyzeSize(bw, bh, min_dim) and mean_lum < threshold then
                pictures_kept_as_is = pictures_kept_as_is + 1
                local tx0, ty0, tx1, ty1 = trimWhiteMarginsRGB32(data_n, data_i, stride_n, stride_i, x0, y0, x1, y1)
                for y = ty0, ty1 do
                    local row_n = y * stride_n
                    local row_i = y * stride_i
                    for x = tx0, tx1 do
                        local off_n = row_n + x * 4
                        local off_i = row_i + x * 4
                        local rn, gn, bn = data_n[off_n], data_n[off_n + 1], data_n[off_n + 2]
                        local ri, gi, bi = data_i[off_i], data_i[off_i + 1], data_i[off_i + 2]
                        if rn ~= ri or gn ~= gi or bn ~= bi then
                            data_n[off_n] = ri
                            data_n[off_n + 1] = gi
                            data_n[off_n + 2] = bi
                            data_n[off_n + 3] = data_i[off_i + 3]
                        end
                    end
                end
            end
        end
    end

    return pictures_total, pictures_kept_as_is
end

--- Generic fallback using BlitBuffer:getPixel / setPixel for any other pixel format.
local function processGeneric(buf_norm, buf_inv, threshold, min_dim)
    local w = tonumber(buf_norm.w)
    local h = tonumber(buf_norm.h)

    local gw = math.ceil(w / CELL_SIZE)
    local gh = math.ceil(h / CELL_SIZE)
    local grid_n = gw * gh

    local cell_cnt = {}
    local cell_lum = {}

    local any_diff = false
    for y = 0, h - 1, SAMPLE_STEP do
        local cy = math.floor(y / CELL_SIZE)
        local cy_off = cy * gw
        for x = 0, w - 1, SAMPLE_STEP do
            local pn = buf_norm:getPixel(x, y):getColor8().v
            local pi = buf_inv:getPixel(x, y):getColor8().v
            if pn ~= pi then
                local idx = cy_off + math.floor(x / CELL_SIZE) + 1
                cell_cnt[idx] = (cell_cnt[idx] or 0) + 1
                cell_lum[idx] = (cell_lum[idx] or 0) + pn
                any_diff = true
            end
        end
    end

    if not any_diff then
        return 0, 0
    end

    local visited = {}
    local queue = {}
    local pictures_total = 0
    local pictures_kept_as_is = 0

    for start_idx = 1, grid_n do
        if cell_cnt[start_idx] and not visited[start_idx] then
            visited[start_idx] = true
            local q_head, q_tail = 1, 1
            queue[1] = start_idx

            local min_cx, max_cx = gw, 0
            local min_cy, max_cy = gh, 0
            local comp_cnt = 0
            local comp_lum = 0

            while q_head <= q_tail do
                local cur = queue[q_head]
                q_head = q_head + 1

                local zero_idx = cur - 1
                local cx = zero_idx % gw
                local cy = math.floor(zero_idx / gw)

                if cx < min_cx then min_cx = cx end
                if cx > max_cx then max_cx = cx end
                if cy < min_cy then min_cy = cy end
                if cy > max_cy then max_cy = cy end

                comp_cnt = comp_cnt + cell_cnt[cur]
                comp_lum = comp_lum + cell_lum[cur]

                if cx > 0 then
                    local nb = cur - 1
                    if cell_cnt[nb] and not visited[nb] then
                        visited[nb] = true
                        q_tail = q_tail + 1
                        queue[q_tail] = nb
                    end
                end
                if cx + 1 < gw then
                    local nb = cur + 1
                    if cell_cnt[nb] and not visited[nb] then
                        visited[nb] = true
                        q_tail = q_tail + 1
                        queue[q_tail] = nb
                    end
                end
                if cy > 0 then
                    local nb = cur - gw
                    if cell_cnt[nb] and not visited[nb] then
                        visited[nb] = true
                        q_tail = q_tail + 1
                        queue[q_tail] = nb
                    end
                end
                if cy + 1 < gh then
                    local nb = cur + gw
                    if cell_cnt[nb] and not visited[nb] then
                        visited[nb] = true
                        q_tail = q_tail + 1
                        queue[q_tail] = nb
                    end
                end
            end

            pictures_total = pictures_total + 1

            local x0 = min_cx * CELL_SIZE
            local y0 = min_cy * CELL_SIZE
            local x1 = math.min(w - 1, (max_cx + 1) * CELL_SIZE - 1)
            local y1 = math.min(h - 1, (max_cy + 1) * CELL_SIZE - 1)
            local bw = x1 - x0 + 1
            local bh = y1 - y0 + 1

            local mean_lum = comp_lum / comp_cnt
            if shouldAnalyzeSize(bw, bh, min_dim) and mean_lum < threshold then
                pictures_kept_as_is = pictures_kept_as_is + 1
                local tx0, ty0, tx1, ty1 = trimWhiteMarginsGeneric(buf_norm, buf_inv, x0, y0, x1, y1)
                for y = ty0, ty1 do
                    for x = tx0, tx1 do
                        local cn = buf_norm:getPixel(x, y)
                        local ci = buf_inv:getPixel(x, y)
                        if cn:getColor8().v ~= ci:getColor8().v then
                            buf_norm:setPixel(x, y, ci)
                        end
                    end
                end
            end
        end
    end

    return pictures_total, pictures_kept_as_is
end

--- Composite `buf_norm` (in-place) with `buf_inv` on a per-picture basis.
-- @param buf_norm BlitBuffer rendered with invert_images = false
-- @param buf_inv  BlitBuffer rendered with invert_images = true
-- @param opts     table: { threshold = 128, min_image_size = 48, Blitbuffer = Blitbuffer }
-- @return number pictures_total, number pictures_kept_as_is
function Analyzer.compositeSmartInvert(buf_norm, buf_inv, opts)
    opts = opts or {}
    local threshold = opts.threshold or 128
    local min_dim = opts.min_image_size or 48
    resolveBufferTypes(opts.Blitbuffer)

    local bb_type = buf_norm.getType and buf_norm:getType() or nil
    if bb_type == TYPE_BB8 then
        return processBB8(buf_norm, buf_inv, threshold, min_dim)
    elseif bb_type == TYPE_BBRGB32 then
        return processBBRGB32(buf_norm, buf_inv, threshold, min_dim)
    else
        return processGeneric(buf_norm, buf_inv, threshold, min_dim)
    end
end

return Analyzer
