# Prompt Dadi: delivery findings (spike, 2026-12-16)

Goal: a prompt sent from the launcher must land in the target app as if typed there.

## Codex (inside ChatGPT.app, bundle id com.openai.codex)

- `codex exec` threads are stored with source `exec` and the app hides them. Not usable.
- Running the first turn in our own `codex app-server` and then opening `codex://threads/<id>`
  (the first version) works, but the link brings the app to the front (a flash, even with
  `open -g`), and the app shows the thread as "open in another app" (with Retry / Branch chat)
  because our app-server holds the thread's writer lock until the turn ends. It never clears
  that banner by itself.
- `thread/queue/add` on an idle thread runs the prompt at once, in whichever app-server queued it.
  Not a way to hand a prompt over.
- Works (2026-12-16, codex-cli 0.175): let the app run the turn.
  1. Our own `codex app-server` on stdio: `initialize` (clientInfo name `prompt_dadi`,
     `experimentalApi`), `initialized`, `threadSection/list` (find "Pinned"), `thread/start`
     (`cwd`, `sandbox: "danger-full-access"`, `approvalPolicy: "never"`), `thread/name/set`,
     `thread/section/move` into Pinned (`beforeThreadId` = the first pinned thread, read from
     `~/.codex/state_5.sqlite`, to land on top).
  2. `thread/settings/update` with `model`, `effort`, `sandboxPolicy: {type: dangerFullAccess}`,
     `approvalPolicy: "never"`. Without it the app runs the prompt with its own defaults
     (a thread with no turns keeps no model of its own).
  3. Close stdin and wait for the app-server to exit (releases the writer lock).
  4. `codex queue --thread <id> --message=<prompt>`: stores the prompt, doesn't run it.
  5. `open -g codex://threads/wake/<id>`: the app checks the thread has queued input and resumes
     it in its own app-server, which runs the prompt. The app's window doesn't come forward
     (verified: the frontmost app never changes) and the app owns the thread from then on.
- Prompt Dadi no longer sees the turn finish; errors during the turn show in the app.

## Claude Code tab (Claude.app)

- `claude -p --session-id <uuid> --permission-mode bypassPermissions "<prompt>"`, run in the
  chosen folder, then `claude://resume?session=<uuid>` imports it into the Code tab
  (verified: a local_<uuid> session record appears with the right cwd and title).
- The `claude` CLI needs its own login (`claude` then `/login`); the desktop app's login is separate.
- The Claude app always shows and focuses its window when it handles `claude://resume` (its
  `open-url` handler calls `show()`/`focus()` whenever the route returns true, and resume
  always does). `open -g` doesn't stop that, and no other link imports a session quietly. So
  `ClaudeImports` holds finished session ids (in UserDefaults, `pendingClaudeImports`) and
  sends the links only when Claude is already frontmost: at once if it is, otherwise on the
  next `didActivateApplicationNotification` for `com.anthropic.claudefordesktop`. The app then
  opens the newest imported session, which is usually what you came to see.
- No external way to pin/star a Code session found. Pin toggle is Codex-only for now.
- Also exists: `claude://code/new?q=<prompt>` (opens a draft, does not send). Not used.

## T3 Code (t3 v0.1.17)

Use `t3 thread start --json <folder> -` with the prompt on stdin. T3 resolves the folder to a registered project and owns the new thread. Explicit overrides require both `--provider` and `--model`. The local provider IDs are `codex` and `claudeAgent`. No session import, window activation or Accessibility permission is needed.

An unset project model can return "Pass modelSelection: the project has no default model." That rejection happens before thread creation, so the sender can launch once with an explicit fallback. Require both a thread ID and a run ID for success. Never repeat a launch after a timeout or missing acknowledgement.

## Failure handling

Any step fails: macOS notification + prompt copied to the clipboard.
