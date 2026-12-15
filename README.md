# Ballast

A tiling window manager for macOS 15 or later. Ballast runs from the menu bar.

## Build and package

From the checkout root, with Xcode selected (`xcode-select -p`):

```sh
scripts/package
```

This builds `build/Ballast.app`, verifies it, and zips it into `build/Ballast-<version>-<build>.zip`. Then it unpacks the zip into a temporary folder and verifies that copy as well. It never installs or launches the app.

| Command | What it does |
| --- | --- |
| `scripts/build` | Builds `build/Ballast.app` in release mode and signs it |
| `scripts/verify [app]` | Checks the bundle identifier (`io.github.andyhite.ballast`), the version against `Resources/Info.plist`, the executable and the signature. Exits nonzero on any mismatch. |
| `scripts/package` | Build, verify, zip, then verify the unzipped copy |

The version comes from `Resources/Info.plist`. `CFBundleShortVersionString` is the release version and `CFBundleVersion` is the build number. Raise both before you hand out a new build.

### Signing

macOS links the Accessibility permission to the app's code signature. Which signature you use decides whether the permission survives a rebuild.

- **Ad-hoc (default).** `scripts/build` signs with `-`. Use this for local testing only. Every rebuild gets a new signature, so macOS treats each one as a new app. After you replace the app, remove Ballast from System Settings → Privacy & Security → Accessibility and grant permission again.
- **Stable identity.** Sign with a certificate from your keychain. Replacement builds then keep the Accessibility permission:

  ```sh
  security find-identity -p codesigning          # list the identities you can use
  BALLAST_CODESIGN_IDENTITY="Apple Development: Name (TEAMID)" scripts/package
  ```

  An Apple Development or Developer ID certificate works. So does a self-signed code-signing certificate made in Keychain Access → Certificate Assistant → Create a Certificate. Sign every build you hand out with the same identity.

`scripts/verify` reports which kind of signature an app has. Notarization is not set up. If you copy a build to another Mac, Gatekeeper will block its first launch. Open it with Control-click → Open.

## Install

1. Unzip `Ballast-<version>-<build>.zip`.
2. Move `Ballast.app` to `/Applications`.
3. Open it. A Ballast icon appears in the menu bar; Ballast has no Dock icon.

To replace a build, choose **Quit Ballast** from the menu first. Then put the new app in its place and open it. If you opened a second copy, the new copy quits and the running one stays.

## First run

1. Click the menu bar icon and choose **Grant Accessibility…**.
2. Turn Ballast on in System Settings → Privacy & Security → Accessibility.
3. Ballast starts managing windows automatically. The menu shows “Observing N windows”.

Ballast starts on launch if it has Accessibility permission and checks again every two seconds. If you revoke permission, Ballast stops managing windows and cannot bring back hidden ones. Grant permission again to restart management, then choose **Show All Windows** or **Quit Ballast** to bring them back.

On the first launch Ballast writes a default configuration to `~/.config/ballast/config.json`.

## Editing your setup

- **Settings…** (⌘,) has five tabs: **Spaces**, **Windows**, **Layouts**, **App Rules** and **Shortcuts**. Ballast checks and saves changes to the config file.
- In **App Rules**, choose a windowed app by name. Ballast lists running and installed apps, excluding background services and menu-bar agents. Use **All Windows** for a default, or pick a known window to copy its title or accessibility identifier. Edit the text to match just part of it. Ballast uses the first matching window rule in the list, then the app default. Matches ignore case and run only when Ballast first sees a standard window. Later title changes and manual moves don’t trigger rules.
- Apps with an **All Windows** rule are dimmed in the picker. Click **+** beside a saved rule to add a window-specific exception for that app.
- **Spaces** lets you choose a display and a saved layout for each Space, even for a setup that isn’t connected. Drag a handle on the left to reorder Spaces, or right-click it to move a Space up or down. Names and order apply to every setup.
- **Windows** sets the gaps between tiles (`innerGap`) and around the layout (`outerGap`) independently. Both default to 8 points and accept 0–64. Choose an active border color (`borderColor`, `#RRGGBB`) or use the system accent. Thickness (`borderWidth`) is 1–8 points, plus 2 with Increase Contrast.
- **Layouts** lets you preview and change one layout at a time. Defaults apply to every display setup. Selecting a layout here doesn’t switch your Space. **Reset** restores only the selected layout’s defaults.
- **Open Config File** opens the JSON file in your default editor. After you edit it, choose **Reload Config**. Ballast refuses a file that does not parse, fails validation, or removes a Space that still holds windows. The menu then shows why, and the running configuration stays as it was. To remove a Space that holds windows, use Settings, which asks where they go.
- If Settings saves while the file has changed on disk, it asks whether to reload the file or apply your change on top of it. It never overwrites a hand edit without asking.
- A layout changed from a key or the menu is temporary. **Save Layout to This Setup** saves it for the current display arrangement.

