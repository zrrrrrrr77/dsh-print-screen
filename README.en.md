# dsh-Print Screen

[中文](README.md) | English

`dsh-print-screen` adds one scissors button to the DSH composer. It works in the DSH desktop app and in a Web profile whose DSH page is open in a supported browser on the **same Windows machine**. Click it and the whole virtual desktop (every monitor) freezes at its original position and pixel size; drag a rectangle on that frozen image, release, and the crop is inserted into the prompt as an image attachment. The shot is stored once, in the DSH attachment library under a content hash, and is not copied into the workspace. Windows only.

```text
composer, bottom left:  [+]  [✂]  [workspace edits]  [Plan]
                           │
                           └─ click ✂ → screen freezes (same place, same size) → drag → release → thumbnail lands in the composer
```

![The scissors button at the left of the composer](scissors-button.png)

## Features

- **One scissors button.** Same as any other composer button: transparent background, icon only, no extra width.
- **Freeze first, then drag.** The entire virtual desktop (all monitors) is frozen, each screen keeping its original position and pixel size; releasing the mouse crops it and inserts the result.
- **DSH hidden by default.** The current frame is frozen onto an overlay first, then the current DSH window is hidden and the screen is captured again, then it is restored right away (maximized state included). Windows DSH was covering end up in the shot, and **you never see DSH vanish** — the overlay is marked `WDA_EXCLUDEFROMCAPTURE`. The desktop app makes the Electron window fully transparent for the moment; a Web profile hides the **entire browser window** that holds the DSH page (other tabs in that same browser window are hidden with it for the moment).
- **Missing and failed hides are reported.** If a hide capture finds no DSH window (for example an unrecognized browser, a changed window title, or a minimized window), the shot still completes from the current screen, but the UI says that no DSH window was hidden and the log records `matched=0`. If one or more matched windows cannot actually be hidden, the capture also continues, with an explicit warning that the image may include DSH and a `hideFailed` count.
- **Two ways to keep it visible.** Hold `Shift` while clicking, or press `Ctrl+Shift+Alt+1`.
- **The shortcut works from any window.** The resident helper registers `Ctrl+Alt+1` with `RegisterHotKey`, so a renderer-level `keydown` is no longer required and you do not have to click DSH first. Every broadcast has an event id. When several DSH pages receive the same global press, every page reports in (pages without a usable composer or already capturing also decline), and the host picks the page that is focused, then the most recently active, then visible, waiting at most 250ms for all reports; the others step aside silently. Hidden pages remain eligible as a fallback, so the global shortcut still works when the DSH tab is in the background.
- **Inserted into the composer.** The shot goes through the session's own attachment API, so the thumbnail appears under the input and is sent with the message on Enter. If that fails it falls back to a synthetic paste event, and finally to the clipboard with a `Ctrl+V` hint.
- **Timestamped filenames.** Attachments are named `screenshot-2026-10-26_22-31-05.png` (local time, second precision), so several shots never collide.
- **One copy, no duplication.** The image is stored once in the DSH attachment library (`~/.dsh/attachments`), named by its content hash; no copy is written into the workspace, and uploading the same image twice still stores only one object.
- **Indexed per session, only after the image really reached a message.** A capture that was never inserted (cancelled, insertion failed, clipboard-only) is **not** recorded, so every entry in `screenshots.json` corresponds to an attachment you can actually see. Entries carry the time, filename, sha256, size, session id/title, `via` (`attached` = official attachment channel, `pasted` = synthetic paste event), and `object` — a path written only when the file really exists in the attachment library, otherwise `null`.
- **Mutually exclusive with other writers.** Ledger appends and dsh-destroyer 1.7.3+'s deletion cleanup share the same per-ledger cross-process write lock (a sibling `.screenshots.json.lock`): read–append–write happens inside the lock, and the file is replaced via a temporary file and atomic rename. Malformed JSON or non-array ledgers are no longer treated as empty and overwritten; `/record` reports `ledgerSaved:false`. Inside the lock, `/record` also checks that the session still points at the same directory: if the session is permanently deleted while the record is in flight, no entry is written back to the old ledger; if it moved to the recycle bin or another workspace, the entry is redirected to the new directory. An older dsh-destroyer does not honor this lock, so concurrent overwrites remain possible until it is upgraded.
- **Optional extra backup.** Set `SAVE_TO_SESSION` to `true` in `client.js` to also write a same-named PNG into the session folder (costs double the disk per shot).

