# Working on Toolshed

The whole app is `toolshed.ps1`. It runs in the Windows PowerShell 5.1 that comes with Windows, and draws its window with WPF. There is nothing to build or install.

Please open an issue before you start on a new tool or a larger change, so we can agree on it first.

## Run it

```powershell
powershell -ExecutionPolicy Bypass -File toolshed.ps1
```

## Test it

```powershell
# Parses every tool, runs the read-only ones, downloads the others and checks them. Starts none of them.
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-Tools.ps1

# Checks the cards, scrolling, search, theme change and small screens. Shows nothing.
powershell -NoProfile -ExecutionPolicy Bypass -STA -File tests\Test-Window.ps1

# Opens the real window, clicks through it and checks the result. Leave the mouse and keyboard alone for a minute.
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Capture-Ui.ps1 -OutDir C:\shots

# Draws every page to a picture, in light and dark
powershell -NoProfile -ExecutionPolicy Bypass -STA -File tests\Render-Pages.ps1 -OutDir C:\shots
```

## Add a tool

Tools are entries in the `$defs` list. Copy one that is close to yours and change it. A tool has to:

- say in plain words what it does (`Desc`, `Detail`), and ask first (`Confirm`) if it changes something that is hard to undo,
- fail when it fails: throw an error instead of ending with a green "Done",
- use `Get-Download` with `Assert-Hash` (a fixed version) or `Assert-Signature` (the publisher's name) for anything it downloads,
- ask for administrator rights (`Admin = $true`) only if it needs them,
- come from its publisher. No activation scripts, cracks or licence workarounds.

## Update a pinned download

1. Download the new version from the publisher and read what changed.
2. Put the new address and SHA-256 in the tool's `Body`, and the version in its `Detail`.
3. Run `Test-Tools.ps1`.

## Keep in mind

- `toolshed.ps1` stays plain ASCII, so it survives any download encoding. Use `[char]0x....` in code and `&#x....;` in XAML.
- Nothing gets compiled. `Add-Type` with C# writes to the temp folder and fails for some account names.
- PowerShell likes to wrap objects before it hands them to WPF. The comments in the data section say where that matters.

## The website

`site` holds https://utility.candygoogy.dev: static files, no framework. `site\build.ps1` puts the page and the script together in `site\dist`.
