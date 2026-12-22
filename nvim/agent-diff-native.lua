-- Agent Diff for Neovim in a terminal: reviews the files an agent changed, as inline diffs in the real buffers.
-- Trigger: bin/agent-diff writes "<base-tree> <current-tree>" to .git/agent-diff/review.
-- vscode-neovim uses agent-diff.lua instead.
if vim.g.vscode then
  return
end

local api, uv = vim.api, vim.uv
local ns = api.nvim_create_namespace("agent-diff")
local group = api.nvim_create_augroup("agent-diff", {})

local repos = {} -- { top, file, seen, pending, watcher }
local scans = 0 -- git calls of discover() that still run
local generation = 0 -- drops results of a discover() for an old folder

local files = {} -- { top, rel, status, base, buf, hunks, ours }
local pos = 1
local tab -- the review has its own tab page, so your window layout stays

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = "Agent Diff" })
end

local function git(top, ...)
  local r = vim.system({ "git", "-C", top, ... }):wait()
  return r.code == 0 and r.stdout or nil, r.stderr
end

-- ── Repos ────────────────────────────────────────────────────────────────

-- Changes each time bin/agent-diff replaces the review file.
local function stamp(file)
  local s = uv.fs_stat(file)
  return s and ("%d:%d:%d"):format(s.ino, s.mtime.sec, s.mtime.nsec)
end

local function on_event(repo)
  local now = stamp(repo.file)
  if not now or now == repo.seen then
    return
  end
  repo.seen, repo.pending = now, true
  -- Only a message: you can be typing when the agent stops.
  notify(("Agent changed files in %s. Review: :AgentDiff"):format(vim.fs.basename(repo.top)))
end

local function add_repo(gitdir, top)
  local dir = gitdir .. "/agent-diff"
  vim.fn.mkdir(dir, "p") -- a watcher needs its folder to exist
  local repo = { top = top, file = dir .. "/review", watcher = uv.new_fs_event() }
  repo.seen = stamp(repo.file)
  repo.watcher:start(dir, {}, vim.schedule_wrap(function()
    if not repo.watcher:is_closing() then
      on_event(repo)
    end
  end))
  repos[#repos + 1] = repo
end

-- Watches the repo of the working folder, else each repo one level down (same rule as bin/agent-diff).
local function discover()
  for _, repo in ipairs(repos) do
    repo.watcher:close()
  end
  repos, scans, generation = {}, 0, generation + 1
  local gen = generation
  local cwd = vim.fn.getcwd(-1, -1)

  local function scan(dir, otherwise)
    scans = scans + 1
    vim.system(
      { "git", "-C", dir, "rev-parse", "--absolute-git-dir", "--show-toplevel" },
      { text = true },
      vim.schedule_wrap(function(r)
        if gen ~= generation then
          return
        end
        local out = vim.split(r.stdout, "\n")
        if r.code == 0 then
          add_repo(out[1], out[2])
        elseif otherwise then
          otherwise()
        end
        scans = scans - 1
      end)
    )
  end

  scan(cwd, function()
    for name in vim.fs.dir(cwd) do
      if uv.fs_stat(cwd .. "/" .. name .. "/.git") then
        scan(cwd .. "/" .. name)
      end
    end
  end)
end

-- ── Diff ─────────────────────────────────────────────────────────────────

-- File content in the snapshot tree, as buffer lines.
local function base_lines(f)
  if f.status == "A" then
    return {}
  end
  local text = git(f.top, "cat-file", "blob", f.base .. ":" .. f.rel) or ""
  if text:find("\0", 1, true) then
    return nil -- binary
  end
  local bo = vim.bo[f.buf]
  if f.status ~= "D" then
    if bo.fileencoding ~= "" and bo.fileencoding ~= "utf-8" then
      text = vim.iconv(text, bo.fileencoding, "utf-8") or text
    end
    if bo.fileformat == "dos" then
      text = text:gsub("\r\n", "\n")
    end
    text = text:gsub("^\239\187\191", "") -- byte order mark, not part of the buffer
  end
  if text == "" then
    return {}
  end
  return vim.split((text:gsub("\n$", "")), "\n", { plain = true })
end

local function join(lines)
  return #lines == 0 and "" or table.concat(lines, "\n") .. "\n"
end

-- One removed line. The spaces carry the highlight to the edge of the window.
local function removed(line, tabstop)
  local out = line:gsub("\t", (" "):rep(tabstop))
  return { { out .. (" "):rep(math.max(0, vim.o.columns - api.nvim_strwidth(out))), "DiffDelete" } }
end

-- A hunk is { base start, base count, buffer start, buffer count }. With count 0, start is the line before it.
local function render(f)
  local buf = f.buf
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  f.hunks = {}
  if f.status == "D" then
    api.nvim_buf_set_extmark(buf, ns, 0, 0, {
      end_row = api.nvim_buf_line_count(buf),
      hl_group = "DiffDelete",
      hl_eol = true,
      strict = false,
    })
    return
  end
  if not f.old then
    return -- binary
  end
  f.hunks = vim.diff(join(f.old), join(api.nvim_buf_get_lines(buf, 0, -1, false)), { result_type = "indices" })
  for _, h in ipairs(f.hunks) do
    local old, count, new, added = unpack(h)
    if added > 0 then
      api.nvim_buf_set_extmark(buf, ns, new - 1, 0, {
        end_row = new - 1 + added,
        hl_group = "DiffAdd",
        hl_eol = true,
        priority = 50, -- below syntax colors
        strict = false,
      })
    end
    if count > 0 then
      local virt = {}
      for i = old, old + count - 1 do
        virt[#virt + 1] = removed(f.old[i], vim.bo[buf].tabstop)
      end
      api.nvim_buf_set_extmark(buf, ns, math.max(new - 1, 0), 0, {
        virt_lines = virt,
        virt_lines_above = added > 0 or new == 0,
      })
    end
  end
end

-- ── Review ───────────────────────────────────────────────────────────────

local actions -- key -> function, below

-- Takes the review out of a buffer. Deletes the buffer if only the review used it.
local function release(f)
  local buf = f.buf
  if not buf or not api.nvim_buf_is_valid(buf) then
    return
  end
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  api.nvim_clear_autocmds({ group = group, buffer = buf })
  for lhs in pairs(actions) do
    pcall(vim.keymap.del, "n", lhs, { buffer = buf })
  end
  if f.ours and not vim.bo[buf].modified and #vim.fn.win_findbuf(buf) == 0 then
    api.nvim_buf_delete(buf, {})
  end
end

local function finish()
  local old, old_tab = files, tab
  files, tab = {}, nil
  if old_tab and api.nvim_tabpage_is_valid(old_tab) then
    if #api.nvim_list_tabpages() > 1 then
      vim.cmd.tabclose(api.nvim_tabpage_get_number(old_tab))
    else
      vim.cmd.enew()
    end
  end
  vim.tbl_map(release, old)
end

local function load_buffer(f)
  if f.status == "D" then
    f.buf, f.ours = api.nvim_create_buf(false, true), true
    api.nvim_buf_set_name(f.buf, ("agent-diff://%d/%s"):format(f.buf, f.rel))
    api.nvim_buf_set_lines(f.buf, 0, -1, false, base_lines(f) or { "(binary file)" })
    vim.bo[f.buf].filetype = vim.filetype.match({ buf = f.buf, filename = f.rel }) or ""
    vim.bo[f.buf].modifiable = false
  else
    local path = f.top .. "/" .. f.rel
    f.ours = vim.fn.bufloaded(path) == 0
    f.buf = vim.fn.bufadd(path)
    vim.bo[f.buf].buflisted = true
  end
end

-- First show of a file: diff it, and keep the diff correct while you edit.
local function attach(f)
  f.old = f.status ~= "D" and base_lines(f) or nil
  for lhs, action in pairs(actions) do
    vim.keymap.set("n", lhs, action[1], { buffer = f.buf, nowait = true, desc = "Agent Diff: " .. action[2] })
  end
  if f.status ~= "D" then
    api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "BufReadPost", "FileChangedShellPost" }, {
      group = group,
      buffer = f.buf,
      callback = function()
        render(f)
      end,
    })
  end
