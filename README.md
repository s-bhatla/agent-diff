# agent-diff

After each omp or Claude Code run, review an inline diff of each file the agent changed, in VS Code, Neovim or the terminal.

## Install

```bash
./install.sh
```

The script installs each part and skips a tool that you do not have:

1. `bin/agent-diff` to `~/.local/bin/`
2. The VS Code extension, packaged with `npx @vscode/vsce`
3. Two files to `~/.local/share/nvim/site/plugin/`. Neovim loads them at startup, with or without a config, and LazyVim too. The step runs if `nvim` or vscode-neovim is installed.
   - `nvim/agent-diff-native.lua`: the review for Neovim in a terminal. It needs Neovim 0.10 or later, and no other plugin.
   - `nvim/agent-diff.lua`: the keys for the [vscode-neovim](https://github.com/vscode-neovim/vscode-neovim) extension.
4. `omp/agent-diff.ts` to `~/.omp/agent/extensions/`
5. The hooks from `claude/hooks.json` into `~/.claude/settings.json`. The old file goes to `settings.json.bak`.

You can run it again. It does not add the hooks twice. Reload your VS Code windows and restart Neovim after you install.

## Use in VS Code

These keys work only in an agent diff tab. Other tabs keep the normal VS Code keys.

An agent diff tab has two modes:

- **Review**: each agent run starts in this mode. The plain keys in the table move through the changes and files.
- **Edit**: the editor works as usual. Only the `cmd+alt` keys work.

To switch the mode, press `cmd+alt+enter` (`ctrl+alt+enter`), or click the Review / Edit button in the status bar. Nothing else switches it.

With vscode-neovim, the plain keys work in normal mode. Neovim gets these keys before VS Code does, so `nvim/agent-diff.lua` maps them in Neovim. Outside an agent diff tab, and in edit mode, each key keeps its old mapping.

A notification at the bottom right shows the keys for the current mode. Click a key in it to run that action.
Esc or "Cancel" hides the notification. The next mode switch or agent diff tab shows it again.

| Action | Review mode | Edit mode (macOS) | Edit mode (Linux, Windows) |
|---|---|---|---|
| Previous / next change in the file | `up` / `down` | `cmd+alt+up` / `cmd+alt+down` | `ctrl+alt+up` / `ctrl+alt+down` |
| Previous / next file | `left` / `right` | `cmd+alt+left` / `cmd+alt+right` | `ctrl+alt+left` / `ctrl+alt+right` |
| Dismiss this file | `backspace` | `cmd+alt+backspace` | `ctrl+alt+backspace` |
| Dismiss all files | `shift+backspace` | `cmd+alt+shift+backspace` | `ctrl+alt+shift+backspace` |

The `cmd+alt` keys also work in review mode.

Dismiss closes the tab and removes the file from the review. The change of the agent stays in the file.

The commands are also in the command palette under "Agent Diff".

The extension adds no editor title bar buttons. The ↑ ↓ there belong to VS Code and show in every diff. To hide them, right-click one and choose "Hide". That hides them in all diff editors.

## Use in Neovim

When the agent stops, Neovim shows a message. It does not open anything until you ask.

- `:AgentDiff` or `<leader>ar` opens the review in its own tab page. If `<leader>ar` already has a mapping, that mapping stays.
- `:AgentDiff files` shows a list of the files.
- `nvim +AgentDiff` opens the last review from the shell.

You see the real file, so you can edit it and save it. Added lines are highlighted, and removed lines show above them. The diff follows your edits.

These keys work in normal mode, only in the files of the review:

| Action | Key |
|---|---|
| Previous / next change in the file | `up` / `down` |
| Previous / next file | `left` / `right` |
| Reject this change | `X` |
| Dismiss this file | `backspace` |
| Dismiss all files | `shift+backspace`, or close the tab page |

Reject puts back the lines from before the agent run. `u` takes it back, and `:w` saves it. It does not work on new or deleted files.

Some terminals send `shift+backspace` as `backspace`. Close the tab page there.

## Use in the terminal

```bash
agent-diff show [dir]
```

This prints the diff of the last agent run. It uses [delta](https://github.com/dandavison/delta) if you have it (`n` / `N` jump between files), else `less`.

## How it works

- `agent-diff snapshot` runs before the agent. It records the work tree as a git tree object, through a private index.
- `agent-diff done` runs after the agent. If the tree changed, it writes both tree hashes to `.git/agent-diff/review`.
- Each VS Code window watches the git folder of its own workspace, so the review opens in the correct window. Neovim watches the git folder of its working folder.
- If the folder is not a git repo, both sides use each git repo one level down. You can open `~/projects` in VS Code and run the agent there.

It makes no commits, refs, stash entries or changes to your staged files. Git removes the unused tree objects with `git gc` after 2 weeks.

## Limits

- It works in a git repo, or in a folder with git repos one level down. Deeper repos are not found. It does not show changes to gitignored files.
- A new run in a repo replaces the files of that repo that you did not review yet.
- During a review in VS Code, it sets `diffEditor.renderSideBySide` to `false`. "Dismiss all" puts back your old value.
- Large untracked files that git does not ignore make each snapshot slower.

## Test

```bash
./test.sh
```
