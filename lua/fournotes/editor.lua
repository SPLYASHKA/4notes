local md = require("fournotes.markdown")
local store = require("fournotes.store")
local api = vim.api
local M = {}
local pending = api.nvim_create_namespace("fournotes-normalize")

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "4notes" })
end

local function guard(fn)
  return function(...)
    local ok, err = pcall(fn, ...)
    if not ok then
      notify(tostring(err), vim.log.levels.ERROR)
    end
  end
end

local function open(note)
  vim.cmd.edit({ args = { note.path }, mods = { hide = true } })
end

local ignored = {
  code_span = true,
  fenced_code_block = true,
  indented_code_block = true,
  minus_metadata = true,
  plus_metadata = true,
  html_block = true,
}

local function in_prose(buf, row, col)
  local parser = vim.treesitter.get_parser(buf, "markdown")
  parser:parse({ row, row + 1 })
  local node = vim.treesitter.get_node({ bufnr = buf, pos = { row, col }, ignore_injections = false })
  while node do
    if ignored[node:type()] then
      return false
    end
    node = node:parent()
  end
  return true
end

local function set_link(buf, row, col, source, replacement)
  if source == replacement or not api.nvim_buf_is_loaded(buf) or not vim.bo[buf].modifiable then
    return
  end
  local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
  if not line or line:sub(col + 1, col + #source) ~= source then
    return
  end
  local win = api.nvim_get_current_win()
  local cursor = api.nvim_win_get_buf(win) == buf and api.nvim_win_get_cursor(win) or nil
  api.nvim_buf_set_text(buf, row, col, row, col + #source, { replacement })
  if cursor and cursor[1] == row + 1 then
    local end_col = col + #source
    local at_last_bracket = cursor[2] == end_col - 1 and source:sub(-2) == "]]" and api.nvim_get_mode().mode == "n"
    if cursor[2] >= end_col or at_last_bracket then
      api.nvim_win_set_cursor(win, { row + 1, cursor[2] + #replacement - #source })
    end
  end
end

local function setup_normalization(group, root)
  local last_insert = {}

  local function normalize(buf, row, prefix, edited_at)
    if prefix:sub(-2) ~= "]]" then
      return
    end
    for link in md.links(prefix) do
      if
        link.last == #prefix
        and (not edited_at or (edited_at >= link.first and edited_at < link.last - 2))
        and not link.label
        and not link.heading
        and not md.explicit(link.target)
      then
        local slug = md.slugify(link.target)
        local path = root(buf)
        local name = api.nvim_buf_get_name(buf)
        if slug == "" or slug == link.target or not path or name:sub(1, #path + 1) ~= path .. "/" then
          return
        end
        local mark = api.nvim_buf_set_extmark(buf, pending, row, link.first, { right_gravity = false })
        vim.schedule(guard(function()
          if not api.nvim_buf_is_loaded(buf) then
            return
          end
          local pos = api.nvim_buf_get_extmark_by_id(buf, pending, mark, {})
          api.nvim_buf_del_extmark(buf, pending, mark)
          if #pos == 0 or not in_prose(buf, pos[1], pos[2]) then
            return
          end
          if api.nvim_get_current_buf() == buf then
            -- Keep the closing bracket and the normalization in one undo step.
            pcall(vim.cmd.undojoin)
          end
          set_link(buf, pos[1], pos[2], link.source, md.link(slug, link.target))
        end))
        return
      end
    end
  end

  api.nvim_create_autocmd("InsertCharPre", {
    group = group,
    callback = function(event)
      if vim.bo[event.buf].filetype ~= "markdown" then
        return
      end
      local row, col = unpack(api.nvim_win_get_cursor(0))
      if vim.v.char == "]" then
        normalize(event.buf, row - 1, api.nvim_get_current_line():sub(1, col) .. "]")
      else
        last_insert[event.buf] = { row, col }
      end
    end,
  })

  -- Pairing plugins can move over an existing closing bracket instead of
  -- inserting one. Only consider the link we've edited in this insert session.
  api.nvim_create_autocmd({ "CursorMovedI", "InsertLeave" }, {
    group = group,
    callback = function(event)
      local edited = last_insert[event.buf]
      if event.event == "InsertLeave" then
        last_insert[event.buf] = nil
      end
      if not edited then
        return
      end
      local row, col = unpack(api.nvim_win_get_cursor(0))
      if row == edited[1] then
        local end_col = event.event == "InsertLeave" and col + 1 or col
        normalize(event.buf, row - 1, api.nvim_get_current_line():sub(1, end_col), edited[2])
      end
    end,
  })
end

local function found_locally(target, entries)
  target = md.decode(target)
  local slug = md.slugify(target)
  for _, note in ipairs(entries) do
    if note.slug == slug or note.id == target then
      return true
    end
  end
  return false
end

local function from_link(ctx)
  local buf, win = api.nvim_get_current_buf(), api.nvim_get_current_win()
  local root = ctx.required_root(buf)
  local row, col = unpack(api.nvim_win_get_cursor(win))
  local line = api.nvim_get_current_line()
  for link in md.links(line) do
    if col >= link.first and col < link.last and in_prose(buf, row - 1, link.first) then
      if link.doc == "" or link.heading or md.explicit(link.doc) then
        return notify(
          "Создание поддерживается для ссылок на названия заметок без пути или якоря"
        )
      end
      local tick = api.nvim_buf_get_changedtick(buf)
      local function finish(resolved)
        if not api.nvim_buf_is_loaded(buf) or api.nvim_buf_get_changedtick(buf) ~= tick then
          return
        end
        local entries = store.list(root)
        if resolved or found_locally(link.doc, entries) then
          return notify("Ссылка уже разрешена")
        end
        if not vim.bo[buf].modifiable then
          error("Буфер недоступен для записи", 0)
        end
        local title = link.label and link.label ~= "" and link.label or md.decode(link.doc)
        title = title:gsub("\\%]", "]")
        local note = store.create(root, { title = title })
        set_link(buf, row - 1, link.first, link.source, ctx.make_link(note, entries, title))
        if api.nvim_get_current_buf() == buf then
          open(note)
        end
      end

      for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf, name = "marksman" })) do
        if client:supports_method("textDocument/definition", buf) then
          local encoding = client.offset_encoding
          local params = vim.lsp.util.make_position_params(win, encoding)
          params.position.character = vim.str_utfindex(line, encoding, link.first + 2)
          if
            client:request(
              "textDocument/definition",
              params,
              guard(function(err, result)
                if err then
                  error(err.message or "Marksman не смог проверить ссылку", 0)
                end
                finish(type(result) == "table" and next(result) ~= nil)
              end),
              buf
            )
          then
            return
          end
        end
      end
      finish(false)
      return
    end
  end
  notify("Под курсором нет вики-ссылки")
end

local function from_selection(ctx)
  local mode = vim.fn.mode()
  if mode ~= "v" then
    return notify("Выделите название посимвольно на одной строке")
  end
  local buf = api.nvim_get_current_buf()
  local root = ctx.required_root(buf)
  local a, b = vim.fn.getpos("v"), vim.fn.getpos(".")
  local opts = { type = mode, exclusive = vim.o.selection == "exclusive" }
  local region = vim.fn.getregionpos(a, b, opts)
  if #region ~= 1 then
    return notify("Выделите название на одной строке")
  end
  local start = region[1][1]
  local row, col = start[2] - 1, start[3] - 1
  local source = vim.fn.getregion(a, b, opts)[1]
  if not source or vim.trim(source) == "" or not vim.bo[buf].modifiable then
    return notify("Нужно непустое выделение в редактируемом буфере")
  end
  local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
  if not line or line:sub(col + 1, col + #source) ~= source or not in_prose(buf, row, col) then
    return notify("Выделите текст, а не код или виртуальные пробелы")
  end
  local entries = store.list(root)
  local title, note = vim.trim(source), nil
  local slug = md.slugify(title)
  for _, item in ipairs(entries) do
    if item.title == title or (slug ~= "" and item.slug == slug) then
      if note then
        return notify(
          "Несколько заметок с таким названием; выберите нужную через FourNotesPick"
        )
      end
      note = item
    end
  end
  note = note or store.create(root, { title = title })
  vim.cmd.normal({ args = { "\27" }, bang = true })
  set_link(buf, row, col, source, ctx.make_link(note, entries, source))
end

function M.setup(ctx)
  local notes = ctx.notes
  api.nvim_create_user_command(
    "FourNotesCreate",
    guard(function(cmd)
      local root = ctx.required_root()
      local function create(title)
        open(store.create(root, { title = title, bundle = cmd.bang }))
      end
      if cmd.args ~= "" then
        create(cmd.args)
      else
        vim.ui.input(
          { prompt = "Название заметки: " },
          guard(function(title)
            if title and vim.trim(title) ~= "" then
              create(title)
            end
          end)
        )
      end
    end),
    { nargs = "*", bang = true, desc = "Создать заметку (! — с папкой)" }
  )

  api.nvim_create_user_command(
    "FourNotesPick",
    guard(function(cmd)
      local query = vim.fn.tolower(vim.trim(cmd.args))
      local entries = vim.tbl_filter(function(note)
        return vim.fn.tolower(note.title):find(query, 1, true) ~= nil
      end, notes.list())
      if #entries == 0 then
        return notify("Заметки не найдены")
      end
      local select = ctx.select or vim.ui.select
      select(
        entries,
        {
          prompt = "Заметки",
          format_item = function(note)
            return (note.title:gsub("%s+", " "))
          end,
        },
        guard(function(note)
          if note then
            open(note)
          end
        end)
      )
    end),
    { nargs = "*", desc = "Выбрать заметку по H1" }
  )

  api.nvim_create_user_command(
    "FourNotesExpand",
    guard(function(cmd)
      local current = cmd.args == "" and notes.current()
      local id = current and current.id or cmd.args
      if not notes.expand(id) then
        notify("Заметка не найдена", vim.log.levels.WARN)
      end
    end),
    { nargs = "?", desc = "Преобразовать заметку в папочную" }
  )

  api.nvim_create_user_command(
    "FourNotesFromLink",
    guard(function()
      from_link(ctx)
    end),
    { desc = "Создать заметку из вики-ссылки под курсором" }
  )

  vim.keymap.set(
    "x",
    "<Plug>(fournotes-from-selection)",
    guard(function()
      from_selection(ctx)
    end),
    { desc = "Создать заметку из выделенного текста" }
  )

  local group = api.nvim_create_augroup("FourNotes", { clear = true })
  if ctx.normalize then
    setup_normalization(group, ctx.root)
  end
end

return M
