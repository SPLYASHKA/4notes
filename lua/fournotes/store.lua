local md = require("fournotes.markdown")
local uv = vim.uv
local M = {}
local alphabet = "abcdefghijklmnopqrstuvwxyz0123456789"
local id_length = 8
local word_attempts = 16

local function valid_id(id)
  return type(id) == "string" and #id == id_length and id:match("^[a-z0-9]+$") ~= nil
end

local function stat(path)
  local info, err, code = uv.fs_lstat(path)
  if not info and code ~= "ENOENT" then
    error(err, 0)
  end
  return info
end

local function paths(root, id)
  local base = vim.fs.joinpath(root, "notes", id)
  return base .. ".md", base, vim.fs.joinpath(base, id .. ".md")
end

local function entry(id, title, path, bundle)
  return { id = id, title = title, slug = md.slugify(title), path = path, bundle = bundle }
end

-- Neovim buffer names resolve symlinks (notably /var -> /private/var on macOS).
function M.canonical(path)
  local parent = vim.fs.dirname(path)
  local real = uv.fs_realpath(path)
  if real then
    return vim.fs.normalize(real)
  elseif not parent or parent == path then
    return path
  end
  return vim.fs.joinpath(M.canonical(parent), vim.fs.basename(path))
end

function M.root(configured, buf)
  if configured then
    return configured
  end
  local name = vim.api.nvim_buf_get_name(buf or 0)
  local start = name ~= "" and vim.fs.dirname(name) or vim.fn.getcwd()
  -- vim.fs.find also works for a not-yet-created note directory.
  local marker = vim.fs.find(".marksman.toml", { path = start, upward = true, type = "file" })[1]
  return marker and M.canonical(vim.fs.dirname(marker)) or nil
end

local function random_bytes(count)
  local bytes, err = uv.random(count)
  if not bytes then
    error(err, 0)
  end
  return bytes
end

local function random_index(count)
  local limit = 65536 - 65536 % count
  while true do
    local hi, lo = random_bytes(2):byte(1, 2)
    local value = hi * 256 + lo
    if value < limit then
      return value % count + 1
    end
  end
end

