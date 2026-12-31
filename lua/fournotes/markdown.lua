local M = {}
local punctuation = require("fournotes.punctuation")

local function is_punctuation(cp)
  local lo, hi = 1, #punctuation
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    local range = punctuation[mid]
    if cp < range[1] then
      hi = mid - 1
    elseif cp > range[2] then
      lo = mid + 1
    else
      return true
    end
  end
  return false
end

local function is_space(cp)
  return cp == 0x20
    or (cp >= 9 and cp <= 13)
    or cp == 0x85
    or cp == 0xA0
    or cp == 0x1680
    or (cp >= 0x2000 and cp <= 0x200A)
    or cp == 0x2028
    or cp == 0x2029
    or cp == 0x202F
    or cp == 0x205F
    or cp == 0x3000
end

function M.slugify(title)
  local chars = vim.fn.split(title, "\\zs")
  local first = 1
  while chars[first] and is_space(vim.fn.char2nr(chars[first])) do
    first = first + 1
  end

  -- Marksman Misc.fs, String.Slug: punctuation ends a chunk, but only
  -- whitespace or an ASCII hyphen requests a separator between chunks.
  local out, separator, state = {}, false, 0
  for i = first, #chars do
    local char = chars[i]
    local cp = vim.fn.char2nr(char)
    local sep = char == "-" or is_space(cp)
    if sep then
      separator = true
    end
    if not sep and not is_punctuation(cp) then
      if separator and state == 2 then
        out[#out + 1] = "-"
        separator = false
      end
      state = 1
      out[#out + 1] = cp <= 0xFFFF and vim.fn.tolower(char) or char
    elseif state == 1 then
      state = 2
    end
  end
  return table.concat(out)
end

local h1_query

function M.title(text)
  text = text:gsub("^\239\187\191", "")
  h1_query = h1_query
    or vim.treesitter.query.parse(
      "markdown",
      [[
    (atx_heading (atx_h1_marker)) @title
    (setext_heading (setext_h1_underline)) @title
  ]]
    )
  local tree = vim.treesitter.get_string_parser(text, "markdown"):parse()[1]
  for _, node in h1_query:iter_captures(tree:root(), text) do
    local content = node:field("heading_content")[1]
    if content then
      local title = vim.trim(vim.treesitter.get_node_text(content, text))
      if node:type() == "atx_heading" then
        title = title:gsub("[ \t]+#+$", "")
      end
      if title ~= "" then
        return title
      end
    end
    return nil
  end
end

function M.link(target, label)
  label = label:gsub("[\r\n]+", " "):gsub("%]", "\\]")
  return "[[" .. target .. "|" .. label .. "]]"
end

function M.explicit(target)
  return target:match("^%.?%./")
    or target:match("^/")
    or target:lower():match("%.markdown$")
    or target:lower():match("%.md$")
    or target:match("^[^%s]+/[^%s]+$")
end

function M.decode(target)
  return (target:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

function M.links(line)
  local offset = 1
  return function()
    while true do
      local first = line:find("[[", offset, true)
      if not first then
        return
      end
      offset = first + 2
      local escaped = line:sub(1, first - 1):match("(\\+)$")
      if not escaped or #escaped % 2 == 0 then
        local pipe, close
        for i = offset, #line do
          local char = line:sub(i, i)
          if char == "|" and not pipe and line:sub(i - 1, i - 1) ~= "\\" then
            pipe = i
          elseif char == "]" and line:sub(i - 1, i - 1) ~= "\\" then
            if line:sub(i + 1, i + 1) == "]" then
              close = i
            end
            break
          elseif char == "[" and not pipe then
            break
          end
        end
        if close then
          local target = line:sub(offset, (pipe or close) - 1)
          local label = pipe and line:sub(pipe + 1, close - 1) or nil
          offset = close + 2
          local doc, heading = target:match("^([^#]*)#(.*)$")
          -- Columns are zero-based, end-exclusive byte offsets.
          return {
            first = first - 1,
            last = close + 1,
            source = line:sub(first, close + 1),
            target = target,
            doc = doc or target,
            label = label,
            heading = heading,
          }
        end
      end
    end
  end
end

return M
