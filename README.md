<h1 align="center">Ballast</h1>

<p align="center"><strong>A native macOS tiling window manager that remembers how you work on each display.</strong></p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#layouts">Layouts</a> ·
  <a href="#shortcuts">Shortcuts</a> ·
  <a href="#settings">Settings</a> ·
  <a href="#troubleshooting">Troubleshooting</a>
</p>

![Illustration of Ballast in Stack layout: artwork on the left, code and a chart on the right, with Space and window controls above.](docs/ballast.svg)

Keep your editor beside a browser at your desk. Unplug your monitor and switch to scrolling columns on your laptop. Ballast remembers the layout you chose for each setup, so the same windows stay together, in the same order.

- **Make room automatically.** Open a window and Ballast tiles it alongside the others. Close it and the remaining windows fill the gap.
- **See what’s open.** Each display has a Space Bar for switching workspaces and an App Bar with one icon per window, even when several belong to the same app.
- **Move windows your way.** Swap tiles with the keyboard, drag a window onto another tile, or drop its icon on a different Space.

## Install

**[Download Ballast for Mac](https://github.com/andyhite/ballast/releases/latest/download/Ballast.dmg)** · Apple Silicon · macOS 15 Sequoia or later

1. Open **Ballast.dmg** and drag **Ballast** to **Applications**, or install with Homebrew: `brew install --cask andyhite/tap/ballast`. If Homebrew requires trust, [review the cask](https://github.com/andyhite/homebrew-tap/blob/HEAD/Casks/ballast.rb), run `brew trust --cask andyhite/tap/ballast`, and retry the install.
2. Open Ballast from Applications. Look for the split rectangle in the menu bar. Ballast has no Dock icon.
3. Click the icon, choose **Grant Accessibility…**, and enable **Ballast** in **System Settings → Privacy & Security → Accessibility**. Ballast uses this permission to move and resize windows. It starts tiling automatically when you grant access.
4. Optional: to start Ballast when you log in, turn on **Settings → General → Launch at Login**. It’s off until you turn it on. If macOS asks for approval, choose **Open Login Items Settings** and allow Ballast.

Ballast is signed with a Developer ID and notarized by Apple, so it opens without warnings. If macOS says it can’t verify Ballast or that it may be damaged, don’t override the warning: move that copy to the Trash and download it again from the link above. To check a copy, run `spctl --assess --type execute --verbose /Applications/Ballast.app`. A good copy reports `accepted` and `source=Notarized Developer ID`.

### Try it with three windows

1. Open three windows on the same display. Choose **Layout → Stack** from the Ballast menu to give one window most of the screen.
2. Press <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>G</kbd> to give the windows equal space in a grid. Press <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>S</kbd> to switch back.
3. Choose **Layout → Save to This Setup** to keep a changed layout, or a temporary display from **Move Space to Display**, for this Space and display setup. If the option is absent, nothing differs from what’s saved.

### Pause tiling

Choose **Pause Tiling** in the menu bar to move windows freely without quitting. Ballast brings back windows it moved offscreen, including Scrolling columns that are less than half visible. It leaves hidden apps and minimized windows alone. If any window stays offscreen, the menu names it and Ballast keeps its recovery record. Unhide its app or restore it from the Dock if needed, then choose **Retry Restore**.

While paused, **Help → Diagnostic Report** shows how many windows Ballast couldn’t restore, without naming them. It omits the window and Space lists from before the pause. Open a new report after **Retry Restore** to see the updated count.

The pause icon replaces the split rectangle. Ballast stops moving and focusing windows, hides both bars and releases its management shortcuts. The menu, Settings, Help, permission checks, updates and Quit still work. To use one key in both directions, assign **Pause or Resume Tiling** in **Settings → Shortcuts → Windows** (`toggle-tiling`, unbound by default).

Choose **Resume Tiling** to arrange windows on the displays connected now. Surviving windows keep their Spaces and order. Ballast drops closed windows, applies rules to new ones and follows the focused window when possible. Restoring Accessibility access doesn’t end a manual pause. Quitting or installing an update does: pause lasts only until Ballast relaunches and never changes your saved settings.

If Ballast still can’t show a window on a visible Space after you resume, choose **Retry Restore** in the menu. This retries the restore without resetting your layouts or switching focus.

### Session Restoration

Turn on **Settings → General → Session Restoration** to arrange returning windows after an app or Mac restart. It’s off by default, including after an upgrade. You or macOS reopen apps and documents. Ballast never launches them, restores browser tabs or takes focus to restore a session.

Ballast needs a unique match for the app and a stable local document URL the app provides. A title, nickname, window number or position isn’t enough. Unsaved documents, duplicate views of a file and windows with uncertain identities follow the usual app rules. Ballast won’t ask you to pair them.

- **Still open:** Even with this setting off, relaunching Ballast restores Space membership, order, Stack Groups and anchors for the same live windows. Recovery of hidden windows always takes priority.
- **Reopened:** Ignore rules still exclude windows. If Ballast matches a window within 10 minutes of first seeing it, saved placement wins over ordinary placement rules. Ballast restores the Space, relative order, floating or tiled state, nickname, Stack Group order and selection, and preferred anchor percentages. It uses the current displays, layout and minimum sizes, not old coordinates, Compare or temporary maximize. Deleted Spaces stay deleted. Your edits take priority over late matches.
- **Matched after 10 minutes:** The window stays where it is. Ballast restores its nickname, keeps compatible Stack Group links and saves the current placement for next time.

Ballast keeps one encrypted session on this Mac, not a history. It saves those properties, last-seen dates and keyed fingerprints of apps and documents. The key stays separate in the local login keychain. The session contains no raw titles, paths, URLs, Accessibility identifiers or screenshots. Nicknames are saved as labels, never used to identify a window. Session data and keys stay out of diagnostic reports and bug reports.

When a window closes, Ballast removes its entry only if the same app process is still running at least 15 seconds later. If the app quits during that time, Ballast keeps the entry. A missing window expires seven days after Ballast last identified it, even if you restart again. To stay within 256 entries, Ballast drops the oldest missing windows first. If more than 256 windows are open, Ballast keeps the previous session.

If Ballast can’t access the session key, read the session or save changes, check **Settings → General** for the error. Ballast retries after an hour. A damaged file that Ballast can’t decrypt is replaced on the next save. A session from a newer version of Ballast stays untouched.

Choose **Clear Saved Session** to delete the saved entries and their key and cancel pending matches. If restoration is on, Ballast creates a new key and can save windows it observes afterward, including ones still open. Turning restoration off deletes the session and its key and stops collection. Neither action moves windows, changes app rules or erases live-window or emergency recovery. If deletion fails, saving and matching stop. Check access to your login keychain and `~/Library/Application Support/Ballast/Session`, then try **Clear Saved Session** again.

## Layouts

![Layout diagrams, from left to right: Stack, Grid, BSP, Monocle, Track, Scrolling, and Floating.](docs/layouts.svg)

Choose a layout from the menu or press **Control + Option** with the key below. Use **Settings → Layouts** to preview and adjust defaults without switching your current Space.

| Layout | Key | When to use it |
| :--- | :---: | :--- |
| **Stack** | S | Keep a large editor on one side and stack reference windows on the other. |
| **Grid** | G | Compare windows side by side. Set the column count and decide whether to stretch the last row. |
| **BSP** | B | Split the screen into smaller panes. Drag a divider to set the proportions. |
| **Monocle** | M | Focus on one window at a time. Set its width and height for comfortable reading. |
| **Track** | T | Group related windows in rows or columns and resize them together. |
| **Scrolling** | C | Keep wide columns on a small screen. The view scrolls as you move focus. |
| **Floating** | ⇧ F | Place windows freely across the whole Space. To float just one window, use **⌃⌥ F**. |

## Shortcuts

**⌃ Control · ⌥ Option · ⇧ Shift · ⌘ Command**

| Action | Default shortcut |
| :--- | :--- |
| Find a window across all Spaces and displays in Overview | ⌃⌥ O |
| Compare the focused window with another window | ⌃⌥ D |
| Focus a window in a direction | ⌃⌥ Arrow |
| Switch between the last two focused windows, even across Spaces | ⌃⌥ Tab |
| Swap with a neighboring window | ⌃⌥⇧ Arrow |
| Swap a secondary Stack tile with the main window | ⌃⌥⇧ Return |
| Previous / next Space on this display | ⌃⌥⌘ ← / → |
| Switch to a numbered Space | ⌃⌥ 1–9 |
| Send a window to a Space | ⌃⌥⇧ 1–9 |
| Send a window and follow it | ⌃⌥⌘ 1–9 |
| Cycle through favorite layouts | ⌃⌥ L |

Choose **Overview** from the Ballast menu or press **Control + Option + O**. Type an app, window title, nickname or Space name. Use **↑** and **↓** to highlight a window, then press **Return** or click a result to go to it on its own display. Browsing leaves your Spaces and window order alone. Press **Escape** or the Overview shortcut again to cancel.

If you switch to another app, cancelling won’t take focus back from it. Overview closes when displays change or Ballast loses Accessibility access. If a window closes or refuses the switch, check the Ballast menu for the reason.

Ballast starts with four Spaces. Number keys stay with the Spaces you bound them to, even when you reorder them. New Spaces start without shortcuts. Bind them in **Settings → Shortcuts → Spaces**, or choose **Restore Default Shortcuts** to number the first nine Spaces in their current order and reset all other shortcuts. Previous and next stop at either end of the focused display’s list.

When you switch to an empty Space or move the last available window to a hidden Space, the parked window stops receiving keystrokes. Ballast skips minimized windows, full-screen windows and windows in hidden apps when choosing what to focus.

**Full-screen games.** A borderless game gets a temporary Space after the regular Spaces on its display. Both bars and the focus ring disappear there. Space and display shortcuts still work; other Ballast shortcuts are released while the game has focus. Other displays keep their bars.

Switch to a regular Space on the same display to hide the game. Ballast uses macOS Hide, which hides all windows of that app rather than moving its render window offscreen. Select the game in the Space Bar or the Spaces menu to return. When the game leaves full screen, its temporary Space disappears and its window keeps its original place in the regular Space.

If Ballast misses a game, choose **Immersive** for the app in **Settings → App Rules**. This treats the app as immersive even when windowed. Native macOS full-screen Spaces and games that capture a display instead suspend Ballast until you return.

Updates leave existing shortcuts alone. New defaults apply only on first run or when you choose **Restore Default Shortcuts**.

If an app stops responding, Ballast drops window commands that wait more than a second and reports the dropped commands in the menu. A held resize stops if its window or layout changes.

<details>
<summary>More shortcuts: resizing, displays, and tracks</summary>

| Action | Default shortcut |
| :--- | :--- |
| Focus next / previous window | ⌃⌥ N / P |
| Return to the last used Space | ⌃⌥ <kbd>`</kbd> |
| Toggle Monocle | ⌃⌥ Z |
| Maximize or restore | ⌃⌥ Return |
| Make narrower / wider / shorter / taller | ⌃⌥⇧⌘ ← / → / ↑ / ↓ (hold to repeat) |
| Focus the display to the left / right | ⌃⌥ , / . |
| Send to the display to the left / right | ⌃⌥⇧ , / . |
| Move the current Space to the display to the left / right | Unbound. Set **Move Space to Display** in **Settings → Shortcuts**. |
| Group with the previous / next track | Unbound. Set **Group with Previous Track** and **Group with Next Track** in **Settings → Shortcuts → Tracks**. |
| Split out of a track | ⌃⌥ <kbd>\</kbd> |
| Rotate tracks | ⌃⌥⇧ T |
| Restore window layouts | ⌃⌥ R |

</details>

### Preserve a window’s size

Right-click its App Bar icon and open **Anchor**. Choose **Preserve Width**, **Preserve Height**, **Preserve Size** (both), or **Remove Anchor**. In a crowded bar, use **Windows → Anchor** and choose the window by name. You can check a different window without focusing it. Show a hidden tile before capturing a new dimension.

Hover over the anchor mark to see each saved dimension. An exclamation point means the size doesn’t fit. The menu and VoiceOver give the same reason, requested size and actual size. For keyboard access, use **Focused Window → Anchor** or assign **Inspect Anchor** in **Settings → Shortcuts → Windows**. Use the arrow keys and Return to choose an action, or Escape to dismiss. All five commands start unbound.

Ballast saves a percentage of the whole usable display after reserved space and outer gaps. A 900 pt width on 1,800 usable points becomes 600 pt on 1,200. Deliberately resizing that window by dragging or using a resize shortcut updates only the anchored dimension you change. Moving a neighbor or docking doesn’t change the request.

Gaps and app minimums come first. Unanchored tiles absorb changes first. Competing anchors share a shortfall equally until each reaches its minimum. In BSP, this applies only to anchors that meet at the same divider. An anchor deeper in the tree gives way before one closer to the root. A Stack Group uses the largest request on each axis, even from different members. Shared rows and columns stay aligned. Ballast restores each preference when room returns.

Anchors pause in Monocle, Floating, Compare and temporary maximize, and on axes without a usable split. Scrolling preserves only width. Anchors follow the same live window across Spaces, displays and Ballast restarts. [Session Restoration](#session-restoration) can also restore them for reopened documents.

### Share a tile with a Stack Group

Hold **Option** and drag an App Bar icon onto another tiled window’s icon in the same Space. Release when the target is outlined. Or right-click the source icon and choose **Group With…**. The same command is in **Focused Window** in the Ballast menu. The target keeps its place. Only the window you chose joins the end of the group and comes to the front. A window with native tabs counts as one member.

If you minimize a member, restore it before adding another window to the group, ungrouping it, or moving the whole group. Inactive members that Ballast has hidden still work as drop targets.

Click any joined icon to show that member without moving the tile. When space is tight, choose a window by name in **Windows**. **Overview** also lists every member and takes you to its Space and display. In **Settings → Shortcuts → Windows**, assign keys to **Group With…**, **Previous Group Member**, **Next Group Member**, **Detach Window** or **Ungroup**. These commands start unbound and are separate from directional focus and Track commands.

An ordinary drag, send or **Float Window** takes only that window out of the group. **Detach Window** places it alongside the group. **Ungroup** separates all members. A lone remaining window becomes a normal tile. To send everyone together, choose **Move Group** and a Space, or assign a destination key in **Settings → Shortcuts → Spaces**.

The tile uses the largest minimum width and the largest minimum height among its members, even if different windows need them. If it won’t fit, the usual overflow rules apply. Switching layouts or displays keeps the group. **Floating** shows all members separately until you return to a tiled layout. Ballast restores hidden windows on quit and remembers group order and selection on relaunch for the same live windows.

### Compare two live windows

Focus a window and choose **Compare Windows** from the Ballast menu or press **Control + Option + D**. The focused window moves to the left. On the right, search Overview for another window, including one from the same app, another Space or another display. Use **↑** and **↓**, then **Return**, or click a result. Dimmed results explain why a window can’t be compared. Press **Escape** or click **Cancel** to leave without choosing.

Compare brings the window to you without switching Spaces. If it was visible on another display, the same app-icon plate used for Space transitions holds its place. Neither window changes Space or order. The split starts as close to half as the windows allow. Drag the divider or choose **Move Divider Left** or **Move Divider Right** from the Ballast menu. Resizing here doesn’t change your layout.

Once you’ve chosen, type in either app as usual, including **Escape**. Press the Compare shortcut again or click **Compare ×** in the Space Bar to return both windows and focus the original. Switching Spaces or focusing a third window ends Compare and keeps your new destination. Closing either window returns the other. Display changes, pausing, quitting and loss of Accessibility access also end Compare.

Use the divider to resize the split. Moving or resizing a window directly, changing the gaps or toggling bar auto-hide ends Compare. Minimizing a window, hiding its app or taking it full screen also ends Compare. Ballast returns the other window right away and retries the unavailable one when it’s back on the desktop.

If an app refuses to put a window back, Ballast waits longer between retries, up to 64 seconds. The Compare shortcut tells you which window is still being returned. If a window needs more room than the split allows, the picker dims it the next time you try the same pair.

Window commands such as sending a window to another Space, moving it, floating it or grouping it depend on which side has focus. With the left window focused, Compare ends and the command applies to that window. With the right window focused, the command only ends Compare and returns both windows to their places.

When Compare ends, Ballast applies your current layout, tiles new windows and fills gaps left by closed windows. If you borrowed an unselected Stack Group member, Ballast hides it again without changing the group’s selection.

### Move a Space

By default, Ballast assigns Spaces to displays by Space ID, not list position. With two displays, Spaces 1 and 3 start on the first display and 2 and 4 on the second. Removing or reordering a Space leaves the others on their displays.

Until you quit, Ballast remembers which Space each display showed in each setup. When you reconnect, the focused Space takes priority on its display. Other displays show their last Space if it’s still assigned there, or their first assigned Space.

Choose **Spaces → Move Space to Display** and a direction, or use a shortcut you’ve assigned. The focused Space moves to the same neighboring display that **Go to Display** would select. Focus, window membership, order, and layouts stay intact.

- **If the source display has other Spaces**, it shows the next one, or the previous one if you moved the last in the list. The Space you replaced on the destination stays assigned there. Select it in that display’s Space Bar to show it again.
- **If you move the source display’s only Space**, the two visible Spaces swap displays.

The move lasts until you restore layouts, change display setups or quit Ballast. Changing resolution doesn’t undo it. Choose **Save to This Setup** to keep the move. After a swap, this saves both display assignments together, but not the other Space’s temporary layout.

**Restore Window Layouts** (⌃⌥R) returns every Space to its saved display and layout. It resets temporary sizing, Track groups, scrolling positions and maximization without changing which windows belong to each Space or their order.

## Settings

Choose **Settings…** from the menu bar. You can configure Ballast without editing a file.

| Tab | What you can change |
| :--- | :--- |
| **General** | Turn **Launch at Login** on or off. Settings shows what macOS reports, including changes made in System Settings and approval it’s waiting for. Under **Menu Bar**, show the active Space’s layout name next to the Ballast icon. Turn **Check for Updates Automatically** on or off and check now. |
| **Spaces** | Name and reorder Spaces. Assign each a display and layout for each setup, even when disconnected. Center the two bars or move them to opposite edges. |
| **Windows** | Adjust gaps, the active window’s border, and transition previews. |
| **Layouts** | Choose and reorder the layouts in **Cycle Layout**. Direct shortcuts still reach every layout. Tune or reset each layout’s defaults across display setups. |
| **App Rules** | Choose where new windows open. Set a default for an app and add exceptions by window title or Accessibility identifier. |
| **Shortcuts** | Change or clear a binding. **Restore Default Shortcuts** resets every category. Settings refuses a key held by macOS or another app without saving the change. If you set a taken key in `config.json` and choose **Reload Config**, Ballast keeps your choice in the file and uses the previous key if it’s still available. The menu, Settings and the Interactive Tutorial show which key works or say when none does. **Reload Config** tries again. |

<details>
<summary>Using the bars and dragging windows</summary>

- **Space Bar:** Click a name or miniature to switch Spaces. A dashed outline marks an empty Space. Right-click to see its windows and layout.
- **App Bar:** Hover for a window’s title, click to focus, or drag to reorder. An arrow badge marks a window that didn’t fit. Click it to bring the window into view. Drop an icon on a Space to move the window there.
- **Title bar:** Drag a window over another tile, a Space, or another display. The dashed highlight shows where it will land when you release it. Release the window before using a shortcut, menu command, or bar action. Ballast won’t queue commands during a drag. If it skips a command, open the warning icon in the menu bar to see why.

For precise placement, drag an App Bar icon onto another Space and pause until its preview opens. Move into the large map. Use a tile’s top or left edge to insert before it, its bottom or right edge to insert after it, or its center to swap windows. **Add to end** appends the window. The small map shows the result. Release to apply the labelled action without switching Spaces. Press Escape or drag away from the bars and preview to cancel.

Without dragging, right-click the icon and choose **Place in Space**. In the compact **Windows** menu, choose **Place in Space** and pick a window first. Choose a Space, then append or pick a tile and an action. Floating windows and Floating destinations offer only append.

To tell similar windows apart, right-click an App Bar icon and choose **Rename Window…**. In the compact **Windows** menu, choose **Rename Window…** and pick a window. For the focused window, use **Focused Window → Rename Window…** in the menu bar or assign a key in **Settings → Shortcuts → Windows**.

**Save** trims surrounding spaces. Save a blank name or choose **Clear Nickname** to remove it. **Cancel** keeps the old name. Hover to see the app and its current title. Nicknames follow windows across Spaces, displays and title changes without changing app titles or rules. By default they last only while Ballast tracks the window. With [Session Restoration](#session-restoration) on, Ballast also saves nicknames locally for matching reopened documents.

In **Settings → Spaces**, set **Bar tint** from 0% to 60% (default 25%) and its **Tint color**: Automatic (black in Dark Mode, white in Light Mode), Accent, or a custom color (`barTintColor` in `config.json`: `"accent"` or `"#RRGGBB"`). The bars use Liquid Glass on macOS 26 and later and a blurred background on earlier versions.

Turn on **Automatically hide and show bars** (`barAutoHide`, off by default). Hover in the menu bar above the bars to slide them into view over your windows.

</details>

<details>
<summary>Matching windows with app rules</summary>

Choose a running or installed app. Select **All Windows** for an app-wide default, or pick a known window to copy its title or identifier. Shorten the text to match part of it. Use **+** beside a saved rule to add an exception.

**Preview** shows which known windows the rule would match if they opened now, accounting for earlier exceptions. Choose **Refresh Windows** to include newly opened windows. Saving won’t move existing windows.

Ballast checks window rules in order, ignoring case regardless of your Mac’s language. For example, `STRASSE` matches `Straße`. The first match wins; otherwise the app default applies.

Floating panels such as Crest’s Quick Window open as floating windows. They appear in the App Bar and keyboard navigation. Dialogs and windows matching **Ignore** follow their Space but stay out of the bar and navigation.

If no specific rule matches when a standard window opens, Ballast checks title rules once more on the first title it receives or the first change to a placeholder like “New Tab”. Moving, floating, grouping or nicknaming the window cancels that check. Later title changes never move it.

</details>

<details>
<summary>Motion and optional Screen Recording access</summary>

Ballast shows app icons during Space switches, scrolling and Overview, including the Compare picker. To preview window contents instead, enable **Settings → Windows → Use Window Snapshots** and allow Screen Recording. Snapshots stay in memory only during the transition or while the picker is open. Neither picker asks for permission. If snapshots are off, denied or unavailable, you can still search and choose windows by icon and label with the keyboard or pointer.

For instant changes, enable **System Settings → Accessibility → Display → Reduce motion**.

</details>

<details>
<summary>Editing the JSON configuration</summary>

Ballast creates `~/.config/ballast/config.json` on first launch. In **Settings → General**, choose **Open Config File**, edit and save, then choose **Reload Config**. If the file is invalid or removes a Space that still contains windows, Ballast keeps the running configuration and explains the problem in the menu. Remove occupied Spaces in Settings so you can choose where their windows go.

Use a regular file no larger than 1 MiB (1,048,576 bytes). List 1 to 128 Spaces in `spaces`. You can omit `setups`, `shortcuts` (up to 512) and `appRules` (up to 1,024). Omitted lists start empty, and Ballast writes all four lists when it saves. In shortcut actions, write the Space ID without a sign or leading zeros: `focus-space-3`, not `focus-space-03`.

If `config.json` is a symbolic link, Ballast saves changes to its target and keeps the link. If the target is missing, restore it and choose **Reload Config**. Ballast won’t replace the link with defaults.

If Ballast doesn’t recognize a top-level key or a key under `layouts`, the menu and Settings list it. Ballast uses the settings it knows but won’t save changes or upgrade the file while those keys remain. Check the spelling or update Ballast, then choose **Reload Config**.

If Ballast can’t read the configuration or recovery file at startup, it manages no windows. The same applies if a Space still has windows from the last session (including attached windows) and the Space or `config.json` is missing. **Restore Hidden Windows** shows any window Ballast had hidden. Windows that have since closed don’t count.

The menu and Settings explain what to fix. If Ballast could read a valid configuration, Settings and **Last Valid Configuration** in the menu show its Spaces, shortcuts and app rules. Ballast won’t save edits or upgrade the file until you fix the problem and choose **Reload Config**. If Ballast couldn’t create `config.json` on first launch, make the folder writable and choose **Reload Config** to create it.

If the file changes while you’re using Settings, Ballast asks whether to reload it or apply your changes on top. For an App Rules row, **Keep My Change** updates only the field you edited. If the rule is gone, Ballast tells you and leaves the file alone.

`"version"` names the file format, not the Ballast release. This Ballast reads format `1` and older files with no `version` key, which it reads as format 1; it always writes format `1`. Keys added in later releases are optional and take their defaults when absent. A file from a newer Ballast (a higher `version`) is refused and left unchanged: update Ballast to use it.

Before upgrading an older `config.json`, Ballast saves an exact copy in `~/.config/ballast/backups/`, readable only by you. The menu shows where. To restore the original, quit Ballast and copy the backup over `config.json`.

If Ballast can’t write the backup or replace the file, it uses the upgraded settings in memory and leaves the file unchanged. The menu and Settings explain why. Ballast retries on launch, **Reload Config** or a Settings save. It won’t overwrite a file that changed or disappeared during the upgrade.

Upgrading Ballast keeps your configuration as you left it: customized and unbound shortcuts, Space IDs, names and order, each display setup’s Space assignments and layouts (including setups for displays not connected now), window rules, and gap, border, bar and layout preferences. Settings added in a new release take their defaults only where your file doesn’t set them. This holds for every release before 1.0 and after; a release that can’t keep it will say so in its release notes.

</details>

## Troubleshooting

**Where did my windows go?** Ballast moves windows from inactive Spaces and unselected Stack Group members offscreen rather than minimizing them. Focus a group member to show it in the same tile. The Floating layout shows all members until you switch back to a tiled layout. Choose **Quit Ballast** to restore windows and stop tiling, then reopen it to resume. If Ballast crashed, reopen it first. It reads `~/Library/Application Support/Ballast/recovery.json` to find hidden windows.

Quitting also brings back Scrolling columns that are less than half visible. If you paused tiling, Ballast moves parked windows back without unhiding their apps. If Ballast is on hold, it uses its recovery records before quitting. Without Accessibility access, it leaves the records for the next launch.

**Do Stack Groups survive a restart?** Reopening or updating Ballast restores each group’s Space, window order and selection while those same windows are still open. With [Session Restoration](#session-restoration) on, uniquely identified members can also rejoin as their apps reopen. You can use a partial group without waiting for the others.

**Ballast stopped tiling.** If the menu says **Tiling Paused**, choose **Resume Tiling**. If Accessibility is off, grant access again before restoring hidden windows or resuming.

**Why does the menu say “Not responding”?** If an app times out or takes more than a quarter of a second to answer an Accessibility request, Ballast leaves it alone for five seconds. You can still focus other windows unless Ballast needs to hide a window that won’t respond. When the app answers again, Ballast tiles its skipped windows on visible Spaces without taking focus. Ballast also retries requests to report new windows or focus changes if an app was still starting up.

**How long does Ballast remember a closed window?** Some apps hide a window when you close it. If the app stops listing it and macOS keeps it out of the window order for **five minutes**, Ballast removes its tile on the next complete check. A window that returns sooner keeps its Space and position. Being on another macOS desktop isn’t enough to count as closed. Ballast keeps known native tabs, windows it parked, minimized and full-screen windows, and windows of hidden apps. If one window disappears as a new tab bar appears, Ballast keeps its place until it returns or the tab group ends. If macOS can’t confirm the window’s order, Ballast waits for it to disappear from the window server or for the app to quit.

**Why can tabs appear as separate windows?** macOS can give each native tab its own window number. Once two windows have hosted the same Accessibility tab bar in the same app, Ballast keeps one tile and one App Bar item. Switching tabs updates the title and directs window actions to the selected tab without changing the tile’s Space, position, size, or float setting. App rules run when the tile first joins a Space, not on each switch.

- **First tab:** If one window gains a tab bar as exactly one ungrouped window of the same app disappears from the list but stays open, Ballast keeps its Space and position instead of applying the app’s Space rule again. If the match is ambiguous, normal rules apply. Ballast waits to see both tabs host the same bar before treating them as one tile.
- **Merge:** Once Ballast sees the same bar on both windows, it removes the extra tile. A missing window alone doesn’t prove a merge.
- **Detach:** When previously grouped windows appear separately, the original bar keeps the tile. If both lose the bar, the last selected window keeps it. Ballast places the detached window immediately after that tile without changing focus, unless an app rule or saved placement applies.
- **Close:** When one window remains and a complete listing shows no tab bar, Ballast keeps the tile and treats it as an ordinary window again.

The bar must belong to the listed window and include at least two distinct native tab buttons in its Accessibility contents. A tab view that reports the selected page as its contents doesn’t qualify. If macOS temporarily stops reporting the bar or the selected window, Ballast keeps the tile and its recovery record. While the window is grouped, Ballast checks that the bar still belongs to it or that macOS still lists it without a tab bar before acting. Matching titles, frames, or process IDs never establish membership.

Not supported: tabs inside an app’s content (such as browser tabs), tabs that haven’t shown their bar, and bars macOS hides or rebuilds (including some full-screen transitions). Ambiguous windows stay independent. This uses the existing Accessibility permission. If macOS can’t provide window numbers, Ballast leaves windows alone.

The rule follows [observations of the shared tab bar in Finder, Terminal, and TextEdit](https://github.com/lwouis/alt-tab-macos/blob/master/src/switcher/state/TabGroupResolverSpecs.md) and [macOS 26 observations of changing window numbers and incomplete listings](https://github.com/nikitabobko/AeroSpace/discussions/2214). These are observed behaviors, not guarantees from macOS.

**A shortcut doesn’t work.** If macOS or another app already uses the key, Ballast names the conflict in the menu. Assign a different key in **Settings → Shortcuts**.

### Supervised hardware checklist: Session Restoration

Run only by hand, with the Mac owner present and approving the restart. Save your work first. Use a disposable account with Accessibility already granted and record the starting setup, order and focus.

1. Verify restoration is off, then turn it on. Open distinct local test documents in two apps and an unsaved window. Move documents to another Space, give one a nickname, group two, select a member and preserve its width.
2. Restart the Mac without closing individual documents. Change the connected displays before login. Open Ballast and let macOS reopen the apps, or reopen them yourself in reverse order.
3. Check Space order, group selection, nickname and width percentage against the current displays. Check that uncertain windows follow ordinary rules with no pairing prompt or focus switch. Move or rename an early return before a late member arrives and verify the edit sticks.
4. Clear the saved session, then disable restoration. Check that windows and rules stay put. Relaunch Ballast with the same windows open to check live recovery, then restart the apps to check that optional placements no longer return.
5. Restore the original setup, order, settings and focus. Record these results separately from automated tests.

### Supervised hardware checklist: native tabs

Run these checks by hand on a Mac with Accessibility enabled. Use a test session with only disposable windows, since **Merge All Windows** affects the entire app. Record the starting display setup, layouts, Space membership, window order, and focus.

1. In Finder, open three windows, including two showing the same folder. Verify separate tiles. Choose **Window → Merge All Windows** and select each tab. Check for one tile and one App Bar item with the selected title.
2. Drag a tab into a new window. Check that the original group keeps its position and the detached window appears once beside it. Merge again, select each tab, and close all but one. Check that the remaining window keeps the tile.
3. Switch to another Ballast Space and back. Check that the window returns on screen. If available, disconnect and reconnect an external display and check membership, order, and focus. Close the last test window and check that its tile disappears.
4. Repeat in Terminal using idle shells. In a browser, switch between ordinary tabs and check that Ballast still sees only the browser window.
5. Restore the starting setup, layout, order, and focus. Record Finder and Terminal results separately from automated tests.

## Updates and removal

**Update:** Choose **Check for Updates…** from the menu bar, or **Check Now** in **Settings → General → Updates**. Ballast asks GitHub for the latest signed release and says what it found: up to date, a new version, offline, or an update it refused because its signature didn’t verify. A new version opens a window with its release notes; nothing downloads or installs until you choose **Install Update**. Ballast only installs updates signed with its own key, for this app.

With Homebrew, you can also quit Ballast and run `brew upgrade --cask andyhite/tap/ballast`. A general `brew upgrade` skips self-updating apps by default.

To check once a day without asking, turn on **Settings → General → Check for Updates Automatically**. It’s off until you turn it on, and checking by hand works either way. An update found in the background doesn’t open a window over your work: the menu shows **Ballast X is available**, and **Check for Updates…** brings it up. If a background check fails before finding an update, the previous status stays in the menu and Settings.

Before an update relaunches Ballast, it brings back every window it hid, as quitting does. If a window can’t be restored, the update waits and Ballast keeps its recovery record. Ballast stays paused if you paused it; otherwise tiling continues. Choose **Retry Restore** when available, then **Install Update**. Quitting now installs the update without reopening Ballast.

You can still update by hand: choose **Quit Ballast**, download the [latest release](https://github.com/andyhite/ballast/releases/latest), replace the app in Applications, and reopen it. If you’re switching from a locally signed build, you may need to remove Ballast from the Accessibility list and grant access again. Updating never turns on Launch at Login.

macOS keeps Ballast’s Accessibility access across an update when both copies have the same code requirement. To check before replacing, open the new DMG and compare `codesign --display --requirements - /Applications/Ballast.app` with `codesign --display --requirements - /Volumes/Ballast/Ballast.app`. Matching `designated =>` lines keep access. Different lines mean you’ll grant access again.

**Uninstall:** Turn off **Settings → General → Launch at Login**, then choose **Quit Ballast** to restore hidden windows.
If Ballast warns that windows may stay hidden, cancel and turn Accessibility access back on before quitting. If it lists windows it couldn’t restore, reopen Ballast with access to retry before uninstalling.

- **Homebrew:** Run `brew uninstall --cask ballast` to keep your settings, or `brew uninstall --zap --cask ballast` to erase settings, recovery data, update preferences and cached downloads too.
- **DMG:** Delete `/Applications/Ballast.app`. To erase saved data too, delete `~/.config/ballast`, `~/Library/Application Support/Ballast` and `~/Library/Caches/io.github.andyhite.ballast`, then run `defaults delete io.github.andyhite.ballast`.

If you erase saved data with either method, also remove the Session Restoration key from your login keychain. If you turned restoration off first, Ballast already removed it.

```sh
security delete-generic-password -s io.github.andyhite.ballast.session-key -a session
```

For either method, remove Ballast from the Accessibility list. If it still appears in **System Settings → General → Login Items**, remove it there. Deleting the app removes its updater; Ballast installs no background services.

<details>
<summary>Developer reference: signing and packaging</summary>

Run these commands from the project root with Xcode selected (`xcode-select -p`).

| Command | Result |
| :--- | :--- |
| `scripts/build` | Builds `build/Ballast.app` in release mode with ad-hoc signing by default. |
| `scripts/build --dev` | Signs the local app with the same Developer ID selection and hardened runtime as a release. Doesn’t install, launch, or notarize it. |
| `scripts/verify [--distribution] [app]` | Checks the bundle ID, version, executable, and signature. `--distribution` also requires a Developer ID signature, hardened runtime, and a secure timestamp. Neither mode checks notarization. |
| `scripts/package` | Builds and verifies the app, creates `build/Ballast-<version>-<build>.zip`, then verifies an extracted copy. |
| `scripts/release --local` | Builds a Developer ID–signed, timestamped DMG for the current Mac architecture and verifies the app inside it. Skips notarization, so the DMG is for local testing only. |
| `scripts/release` | Submits the signed DMG to Apple, requires an `Accepted` result, staples and validates the ticket, and checks Gatekeeper on the DMG and the app inside it before saving `build/Ballast-<version>-<build>.dmg`. |
| `scripts/release --dry-run` | Previews the next version, build number, release channel, and release notes without modifying the checkout. |
| `scripts/release --publish` | Builds and notarizes a snapshot of `main`, merges and pushes the version bump, then publishes `Ballast.dmg`, the versioned `Ballast-<version>-<build>.dmg` and the signed update feed `appcast.xml` on GitHub. After stable publication, updates `Casks/ballast.rb` in `andyhite/homebrew-tap` using the authenticated `gh` account, which needs write access to the tap. |
| `scripts/release {--dry-run \| --publish} --rc` | Previews or publishes the next numbered release candidate, `vX.Y.Z-rc.N`, as a GitHub prerelease. |

To switch between development and production without changing signing identities, run `scripts/build --dev` with the release certificate in your keychain. Quit Ballast, then replace `/Applications/Ballast.app` with `build/Ballast.app`. If you previously used an ad-hoc build, macOS may ask you to grant permissions again. With multiple Developer IDs, set `BALLAST_CODESIGN_IDENTITY` to the full release certificate name.

For local builds that don’t need to share permissions with production, you can also select a stable development certificate:

```sh
security find-identity -p codesigning
BALLAST_CODESIGN_IDENTITY="Apple Development: Name (TEAMID)" scripts/package
```

Replace the example with your identity. `scripts/build` enables the hardened runtime for the app and Sparkle whenever you sign with a certificate. Local ad-hoc and Apple Development packages don’t need a timestamp server or notarization. `scripts/verify` checks that Sparkle’s nested components have valid signatures from the same signer and team as the app. It requires hardened runtime on those components for Developer ID Application builds, even without `--distribution`. The ZIP is for local testing only.

For a DMG, install a **Developer ID Application** certificate and its private key in your keychain. If you have several, set `BALLAST_CODESIGN_IDENTITY` to the full certificate name. Before your first notarized release, run `xcrun notarytool store-credentials ballast-notary` and follow the prompts. The credentials stay in your keychain; never put them in the repository, environment, logs or issues. Use `--local` to skip submission to Apple.

`scripts/release` and `scripts/release --publish` check the Developer ID, `notarytool`, `stapler`, and the `ballast-notary` profile before they commit, push or build anything, and stop with the missing prerequisite. A stable `--publish` also checks the Sparkle update signing key; see [update signing](docs/update-signing.md). They stop if Apple rejects the submission, printing Apple’s log, or if any signature, stapling or Gatekeeper check fails, and then save nothing. By default, `scripts/check` and `scripts/package` sign ad-hoc and never contact Apple.

A passing `scripts/check`, `scripts/package` or `scripts/verify` shows that the tooling works and the signature is valid. Only a notarized release run is release evidence. Before publishing a stable release, record the output of a release candidate’s publish, then on another Mac download its DMG through a browser so it’s quarantined, install it and open it. Check that Gatekeeper accepts it without warnings and that replacing the previous release keeps Accessibility access.

Use Conventional Commits. Since the latest `vX.Y.Z` tag on `origin`, `fix:` and `perf:` trigger a patch, `feat:` a minor, and `!` or a `BREAKING CHANGE:` footer a major (minor before 1.0). The highest bump wins. Other changes alone don’t trigger a release.

Preview with `scripts/release --dry-run`, then run `scripts/release --publish` from a clean `main` checkout synced with GitHub on Apple Silicon with GitHub CLI authenticated. Append `--patch`, `--minor`, or `--major` to either command to override the inferred bump. Use `--major` to ship 1.0.

Stable releases and release candidates run `scripts/check` after checking signing credentials, including on retries and rebuilds. If the checks fail, the script stops before changing the version, pushing to `main`, or uploading files.

Publishing uses a temporary detached worktree. You can keep merging into `main` during checks, signing and notarization. The script copies the verified DMG to `build/`, merges the version commit into `main` and pushes the combined history. The release tag points to the snapshot with its version bump, so later merges ship next time. Leave `Resources/Info.plist` unchanged and the index unstaged for the merge. Only one publish can run per local repository.

Publishing uses Python 3 and the authenticated GitHub CLI. It reports elapsed time for each GitHub draft operation. Each upload has a five-minute limit; other draft requests have 45 seconds. On transient failures, the script retries reads and uploads up to twice. It checks what GitHub received before retrying an upload and verifies every file’s size and SHA-256 hash before publishing.

If publishing stops before the version bump reaches `main`, rerun the original command. Once the bump is on `main`, retry without a version override. If `main` includes changes outside that version commit, review `scripts/release --dry-run --rebuild` first. Run `scripts/release --publish --rebuild` to include those changes under the same unpublished version with a new build number. Keep `--rc` for a pending candidate. An already tagged release cannot be rebuilt.

If GitHub published the stable release but the Homebrew update failed or never ran, rerun `scripts/release --publish` without an override. With no releasable changes, it updates a stale cask using the published `Ballast.dmg` SHA-256 without rebuilding or publishing again. If the tap already lists that version, nothing changes. Release candidates never touch the tap.

Release candidates go through the same signing, notarization, stapling, and Gatekeeper checks as stable releases. Each one targets the next stable version, takes the next unused `-rc.N` for that version on `origin`, and commits the next build number, so builds keep increasing and the stable release that follows gets a higher build than every candidate. A candidate is published as a GitHub prerelease, never latest, with a versioned asset such as `Ballast-1.0.0-rc.1-43.dmg`. The stable download link, stable version inference and the update feed ignore candidates.

To select a candidate:

1. Preview with `scripts/release --dry-run --rc` (add `--major` for 1.0), then publish it with `scripts/release --publish --rc` and the same override. Retry a stopped candidate with `scripts/release --publish --rc` and no override.
2. Identify the candidate under test by its tag and build, for example `v1.0.0-rc.2` build 44. Testers install it from its prerelease page.
3. If testing finds a blocker, land the fix and publish the next candidate. Each one gets a new number and build.
4. To ship the chosen candidate, publish stable from `main` while its release commit is still the head: `scripts/release --dry-run --rc` must report `No changes since v1.0.0-rc.N.`, and then `scripts/release --publish` (with `--major` for 1.0) releases the same code under the next build. If anything has landed since, publish and test a new candidate first.

</details>