local function random_chars(count)
  local chars = {}
  while #chars < count do
    local bytes = random_bytes(count - #chars)
    for i = 1, #bytes do
      local byte = bytes:byte(i)
      if byte < 252 then -- rejection sampling: 252 is divisible by 36
        local index = byte % #alphabet + 1
        chars[#chars + 1] = alphabet:sub(index, index)
      end
    end
  end
  return table.concat(chars)
end

local function word_id()
  local words = require("fournotes.id_words")
  local word = words[random_index(#words)]
  local count = id_length - #word
  local offset = random_index(count + 1) - 1
  local filler = random_chars(count)
  return filler:sub(1, offset) .. word .. filler:sub(offset + 1)
end

local function read_title(path)
  local file, err = io.open(path, "rb")
  if not file then
    error(err, 0)
  end
  local text, read_err = file:read("*a")
  file:close()
  if not text then
    error(read_err, 0)
  end
  return md.title((text:gsub("\r\n", "\n")))
end

function M.get(root, id)
  if not valid_id(id) then
    return nil
  end
  local file, dir, nested = paths(root, id)
  local flat, folder = stat(file), stat(dir)
  local main = folder and folder.type == "directory" and stat(nested)
  flat = flat and flat.type == "file"
  main = main and main.type == "file"
  if flat and main then
    error("Две заметки с ID " .. id, 0)
  end
  local path = flat and file or main and nested
  if path then
    local title = read_title(path)
    if title then
      return entry(id, title, path, not flat)
    end
  end
end

function M.list(root)
  local notes = vim.fs.joinpath(root, "notes")
  local scan, err, code = uv.fs_scandir(notes)
  if not scan and code ~= "ENOENT" then
    error(err, 0)
  end
  local result, seen = {}, {}
  while scan do
    local name, kind = uv.fs_scandir_next(scan)
    if not name then
      break
    end
    local id = kind == "file" and name:match("^([a-z0-9]+)%.md$") or name
    if valid_id(id) and not seen[id] then
      seen[id] = true
      local note = M.get(root, id)
      if note then
        result[#result + 1] = note
      end
    end
  end
  table.sort(result, function(a, b)
    local a_title, b_title = vim.fn.tolower(a.title), vim.fn.tolower(b.title)
    return a_title == b_title and a.id < b.id or a_title < b_title
  end)
  return result
end

function M.current(root, buf)
  local name = vim.api.nvim_buf_get_name(buf or 0)
  local prefix = vim.fs.joinpath(root, "notes") .. "/"
  if name:sub(1, #prefix) == prefix then
    local relative = name:sub(#prefix + 1)
    local bundle = relative:match("^([a-z0-9]+)/")
    local note = M.get(root, bundle or relative:match("^([a-z0-9]+)%.md$"))
    if note and (not bundle or note.bundle) then
      return note
    end
  end
end

function M.allocate(root, opts, id_style)
  local title = opts.title
  if type(title) ~= "string" or title:find("[\r\n%z]") or vim.trim(title) == "" then
    error("Нужен непустой однострочный title", 0)
  end
  title = vim.trim(title)
  -- Validate the exact H1 we'll write. In particular, '#' alone does not
  -- produce a title, and optional ATX closing hashes aren't part of it.
  local heading = md.title("# " .. title .. "\n")
  if heading ~= title then
    error("title должен быть допустимым текстом заголовка H1", 0)
  end
  if opts.bundle ~= nil and type(opts.bundle) ~= "boolean" then
    error("bundle должен быть boolean", 0)
  end
  for attempt = 1, 128 do
    local id = id_style == "word" and attempt <= word_attempts and word_id() or random_chars(id_length)
    local file, dir, nested = paths(root, id)
    if not stat(file) and not stat(dir) then
      return entry(id, title, opts.bundle and nested or file, opts.bundle == true)
    end
  end
  error("Не удалось выделить свободный ID", 0)
end

function M.create(root, opts, id_style)
  local note = M.allocate(root, opts, id_style)
  local parent = vim.fs.dirname(note.path)
  vim.fn.mkdir(vim.fs.joinpath(root, "notes"), "p")
  if note.bundle then
    local ok, err = uv.fs_mkdir(parent, 493) -- 0755
    if not ok then
      error(err, 0)
    end
  end

  local fd, err = uv.fs_open(note.path, "wx", 420) -- 0644, no overwrite
  if not fd then
    if note.bundle then
      uv.fs_rmdir(parent)
    end
    error(err, 0)
  end
  local text = "# " .. note.title .. "\n"
  local written, write_err = uv.fs_write(fd, text, 0)
  local closed, close_err = uv.fs_close(fd)
  if written ~= #text or not closed then
    uv.fs_unlink(note.path)
    if note.bundle then
      uv.fs_rmdir(parent)
    end
    error(write_err or close_err or "Не удалось записать заметку полностью", 0)
  end
  return note
end

function M.expand(root, id)
  local note = M.get(root, id)
  if not note or note.bundle then
    return note
  end
  local _, dir, path = paths(root, id)
  local buf = vim.fn.bufnr(note.path)
  if vim.fn.bufnr(path) ~= -1 then
    error("Целевой путь уже связан с буфером: " .. path, 0)
  end
  local made, mkdir_err = uv.fs_mkdir(dir, 493)
  if not made then
    error(mkdir_err, 0)
  end
  local moved, move_err = uv.fs_rename(note.path, path)
  if not moved then
    uv.fs_rmdir(dir)
    error(move_err, 0)
  end
  if buf ~= -1 then
    local ok, err = pcall(vim.api.nvim_buf_set_name, buf, path)
    if not ok then
      if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_get_name(buf) == path then
        error(err, 0) -- BufFilePost failed, but the rename already happened.
      end
      local restored, restore_err = uv.fs_rename(path, note.path)
      if restored then
        uv.fs_rmdir(dir)
      end
      error(restore_err or err, 0)
    end
    -- Neovim may leave an unloaded alternate buffer with the old name.
    local old = vim.fn.bufnr(note.path)
    if old ~= -1 and not vim.api.nvim_buf_is_loaded(old) and not vim.bo[old].modified then
      vim.api.nvim_buf_delete(old, {})
    end
  end
  note.path, note.bundle = path, true
  return note
end

return M
