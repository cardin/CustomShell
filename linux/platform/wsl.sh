#!/usr/bin/env bash

# Defines WSL-only interoperability and maintenance commands. This file is
# sourced only after WSL detection and color initialization.

# Use VS Code (Windows) as the default editor inside WSL so it opens in the
# Windows-side GUI. Only set here because this file is sourced only on WSL.
if command -v code >/dev/null 2>&1; then
    export EDITOR="${EDITOR:-code --wait}"
fi

# Locate Windows cmd.exe without relying on PATH. Discovery is shared with the
# installer, which embeds the same executable in /usr/local/bin/cmd.exe for
# processes that start without the Windows directories on PATH.
customshell_wsl_core="$({ cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../core" && pwd -P; })"
# shellcheck source=../core/wsl-interop.sh
source "$customshell_wsl_core/wsl-interop.sh"
unset customshell_wsl_core

customshell_cmd_exe="$(customshell_find_cmd_exe || true)"
# A path with quotes or a newline cannot be embedded in the generated wrapper
# or handed to the interpreter safely.
customshell_cmd_usable=false
if customshell_cmd_exe_usable "$customshell_cmd_exe"; then
    customshell_cmd_usable=true
fi

# WSLENV=USERPROFILE/up (set by Windows setup) hands the translated Windows
# profile path only to processes launched by wsl.exe. sshd, `su -`, and systemd
# services start Bash directly, so derive the same value through cmd.exe there
# rather than leaving the WSL helpers and the SSH mirror without it.
if [[ -z ${USERPROFILE:-} && "$customshell_cmd_usable" == true ]] &&
    command -v wslpath >/dev/null 2>&1; then
    customshell_windows_profile="$("$customshell_cmd_exe" /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r')"
    if [[ -n "$customshell_windows_profile" ]]; then
        customshell_translated_profile="$(wslpath -u "$customshell_windows_profile" 2>/dev/null)" ||
            customshell_translated_profile=""
        if [[ -n "$customshell_translated_profile" ]]; then
            export USERPROFILE="$customshell_translated_profile"
        fi
    fi
fi

if [[ -z ${USERPROFILE:-} ]]; then
    echo -e "${Blue}Need to share WSL variable \$USERPROFILE!"
    echo -e "${Blue}Ignore this error if you're using \"su -\". Next time, use \"su root\"."
fi

# Open links with the default Windows browser on any WSL device so tools such
# as `npm login` and `az login` use the Windows-side GUI instead of requiring a
# Linux browser. sensible-browser evals $BROWSER, so export a generated
# space-free wrapper that runs rundll32.exe with url.dll,FileProtocolHandler.
# cmd.exe `start` is unusable because cmd.exe re-parses its own command line,
# splitting a URL at `&` and expanding `%VAR%` pairs, while WSL passes each
# argument to a Windows binary as one argv entry. explorer.exe was rejected too:
# it treats a long authorize URL as a shell path and opens Documents instead.
customshell_rundll32_exe="$(customshell_find_rundll32_exe || true)"
customshell_rundll32_usable=false
if customshell_cmd_exe_usable "$customshell_rundll32_exe"; then
    customshell_rundll32_usable=true
fi

if [[ "$customshell_rundll32_usable" == true ]]; then
    customshell_wrapper="${HOME:?HOME is not set}/.cache/customshell/windows-browser"
    # Refresh when BROWSER is unset or already names the managed wrapper, so a
    # shell that inherited the path picks up generator changes without a restart.
    if [[ -z ${BROWSER:-} || ${BROWSER:-} == "$customshell_wrapper" ]]; then
        customshell_wrapper_content="$(printf '#!/bin/sh\n# Open files or URLs with the default Windows handler from WSL.\n# CustomShell maintains this wrapper; see linux/platform/wsl.sh.\n# rundll32.exe receives one argv per argument, so cmd.exe never re-parses a\n# URL and characters such as & and percent escapes arrive unchanged.\nexec "%s" url.dll,FileProtocolHandler "$@"\n' "$customshell_rundll32_exe")"
        if [[ ! -f "$customshell_wrapper" ||
            "$(<"$customshell_wrapper")" != "$customshell_wrapper_content" ]]; then
            mkdir -p -- "$(dirname -- "$customshell_wrapper")" &&
                printf '%s\n' "$customshell_wrapper_content" >"$customshell_wrapper" &&
                chmod 755 -- "$customshell_wrapper"
        elif [[ ! -x "$customshell_wrapper" ]]; then
            chmod 755 -- "$customshell_wrapper"
        fi
        [[ -x "$customshell_wrapper" ]] && export BROWSER="$customshell_wrapper"
    fi
fi
unset customshell_cmd_exe
unset customshell_cmd_usable customshell_windows_profile customshell_translated_profile
unset customshell_rundll32_exe customshell_rundll32_usable
unset customshell_wrapper customshell_wrapper_content

