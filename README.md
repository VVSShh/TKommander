# TKommander

TKommander is a lightweight, orthodox two-panel file manager written in Tcl/Tk. It is designed for keyboard-driven file browsing, file operations between panels, and quick command-line work in the active directory.

## Requirements

- Tcl/Tk 8.6 or newer
- `wish` available on your `PATH`

The application runs on Linux, macOS, and Windows.

## Start

From this directory, run:

```sh
wish tkommander.tcl
```

You can open two directories at startup:

```sh
wish tkommander.tcl ~/Documents ~/Downloads
```

If a startup directory is omitted or unavailable, TKommander uses the saved directory or your home directory.

## Navigation and panels

| Key | Action |
| --- | --- |
| `Tab` | Switch active panel |
| `Enter` | Open the selected directory or file |
| `Backspace` / `Alt+Up` | Go to the parent directory |
| `Ctrl+L` | Enter a directory path |
| `Ctrl+\` | Go to the filesystem root |
| `Alt+O` | Set the other panel to the current directory |
| `Ctrl+U` | Swap the panel directories |
| `Ctrl+R` | Refresh both panels |
| `Ctrl+H` | Show or hide hidden files |
| `Ctrl+B` / `Ctrl+D` | Add a bookmark / open the bookmark menu |
| Type letters | Jump to the next matching name |

Click a column heading to sort by name, size, or date. Use the **Sort** menu for extension sorting and reverse order.

## Selection and file operations

File operations use marked items when there are any; otherwise, they use the item under the cursor.

| Key | Action |
| --- | --- |
| `Insert` | Mark or unmark the current item and move down |
| `Space` | Mark or unmark; calculate directory size for a directory |
| `+` / `-` | Select / unselect files by name mask |
| `*` | Invert file marks |
| `Ctrl+A` / `Esc` | Mark all / clear marks |
| `F2` | Rename |
| `F3` | View a file; calculate size for a directory |
| `F4` | Edit a file |
| `Shift+F4` | Create and edit a file |
| `F5` / `F6` | Copy / move to the other panel |
| `F7` | Create a directory |
| `F8` / `Delete` | Delete selected items |
| `F9` | Show properties and recursive size |
| `F10` / `Ctrl+Q` | Quit |

The viewer supports text and hexadecimal views, search, and wrapping. It loads up to the first 2 MiB of a file. The editor warns before opening large or binary-looking files and asks whether to save unsaved changes when you close it or quit TKommander. Delete removes items permanently.

## Command line

Press `Ctrl+E` to focus the command line. Commands run in the active panel's directory. Enter `cd DIR` to change that panel's directory. On Unix-like systems commands run through `sh`; on Windows they run through `cmd.exe`. End a command with `&` to start it in the background with output discarded.

Press `Ctrl+Enter` to insert the selected name into the command line. `Up` and `Down` move through command history. `Esc` or `Tab` returns focus to the panel.

## Configuration

TKommander saves its settings to `~/.tkommander.conf` when it quits. The file stores the panel directories, active panel, window geometry, sorting, hidden-file visibility, and bookmarks.

Press `F1` inside the application for the built-in key-binding reference. Use **Help → About** for version information.
