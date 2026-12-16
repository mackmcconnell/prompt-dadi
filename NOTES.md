# Prompt Dadi: delivery findings (spike, 2026-12-16)

Goal: a prompt sent from the launcher must land in the target app as if typed there.

## Codex (inside ChatGPT.app, bundle id com.openai.codex)

- `codex exec` threads are stored with source `exec` and the app hides them. Not usable.
- `codex queue` only stores the message; the app does not run it until the thread is open. Not usable.
- Works: run our own `codex app-server` on stdio (same recipe as
  `~/code/aigency/apps/decision-queue/dq/handoff.py`):
  1. `initialize` (clientInfo name `prompt_dadi`), then the `initialized` notification
  2. `threadSection/list`, find the section named "Pinned" (a pin in the app is that section)
  3. `thread/start` with `cwd`, `sandbox: "danger-full-access"`, `approvalPolicy: "never"`
  4. `thread/name/set`
  5. `thread/section/move` into Pinned (pass `beforeThreadId` = the first pinned thread to land on top)
  6. `turn/start` with `sandboxPolicy: {type: dangerFullAccess}`, `approvalPolicy: "never"`
  7. wait for `turn/completed`, then close stdin so the app-server exits. That releases the
     thread's writer lock; until then the app shows the thread as "open in another app".
- The app does not notice new threads by itself. `open -g codex://threads/<id>` makes it load
  the thread (and switches its window to that thread). Restore the previously frontmost app after.

## Claude Code tab (Claude.app)

- `claude -p --session-id <uuid> --permission-mode bypassPermissions "<prompt>"`, run in the
  chosen folder, then `open -g "claude://resume?session=<uuid>"` imports it into the Code tab
  (verified: a local_<uuid> session record appears with the right cwd and title).
- The `claude` CLI needs its own login (`claude` then `/login`); the desktop app's login is separate.
- `claude://resume` appears to bring Claude to the front: restore the previous app after.
- No external way to pin/star a Code session found. Pin toggle is Codex-only for now.
- Also exists: `claude://code/new?q=<prompt>` (opens a draft, does not send). Not used.

## Failure handling

Any step fails: macOS notification + prompt copied to the clipboard.