end

local function hunk_line(h)
  return math.min(math.max(h[3], 1), api.nvim_buf_line_count(0))
end

local function jump(h)
  local line = hunk_line(h)
  api.nvim_win_set_cursor(0, { line, 0 })
  vim.cmd("normal! zvzz")
  if line == 1 and h[2] > 0 then
    vim.fn.winrestview({ topline = 1, topfill = h[2] }) -- else lines removed above line 1 stay hidden
  end
end

local function show(i)
  if #files == 0 then
    return finish()
  end
  pos = (i - 1) % #files + 1 -- wrap around at both ends
  local f = files[pos]
  if tab and api.nvim_tabpage_is_valid(tab) then
    api.nvim_set_current_tabpage(tab)
  else
    vim.cmd.tabnew()
    vim.bo.bufhidden = "wipe"
    tab = api.nvim_get_current_tabpage()
  end
  local new = not f.buf or not api.nvim_buf_is_valid(f.buf)
  if new then
    load_buffer(f)
  end
  api.nvim_set_current_buf(f.buf)
  if f.status ~= "D" then
    vim.cmd.checktime(f.buf) -- the agent changed the file on disk. Neovim warns if you have unsaved edits.
  end
  if new then
    attach(f)
  end
  render(f)
  if new and f.hunks[1] then
    jump(f.hunks[1])
  end
  local what = ({ A = "new", D = "deleted" })[f.status]
    or (f.old and ("%d change%s"):format(#f.hunks, #f.hunks == 1 and "" or "s") or "binary")
  api.nvim_echo({ { ("agent %d/%d  %s  (%s)"):format(pos, #files, f.rel, what) } }, false, {})
end

-- The file in the current buffer, else the last file shown.
local function current()
  local buf = api.nvim_get_current_buf()
  for i, f in ipairs(files) do
    if f.buf == buf then
      return i
    end
  end
  return pos
end

local function dismiss()
  local i = current()
  local f = table.remove(files, i)
  if #files == 0 then
    files = { f }
    return finish()
  end
  show(i) -- the next file now sits at index i
  release(f)
end

local function change(step)
  local f = files[current()]
  render(f) -- TextChanged does not fire while keys are queued, so the hunks can be old
  local hunks = f.hunks
  if #hunks == 0 then
    return
  end
  local line = api.nvim_win_get_cursor(0)[1]
  local from, to = 1, #hunks
  if step < 0 then
    from, to = to, from
  end
  for i = from, to, step do
    if (hunk_line(hunks[i]) - line) * step > 0 then
      return jump(hunks[i])
    end
  end
  jump(hunks[from]) -- wrap around
end

-- Puts back the lines from before the agent run. Changes the buffer only: `u` takes it back, `:w` saves it.
local function reject()
  local f = files[current()]
  if f.status == "A" or f.status == "D" then
    return notify("Reject works on changed files, not on new or deleted files", vim.log.levels.WARN)
  end
  render(f) -- same reason as in change()
  local line = api.nvim_win_get_cursor(0)[1]
  for _, h in ipairs(f.hunks) do
    local old, count, new, added = unpack(h)
    if line >= hunk_line(h) and line <= math.max(hunk_line(h), new + added - 1) then
      local start = added > 0 and new - 1 or new
      api.nvim_buf_set_lines(f.buf, start, start + added, true, vim.list_slice(f.old, old, old + count - 1))
      return render(f)
    end
  end
  notify("No change on this line")
end

actions = {
  ["<Up>"] = { function() change(-1) end, "previous change" },
  ["<Down>"] = { function() change(1) end, "next change" },
  ["<Left>"] = { function() show(current() - 1) end, "previous file" },
  ["<Right>"] = { function() show(current() + 1) end, "next file" },
  ["<BS>"] = { dismiss, "dismiss file" },
  ["<S-BS>"] = { finish, "dismiss all files" },
  ["X"] = { reject, "reject change" },
}

-- A new run replaces the files of its own repo only.
local function load_review(repo)
  repo.pending = nil
  local ok, lines = pcall(vim.fn.readfile, repo.file)
  local base, cur = (ok and lines[1] or ""):match("^(%x+) (%x+)$")
  if not base then
    return
  end
  local out, err = git(repo.top, "diff", "--no-renames", "--name-status", "-z", base, cur)
  if not out then
    return notify(("Cannot read the review of %s: %s"):format(repo.top, err), vim.log.levels.ERROR)
  end
  local keep = {}
  for _, f in ipairs(files) do
    if f.top == repo.top then
      release(f)
    else
      keep[#keep + 1] = f
    end
  end
  files = keep
  pos = #files + 1
  for status, rel in out:gmatch("(%a)%z(%Z+)%z") do
    files[#files + 1] = { top = repo.top, rel = rel, status = status, base = base }
  end
end

local function open()
  vim.wait(3000, function() return scans == 0 end, 10) -- for `nvim +AgentDiff`
  local pending = vim.tbl_filter(function(r) return r.pending end, repos)
  if #pending > 0 then
    vim.tbl_map(load_review, pending)
  elseif #files == 0 then
    vim.tbl_map(load_review, repos) -- the last review, also from before Neovim started
    pos = 1
  end
  if #files == 0 then
    return notify("No agent changes to review")
  end
  show(pos)
end

local function pick()
  if #files == 0 then
    open()
  end
  if #files == 0 then
    return
  end
  vim.ui.select(files, {
    prompt = "Agent Diff",
    format_item = function(f) return f.status .. "  " .. f.rel end,
  }, function(_, i)
    if i then
      show(i)
    end
  end)
end

api.nvim_create_user_command("AgentDiff", function(o)
  if o.args == "files" then
    pick()
  elseif o.args == "" then
    open()
  else
    notify("Usage: :AgentDiff [files]", vim.log.levels.ERROR)
  end
end, { nargs = "?", complete = function() return { "files" } end, desc = "Review the files the agent changed" })

-- A close of the review tab (:q, :tabclose) is the same as "dismiss all".
api.nvim_create_autocmd("TabClosed", {
  group = group,
  callback = vim.schedule_wrap(function()
    if tab and not api.nvim_tabpage_is_valid(tab) then
      finish()
    end
  end),
})
api.nvim_create_autocmd("DirChanged", { group = group, pattern = "global", callback = discover })
discover()

local function map()
  if vim.fn.maparg("<leader>ar", "n") == "" then
    vim.keymap.set("n", "<leader>ar", "<Cmd>AgentDiff<CR>", { desc = "Agent Diff: review" })
  end
end
-- LazyVim sets its keymaps on VeryLazy, after this file runs, so wait for it.
if package.loaded.lazy and vim.v.vim_did_enter == 0 then
  api.nvim_create_autocmd("User", { group = group, pattern = "VeryLazy", once = true, callback = map })
else
  map()
end
