# Prompt Dadi 🌹

![Prompt Dadi Banner](assets/prompt-dadi-banner.png)

A tiny Mac menu-bar app: press a hotkey anywhere, type a prompt, hit Return, and it starts a new
thread in **Codex** or **T3**, or a new session in the **Claude** app's Code tab, in the project
folder you pick. You can also message your existing **Dot** conversation in ChatGPT.

- Default hotkey: **left ⌃ + left ⌘ + left ⇧ + Return** (change it in Settings)
- Paste a screenshot with **⌘V**, or use the paperclip (**⌘O**) to pick files. Add up to five per prompt and click × to remove one.
- Return sends, Shift-Return adds a line, Esc closes (your draft is kept)
- ⌘1 Codex, ⌘2 Claude Code, ⌘3 Dot, ⌘4 T3, ⌘P pin on/off, ⌘F search folders, ⌘M pick model, ⌘, Settings
- Folders come from `~/code` (changeable), most recently used first; ⌘F fuzzy-searches them
- Pick the model per prompt; each app's default model is saved in Settings (Codex: GPT-6.1-Sol, Claude: Opus 5.5). Direct Codex and Claude sends use medium thinking
- Codex threads are pinned to the top of Pinned by default; Claude sessions can't be pinned yet
- Codex and Claude prompts run in full auto, directly in the folder
- If anything fails you get a notification and the prompt is copied to your clipboard

Attachments are local file paths included in the prompt. Keep picked files in place while the assistant reads them. Pasted images stay in memory until you send, then Prompt Dadi saves them as PNGs in `~/Library/Caches/PromptDadi/Attachments` and removes copies older than a week on launch. Dot gets plain paths after the message, separated by ` | ` for multiple files. It needs access to your Mac to open them.

## Send to T3

Keep T3 Code running with the `t3` CLI on your login shell's PATH. Add the project to T3 first.
Press **⌘4** in the launcher, select the project with **⌘F**, and press Return. Each send starts
a new thread in the background. Select T3 under Settings → Default app to skip ⌘4.

T3 uses its own project permissions and model. If no default model is configured, Prompt Dadi
uses GPT-6.3-Astra for that send. Use **⌘M** to override the model for one prompt. The success
toast confirms T3 accepted the run. Check T3 for the result or any later errors.

## Message Dot (experimental)

1. **Always use Dot menu bar** is off by default. Prompt Dadi tries an open ChatGPT Dot input first. If none is found, it opens the Dot menu bar panel and dismisses it after sending. It leaves an already-open panel alone. Retrying the exact same text reuses the existing draft. A different draft is preserved for review. Multiple matches or uncertain delivery stop the send without automatic retries.
2. Turn **Always use Dot menu bar** on to use the panel first and keep it open. Leave **Dot name** blank for automatic panel detection or enter the name to require a match.
3. Click **Check Dot input**. Allow Prompt Dadi under **System Settings → Privacy & Security → Accessibility** if prompted, then check again. This checks recognition only.
4. Press the launcher hotkey, choose **⌘3**, type your message and press Return. Dot uses its existing context without a project folder, model selection or pinning.

Delivery depends on ChatGPT exposing the input and a nearby Send button through macOS Accessibility with English labels. Prompt Dadi never opens a new thread as a fallback. If submission is uncertain, check Dot for a draft or sent message before retrying.

## Visual style guide

Open [the style guide](style-guide/index.html) in a browser. Its fonts and artwork work offline. Type a headliner into the poster study to preview the lettering.

## Build and install

```bash
./scripts/build-app.sh --install
```

Builds `build/Prompt Dadi.app`, copies it to `~/Applications`, and launches it.

The build uses an Apple Development certificate. If multiple identities match, set
`PROMPT_DADI_SIGN_IDENTITY` to the certificate fingerprint from `security find-identity -v -p codesigning`.
After switching from ad hoc signing, you may need to remove and re-add the installed app in Accessibility once.
Future installs check the previous signed app’s identity before replacing it.

## Needs

- `codex` and `claude` CLIs on your login shell's PATH, each signed in
- The Codex (ChatGPT) app and the Claude app

How delivery works and why: see [NOTES.md](NOTES.md).

## Test hooks

```bash
.build/debug/PromptDadi --send codex ~/code/some-project "prompt"   # add --no-pin to skip pinning
.build/debug/PromptDadi --send claude ~/code/some-project "prompt"
.build/debug/PromptDadi --send t3 ~/code/some-project "prompt"   # optional --model gpt-6.3-astra before the prompt
.build/debug/PromptDadi --snapshot /tmp/panel.png t3
.build/debug/PromptDadi --snapshot /tmp/files.png codex --files assets/prompt-dadi-icon.png README.md
```