Each display has two floating bars below the menu bar. They use Liquid Glass on macOS 26 or later and a blurred background on earlier versions. In **Settings → Spaces**, choose **Centered** (the default) to keep the gap between them at the center of the display, or **Edges** to move them to opposite ends. **Bar tint** (`barTint`, 0–60%) adds black in Dark Mode and white in Light Mode. It defaults to 25%. Set it to 0% for untinted glass.

- **Space Bar:** Click a miniature or name to switch Spaces. The accent marks the focused display; a dashed outline means the Space is empty. Right-click for its windows and layout.
- **App Bar:** Each icon represents one window in Space order. The selected window shows its title when space permits. Hover for the full title, click to focus, or drag to reorder. Drop an icon on another Space to send that window there.

Drag a window by its title bar. The solid outline follows the window. A dashed highlight marks the tile to swap with, the Space Bar destination to send to, or the landing area on another display. The tile highlight stays behind the window you’re dragging. Release to commit the move.

Ballast animates tile moves and resizes. Scrolling columns and Spaces slide in the direction of travel: go forward to bring windows in from the right, or back to bring them in from the left. Turn on **System Settings → Accessibility → Display → Reduce motion** for instant changes.

Space switches and scrolling move temporary panels instead of resizing windows at the edge of a display. By default, each panel shows its app icon. To see window contents instead, turn on **Settings → Windows → Use Window Snapshots** and allow Screen Recording. Snapshots stay in memory only for the transition. If permission is off or a snapshot isn’t ready, Ballast uses the app icon.

### Layout defaults

| Layout | What you can change |
| --- | --- |
| Stack | Put the primary window on the left or right and set its width. |
| Floating | Keep windows fully on screen or just keep their title bars reachable. Move off-screen windows to the nearest edge or center them. This also applies to individual windows you float. |
| Monocle | Set the centered window’s width and height and choose whether to use the screen edge gap. |
| BSP | Choose the first split direction and how much of each split goes to its first pane. Dividers you move keep their proportions. |
| Grid | Choose a preferred column count and stretch the last row or align it with the columns above. Keeping windows visible takes priority. |
| Track | Choose rows or columns and group 1–6 consecutive windows per track. Tracks you group, split or resize by hand keep their arrangement. |
| Scrolling | Set the default column width, scroll only when needed or bring the focused column first, and center columns in unused space. Resized columns keep their widths. |

## Shortcuts

In Settings → Shortcuts, choose a category to change or clear a key. Upgrading keeps your saved keys. **Restore Default Shortcuts** replaces all categories with the defaults below. If macOS or another app already uses a key, the menu names it, and that action stays unbound.

| Keys | Action |
| --- | --- |
| ⌃⌥ Arrows | Focus a window in that direction |
| ⌃⌥⇧ Arrows | Swap with a window in that direction |
| ⌃⌥ N / P | Focus next / previous |
| ⌃⌥ 1–9 | Show Space 1–9 |
| ⌃⌥⇧ 1–9 | Send the focused window to Space 1–9 |
| ⌃⌥⌘ 1–9 | Send to Space 1–9 and follow |
| ⌃⌥⌘ ← / → | Previous / next Space on the focused display, stopping at either end |
| ⌃⌥ \` | Return to the last used Space |
| ⌃⌥ S / M / B / G / T / C | Stack / Monocle / BSP / Grid / Track / Scrolling layout |
| ⌃⌥⇧ F | Floating layout for the whole Space |
| ⌃⌥ Space | Cycle layout |
| ⌃⌥ Z | Toggle Monocle |
| ⌃⌥ Return | Maximize or restore |
| ⌃⌥ F | Float or tile the focused window |
| ⌃⌥⇧⌘ ← / → / ↑ / ↓ | Narrower / wider / shorter / taller (hold the keys to repeat) |
| ⌥⌘ ← / → | Group with the previous / next track |
| ⌃⌥ \\ | Split out of track |
| ⌃⌥⇧ T | Rotate tracks |
| ⌃⌥ , / . | Focus the display on the left / right |
| ⌃⌥⇧ , / . | Send to the display on the left / right |
| ⌃⌥ R | Tile windows |

## Recovery

Switching Spaces moves the outgoing windows off-screen without minimizing them. An empty Space shows no managed windows on its display. If a window refuses to move off-screen, Ballast rolls back the switch and names the window in the menu. If windows go missing:

- **Show All Windows** (in the menu) brings back every hidden window.
- **Quit Ballast** shows every hidden window and stops managing windows. Open Ballast again to resume.

Ballast records each window it hides in `~/Library/Application Support/Ballast/recovery.json`. If Ballast crashes or is force-quit, reopen it. Ballast reads this file automatically so **Show All Windows** and **Quit Ballast** can bring those windows back.

## Uninstall

1. Choose **Quit Ballast** from the menu. This shows any hidden windows.
2. Delete `/Applications/Ballast.app`.
3. Remove the permission: `tccutil reset Accessibility io.github.andyhite.ballast`, or remove Ballast from System Settings → Privacy & Security → Accessibility.
4. Optionally, delete your configuration and recovery state: `rm -rf ~/.config/ballast ~/Library/Application\ Support/Ballast`.

Ballast installs no login items, background services or updaters.
