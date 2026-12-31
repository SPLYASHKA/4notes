local md = require("fournotes.markdown")
local store = require("fournotes.store")
local M = { slugify = md.slugify }
local configured_root
local id_style = "random"

local function root(buf)
  return store.root(configured_root, buf)
end

local function required_root(buf)
  local path = root(buf)
  if not path then
    error(
      "Укажите fournotes.setup({ root = ... }) или добавьте .marksman.toml в корень хранилища",
      0
    )
  end
  return path
end

local function create(path, opts)
  return store.create(path, opts, id_style)
end

function M.allocate(opts)
  return store.allocate(required_root(), opts or {}, id_style)
end

function M.create(opts)
  return create(required_root(), opts or {})
end

function M.get(id)
  local path = root()
  return path and store.get(path, id) or nil
end

function M.list()
  return store.list(required_root())
end

function M.current(buf)
  local path = root(buf)
  return path and store.current(path, buf) or nil
end

function M.expand(id)
  return store.expand(required_root(), id)
end

local function make_link(note, entries, label)
  local target = note.slug ~= "" and note.slug or note.id
  for _, other in ipairs(entries) do
    if other.id ~= note.id and (other.slug == target or other.id == target) then
      target = note.id
      break
    end
  end
  for _, other in ipairs(entries) do
    if other.id ~= note.id and other.slug == target then
      -- Even the ID is someone's title. Use an exact workspace-relative path.
      target = note.bundle and ("/notes/" .. note.id .. "/" .. note.id .. ".md") or ("/notes/" .. note.id .. ".md")
      break
    end
  end
  return md.link(target, label or note.title)
end

function M.link(id)
  local path = root()
  local note = path and store.get(path, id)
  return note and make_link(note, store.list(path)) or nil
end

function M.setup(opts)
  opts = opts or {}
  assert(opts.id_style == nil or opts.id_style == "random" or opts.id_style == "word", "id_style: random или word")
  id_style = opts.id_style or "random"
  if opts.root ~= nil then
    assert(type(opts.root) == "string" and opts.root ~= "", "root должен быть непустым путём")
    configured_root = store.canonical(vim.fs.normalize(vim.fn.fnamemodify(opts.root, ":p")))
  else
    configured_root = nil
  end
  require("fournotes.editor").setup({
    notes = M,
    root = root,
    required_root = required_root,
    create = create,
    make_link = make_link,
    normalize = opts.normalize ~= false,
    select = opts.select,
  })
end

return M
