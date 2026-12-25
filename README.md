<p align="center">
  <img src="assets/icon/toolshed-256.png" width="96" height="96" alt="">
</p>

<h1 align="center">Toolshed</h1>

<p align="center">
  <b>The tools I reach for when I fix a Windows PC, in one window.</b><br>
  Repair Windows, clean it up, install apps and find out what's wrong.
</p>

```powershell
irm https://utility.candygoogy.dev | iex
```

Paste that into PowerShell on Windows 10 (version 1803 or newer) or Windows 11. Nothing gets installed, and opening the window changes nothing.

Open PowerShell first, then paste. Microsoft Defender can block the command when PowerShell is started with it, as in `powershell -Command "irm ... | iex"`, because malware often starts that way.

<picture>
  <source media="(prefers-color-scheme: light)" srcset=".github/readme/repair-light.png">
  <img src=".github/readme/repair-dark.png" alt="The Repair page of Toolshed: create a restore point, repair system files, repair the Windows image, scan the system drive, reset Windows Update and reset the network stack, each with a Run button">
</picture>

**Status:** new. I use it on Windows 11 myself, so if something looks wrong on Windows 10, [tell me](https://github.com/candygoogy/toolshed/issues/new/choose).

## What's in it

| Page | Tools |
|---|---|
| **Home** | What the PC is, how full its drives are and what needs attention: a pending restart, a full drive, Secure Boot off |
| **Repair** | Restore point, SFC, DISM, CHKDSK scan, Windows Update reset, network reset, memory test, advanced startup |
| **Clean up** | [WinUtil](https://github.com/ChrisTitusTech/winutil), [Win11Debloat](https://github.com/Raphire/Win11Debloat), [O&O ShutUp10++](https://www.oo-software.com/en/shutup10), Disk Cleanup, Storage settings |
| **Apps** | Pick from 46 apps and install them together with winget, or update everything you have |
| **Diagnose** | Drive health, recent crashes, battery report, Reliability Monitor, [Autoruns](https://learn.microsoft.com/sysinternals/downloads/autoruns), [Process Explorer](https://learn.microsoft.com/sysinternals/downloads/process-explorer), [TCPView](https://learn.microsoft.com/sysinternals/downloads/tcpview), [CrystalDiskInfo](https://crystalmark.info/en/software/crystaldiskinfo/) |
| **Windows tools** | Shortcuts to the built-in consoles that are hard to find |

## Why not just WinUtil?

Use it. If debloating Windows is all you want, run WinUtil or Win11Debloat directly. Toolshed starts those same tools, and puts repairs, app installs and diagnostics next to them.

What it adds is a look before you press the button. Click any tool and you get what it does, where it comes from and the commands it runs:

<picture>
  <source media="(prefers-color-scheme: light)" srcset=".github/readme/commands-light.png">
  <img src=".github/readme/commands-dark.png" alt="The WinUtil card opened: a description, a link to its source and the commands that download it, compare its checksum and start it">
</picture>

It has no activation scripts, cracks or licence workarounds, and it won't get any.

## Before you run a stranger's script

Read it first: [`toolshed.ps1`](toolshed.ps1). The address gives PowerShell that same file. To compare them yourself:

```powershell
irm https://utility.candygoogy.dev/toolshed.ps1 -OutFile from-address.ps1
irm https://raw.githubusercontent.com/candygoogy/toolshed/main/toolshed.ps1 -OutFile from-github.ps1
Get-FileHash from-address.ps1, from-github.ps1
```

Both hashes must be the same. A test compares them every day too.

- **Administrator rights are asked for per tool.** The window itself runs without them, unless you started it from an administrator terminal.
- **Downloads are checked.** WinUtil, Win11Debloat and CrystalDiskInfo must match a checksum written in the script. The Sysinternals tools and ShutUp10++ must carry a valid signature from Microsoft or O&O. If the check fails, the file isn't started. This covers the file Toolshed downloads, not what a tool fetches by itself later.
- **Bigger changes ask first.** Resetting Windows Update or the network, restarting, and installing or updating apps all say what will happen before they do it.
- **It sends me nothing.** There is no telemetry and no account.

## What it leaves behind

| Folder | What's in it |
|---|---|
| `Documents\Toolshed` | Your reports. If Windows blocks that folder, they go to `%LOCALAPPDATA%\Toolshed` |
| `Program Files\Toolshed` | Downloaded tools that run as administrator, and small files that tell the window how a tool ended |
| `%TEMP%\Toolshed` | Working files |

WinUtil and Win11Debloat keep their own logs and backups in `%LOCALAPPDATA%\winutil` and `%LOCALAPPDATA%\Win11Debloat`. You need those backups to undo what Win11Debloat changed.

Delete the folders in the table and Toolshed is gone. What a tool changed in Windows stays changed, so create a restore point first.

## Help

Something broke, or a tool is missing? [Open an issue](https://github.com/candygoogy/toolshed/issues/new/choose). Security problems go through a [private report](SECURITY.md). To change something yourself, start with [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE). The tools it downloads have their own licenses.
