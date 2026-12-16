# Prompt Dadi 🌹

![Prompt Dadi Banner](assets/prompt-dadi-banner.png)

A tiny Mac menu-bar app: press a hotkey anywhere, type a prompt, hit Return, and it starts a new
thread in the **Codex** app or a new session in the **Claude** app's Code tab, in the project
folder you pick, without leaving what you're doing.

- Default hotkey: **left ⌃ + left ⌘ + left ⇧ + Return** (change it in Settings)
- Return sends, Shift-Return adds a line, Esc closes (your draft is kept)
- ⌘1 Codex, ⌘2 Claude Code, ⌘P pin on/off, ⌘F search folders, ⌘M pick model, ⌘, Settings
- Folders come from `~/code` (changeable), most recently used first; ⌘F fuzzy-searches them
- Pick the model per prompt; each app's default model is saved in Settings (Codex: GPT-6.1-Sol, Claude: Opus 5.5). Thinking is always medium
- Codex threads are pinned to the top of Pinned by default; Claude sessions can't be pinned yet
- Prompts run in full auto, directly in the folder
- If anything fails you get a notification and the prompt is copied to your clipboard

## Build and install

```bash
./scripts/build-app.sh --install
```

Builds `build/Prompt Dadi.app`, copies it to `~/Applications`, and launches it.

## Needs

- `codex` and `claude` CLIs on your login shell's PATH, each signed in
- The Codex (ChatGPT) app and the Claude app

How delivery works and why: see [NOTES.md](NOTES.md).

## Test hooks

```bash
.build/debug/PromptDadi --send codex ~/code/some-project "prompt"   # add --no-pin to skip pinning
.build/debug/PromptDadi --send claude ~/code/some-project "prompt"
.build/debug/PromptDadi --snapshot /tmp/panel.png codex
```
