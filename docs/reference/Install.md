# Installing and upgrading CustomShell

Run the setup script on first installation, after pulling upgrades, and whenever
the repository moves to a new location. It is idempotent: re-running it makes no
changes when the setup is already current.

```ps1
# Windows
& <repo>\pwsh\Install.ps1
```

```sh
# Linux and WSL
bash <repo>/linux/install.sh
```

## What the setup script does

- Adds a marker-delimited block to the shell profile that sources the entry
  point (`pwsh/main.ps1` or `linux/main.sh`). On Windows the block is written to
  the current user's all-hosts profile (`profile.ps1`). On Linux and WSL a
  second managed block in `~/.profile` sources the runtime-generated
  `~/.config/customshell/env.sh` for POSIX login shells (`sh -lc`) and Bash
  login shells, whose startup does not reach CustomShell's interactive
  `.bashrc` block. Both Linux blocks also point `BASH_ENV` at
  `linux/noninteractive.sh` when it is empty, so `bash -c` and scripts started
  by tools inherit the user-local paths and portable defaults. A stale block is
  updated in place; an unmarked manual `source` line is reported and left
  untouched.
- Persists the environment values listed under
  [Persistent environment](#persistent-environment).
- Installs a `cmd.exe` shim at `/usr/local/bin/cmd.exe` on WSL, using sudo only
  for that file. Processes started without the Windows directories on PATH, such
  as the OpenCode Desktop server, need it to launch Windows programs and the
  default browser. `CUSTOMSHELL_SYSTEM_BIN_DIR` relocates the target, and
  `--no-wsl-shim` skips it.
- Installs or registers shared tool configuration:
  - Espanso (Windows): `config/espanso/customshell.yml` is installed into the
    `match/` directory of the root Espanso reports for itself. See
    [Espanso layout](#espanso-layout).
  - Clink (Windows, when `clink` is available): registers `config/clink` as a
    Lua script path with `clink installscripts`; selects the Clink prompt from
    `Settings.psd1` (`oh-my-posh` with `ohmyposh.theme` set to
    `config/omp/catppuccin_gruvbox.json`, or `starship` with `STARSHIP_CONFIG`
    set to `config/starship/catppuccin-powerline.toml`; `none` selects no
    custom prompt); and points `clink.autostart` at
    `config/clink/clink_start.cmd`. Clink only runs inside `cmd.exe`, so it uses
    the standalone (glyph) themes. All changes go through the Clink CLI, and the
    registered path and managed settings are recorded so `-Uninstall` can
    reverse them. When `clink` is not on `PATH`, these steps are skipped with an
    advisory.
  - Git (Linux, when `git` is available): configures the global credential cache
    with a six-hour timeout and records the previous helper values for uninstall.
- Resolves the Espanso root on Windows by asking the tool (`espansod path
  config` then `espanso path config`), then falls back to
  `%APPDATA%\espanso`. The `-EspansoRoot` option overrides detection.
- Reports unavailable expected commands on every run; `-Check` / `--check` also
  reports setup freshness. Missing optional tools never fail the run, and
  profile startup does not enumerate commands.

All other startup behavior remains runtime-managed: PATH, aliases, prompt
initialization, the SSH agent, and the generated `environment.d` and
`customshell/env.sh` files are handled by startup code and are never modified
here.

## What it does not do

- No package installation. The WSL `cmd.exe` shim is the only system file setup
  writes, and it uses sudo only when the target directory is not writable.
- No creation of symbolic links or junctions on Windows; configuration files
  are copied so no elevation is required.
- No changes to secrets, SSH data, or CA certificates. Git credential-helper
  configuration is the only Git state changed. The installer never writes
  `environment.d` or `customshell/env.sh` directly; runtime startup publishes the
  managed values.

## Persistent environment

Setup keeps these values set (Windows values live in the User environment scope
unless noted):

- `GTK_OVERLAY_SCROLLING=0` (Linux only) — use traditional GTK scrollbars. The
  managed profile block exports it and runtime startup publishes it to
  `~/.config/environment.d/90-customshell.conf` for graphical applications.
- `UV_SYSTEM_CERTS=true` — use the platform certificate store for uv, which
  otherwise bundles Mozilla roots. On Linux, startup exports it from the managed
  profile block and publishes it to
  `~/.config/environment.d/90-customshell.conf` for the systemd user session.
- `WSLENV=USERPROFILE/up` — share the Windows user-profile path with WSL,
  translating the path and applying only from Windows to WSL. Shells that
  `wsl.exe` did not start (sshd, `su -`, systemd services) are outside that
  translation; Linux startup derives the same path through `cmd.exe` and
  `wslpath` when Windows command access is available.
- `CONDA_PATH=<directory containing conda.exe>` — set when conda is found on
  `PATH`, so profile startup can lazily initialize conda. It is not set when
  conda is absent, and an existing valid value is respected and left unmanaged.
- `STARSHIP_CONFIG=<repo>\config\starship\catppuccin-powerline.toml` — set when
  `Settings.psd1` selects the `starship` prompt, so Starship (including Clink's
  starship prompt) reads the repository theme. It is cleared when the prompt
  changes away from starship.

On Windows these values and the exact values setup applied are tracked in
`%LOCALAPPDATA%\CustomShell\environment.json`; `-Uninstall` clears values it
still owns, and locally modified values are reported and kept. This ownership
check also applies when a value is no longer desired after settings change.
Legacy `environment.txt` state is read conservatively and migrated on the next
successful install. `CONDA_PATH` is recorded only when setup set it, and
`STARSHIP_CONFIG` only while the starship prompt is selected.
`-EnvironmentScope Process` applies changes to the current process only and
exists so tests never touch the registry.

Windows setup also fills in missing `TMPDIR`, `USER`, `HOME`, `PROJECTS_W`, and
`PROJECTS_L` values in User scope. `PROJECTS_L` is resolved through `wsl.exe`
and stays unset when WSL is unavailable. It never replaces a nonempty value,
even with `-Force`. `-Check`
accepts existing User or Machine values and reports a process-only value as
not persistent. If you want setup to fill that name, rerun it from a process
without the override. An install rerun drops ownership of an edited default.
See [portable environment variables](../INTERFACES.md#portable-environment-variables).

On Linux and WSL, runtime startup also writes a safely shell-quoted copy to
`~/.config/customshell/env.sh`. The managed `~/.profile` block sources it, so
POSIX login shells (`sh -lc`) and Bash login shells see the certificate and tool
values at exec without starting an interactive Bash. The artifact is written
only from values that are present and valid; a missing artifact is a no-op.

On Linux and WSL, rerun setup to add the `TMPDIR`, `PROJECTS_L`, and
`PROJECTS_W` fallbacks to the managed `~/.profile` hook. Bash startup and the
login hook set these at runtime, not through a generated file.

`BASH_ENV` is set to `linux/noninteractive.sh` only when it is empty, in both
Linux blocks. That entry point adds `~/.local/bin` and the Linuxbrew directory
and fills the same `TMPDIR` and project defaults for non-interactive Bash, so a
`bash -c` or script runner launched from a configured session finds the same
commands. It intentionally skips interactive setup. An existing `BASH_ENV` is
kept, so another tool's value wins; remove it and rerun setup to opt in.

Processes already running before setup keep their old environment block, so a
new session may not see new values until the environment refreshes (sign out and
back in, or restart the terminal host). Linux shells pick them up the next time
they start.

## Linux and WSL options

```text
--check              Report current state without changing anything.
--dry-run            Print intended actions without changing anything.
--uninstall          Remove the managed profile, links, Git helper, and
                     generated environment files.
--bashrc <path>      Override the rc file to edit.
--profile <path>     Override the POSIX login profile to edit.
-h, --help           Show help and exit.
```

Linux installs no Espanso configuration; Espanso integration is Windows-only.
On Linux, links created by older versions are not removed automatically: delete
`<root>/match/_base.yml` and `<root>/config/whitelist.yml` if they still point
into the repository.

Linux records previous global Git credential-helper values under
`${XDG_STATE_HOME:-~/.local/state}/customshell/`. `--uninstall` restores them
only while the configured cache helper is still unchanged; a locally modified
helper is reported and kept.

`--check` exits non-zero when the profile block, POSIX login block, or Git
helper are missing or stale, and reports the `CUSTOM_CA_CERT` prerequisite (only
needed on managed devices). Advisories about optional commands do not affect the
exit status.

### tmux clipboard compatibility

The optional `allow-passthrough` setting requires tmux 3.3 or newer. The shared
configuration uses `set -gq` so older versions skip the unsupported setting
without a configuration error. Newer versions need the setting to explicitly
enable passthrough; older versions already provide passthrough without it.

Standard OSC 52 copying may still work on older tmux versions. Older releases
also had DCS passthrough behavior, so the missing option does not by itself prove
wrapped OSC 52 copying will fail. Both paths depend on the outer terminal's OSC 52
support and permissions.

## Windows options

```text
-Check                Report current state without changing anything.
-Help                 Print help and exit.
-DryRun               Print intended actions without changing anything.
-Uninstall            Remove the managed profile block and configuration.
-Force                Replace conflicting configuration files (with a backup).
-ProfilePath <path>   Override the profile file to edit (defaults to the
                      current user's all-hosts profile).
-EspansoRoot <dir>    Override the Espanso configuration root.
-ClinkCommand <cmd>   Override the Clink command (defaults to clink on PATH).
-SettingsPath <path>  Override the settings data file (defaults to
                      pwsh/Settings.psd1).
-StateDir <dir>       Override the install-manifest and state directory.
-EnvironmentScope     User (default) or Process. Process is for testing only.
```

Windows copies `config/espanso/customshell.yml` into `<root>\match`, recording
the destination in `%LOCALAPPDATA%\CustomShell\installed.txt`. On upgrade it also
removes the managed `_base.yml` and `whitelist.yml` files installed by older
releases; files the manifest does not track are left alone. A conflicting file
is skipped unless `-Force` is given, in which case it is backed up to
`<file>.customshell.bak`.
`-Uninstall` removes only tracked files that still match the shipped source, and
reports and keeps locally modified files. Clink state is tracked separately in
`%LOCALAPPDATA%\CustomShell\clink.json`.

`-Check` exits non-zero when the profile block or expected configuration files
are missing or stale, when another profile also sources CustomShell, when a
User-scope environment value differs, or when Clink is installed but its script
path or managed settings are stale. Missing optional commands, and Clink itself,
do not affect the exit status when absent.

## Layout

The entry scripts are thin and delegate to focused modules so behavior is easy to
find and test:

```text
linux/install.sh              linux/install/common.sh
                              linux/install/profile.sh
                              linux/install/environment.sh
                              linux/install/git.sh
                              linux/install/checks.sh

pwsh/Install.ps1              pwsh/Install/Common.ps1
                              pwsh/Install/Profile.ps1
                              pwsh/Install/Environment.ps1
                              pwsh/Install/Espanso.ps1
                              pwsh/Install/Configs.ps1
                              pwsh/Install/Clink.ps1
                              pwsh/Install/Checks.ps1
```

## Prompt configuration

The prompt is selected by `pwsh/Settings.psd1` (PowerShell) or `PRETTY_PROMPT`
(Bash). Oh My Posh and Starship read their themes directly from `config/omp/`
and `config/starship/`. Starship is pointed at the repository theme through
`STARSHIP_CONFIG`, choosing `catppuccin-powerline.toml` for standalone terminals
and `plain-text-symbols.toml` otherwise. Bash keeps glyph themes in bare WSL
sessions and uses plain-text themes in bare native Linux sessions. The Oh My Posh
themes set the git segment's `native_fallback`, so WSL repositories on Windows
drives still show their branch when Windows `git.exe` is not on `PATH`; status
collection there is slower than on the Linux filesystem.

## Espanso layout

Espanso keeps its configuration under a single root containing `config/` and
`match/`. The repository follows that layout: `customshell.yml` is installed
into `match/`, where Espanso loads every YAML file whose name does not start
with an underscore. The file is therefore active in every application;
app-specific filtering is not used.

Scoop installs Espanso in portable mode, so the root is a `.espanso` junction
under `scoop\persist\espanso` (reported by `espanso path config` as the
versioned `scoop\apps\espanso\current\.espanso` path, which points at the same
place). The installer prefers the tool's own report, so it follows updates
across Espanso versions.

## Known limitations

- `BASH_ENV` coverage depends on inheritance. A process that runs no profile,
  such as a Windows to WSL interoperability launch, a service with its own
  environment, or a shell started before setup, keeps its own `PATH` and
  defaults. Restart the launching host after setup.
- Clink configuration is skipped when `clink` is not on `PATH`; installer runs
  report an advisory and `-Check` treats it as optional.
- Clink always uses the standalone (glyph) themes, so a glyph-limited console
  may render them imperfectly.
- `clink.autostart` is executed as a command line, so a repository path
  containing spaces may need manual quoting.
