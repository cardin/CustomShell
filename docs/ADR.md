# Architecture decision records

An ADR records a significant decision that was accepted, with its context and
consequences. Write it when the decision is accepted, not at merge time. Do not
rewrite an accepted ADR to match later code: add a new ADR and mark the old one
`Superseded by ADR-NNNN`. Preserve accepted history.

Not every architectural fact qualifies. Write an ADR when the decision involves
a non-obvious trade-off, is costly to reverse, or constrains multiple components
or a compatibility surface. If the tree already shows it, or a requirement
already states it, leave it in the design or requirement instead.

Format: `ADR-NNNN`, four digits. Numbers are stable once the record is referenced
or merged; rejected drafts are removed before that. Status is `Accepted`,
`Superseded by ADR-NNNN`, `Deprecated`, or `Rejected`.

## Index

| ID | Title | Status |
| --- | --- | --- |
| ADR-0001 | Installer-owned environment values, runtime publication | Accepted |
| ADR-0002 | Use native names for portable environment variables | Accepted |
| ADR-0003 | Non-interactive Bash environment through BASH_ENV | Accepted |
| ADR-0004 | Open WSL files and URLs with explorer.exe | Superseded by ADR-0005 |
| ADR-0005 | Open WSL files and URLs through url.dll,FileProtocolHandler | Accepted |

## ADR-0001: Installer-owned environment values, runtime publication

- **Status:** Accepted
- **Date:** 2026-11-12 (recorded; the practice predates this record)

**Context.** Some values must survive across sessions and reach processes that
never source the interactive shell. Profile blocks alone do not cover
`systemd --user`, graphical applications, or POSIX login shells.

**Decision.** Setup owns the persistent values and records what it set. Runtime
startup publishes the Linux values to
`~/.config/environment.d/90-customshell.conf` and
`~/.config/customshell/env.sh`. Setup never writes those generated files
directly. Uninstall removes only values and files it still owns.

**Consequences.** Setup and startup have separate responsibilities that must
not blur. Modified values and files are reported and kept rather than
overwritten. A running process keeps its old environment until it restarts.

## ADR-0002: Use native names for portable environment variables

- **Status:** Accepted
- **Date:** 2026-11-22

Use the native Linux names rather than CustomShell-specific aliases so scripts
can use the same names on Windows and WSL. Persist missing Windows values at
setup so they reach processes that do not load PowerShell. Existing values
take precedence over defaults, and WSL keeps its own user and home.
See [portable environment variables](INTERFACES.md#portable-environment-variables).

## ADR-0003: Non-interactive Bash environment through BASH_ENV

- **Status:** Accepted
- **Date:** 2026-11-23

**Context.** Non-interactive Bash (`bash -c`, script runners, agent shells)
reads no profile. The managed `.bashrc` block is skipped because the stock
Debian guard returns for non-interactive shells, and `~/.profile` is read only
by login shells. Those processes therefore missed `~/.local/bin` and the
portable defaults even though the values were configured.

**Decision.** Both managed blocks export `BASH_ENV` to
`linux/noninteractive.sh` when it is empty. That entry point composes only
`core/paths.sh` and `core/portable-env.sh`; it never sources `linux/main.sh`.
A nonempty `BASH_ENV` is preserved so another tool's setting wins.

**Consequences.** Children of a managed shell receive the paths and defaults,
including tools that spawn Bash themselves. The entry point must stay silent and
free of interactive setup, because it runs for every non-interactive Bash. The
contract stops at inherited environments: processes launched without a profile,
such as a Windows to WSL interoperability process, or started before setup, are
unaffected and keep their own environment. Moving the repository requires a
reinstall so the exported path follows it.
See [non-interactive shells](INTERFACES.md#non-interactive-shells).

## ADR-0004: Open WSL files and URLs with explorer.exe

- **Status:** Superseded by ADR-0005
- **Date:** 2026-12-01

**Context.** The generated `BROWSER` wrapper ran `cmd.exe /C start`, so every
URL passed through cmd's own command-line parser. WSL hands a Windows binary
each argument as one argv entry, but cmd re-parses that line: `&` starts another
command and `%VAR%` pairs expand, so an OAuth authorize URL opened truncated and
`az login` ran the remaining query parameters as commands. Quoting does not
cover both cases: cmd expands `%` inside double quotes and `cmd /C` has no
escape for it.

**Decision.** The wrapper runs Windows `explorer.exe` with `"$@"`, through WSL
interop only. It ignores explorer's exit status, which is 1 even on success, and
is not generated when `explorer.exe` cannot be found; there is no cmd.exe
fallback.

**Consequences.** URLs and paths keep `&`, `%`, `+`, and spaces intact, and
there is no PowerShell startup cost. The wrapper's status cannot report a
failed open. Sessions that exported the wrapper path refresh the file in place,
so generator changes reach them without a restart. Linux-absolute paths are not
translated; relative and Windows paths resolve as before.

## ADR-0005: Open WSL files and URLs through url.dll,FileProtocolHandler

- **Status:** Accepted
- **Date:** 2026-12-01

**Context.** ADR-0004 replaced cmd.exe with explorer.exe, which works for short
URLs but not for the real one: `az login`'s 612-character authorize URL makes
explorer.exe open a File Explorer window at Documents and no browser tab, while
`https://example.com` still opens Edge. explorer.exe treats the long argument as
a shell path and drops it. The alternatives are closed: cmd.exe still re-parses
the URL because WSL does not quote the argument for it (`start` also reports
"Access is denied"), and powershell.exe cannot run from this WSL at all
(`Invalid argument`), so `Start-Process` is unavailable.

**Decision.** The wrapper execs `rundll32.exe url.dll,FileProtocolHandler "$@"`.
WSL passes each argument as one argv entry, so the URL never reaches a command
interpreter, and FileProtocolHandler hands the target to the shell, which also
opens files with their default program. Discovery mirrors cmd.exe: PATH first,
then the mounted Windows System32 directory. There is no cmd.exe fallback, and
the wrapper is generated only on WSL when rundll32.exe is found.

**Consequences.** Full authorize URLs and paths keep `&`, `%`, `+`, and spaces,
and the wrapper returns rundll32's status, which is 0 on success. Sessions that
exported the wrapper path refresh the file in place. Linux-absolute paths are
still not translated to Windows paths.