# wcd
# Changes directory using a Windows-style path converted by wslpath.
wcd() {
    if [[ -z ${1:-} ]]; then
        echo "Usage: wcd WINDOWS_PATH" >&2
        return 2
    fi
    cd "$(wslpath "$1")" || return
}

# wpushd
# Pushes a Windows-style path, converted by wslpath, onto the directory stack.
wpushd() {
    if [[ -z ${1:-} ]]; then
        echo "Usage: wpushd WINDOWS_PATH" >&2
        return 2
    fi
    pushd "$(wslpath "$1")" || return
}

# cmd
# Executes the supplied command through Windows Command Prompt.
cmd() { cmd.exe /C "$@"; }

# release-ram
# Requests that Linux drop filesystem caches through the kernel interface.
release-ram() { echo 1 | sudo tee /proc/sys/vm/drop_caches; }

# mirror-win-ssh
# Mirrors the Windows SSH directory into WSL and applies OpenSSH permissions.
mirror-win-ssh() (
    if ! command -v rsync >/dev/null 2>&1; then
        echo "Error: rsync is not installed." >&2
        echo "Install it with: sudo apt install rsync" >&2
        return 1
    fi
    if ! command -v cmd.exe >/dev/null 2>&1; then
        echo "Error: cmd.exe not found. Are you running inside WSL?" >&2
        return 1
    fi
    if ! command -v realpath >/dev/null 2>&1; then
        echo "Error: realpath is not installed." >&2
        return 1
    fi
    if [[ -z ${USERPROFILE:-} ]]; then
        echo "Error: USERPROFILE is not set; refusing to infer a Windows SSH source." >&2
        return 1
    fi

    local home_path src dest
    home_path="$(realpath -m -- "${HOME:?HOME is not set}")" || return 1
    src="$(realpath -m -- "$USERPROFILE/.ssh")" || return 1
    dest="$(realpath -m -- "$home_path/.ssh")" || return 1
    if [[ "$home_path" == / || "$dest" == / || "$src" == / || "$src" == "$dest" ]]; then
        echo "Error: Refusing unsafe SSH mirror paths." >&2
        return 1
    fi
    if [[ ! -d "$src" ]]; then
        echo "Windows .ssh directory not found: $src" >&2
        return 1
    fi
    if [[ -L "$USERPROFILE/.ssh" || -L "$home_path/.ssh" ]]; then
        echo "Error: SSH mirror source and destination must not be symbolic links." >&2
        return 1
    fi
    if [[ -n "$(find "$src" -type l -print -quit)" || -n "$(find "$src" -type f -links +1 -print -quit)" ]]; then
        echo "Error: Windows SSH source contains symbolic or hard links." >&2
        return 1
    fi

    local staging="" backup="" preserve_backup=false
    trap '
        [[ -z "$staging" ]] || rm -rf -- "$staging"
        if [[ -n "$backup" && "$preserve_backup" != true ]]; then rm -rf -- "$backup"; fi
    ' EXIT

    staging="$(mktemp -d "$home_path/.ssh.customshell.stage.XXXXXX")" || return 1
    if ! rsync -a "$src/" "$staging/"; then
        echo "Error: Failed to stage the Windows SSH directory." >&2
        return 1
    fi

    chmod 700 "$staging" || return 1
    find "$staging" -type d -exec chmod 700 {} \; || return 1
    find "$staging" -type f -exec chmod 600 {} \; || return 1
    find "$staging" -type f -name '*.pub' -exec chmod 644 {} \; || return 1
    [[ ! -f "$staging/known_hosts" ]] || chmod 644 "$staging/known_hosts" || return 1
    [[ ! -f "$staging/authorized_keys" ]] || chmod 600 "$staging/authorized_keys" || return 1
    [[ ! -f "$staging/config" ]] || chmod 600 "$staging/config" || return 1

    if [[ -e "$dest" ]]; then
        if [[ ! -d "$dest" ]]; then
            echo "Error: SSH mirror destination is not a directory: $dest" >&2
            return 1
        fi
        backup="$(mktemp -d "$home_path/.ssh.customshell.backup.XXXXXX")" || return 1
        rmdir -- "$backup" || return 1
        if ! mv -- "$dest" "$backup"; then
            echo "Error: Failed to stage the existing SSH directory." >&2
            return 1
        fi
        preserve_backup=true
        if ! mv -- "$staging" "$dest"; then
            if mv -- "$backup" "$dest"; then
                backup=""
                preserve_backup=false
                echo "Error: Failed to publish SSH mirror; the original was restored." >&2
            else
                echo "Error: Publication and rollback failed; original SSH data is at: $backup" >&2
            fi
            return 1
        fi
        staging=""
        preserve_backup=false
        rm -rf -- "$backup"
        backup=""
    else
        mv -- "$staging" "$dest" || return 1
        staging=""
    fi

    echo "Mirrored $src -> $dest"
    ls -ld "$dest"
    ls -l "$dest"
)
