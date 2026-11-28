-- Test-only stand-in for luci.jsonc (parse/stringify). NOT used on the router.
local M = {}
local NULL = setmetatable({}, {__tostring = function() return 'null' end})
M.NULL = NULL

local function skip_ws(s, i)
  while true do
    local c = s:sub(i, i)
    if c == ' ' or c == '\t' or c == '\n' or c == '\r' then i = i + 1 else return i end
  end
end

local function utf8_encode(cp)
  if cp < 0x80 then return string.char(cp)
  elseif cp < 0x800 then return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64)
  elseif cp < 0x10000 then
    return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
  else
    return string.char(0xF0 + math.floor(cp / 262144), 0x80 + math.floor(cp / 4096) % 64,
      0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
  end
end

local function parse_string(s, i)
  -- s[i] == '"'
  i = i + 1
  local out = {}
  while true do
    local c = s:sub(i, i)
    if c == '' then return nil end
    if c == '"' then return table.concat(out), i + 1 end
    if c == '\\' then
      local e = s:sub(i + 1, i + 1)
      local map = {['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t'}
      if map[e] then out[#out + 1] = map[e]; i = i + 2
      elseif e == 'u' then
        local h = s:sub(i + 2, i + 5)
        local cp = tonumber(h, 16)
        if not cp then return nil end
        i = i + 6
        -- surrogate pair
        if cp >= 0xD800 and cp <= 0xDBFF and s:sub(i, i + 1) == '\\u' then
          local h2 = s:sub(i + 2, i + 5)
          local lo = tonumber(h2, 16)
          if lo and lo >= 0xDC00 and lo <= 0xDFFF then
            cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
            i = i + 6
          end
        end
        out[#out + 1] = utf8_encode(cp)
      else return nil end
    else
      out[#out + 1] = c
      i = i + 1
    end
  end
end

local parse_value
parse_value = function(s, i)
  local c = s:sub(i, i)
  if c == '{' then
    local t = {}
    i = skip_ws(s, i + 1)
    if s:sub(i, i) == '}' then return t, i + 1 end
    while true do
      i = skip_ws(s, i)
      if s:sub(i, i) ~= '"' then return nil end
      local k
      k, i = parse_string(s, i)
      if not k then return nil end
      i = skip_ws(s, i)
      if s:sub(i, i) ~= ':' then return nil end
      local v
      v, i = parse_value(s, skip_ws(s, i + 1))
      if v == nil then return nil end
      t[k] = v
      i = skip_ws(s, i)
      local d = s:sub(i, i)
      if d == '}' then return t, i + 1 end
      if d ~= ',' then return nil end
      i = i + 1
    end
  elseif c == '[' then
    local t = {}
    i = skip_ws(s, i + 1)
    if s:sub(i, i) == ']' then return t, i + 1 end
    local n = 0
    while true do
      local v
      v, i = parse_value(s, skip_ws(s, i))
      if v == nil then return nil end
      n = n + 1
      t[n] = v
      i = skip_ws(s, i)
      local d = s:sub(i, i)
      if d == ']' then return t, i + 1 end
      if d ~= ',' then return nil end
      i = i + 1
    end
  elseif c == '"' then
    return parse_string(s, i)
  elseif s:sub(i, i + 3) == 'true' then return true, i + 4
  elseif s:sub(i, i + 4) == 'false' then return false, i + 5
  elseif s:sub(i, i + 3) == 'null' then return NULL, i + 4
  else
    local num = s:match('^%-?%d+%.?%d*[eE]?[%+%-]?%d*', i)
    if num and num ~= '' and num ~= '-' and num ~= '-.' then
      local n = tonumber(num)
      if n then return n, i + #num end
    end
    return nil
  end
end

local function strip_nulls(v)
  if type(v) ~= 'table' then return v end
  for k, x in pairs(v) do
    if x == NULL then v[k] = nil
    elseif type(x) == 'table' then strip_nulls(x) end
  end
  return v
end

function M.parse(s)
  if type(s) ~= 'string' then return nil end
  local v, i = parse_value(s, skip_ws(s, 1))
  if v == nil then return nil end
  i = skip_ws(s, i)
  if i <= #s then return nil end -- trailing garbage
  if v == NULL then return nil end
  return strip_nulls(v)
end

local function esc_str(s)
  return '"' .. s:gsub('[%c"\\]', function(c)
    if c == '"' then return '\\"' elseif c == '\\' then return '\\\\'
    elseif c == '\n' then return '\\n' elseif c == '\r' then return '\\r'
    elseif c == '\t' then return '\\t' elseif c == '\b' then return '\\b'
    elseif c == '\f' then return '\\f'
    else return string.format('\\u%04x', c:byte()) end
  end) .. '"'
end

local stringify_value
stringify_value = function(v)
  local tv = type(v)
  if tv == 'nil' or v == NULL then return 'null'
  elseif tv == 'boolean' then return v and 'true' or 'false'
  elseif tv == 'number' then
    if v == math.floor(v) and math.abs(v) < 1e15 then return string.format('%d', v) end
    return string.format('%.14g', v)
  elseif tv == 'string' then return esc_str(v)
  elseif tv == 'table' then
    local n = 0
    for k in pairs(v) do
      if type(k) ~= 'number' or k < 1 or k ~= math.floor(k) then n = -1 break end
      if k > n then n = k end
    end
    if n >= 0 then
      -- array (possibly sparse -> fill nils as null)
      local parts = {}
      for i = 1, n do parts[i] = stringify_value(v[i]) end
      return '[' .. table.concat(parts, ',') .. ']'
    else
      local keys = {}
      for k in pairs(v) do keys[#keys + 1] = k end
      table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
      local parts = {}
      for _, k in ipairs(keys) do
        parts[#parts + 1] = esc_str(tostring(k)) .. ':' .. stringify_value(v[k])
      end
      return '{' .. table.concat(parts, ',') .. '}'
    end
  end
  error('cannot serialize ' .. tv)
end

function M.stringify(v)
  if type(v) == 'table' then
    local count = 0
    for _ in pairs(v) do count = count + 1 end
    if count == 0 then return '[]' end
  end
  return stringify_value(v)
end

return M
