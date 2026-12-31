# 4notes.nvim

Markdown notes for Neovim 0.11+ with stable random IDs, titles taken from the first H1, and title-based wiki links. The files on disk are the source of truth; there is no separate index or database.

[Marksman](https://github.com/artempyanykh/marksman) handles navigation, completion, backlinks, and renaming. Without it, you can still create notes, pick them by title, and normalize wiki links.

## Setup

Add this repository to your `runtimepath` manually or with a plugin manager. 4notes uses Neovim's bundled Markdown Tree-sitter parser.

```lua
require("fournotes").setup({
  root = "~/math",  -- Optional: otherwise use the nearest parent with .marksman.toml
  normalize = true, -- Normalize wiki links when you type the closing bracket
  id_style = "random", -- Use "word" to embed a random word in new IDs
})

vim.keymap.set("n", "<leader>nf", "<cmd>FourNotesPick<cr>")
vim.keymap.set("n", "<leader>nl", "<cmd>FourNotesFromLink<cr>")
vim.keymap.set("x", "<leader>nl", "<Plug>(fournotes-from-selection)")
```

With `id_style = "word"`, each new ID starts as a random three- to five-letter word surrounded by random characters, for example `fox7k2qp`, `7kfox2qp`, or `7k2qpfox`. The ID is still eight characters long. If repeated collisions prevent a word-based ID, 4notes falls back to a fully random one. Existing IDs do not change.

The bundled words come from the [Electronic Frontier Foundation’s Short Wordlist #1](https://www.eff.org/files/2016/09/08/eff_short_wordlist_1.txt), licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The dice codes were stripped and the list was filtered to three- to five-letter ASCII words.

The picker calls `vim.ui.select` by default. To use a different picker or load one on demand, pass a function with the same signature via `setup({ select = fn })`.

If the current buffer is unnamed and `root` is unset, 4notes searches from the working directory. Configure Marksman separately. Here is an example `.marksman.toml` for the vault root:

```toml
[core]
title_from_heading = true

[completion.wiki]
style = "title-slug"

[code_action.create_missing_file]
enable = false  # Use 4notes to create missing notes with stable IDs.
```

```text
math/
├── .marksman.toml
└── notes/
    ├── a7k3xp9m.md
    └── c9m4kt7p/
        ├── c9m4kt7p.md
        └── diagram.png
```

## Commands

| Command | Action |
| --- | --- |
| `:FourNotesCreate [title]` | Create and open a note. Use `:FourNotesCreate!` to give it an attachment directory. Prompts for a title if omitted. |
| `:FourNotesPick [query]` | Pick a note by H1. An optional case-insensitive substring filters the list before it reaches the picker. |
| `:FourNotesExpand [id]` | Move a note into its own directory without changing its ID or losing unsaved buffer changes. Defaults to the current note. |
| `:FourNotesFromLink` | Create and open a note from the unresolved wiki link under the cursor, and update that link in the source buffer. Supports title links, not paths or heading anchors. |
| `<Plug>(fournotes-from-selection)` | Replace a single-line characterwise Visual selection with a link. Create a note from the selected text or link to a matching note if one already exists. |

Typing `[[Spectral Theorem]]` produces `[[spectral-theorem|Spectral Theorem]]`. Cyrillic works too: `[[Спектральная теорема]]` becomes `[[спектральная-теорема|Спектральная теорема]]`. Existing aliases, paths, and heading anchors are left alone. Normalization happens when you close a link in a Markdown buffer inside the vault; it does not rewrite files in bulk.

`:FourNotesFromLink` checks with Marksman when it is attached to the buffer. Without it, the command only checks notes in `notes/`.

## Lua API

```lua
local notes = require("fournotes")
local planned = notes.allocate({ title = "Spectral Theorem", bundle = false })
-- { id, title, slug, path, bundle }
```

- `allocate(opts)` picks an unused eight-character ID and returns its absolute path. It does not create or reserve anything, so check that the destination is still free before writing later.
- `create(opts)` allocates an ID, writes a note with an H1, and returns a record in the same format. Both methods require `title`; `bundle` defaults to `false`.
- `get(id)` reads a note from disk. `list()` returns notes sorted by title. Files without a nonempty H1 are not listed.
- `current([bufnr])` returns the note that owns a buffer, including buffers for attachments inside a note's directory. It defaults to the current buffer.
- `expand(id)` moves a note into its own directory and returns its updated record without changing its ID.
- `slugify(title)` applies Marksman's slug algorithm. `link(id)` builds a wiki link, using the ID or exact path if the title slug is empty or ambiguous among notes.

`get`, `current`, `expand`, and `link` return `nil` if the note is not found. The picker reads titles from disk, so H1 edits show up after you save. Write failures are reported as Lua errors.

## LuaTemplate integration

[LuaTemplate](https://github.com/SPLYASHKA/LuaTemplate) is an optional Neovim plugin for composing buffers from Lua templates. A template can call `fournotes.allocate()` to get an ID and a path, then let LuaTemplate set the filename and insert the content. This example leaves the buffer unsaved until you run `:write`:

```lua
return function(ctx)
  local note = require("fournotes").allocate({ title = "Spectral Theorem" })
  ctx.filename = note.path

  ctx:on_apply(function()
    vim.bo[ctx.bufnr].filetype = "markdown"
    vim.api.nvim_create_autocmd("BufWritePre", {
      buffer = ctx.bufnr,
      callback = function()
        if vim.api.nvim_buf_get_name(ctx.bufnr) == note.path then
          assert(not vim.uv.fs_lstat(note.path), "Note already exists: " .. note.path)
          vim.fn.mkdir(vim.fs.dirname(note.path), "p")
        end
        return true
      end,
    })
  end)

  return { "# " .. note.title, "", "Your notes go here." }
end
```

## Tests

```sh
nvim --headless -u NONE -c 'luafile tests/run.lua'
```

If `marksman` is on your `PATH`, the suite also uses the real language server to test link resolution and note creation from unresolved links.
