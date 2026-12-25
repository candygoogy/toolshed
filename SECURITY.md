# Security

Please report security problems privately, not in a public issue. Open the repository's **Security** tab and choose **Report a vulnerability**, or go straight to <https://github.com/candygoogy/toolshed/security/advisories/new>. Only you and I can see the report.

Say what you did, what happened and how to reproduce it. I'll answer in the report.

## In scope

- `toolshed.ps1` and what https://utility.candygoogy.dev serves.
- A way to make Toolshed start a download that fails its checksum or signature check.
- A way for a program without administrator rights to change what an administrator tool runs, through files Toolshed or its tools read or write: the temp folder, `Program Files\Toolshed`, PowerShell modules, settings files.
- A tool that does something its card doesn't say.

## Not in scope

- Problems inside the third-party tools. Please report those to their authors. If one of them is compromised, do tell me too, so I can take it out.
- Malware that already runs as administrator, or that attacks Windows' own permission prompt rather than Toolshed.

Only the current version gets fixes. The address always serves that one.