## Controls

| Action | Behavior |
|---|---|
| Click the scissors | Capture, hiding the DSH window first |
| `Shift` + click | Capture without hiding DSH (it can be in the shot) |
| `Ctrl+Alt+1` | Same as a click: capture with DSH hidden. **Works system-wide**, even when DSH has no focus (browser or another app in front) |
| `Ctrl+Shift+Alt+1` | Capture with DSH visible |
| Drag a rectangle, release | Crop, insert into the composer, and append a line to `screenshots.json` (DSH is restored as soon as the crop returns) |
| `Esc` / right-click | Cancel |

> Hotkeys match physical keys (`event.code`), so they also fire on layouts where `Shift+1` produces `!`; `!` itself is not handled.

## Speed

Each capture no longer spawns a fresh `powershell.exe` (about 1.2 s of process start plus assembly load, and antivirus scans it again). Instead, **2.5 s after DSH reports `appReady`** the host launches a **persistent screenshot helper**, `helper.ps1` (old hosts without `appReady` fall back to 2.5 s after load, with a 30 s safety net), so the PowerShell/WinForms warm-up no longer competes with session-list and index loading. WinForms, DPI, P/Invoke and the bitmap DIB are initialized once. Since 0.6.0 the freeze form and its pens, fonts and brushes are disposed after every capture and recreated for the next one, trading a few milliseconds for stable consecutive captures. Measured locally on 0.6.0:

| Stage | Measured (0.6.0, local machine) |
|---|---|
| Helper start (once per DSH start, in the background) | ~1.0–1.2 s |
| Click → frozen desktop visible (warm, including a fresh freeze form) | ~0.19–0.24 s |
| First request (includes the first-paint JIT) | ~0.2–0.3 s |
| Drag → cropped image returned | ~0.02 s to save, plus transfer and insertion |

The capture path is `BitBlt` straight into a persistent DIB (30–40 ms faster than GDI+ `CopyFromScreen` per screen). The desktop Electron window becomes transparent with `WS_EX_LAYERED + alpha=0`; a Web-profile browser window uses `SW_HIDE`. The freeze form is disposed and recreated on every shot while the bitmap DIB stays reused across requests. There is only one implementation, `helper.ps1`.

If the helper cannot start or dies mid-request, the host restarts it and retries rather than maintaining a second screenshot script.

## Requirements

| | |
|---|---|
| DSH | `>=0.2.0-rc.2 <0.4.0-0 || >=0.4.0-rc.1 <0.5.0-0` (`engines.dsh`). Tested on `0.2.1-rc.5`, `0.2.2-rc.1`, `0.3.0-rc.1`, and `0.4.0-rc.1`; the 0.3.0-rc.2 plugin API packages are byte-identical to rc.1 (files compared); `0.2.0-rc.2` through `0.2.1-rc.2` install but are untested. |
| OS | **Windows only** (10/11, using the built-in Windows PowerShell 5.1 and System.Drawing/WinForms) |
| Other | No native Node modules, no external service, no API key |

## Install

```sh
# from npm
dsh plugin --profile web add dsh-print-screen

# or from GitHub source
dsh plugin --profile web add github:zrrrrrrr77/dsh-print-screen
```

You can also open **Plugins → Discover** in DSH and install it from the plugin market.

After installing, the scissors sits at the left of the composer, just before "workspace edits". If it is missing, refresh the page; if it is still missing, quit DSH completely and start it again, because the host half only loads on restart.

> Replace `web` in `dsh plugin --profile web` with your own profile name. A desktop build manages its profile itself, so install from the plugin page inside the app instead.

## Using a Web profile (local browser)

Applies when DSH is started with `dsh --profile web` and the page is displayed in a supported browser on the **same Windows machine**. The plugin hides and captures this machine's desktop; if a browser on another device opens this DSH Web page, the plugin cannot hide that remote browser.

