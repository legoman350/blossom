# Blossom

![Blossom: tile, snap and tuck your Mac's windows from the menu bar](docs/images/banner.png)

A macOS menu bar utility with two jobs:

- **Tile** — one hotkey tiles every window on the current desktop into a grid; press
  again to put them all back. The windows are actually moved, so you can keep working in
  the tiled layout.
- **Tuck** — a menu-bar tray for apps you've assigned to **All Desktops** in the Dock.
  Click an app's icon to hide it, click again to bring it back *on the desktop you're on*
  — no "auto-swoosh" to another Space.

Formerly **Tuck**; the tray app was merged into Blossom and the repo renamed.

Keywords: window tiling, grid layout, auto-swoosh, all desktops, space switching, multiple
desktops, menu bar utility, app hider, window management, macOS Spaces

## Install

1. Download **Blossom-x.y.z.zip** from the [Releases](https://github.com/legoman350/blossom/releases)
   page, unzip it, and drag **Blossom.app** into **Applications**.
2. Open it. Blossom isn't notarized by Apple (it's a free, self-signed build), so the first
   time macOS says it can't verify the app. Open **System Settings → Privacy & Security**,
   scroll down to the message about Blossom, and click **Open Anyway**. You only do this
   once. Alternatively, in Terminal:
   `xattr -dr com.apple.quarantine /Applications/Blossom.app`
3. When asked, allow Blossom in **System Settings → Privacy & Security → Accessibility**.
   It needs that to move and resize windows.

Blossom lives in the menu bar (the blossom icon); it has no Dock icon. Requires macOS 13
or later, Apple Silicon or Intel.

## Build

Requires the Xcode Command Line Tools (`xcode-select --install`).

```
./build.sh            # builds build/Release/Blossom.app
./build.sh install    # builds, copies to /Applications, launches
./build.sh test       # runs the layout engine tests
./build.sh release    # universal build + build/Blossom-<version>.zip for a GitHub release
```

Or open **Blossom.xcodeproj** in Xcode and press ⌘R. The *Blossom* scheme builds and runs
the app (Debug, in `build/Debug/`); the *LayoutEngineTests* scheme runs the tests. Both
build paths sign with the same certificate (below), so they share one Accessibility grant.

After adding or removing a source file, run `python3 Tools/gen-xcodeproj.py` to update the
Xcode project (or add the file in Xcode).

## Permissions

**Accessibility** is the only permission, and tiling needs it to move and resize other
apps' windows. Grant it in **System Settings → Privacy & Security → Accessibility**. The
menu bar item shows whether it's granted.

Tuck's hide/show works without it. Accessibility is used only for the optional "open a
new window when the app has none".

The build is ad-hoc signed. If tiling silently stops working after a rebuild, remove
Blossom from the Accessibility list and add it again.

## Settings and hotkeys

To start Blossom when you log in, tick **Open Blossom at login** in Settings → General. It
works once Blossom is installed in /Applications.

Choose **Settings…** (⌘,) in Blossom's menu to change hotkeys. Click a field and press
the new combination: it needs ⌘, ⌃ or ⌥, unless it's an F-key. Esc cancels, and **Clear**
turns that hotkey off. If another app already owns a combination, Blossom says so and
keeps the old one.

| Action | Default |
| --- | --- |
| Tile / Restore | ⌃⌥A |
| Tile Others / Restore | ⌃⌥Q |
| Tuck All / Show All | ⌃⌥H |
| Next Layout | ⌃⌥N |
| Forget Saved Layout | none |
| Open Terminal: a new window of your terminal on the current desktop | ⌃⌥T |
| Switch Windows / Switch Windows Backwards (this desktop only) | ⌥TAB / ⌥⇧TAB |

**Open Terminal** opens a new window of your terminal (Alacritty unless you pick another in
Settings → General: Terminal, iTerm2, Ghostty, WezTerm or kitty) on the desktop you're on,
launching it if needed. It never switches you to a desktop where the terminal already has a window.

**Switch Windows** is ⌘TAB for windows instead of apps, limited to the desktop you're on. Hold
⌥ and tap TAB to step through this desktop's windows, frontmost first; let go of ⌥ to switch. A
quick ⌥TAB jumps to the previous window. ⇧ goes backwards and Esc cancels. Like ⌘TAB, the windows sit in a horizontal row: each shows the
app icon, the window title and a small map of where the window is. There are no live
thumbnails: those would need Screen Recording permission.

Every default except the Switch Windows pair uses **⌃⌥**. To use different modifier keys for all of them at once (⌃⌘, ⌥⌘,
⌃⌥⌘ or ⌃⌥⇧), change **Modifier keys** at the top of Settings → Hotkeys. Shortcuts you've
recorded yourself keep their own keys.

The Settings window also holds the gap between windows (0–12 pt in 1 pt steps, default 8), the Floating
Windows mode and *Reset learned window sizes*.

## Snapping

![Snap positions and their default hotkeys](docs/images/snapping.png)

Move the window you're working in to part of its screen. The Snap Window menu and
**Settings → Snapping** list the same actions in the same order; clicking a menu item does what
its hotkey does. Change any shortcut in Settings.

| Position | Default |
| --- | --- |
| Left / Right / Top / Bottom half | ⌃⌥← ⌃⌥→ ⌃⌥↑ ⌃⌥↓ |
| Top-left / Top-right / Bottom-left / Bottom-right | ⌃⌥U ⌃⌥I ⌃⌥J ⌃⌥K |
| Thirds: press again to cycle left → center → right | ⌃⌥D |
| Two thirds: press again to toggle left ⇄ right | ⌃⌥E |
| Maximize: press again to restore the original size and position | ⌃⌥↩ |
| Center (keeps the size): press again to move it back | ⌃⌥C |
| Fill Empty Space: grow into the largest area no other window covers | ⌃⌥Z |

Turn on *After snapping a window, tile the other windows* (Settings → Snapping) and a
snap also tiles everything else into the space left. Snap to the left half and the rest
fills the right. This doesn't happen after Maximize or Center.

**Fill Empty Space** is the opposite of Tile Others: the other windows stay where they are and
the focused window, floating ones included, moves into the largest empty rectangle between them, one gap from each
edge. If no gap of at least 200 × 200 pt is left, it beeps. Its shortcut is under Settings → Hotkeys.

**Top / Bottom half** change only the height. The window keeps its position and width, so a
left-third window becomes the top-left third. Press ⌃⌥↑ or ⌃⌥↓ again to stretch it to full height,
and again to go back to the half.

If another window manager already uses these keys, Settings shows them as taken. Pick
others, or quit the other app.

## Tiling

![Four of the tiling layouts: Grid, Master + Stack, Columns, Smart Columns](docs/images/layouts.png)

| Action | Result |
| --- | --- |
| **⌃⌥A** | Tile all windows on the current desktop, or restore the saved layout |
| **⌃⌥Q** | Tile Others: keep the focused window where it is and tile the rest beside it. Press again (or ⌃⌥A) to restore |
| Menu → Forget Saved Layout | Drop the saved layout so the next press tiles afresh |
| Menu → Layout | Grid, Master + Stack (frontmost window gets 60%), Columns, Smart Columns, or Settle |
| Settings → Floating windows | Leave floating apps alone (default, others may overlap them), tile around them, or tile them like others. The default for every floating app |
| Right-click a floating app's icon → When Tiling | The same choice for that app only (also in Settings → Floating Apps) |

- One window fills the screen, two split it in half, and more use a near-square grid.
- **Smart Columns** sets up columns first: 3 on an ultrawide screen (wider than 16:9),
  otherwise 2. Extra windows split the columns into top and bottom, starting from the right,
  so the frontmost window keeps its full height longest. When every column is split, it adds
  a column. If minimum sizes don't fit, it uses Grid.
- **Settle** tidies up the arrangement you already have instead of using a fixed pattern.
  Each window stays as close as possible to where it is, at about its current size; overlaps
  and holes are removed. Windows piled on top of each other share the space. With Settle, a
  press after you move, resize, open or close a window settles again; a press with nothing
  changed restores the original layout.
- At most 8 windows are tiled; any beyond that are left alone.
- Works on the display holding the focused window. Each desktop and display keeps its own saved
  layout, so tiling or restoring one leaves the others alone.
- Full-screen windows are skipped. Windows that can't be resized are placed at their own
  size, centered in a cell.
- Minimum window sizes are learned per app, and stubborn windows get bigger cells. Windows
  overlap only when nothing fits.
- Floating apps (below) aren't tiled by default: they're left where they are and other windows
  may tile underneath them. *Tile Around Them* keeps the space they use clear, and *Tile Like
  Others* tiles them too. Set it for all of them, or per app.

**Divider handle.** Hover over the border between two windows that touch and it lights up
with a handle in its middle, like iPad's Split View. Drag it and both windows resize; after
tiling a grid it moves the whole column or row boundary. Outer edges resize one window, as
usual. It works for any windows on the current desktop that touch (within the gap), whether
tiled, snapped or arranged by hand, and stops at each window's minimum size. Settings →
Tiling → Shared edges chooses which borders get a handle: Both (default), Horizontal Only
(side-by-side windows), Vertical Only (stacked windows) or None.

## Tuck

### Setup

1. Right-click an app's Dock icon → **Options** → **Assign To** → **All Desktops**.
2. Its icon appears in your menu bar within ~3 seconds, in one group with Blossom's icon.
   ⌘-drag moves the whole group. For separate icons, or if the group doesn't fit beside a
   notch, turn off *Group menu bar icons* in Settings → Floating Apps.

You can also tick any running app under **Floating Apps** in Blossom's menu. To stop managing
an app, set its Dock assignment back to **None**, or untick it.

Tuck doesn't move anything. macOS already puts All-Desktops windows on every desktop, so
Tuck just switches the app between hidden and shown, using only supported APIs.

### Use

| Action | Result |
| --- | --- |
| Click an app icon | Tuck the app away, or bring it back to this desktop |
| Right-click (or ctrl-click) an app icon | Menu: Show/Tuck Away, Tuck All Away, Auto-tuck, new-window option, Refresh |
| **⌃⌥H** | Tuck all floating apps away, or bring them all back |
| Dimmed icon | That app is tucked away (hidden or minimized) |

**Auto-tuck** is set per app: off, when the app loses focus, or when you switch Spaces
(the default).

Settings from the standalone Tuck app are imported automatically on first launch. Quit the
old Tuck.app so you don't get two icons for every floating app.

### Known limitations

- **Hiding is per app, not per window.** Everything the app has open is hidden.
- **Menu bar space is finite.** On a notched MacBook Pro, icons that overflow past the
  notch don't render. Three or four floating apps is a comfortable ceiling.
- **The Dock tile stays**, and a tucked app is still in ⌘-Tab and Mission Control.
  Removing it from those needs private APIs.
- **Full-screen apps are out of scope.** macOS won't assign them to All Desktops.
- **Finder** resists hiding and behaves oddly as a floating app.
- The app list refreshes on a 3-second poll.
- If no icons appear for Dock-assigned apps, the read of the Dock setting may have broken
  on your macOS version. Use the **Floating Apps** list instead.
