-- nvim --headless -u NONE -c 'luafile tests/run.lua'
vim.opt.runtimepath:prepend(vim.fn.getcwd())
vim.cmd("filetype on")
local api = vim.api
local notes = require("fournotes")
local root = vim.fn.tempname()
local uv = vim.uv
local function eq(expected, actual)
  assert(vim.deep_equal(expected, actual), ("expected %s, got %s"):format(vim.inspect(expected), vim.inspect(actual)))
end

local function write(path, lines)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  eq(0, vim.fn.writefile(lines, path))
end

local function edit(path)
  vim.cmd.edit({ args = { path }, mods = { hide = true } })
end

local function finish(ok, err)
  vim.fn.delete(root, "rf")
  if ok then
    print("4notes: OK")
    vim.cmd("qa!")
  else
    io.stderr:write(err .. "\n")
    vim.cmd("cquit 1")
  end
end

local tests = coroutine.create(function()
  write(root .. "/.marksman.toml", { "[core]", "title_from_heading = true" })
  notes.setup({ root = root })
  local canonical = uv.fs_realpath(root)
  eq("спектральная-теорема", notes.slugify("Спектральная теорема"))
  eq("ёлка-кафе", notes.slugify("\194\160Ёлка, — КАФЕ!\194\160"))
  eq("aб-cd", notes.slugify("A_Б  C+D"))
  eq("a🙂-b", notes.slugify("A🙂 - B"))
  eq("", notes.slugify("— #!"))
  eq("é", notes.slugify("É"))

  local ghost = notes.allocate({ title = "Черновик", bundle = true })
  eq(nil, uv.fs_stat(ghost.path))
  eq(nil, uv.fs_stat(vim.fs.dirname(ghost.path)))
  eq(nil, notes.get(ghost.id))
  write(root .. "/notes/aaaaaaaa.md", { "```md", "# Not a title", "```", "# Сначала ###", "# Второй H1" })
  vim.fn.mkdir(root .. "/notes/bbbbbbbb", "p")
  local random, calls = uv.random, 0
  uv.random = function(n)
    local byte = calls
    calls = calls + 1
    return string.rep(string.char(byte), n)
  end
  local allocated = notes.allocate({ title = "Без записи" })
  uv.random = random
  eq("cccccccc", allocated.id)
  eq(nil, uv.fs_stat(allocated.path))

  notes.setup({ root = root, id_style = "word" })
  local function with_random(mock, fn)
    uv.random = mock
    local ok, result = pcall(fn)
    uv.random = random
    assert(ok, result)
    return result
  end

  local function word_bytes(offsets)
    local chunks = {}
    for _, offset in ipairs(offsets) do
      vim.list_extend(chunks, { "\0\0", string.char(0, offset), string.char(0, 1, 2, 3) })
    end
    return function(n)
      local chunk = table.remove(chunks, 1)
      assert(chunk and #chunk == n, "unexpected random request")
      return chunk
    end
  end

  for offset, id in pairs({ [0] = "acidabcd", [2] = "abacidcd", [4] = "abcdacid" }) do
    eq(
      id,
      with_random(word_bytes({ offset }), function()
        return notes.allocate({ title = "ID со словом" }).id
      end)
    )
  end

  write(root .. "/notes/acidabcd.md", { "# Занятый ID" })
  with_random(word_bytes({ 0, 2 }), function()
    vim.cmd("FourNotesCreate ID со словом")
    eq("abacidcd", notes.current().id)
  end)

  vim.fn.mkdir(root .. "/notes/acidaaaa", "p")
  local fallback = with_random(function(n)
    return string.rep(n == 8 and "\3" or "\0", n)
  end, function()
    return notes.allocate({ title = "Запасной ID" })
  end)
  eq("dddddddd", fallback.id)
  notes.setup({ root = root })

  eq("Сначала", notes.get("aaaaaaaa").title)
  write(root .. "/notes/setext01.md", { "Заголовок Setext", "================" })
  write(root .. "/notes/noh1here.md", { "## Не H1" })
  eq("Заголовок Setext", notes.get("setext01").title)
  eq(nil, notes.get("noh1here"))

  local title = "Спектральная теорема"
  local dest = notes.create({ title = title })
  assert(dest.id:match("^[a-z0-9]+$") and #dest.id == 8)
  eq(dest, notes.get(dest.id))
  local target_link = "[[спектральная-теорема|Спектральная теорема]]"
  eq(target_link, notes.link(dest.id))
  edit(dest.path)
  eq(dest, notes.current())
  api.nvim_buf_set_lines(0, 1, -1, false, { "unsaved" })
  local oldbuf = api.nvim_get_current_buf()
  vim.cmd("FourNotesExpand")
  local expanded = notes.current()
  eq(dest.id, expanded.id)
  eq(true, expanded.bundle)
  eq(oldbuf, api.nvim_get_current_buf())
  eq(true, vim.bo.modified)
  eq(nil, uv.fs_stat(dest.path))
  eq({ "# " .. title }, vim.fn.readfile(expanded.path))
  eq(target_link, notes.link(dest.id))
  eq(expanded, notes.expand(dest.id))
  local attachment = vim.fs.dirname(expanded.path) .. "/images/example.txt"
  write(attachment, { "attachment" })
  edit(attachment)
  eq(expanded, notes.current())
  notes.setup()
  eq(expanded, notes.current())

  -- Picker formats H1, filters on a Cyrillic query and opens the choice.
  local select = vim.ui.select
  vim.ui.select = function(entries, opts, callback)
    eq(1, #entries)
    eq(title, opts.format_item(entries[1]))
    callback(entries[1])
  end
  vim.cmd("FourNotesPick СПЕКТРАЛЬНАЯ")
  vim.ui.select = select
  eq(expanded.path, api.nvim_buf_get_name(0))

  local src = notes.create({ title = "Источник" })
  edit(src.path)
  eq("markdown", vim.bo.filetype)
  eq(canonical, vim.fs.dirname(vim.fs.dirname(src.path)))
  local function input(keys)
    api.nvim_input(keys)
    coroutine.yield()
  end
  input("o[[Спектральная теорема]]!")
  eq(target_link .. "!", api.nvim_get_current_line())
  input("?<Esc>")
  eq(target_link .. "!?", api.nvim_get_current_line())
  vim.cmd.undo()
  eq({ "# Источник" }, api.nvim_buf_get_lines(0, 0, -1, false))
  input("o`[[Код в строке]]`<Esc>")
  eq("`[[Код в строке]]`", api.nvim_get_current_line())
  input("o```<CR>[[Код в блоке]]<CR>```<Esc>")
  eq("[[Код в блоке]]", api.nvim_buf_get_lines(0, 3, 4, false)[1])
  input("o[[Часть#Раздел]] [[Уже|Алиас]] [[./doc.md]]<Esc>")
  eq("[[Часть#Раздел]] [[Уже|Алиас]] [[./doc.md]]", api.nvim_get_current_line())

  -- Simulate a pairing plugin moving across both pre-existing brackets.
  input("o[[]]<Esc>0lliС парными скобками<Right><Right><Esc>")
  eq("[[с-парными-скобками|С парными скобками]]", api.nvim_get_current_line())

  input("o[[Новая заметка]]<Esc>")
  local source_buf = api.nvim_get_current_buf()
  vim.cmd("FourNotesFromLink")
  local created = notes.current()
  eq("Новая заметка", created.title)
  eq("[[новая-заметка|Новая заметка]]", api.nvim_buf_get_lines(source_buf, -2, -1, false)[1])
  edit(src.path)
  api.nvim_win_set_cursor(0, { api.nvim_buf_line_count(0), 2 })
  local before = #notes.list()
  vim.cmd("FourNotesFromLink")
  eq(before, #notes.list())
  eq(src.id, notes.current().id)

  vim.keymap.set("x", "Q", "<Plug>(fournotes-from-selection)")
  input("oДо Выделенный текст После<Esc>0wv2eQ")
  eq("До [[выделенный-текст|Выделенный текст]] После", api.nvim_get_current_line())
  local another = notes.create({ title = title })
  eq("[[" .. another.id .. "|" .. title .. "]]", notes.link(another.id))

  if vim.fn.executable("marksman") == 1 then
    -- Verify actual Marksman resolution, not only the expected slug spelling.
    local id_link = notes.link(another.id)
    write(another.path, { "# Новый заголовок" })
    write(root .. "/other.md", { "# Внешний документ" })
    write(src.path, {
      "# Источник",
      target_link,
      id_link,
      "[[внешний-документ]]",
      "[[запрос-к-серверу|Запрос к серверу]]",
    })
    vim.cmd("edit!")
    local lsp_id = vim.lsp.start({ name = "marksman", cmd = { "marksman", "server" }, root_dir = canonical })
    assert(lsp_id, "could not start Marksman")
    local client = vim.lsp.get_client_by_id(lsp_id)
    assert(
      vim.wait(5000, function()
        return client.initialized
      end),
      "Marksman did not initialize"
    )
    local function destinations(row)
      local response = client:request_sync("textDocument/definition", {
        textDocument = { uri = vim.uri_from_fname(src.path) },
        position = { line = row, character = 3 },
      }, 5000, 0)
      assert(response and not response.err, vim.inspect(response))
      local result = response.result or {}
      if result.uri or result.targetUri then
        result = { result }
      end
      return vim.tbl_map(function(location)
        return vim.uri_to_fname(location.uri or location.targetUri)
      end, result)
    end
    assert(vim.tbl_contains(destinations(1), expanded.path), "Cyrillic slug did not resolve")
    assert(vim.tbl_contains(destinations(2), another.path), "ID did not resolve")
    api.nvim_win_set_cursor(0, { 4, 2 })
    vim.cmd("FourNotesFromLink")
    api.nvim_win_set_cursor(0, { 5, 2 })
    vim.cmd("FourNotesFromLink")
    assert(
      vim.wait(5000, function()
        return notes.current().id ~= src.id
      end),
      "unresolved Marksman link did not create a note"
    )
    eq("Запрос к серверу", notes.current().title)
    eq(before + 3, #notes.list())
    client:stop(true)
  end
end)

local function step()
  local ok, err = coroutine.resume(tests)
  if not ok then
    finish(false, debug.traceback(tests, err))
  elseif coroutine.status(tests) == "dead" then
    finish(true)
  else
    vim.defer_fn(step, 40)
  end
end
vim.schedule(step)