1. Open DSH Web in a browser. Giving DSH a dedicated browser window with only the DSH tab is recommended.
2. **Keep the DSH tab as the active tab of its browser window.** The window title is normally `<session title> - DeepSeek Harness - Google Chrome`; switching to another tab in the same window changes the title to that tab's title, and the plugin may no longer recognize the window.
3. Click the scissors or press the hide shortcut. The plugin finds that browser window and hides the whole window temporarily; freezing, dragging and restoring work as on the desktop. **Other tabs in the same browser window are temporarily hidden with it**; other browser windows are untouched.
4. If the capture ends with “未找到可隐藏的 DSH 窗口” (no DSH window found), nothing was matched: the shot still completes, but DSH/the browser was not hidden. Check that the DSH tab is active, the window title still contains `DeepSeek Harness`, and the window is not minimized, or switch to a browser listed below. This version has no custom title/process configuration.
5. If the UI says “有 N 个 DSH 窗口未能隐藏” (N DSH windows could not be hidden), the target was matched but the operating-system hide did not take effect. The capture still completes by design, so it may contain DSH; retry, use another supported browser, or take a no-hide capture while moving DSH out of the region yourself.
6. To keep the window visible, use the no-hide shortcut or hold `Shift` while clicking the scissors.

Recognized browser processes: Chrome (`chrome.exe`), Microsoft Edge (`msedge.exe`), Firefox (`firefox.exe`), Brave, Vivaldi, Opera, and Chromium. Web title matching is done only for **windows owned by these browser processes**; the title must contain the complete `DeepSeek Harness` page-title segment and the browser suffix must correspond to the actual process. Edge profile names may contain hyphens or span multiple segments (for example `Work-Home` or `Work - Personal`), and Edge multi-tab suffixes (`and N more page(s)` / the Chinese equivalent) plus the zero-width space between `Microsoft` and `Edge` are recognized; Firefox may say `Private Browsing`, and a trailing mode suffix is allowed. If several browser windows match at once, all of them are hidden during the capture. When several DSH pages receive the same global hotkey broadcast, every page reports in and the host arbitrates by focus, recent activity and visibility before deduplicating by event id; pages that cannot capture (or are already capturing) decline, and the host waits at most 250ms.

## Black captures: optional overlay guard (off by default)

On a few Windows 10 + NVIDIA setups, the first shot works and later re-captured rectangles come out entirely black. One observed source is a transparent full-screen window above the desktop: NVIDIA GeForce Overlay (window class `CEF-OSC-WIDGET`) and Windows Input Experience (`Windows.UI.Core.CoreWindow`).

By default the plugin does **not** hide these system windows. Try the guard only if you see that black-frame pattern and turning off NVIDIA Overlay or similar layers makes it go away. The helper reads an environment variable at startup, so set it **before starting DSH**:

Current terminal session only (when starting `dsh --profile web` from a terminal):

```powershell
$env:DSH_SCREENSHOT_HIDE_OVERLAYS = '1'
dsh --profile web
```

Persistent for new processes (then start DSH with a fresh process):

```powershell
setx DSH_SCREENSHOT_HIDE_OVERLAYS 1
```

After setting it, quit DSH completely and start it again. If the helper log still reports `overlay-guard=False`, sign out and back in (or restart Windows) and start DSH again. To turn the guard off, set the variable to `0` (for example `setx DSH_SCREENSHOT_HIDE_OVERLAYS 0`) and restart DSH.

With the guard enabled, the short re-capture phase temporarily hides top-level windows with `ShowWindow(SW_HIDE)` when they satisfy **both** conditions, then restores them right away without activation (`SetWindowPos` with `SWP_SHOWWINDOW | NOACTIVATE | NOZORDER`), preserving window state and not stealing focus:

- the window class is exactly `CEF-OSC-WIDGET` or `Windows.UI.Core.CoreWindow`;
- the window is visible, is not cloaked by DWM, and covers at least **50%** of one display.

The log records `overlay guard hidden=N` (`N=0` means the switch is active but matched nothing). Hide and restore operations verify the actual visibility state; failed restores are retried and logged. This is an experimental compatibility switch for the reported machine and is off by default; while it is on, an open Start menu or similar system surface could in theory be affected, so leave it off if you are unsure. The 0.6.0 “rebuild the freeze form on every shot” behaviour is separate and always on.

## How it works

