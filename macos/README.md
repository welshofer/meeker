# Meeker Archive for Mac

Browse a snapshot of your conversations and actions on macOS 15 or later. The reader runs locally and leaves the original file untouched. Changes on a phone or iPad appear when you open a fresh export.

1. On iPhone or iPad, open **Settings → Sync & storage → Export backup · JSON**. Save the file somewhere you can reach from your Mac.
2. From the repository root with Swift 6 and Xcode installed, run `make mac-build`. Open `macos/.build/Meeker Archive.app` in Finder.
3. Press **⌘O** or drop a backup into the window. Use **⌘F** to search titles, saved transcripts and action titles. Choose a row to read the conversation.
4. Select individual passages or use **⇧⌘C** for the whole transcript. You can also drag the transcript handle or an action title into another app. **⇧⌘W** closes the backup.

The local build uses an ad hoc signature and the Mac App Sandbox. It requests read-only access to the files you choose. It has no network entitlement. Choose a regular JSON file up to 32 MiB. The viewer checks for excessive action links and rejects symbolic links. Opening a file that fails these checks keeps your current view available.

The viewer shows corrected text when available. It omits unsent drafts, cached answers, dismissed actions and undone actions. Keep backups private. They can contain sensitive conversations. Copying, dragging and sharing transfers the selected content outside the viewer.

Run `make mac-test` for the local fixture tests.