- **DPI is the whole game.** The capture script must declare **Per-Monitor V2 DPI awareness**. Without it Windows virtualizes the process at 250% and the frozen image is scaled up 2.5x — which users see as "the screen got bigger", not a 1:1 copy. With it every coordinate is a physical pixel and the display matches the mouse exactly.
- Captures `BitBlt` each screen straight into a persistent DIB (30–40 ms faster than GDI+ `CopyFromScreen`), rebuilding the buffer only when the screen size changes. The freeze window also blits the DIB into its device context inside `Paint` instead of using `BackgroundImage`, whose first full-screen paint takes ~500 ms and visibly stalls the drag.
- **Finding the target window (1A).** The desktop app first takes visible top-level windows owned by a process named `DeepSeek Harness`, then adds windows whose title ends with `DeepSeek Harness`; DWM-cloaked windows (for example on another virtual desktop) are skipped. A Web-profile page lives in a known browser process (Chrome/Edge/Firefox/Brave/Vivaldi/Opera/Chromium) and its title is shaped like `Session title — DeepSeek Harness - Google Chrome` (DSH uses U+2014 em dash; ` - ` and ` – ` are accepted too); therefore only windows of **known browser processes** get the extra browser-suffix matching, and the suffix must correspond to the actual process. Edge profile names may contain hyphens and multiple segments, and Edge multi-tab suffixes and the zero-width space are handled; Firefox may say `Private Browsing`. Other applications still need the exact ending. Logs record title lengths, match counts and browser-process counts, never title text.
- **Hiding depends on the window kind (2A).** The desktop Electron window becomes transparent with `WS_EX_LAYERED + alpha=0`: window state, Z order and focus stay intact, so restoring it does not paint a white frame. Chrome/Edge and other browser windows use `ShowWindow(SW_HIDE)`, because under DirectComposition a transparent window can re-capture as black. `ShowWindow`'s return value is not treated as success: browser hides are confirmed by reading `IsWindowVisible`. Failed targets are not added to the hidden list; they are returned in `hideFailed` and produce a warning. If applying transparency fails, the original extended style is restored before falling back to `SW_HIDE`; when restoring a transparent window, the layered style is read back and a mismatch is treated as a restore failure. Hidden windows are shown with non-activating `SetWindowPos`, preserving maximized/minimized state and not raising a background DSH window above the user's window. The window list is passed through an `ArrayList -Into` parameter so PowerShell does not unroll a single-item collection and break the restore path. Restore protection covers every exceptional path from the first hide attempt, and restoration is verified per window with retries and logging. Focus is returned only when DSH was the foreground window before the shot, and preferably to that exact window.
- **A fresh freeze form for every capture (4A).** The warm-up form is disposed immediately after warm-up; after every capture — success, cancel, self-test or exception — the request's freeze form is also `Dispose()`d and its pens, fonts and brushes released. `Ensure-Form` creates a new one for the next shot. The DIB bitmap buffer is still reused. This avoids a black capture path seen with reused full-screen top-most forms under some GPU/DWM drivers after the second `Show()`.
- **Re-capture only the hidden window rectangles (0.5.1 fix retained).** Once the overlay covers the screen, only the rectangles occupied by hidden windows are read again. They are clipped to each display's `WorkingArea` so a repainting taskbar is not sampled; the strip is opened only when a visible full-screen window really covers the taskbar, and a window spanning displays gets one rectangle per display.
- **Optional overlay guard (3C).** Only with `DSH_SCREENSHOT_HIDE_OVERLAYS=1` does the helper hide top-level windows with the exact classes `CEF-OSC-WIDGET` / `Windows.UI.Core.CoreWindow`, at least half-screen coverage and no DWM cloaking during re-capture, then restore them in a `finally` block. It applies on both the pre-covered path and the fallback capture path (not to self-tests). Hide and restore read back the real visibility state, and failed restores are retried and logged. It is off by default; see “Black captures” above.
- The selection region is **not dimmed and has no shadow**: it is outlined with a crisp two-tone border (black outside, blue inside) so the edges stay visible on any background.
- Insertion has three channels: `ctx.get('conversation').createDrafts()` + `inputActions.addAttachments()`, then a synthetic Lexical `paste` event, then the clipboard.
- Persistence: a capture is finished in a temporary directory; after insertion, DSH's own attachment channel stores the image object in the library (content hash, automatic dedupe). The host computes sha256 and appends `{time, fileName, sha256, size, sessionId/title, object path}` to `screenshots.json`. Appends share a per-ledger write lock with dsh-destroyer 1.7.3+ and replace the file via a temporary file and atomic rename. Malformed JSON or non-array content is left untouched and reported as `ledgerSaved:false`; a failed write does not affect the image. The attachment object path follows `DSH_HOME` (falling back to `~/.dsh`), matching dsh-destroyer's cleanup resolution.

## Privacy and security

- Screenshots **stay on this machine**: the host runs `powershell.exe` with a full-screen WinForms window and the image lives in memory; the chosen crop is handed to the DSH attachment library, and the temporary file used for transfer is deleted as soon as the browser has read it. The plugin makes no external network requests; the client only posts screenshot, ledger and hotkey requests to its own local DSH host routes.
- The plugin runs `powershell.exe -File helper.ps1 -ExecutionPolicy Bypass` with your user privileges (the script ships in the package and can be reviewed). It only hides and restores desktop windows whose process name or title matches DSH, or (for Web profiles) known browser windows carrying the DSH page. With `DSH_SCREENSHOT_HIDE_OVERLAYS=1` it also hides and restores the exact full-screen transparent overlay classes described in “Black captures” during the short re-capture phase; no other window is hidden or restyled.
- Insertion reuses DSH's own attachment path, so a shot travels exactly the same upload and save route as a pasted image.
- **Only three local traces exist**: the image object in the attachment library; `screenshots.json` in the session directory (filename, hash, size, session title); and `%TEMP%\dsh-print-screen-helper.log`, which records timings, match/hidden counts, title lengths and overlay-guard hit counts — never title text or process lists. While a ledger is being written, a transient `.screenshots.json.lock` directory (only the lock holder's PID, hostname, boot time, and a random token) and `.tmp` file appear beside the ledger and are removed when done. A lock left by an abnormal exit is reclaimed only after its process is proven dead or its boot time proves it came from a previous boot.
- For multi-page hotkey arbitration, pages only report locally to the host whether they have focus, their last activation timestamp and whether they are visible (plus a decline when no composer is available or a capture is already running). This is not persisted and contains no session content.
- **The diagnostic dump is off by default.** Only with `DSH_SCREENSHOT_FRAME_DUMP=1` set does a *cancelled* capture write the whole frozen frame to `%TEMP%\dsh-print-screen-last-frame.png`, to check whether DSH ended up in the picture.
- **A sent screenshot does leave the machine**: as a message attachment it goes to the model provider along with the conversation. That is DSH's own behaviour, not a network call made by this plugin.

## Self-test

```sh
node test.mjs          # routes, hotkey arbitration/dedupe, host mutex, one real self-test
node test-hotkey-barrier.mjs # multi-page hotkey: wait for all pages before arbitrating
node test-client.mjs   # shortcuts, matched/hideFailed, hotkey events, priority and session choice
node test-lifecycle.mjs # warm-up disposal, a fresh form per request, real protocol
node test-ledger.mjs   # cross-process ledger lock, concurrent appends, corrupt-file protection
node test-unload.mjs   # unload/reload: routes disposed, helper stopped, in-flight capture fails, clean re-apply
node test-route.mjs    # integration: real route + persistent helper + simulated drag
node --check client.js
node --check index.js
node --check test-lifecycle.mjs
node --check test-ledger.mjs
node --check test-unload.mjs
node --check test-hotkey-barrier.mjs
```

```powershell
powershell -ExecutionPolicy Bypass -File test-helper.ps1   # helper: startup cost, warm latency, simulated drag
powershell -ExecutionPolicy Bypass -File test-hide.ps1     # hide/restore check against a stand-in window
powershell -ExecutionPolicy Bypass -File test-target.ps1   # Web-profile browser title matching: 25 true + 16 false cases
powershell -ExecutionPolicy Bypass -File test-window.ps1   # safe stand-ins: browser/desktop/minimized/alpha-fallback hide and restore
```

> `test-route.mjs` and `test-helper.ps1` show the real full-screen freeze form. Do not move or click the mouse while they run, because real input can interfere with the simulated drag.

The helper protocol has a self-test mode (sixth field `1`: no window, fixed 320x200 crop); that is what `node test.mjs` uses. In an ok/cancel reply, the third field is `matched` (the number of matched windows), and the fourth is `hideFailed` (matched windows that could not actually be hidden); both are empty when hiding was not requested.

> **Hot reload**: after editing plugin files, DSH needs a profile recomposition or Plugin Manager operation (or a restart) to import them again. From this version the four host routes, the warm-up timer and the helper — plus the client's keyboard/activity listeners and hotkey EventSource — are owned by plugin effects and cleaned up on unload, so re-applying no longer fails with a stale `duplicate exact route`, and an old page cannot keep answering hotkeys.

> **When editing the scripts**: every `.ps1` must be saved as **UTF-8 with BOM**. Windows PowerShell 5.1 decodes a BOM-less script with the system ANSI code page (GBK on a Chinese system), which turns the overlay hint "拖动框选区域 · Esc 取消" into mojibake.

## Known limitations

- Windows only.
- **A Web profile hides the whole browser window.** Other tabs in that same window are temporarily hidden; a single tab cannot be hidden by this OS-level approach. The DSH tab must be active and its title must keep the `DeepSeek Harness` segment. Only supported local browsers on the same machine work; a remote device's browser is not controlled.
- **Title-fallback boundary:** when the process name does not match, the desktop path recognizes windows whose title ends with `DeepSeek Harness` (same-named Explorer folder windows are excluded); another app with an identical title ending could still be misidentified — please report that.
- **The overlay guard selects only by class name and screen coverage.** With `DSH_SCREENSHOT_HIDE_OVERLAYS=1`, a full-screen UWP/CEF app that happens to match could also be hidden temporarily; leave it off unless you are chasing the black-capture issue.
- **A few NVIDIA/Windows 10/high-scaling setups showed consecutive black captures.** 0.6.0 rebuilds the freeze form after every shot by default; if black rectangles persist, try `DSH_SCREENSHOT_HIDE_OVERLAYS=1` from “Black captures” (off by default; opt in only if you accept the caveat). These black-capture cases depend on GPU driver/DWM and cannot be guaranteed on every machine.
- **Making the overlay invisible to the capture relies on `WDA_EXCLUDEFROMCAPTURE` (Windows 10 2004+)**: on older builds the plugin falls back to the old hide-then-capture order (you will see DSH disappear). On rare GPU drivers the API can report success yet not take effect, in which case the re-captured rectangle shows the overlay itself — please report that.
- **While DSH runs, `Ctrl+Alt+1` is reserved system-wide** (`RegisterHotKey` semantics). Other apps cannot claim that chord; if another app already holds it, registration fails and the shortcut falls back to "only while DSH has focus".
- The freeze overlay is an ordinary top-most window, so in theory another top-most window can cover a corner of it.
- During a capture DSH is temporarily transparent (desktop) or its browser window is hidden (Web profile). If the helper hangs and is killed after the roughly 2-minute (115-second) timeout, the window can be left in that state and must be restored by restarting DSH (desktop) or reopening the browser (Web profile).
- **Never delete images from the attachment library by hand.** Messages reference them by hash, so removing an object makes the sessions that reference it fail and their images disappear. Use the "Delete Conversation" plugin so images are removed together with the conversation.
- **Case 1: delete an object from the library and that conversation is finished (measured).** Rename one object under `~/.dsh/attachments/v1/objects/` that a message references and the image in the history immediately turns into a "failed to load" placeholder. Send any further message and the model request retries five times before failing with `DeepSeek Messages transport failed` — **nothing in that error suggests a missing attachment**. Objects are addressed by hash, so deleting one removes part of the message, and there is no recycle bin; such a conversation cannot be repaired, only deleted (with the "Delete Conversation" plugin).
- **Case 2: killing the helper mid-capture leaves DSH transparent or hidden.** Desktop captures make the DSH window transparent; a Web profile hides the browser window; normally both are restored as soon as the crop is done. If the helper is killed in between (Task Manager, antivirus, or the roughly 2-minute / 115-second timeout), nothing restores them: the desktop window may be invisible yet clickable, or the browser window may disappear. End any leftover helper, restart the DSH desktop app, or reopen the browser window; DSH sessions are stored on disk and are not lost.

## Changelog

| Version | Change |
| --- | --- |
| 0.6.2 | Coordination with dsh-destroyer 1.7.3: `/record` now verifies inside the ledger write lock that the session still points at the same directory. If the session is permanently deleted while recording is in flight, no entry is written back to the old ledger (`recorded:false`, `reason:"session-unavailable"`); if the session moves to the recycle bin or another workspace, the entry goes to the new directory. The attachment object path now follows `DSH_HOME` (fallback `~/.dsh`), matching dsh-destroyer's cleanup resolution. Pairs with dsh-destroyer 1.7.3, which sweeps ledgers across all registered workspaces, the recycle bin, and historical log cwds, cleans `screenshot-*.png` only in the session's own folder, and retries pending ledger cleanups at runtime with backoff. |
| 0.6.0 | Web-profile support for local browser windows (1A: precise matching of known browser processes, the DSH title segment and the browser suffix corresponding to the actual process; Edge profile names may span multiple segments, and Edge multi-tab suffixes and the zero-width space are handled). Desktop Electron windows still use `alpha=0` transparency while browser windows use `SW_HIDE`, with actual visibility read back (2A). The warm-up form is disposed immediately, and each capture disposes its form and releases its GDI resources (4A). Missing targets and matched targets that fail to hide both continue the capture but produce distinct warnings (5A; helper replies carry `matched` and `hideFailed`). Hide/restore protection covers all exceptional paths, verifies each restored window, retries failures and logs them. When multiple pages receive the same global hotkey, the host first arbitrates by focus, most recent activity and page visibility, then deduplicates by event id; different capture requests are mutually excluded by the host. Ledger appends now use the same per-ledger cross-process write lock as dsh-destroyer 1.7.2+ (a sibling `.screenshots.json.lock`, with read–append–write inside the lock and a temporary file plus atomic rename), so malformed JSON or non-array ledgers are no longer treated as empty and overwritten; `/record` reports `ledgerSaved:false` and logs a warning. All four host routes, the warm-up timer and the helper are now owned by plugin effects and disposed on unload, so hot reload no longer fails with a stale `duplicate exact route`. The new opt-in `DSH_SCREENSHOT_HIDE_OVERLAYS=1` guard, off by default, temporarily hides the exact `CEF-OSC-WIDGET` / `Windows.UI.Core.CoreWindow` transparent top-level windows that are not DWM-cloaked and cover at least half a display during re-capture (3C). A Web profile hides the entire browser window, including other tabs in it; see the Web-profile usage section above. Follow-up hardening: real Edge titles (zero-width space, multi-tab suffixes, multi-segment profiles), the real DSH title separator `—` (U+2014; ` - ` and ` – ` accepted too), non-activating window restore that preserves maximized/minimized state; original style restored before an alpha fallback and layered style read back on restore; focus restored to the exact former foreground window; DWM-cloaked windows skipped; overlay guard applied to the fallback capture path; hotkey arbitration waits for all broadcast pages (at most 250ms) with decline support; unload stops in-flight captures and prevents writes to an ended stdin from crashing the host; session switches pick the focused/visible composer instead of a stale session, and same-named Explorer folder windows are excluded from title fallback. Follow-up additions: helper warm-up waits for DSH `appReady` and then another 2.5 s (30 s safety net) so it does not compete with session loading; a hidden old composer that still holds DOM focus is no longer selected; client global listeners and the hotkey EventSource are owned by plugin effects and removed/closed on unload or reload. |
| 0.5.2 | Works with DSH `0.4.0-rc.1`: (1) `engines.dsh` is now `>=0.2.0-rc.2 <0.4.0-0 || >=0.4.0-rc.1 <0.5.0-0`, keeping 0.2/0.3 support and admitting 0.4.0-rc.1, so DSH 0.4 no longer refuses the bundle as incompatible at startup; (2) image upload matches the 0.4 composer: ordinary Sessions still pass `uploadImages: true`, while a subagent Session passes `false` so its image travels inline; older releases without the Session snapshot keep `true`. Checked against the 0.4.0-rc.1 WebServer route registration, `conversation.input.left` slot, `InputActions.addAttachments`, `createDrafts`, and `workingDirectory.get(session)` APIs; loaded and capture-self-tested on DSH 0.4.0-rc.1 locally. The 0.5.1 cross-monitor taskbar fix is unchanged. |
| 0.5.1 | Fixed the ghosting of the clock/date in the bottom-right corner of the screen hosting DSH when capturing with the window hidden: after hiding the window the rect patch was expanded 24px for the DWM shadow, which reached into the taskbar while the taskbar was being repainted, so the patch read a torn frame. The patch is now clipped per monitor to its `WorkingArea` (which excludes the taskbar); only a window that really covers the taskbar (fullscreen) is patched into that strip, and a window spanning monitors is patched on each screen. Also verified that DSH `0.3.0-rc.2` ships the same plugin API packages as rc.1. |
| 0.5.0 | Works with DSH `0.3.0-rc.1` and widens the floor to `0.2.0-rc.2`: (1) `engines.dsh` is now `>=0.2.0-rc.2 <0.4.0-0`, so the whole 0.2 and 0.3 lines install and 0.4.0 with its prereleases does not; (2) WebServer routes require a signed-in peer by default from 0.3.0, and the plugin's four routes already sit behind the login, so nothing is opened up anonymously; (3) `conversation.createDrafts` now passes `uploadImages: true` — without it 0.3.0 keeps the image in the browser and inlines base64 at send time, leaving no object in the attachment library for the ledger to point at. Behaviour is otherwise identical to 0.4.12. |
| 0.4.12 | Fixed the "DSH flickers on every capture" report: the old flow hid DSH first and only then captured, leaving roughly 160 ms (60 ms settle + 70 ms capture + 30 ms first frame) where the area DSH occupied showed the desktop behind it. It now works in two passes: the current frame is painted onto the freeze overlay (covering the screen), the overlay is marked `WDA_EXCLUDEFROMCAPTURE` (**visible to you, invisible to BitBlt**), DSH is then hidden and only **the rectangles it occupied** are re-captured (no second full-screen grab), with `DwmFlush` replacing the fixed 60 ms wait; the click-to-DSH-gone time is now about 200 ms (was about 330 ms). The overlay repaints in place — you only see the screen freeze, not DSH disappearing. The overlay and bitmap buffer are warmed up at startup so the first capture does not need an extra black frame. Code is otherwise identical to 0.4.11. |
| 0.4.11 | The shortcut is now **global**: the resident helper claims the system-wide `Ctrl+Alt+1` with `RegisterHotKey`, its main loop polls `PeekMessage` while reading stdin asynchronously, and the press is pushed to the renderer over the new `GET /api/dsh-print-screen/events` (SSE). Previously the renderer-level `keydown` only fired while the DSH window had focus, so clicking the browser made the shortcut dead. Also: windows are brought back to the foreground only when DSH was the foreground window before the shot, so triggering from another app no longer pulls you out of what you were looking at. The `Shift` variant (capture without hiding DSH) still goes through the renderer and needs DSH focus. |
| 0.4.10 | Packaging only: `shot-freeze.png` is now listed in `files[]`. The 0.4.9 tarball contained 9 files while `screenshots.json` listed two images, so consumers of that manifest could not resolve the second preview. Code identical to 0.4.9. |
| 0.4.9 | Six fixes: (1) the ledger is written by a client callback (`/record`) only after the image really landed in a message, so no more entries pointing at empty objects; (2) ledger writes are serialised, so rapid consecutive captures no longer drop entries; (3) `object` is written only when the attachment file actually exists; (4) `Ctrl+Alt+1` calls `preventDefault` first, so the key no longer leaks to the browser while the button is still mounting; (5) the shortcut now targets the session that owns the focused composer, so switching sessions from the sidebar no longer pastes into the previous one; (6) `helper.ps1` now restores windows on the self-test path too (it used to leave DSH as a transparent layer: invisible but still clickable), and a later exception no longer restores a second time and steals focus. Also: `workingDirectory` is resolved at runtime instead of being injected, and session-folder copies reject `..`-style filenames. |
| 0.4.8 | Docs only: the measured failure mode of a deleted attachment object (including the exact error text), a note that `object` in `screenshots.json` is a derived path, and a feedback address. Code identical to 0.4.7. |
| 0.4.7 | Docs: changelog, two real-world cases, clearer install and storage notes. Code identical to 0.4.6. |
| 0.4.6 | Fixed the account email in the npm metadata; behaviour unchanged. |
| 0.4.5 | Deprecated, use the latest release. |
| 0.4.4 | First public release, deprecated. |

## Feedback

`102@qq.com` (add "rr210" in front of 102)

## License

MIT
