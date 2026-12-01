#!/usr/bin/env bash

# Exercises transactional WSL SSH mirroring, failure cleanup, path validation,
# and shell-option isolation with disposable Windows and Linux homes.

set -u

test_root="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$test_root"' EXIT

# fail
# Reports an assertion failure and terminates the WSL test script.
fail() {
    echo "FAIL: $*" >&2
    exit 1
}

mkdir -p "$test_root/bin" "$test_root/home/.ssh" "$test_root/windows/.ssh"
cat >"$test_root/bin/cmd.exe" <<'EOF'
#!/usr/bin/env bash
if [[ ${1:-} == /c && ${2:-} == *USERPROFILE* ]]; then
    printf 'C:\\Users\\test\r\n'
fi
exit 0
EOF
# The BROWSER wrapper must reach Windows without cmd.exe parsing the command
# line. This fake models Windows interoperability, which passes each argument
# as one argv entry, and exits 0 like rundll32.exe.
cat >"$test_root/bin/rundll32.exe" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do
    printf 'WINDOWS-ARG[%s]\n' "$arg"
done
exit 0
EOF
cat >"$test_root/bin/wslpath" <<'EOF'
#!/usr/bin/env bash
case "${2:-}" in
    'C:\Users\test') printf '/mnt/c/Users/test\n' ;;
    *) printf '%s\n' "${2:-}" ;;
esac
EOF
printf '#!/usr/bin/env bash\nexit 0\n' >"$test_root/bin/code"
cat >"$test_root/bin/rsync" <<'EOF'
#!/usr/bin/env bash
[[ ${RSYNC_FAIL:-false} == true ]] && exit 1
cp -a -- "$2/." "$3/"
EOF
chmod +x "$test_root/bin/code" "$test_root/bin/cmd.exe" \
    "$test_root/bin/rundll32.exe" "$test_root/bin/wslpath" "$test_root/bin/rsync"

echo "old" >"$test_root/home/.ssh/old-key"
echo "new" >"$test_root/windows/.ssh/new-key"

Blue="" HOME="$test_root/home" USERPROFILE="$test_root/windows" \
    PATH="$test_root/bin:$PATH"
export Blue HOME USERPROFILE PATH
unset EDITOR
source "$(dirname "${BASH_SOURCE[0]}")/../platform/wsl.sh"
[[ "${EDITOR:-}" == "code --wait" ]] || fail "EDITOR was not defaulted to code --wait"

export EDITOR="vim"
source "$(dirname "${BASH_SOURCE[0]}")/../platform/wsl.sh"
[[ "${EDITOR:-}" == "vim" ]] || fail "existing EDITOR was overwritten"
mirror-win-ssh >/dev/null || fail "mirror-win-ssh failed"
[[ -f "$HOME/.ssh/new-key" ]] || fail "new SSH content was not published"
[[ ! -e "$HOME/.ssh/old-key" ]] || fail "stale SSH content was not removed"
case $- in *e*) fail "mirror-win-ssh leaked errexit" ;; esac

echo "preserve" >"$HOME/.ssh/preserve-key"
RSYNC_FAIL=true mirror-win-ssh >/dev/null 2>&1 &&
    fail "mirror-win-ssh succeeded when staging failed"
[[ -f "$HOME/.ssh/preserve-key" ]] || fail "failed mirror changed existing SSH data"
[[ -z "$(find "$HOME" -maxdepth 1 -name '.ssh.customshell.*' -print -quit)" ]] ||
    fail "failed mirror left staging or backup directories"

USERPROFILE="" mirror-win-ssh >/dev/null 2>&1 &&
    fail "mirror-win-ssh accepted an empty USERPROFILE"

# USERPROFILE derivation: WSLENV only reaches shells that wsl.exe starts, so
# startup derives the translated Windows profile path through cmd.exe when the
# variable is absent, as in sshd, `su -`, and systemd service sessions.
profile_root="$test_root/profile"
mkdir -p "$profile_root/home" "$profile_root/empty"

Blue="" HOME="$profile_root/home" PATH="$test_root/bin:$PATH" \
    bash -u -c '
    unset USERPROFILE
    source "$1" >"$HOME/derived.out"
    [[ "${USERPROFILE:-}" == /mnt/c/Users/test ]] || exit 2
    grep -q "Need to share WSL variable" "$HOME/derived.out" && exit 3
    exit 0
' bash "$(dirname "${BASH_SOURCE[0]}")/../platform/wsl.sh" ||
    fail "USERPROFILE was not derived through cmd.exe"

# Without Windows command access the variable stays unset and the warning shows.
Blue="" HOME="$profile_root/home" PATH="/usr/bin:/bin" \
    CUSTOMSHELL_WINDOWS_MOUNT="$profile_root/empty" \
    bash -u -c '
    unset USERPROFILE BROWSER
    source "$1" >"$HOME/no-cmd.out"
    [[ -z "${USERPROFILE:-}" ]] || exit 2
    grep -q "Need to share WSL variable" "$HOME/no-cmd.out" || exit 3
' bash "$(dirname "${BASH_SOURCE[0]}")/../platform/wsl.sh" ||
    fail "USERPROFILE was set without Windows command access"

# BROWSER setup: every WSL session gets a wrapper that hands links and paths to
# Windows rundll32.exe url.dll,FileProtocolHandler, which receives each argument
# as one argv entry, so cmd.exe never re-parses a URL. Preexisting values are
# left alone.
# The sources above already exported a value against the disposable browser
# home, so clear it before exercising the wrapper explicitly below.
browser_root="$test_root/browser"
unset BROWSER
mkdir -p "$browser_root/home"

# run_wsl_sh sources platform/wsl.sh in a disposable HOME with the mock
# Windows commands on PATH.
run_wsl_sh() {
    Blue="" HOME="$browser_root/home" PATH="$test_root/bin:$PATH" \
        bash -u -c "$1" bash "$(dirname "${BASH_SOURCE[0]}")/../platform/wsl.sh"
}

# The wrapper hands the target to the shell through FileProtocolHandler, so the
# URL must arrive as one argv after that fixed handler argument.
run_wsl_sh '
    source "$1"
    [[ "${BROWSER:-}" == "$HOME/.cache/customshell/windows-browser" ]] || exit 2
    wrapper="$BROWSER"
    "$wrapper" https://example.com >"$HOME/wrapper.out" || exit 3
    expected="WINDOWS-ARG[url.dll,FileProtocolHandler]
WINDOWS-ARG[https://example.com]"
    [[ "$(cat "$HOME/wrapper.out")" == "$expected" ]] || exit 4
    first_inode="$(stat -c %i "$wrapper")"
    source "$1"
    [[ "$(stat -c %i "$wrapper")" == "$first_inode" ]] || exit 5
' || fail "BROWSER wrapper was not generated or not idempotent"

# A full authorize URL must reach Windows as one intact argument. cmd.exe used
# to split the command line at `&` and expand `%VAR%` pairs, so `az login`
# opened a truncated URL while the remaining parameters ran as commands.
run_wsl_sh '
    source "$1"
    state="$(printf "a%.0s" {1..470})"
    url="https://login.microsoftonline.com/common/oauth2/authorize?response_type=code&redirect_uri=http%3A%2F%2Flocalhost%3A8400%2F&scope=openid+profile+offline_access&state=$state"
    [[ ${#url} -ge 600 ]] || exit 2
    "$BROWSER" "$url" >"$HOME/url.out" || exit 3
    expected="WINDOWS-ARG[url.dll,FileProtocolHandler]
WINDOWS-ARG[$url]"
    [[ "$(cat "$HOME/url.out")" == "$expected" ]] || exit 4
    "$BROWSER" "$HOME/a file.html" >"$HOME/path.out" || exit 5
    expected="WINDOWS-ARG[url.dll,FileProtocolHandler]
WINDOWS-ARG[$HOME/a file.html]"
    [[ "$(cat "$HOME/path.out")" == "$expected" ]] || exit 6
' || fail "BROWSER wrapper corrupted a URL or path argument"

run_wsl_sh '
    source "$1"
    [[ "${BROWSER:-}" == "$HOME/.cache/customshell/windows-browser" ]] || exit 1
    echo stale >"$BROWSER"
    unset BROWSER
    source "$1"
    grep -q "rundll32.exe" "$BROWSER" || exit 2
    ! grep -q "/C start" "$BROWSER" || exit 3
    "$BROWSER" https://example.com |
        grep -Fxq "WINDOWS-ARG[https://example.com]" || exit 4
' || fail "stale BROWSER wrapper was not regenerated"

# A shell that inherited the managed path refreshes the file in place, because
# the exported value still names it.
run_wsl_sh '
    source "$1"
    echo stale >"$BROWSER"
    source "$1"
    [[ "$BROWSER" == "$HOME/.cache/customshell/windows-browser" ]] || exit 2
    grep -q "rundll32.exe" "$BROWSER" || exit 3
    "$BROWSER" https://example.com |
        grep -Fxq "WINDOWS-ARG[https://example.com]" || exit 4
' || fail "inherited BROWSER wrapper was not refreshed"

# Without rundll32.exe on PATH, the wrapper must find the mounted Windows binary.
win_mount="$browser_root/winmount"
mkdir -p "$win_mount/c/Windows/System32"
printf '#!/usr/bin/env bash\nexit 0\n' >"$win_mount/c/Windows/System32/cmd.exe"
cat >"$win_mount/c/Windows/System32/rundll32.exe" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do
    printf 'FAKE-MOUNT-RUNDLL32[%s]\n' "$arg"
done
exit 0
EOF
chmod +x "$win_mount/c/Windows/System32/cmd.exe" \
    "$win_mount/c/Windows/System32/rundll32.exe"

Blue="" HOME="$browser_root/home" PATH="/usr/bin:/bin" \
    USERPROFILE="$browser_root/home" CUSTOMSHELL_WINDOWS_MOUNT="$win_mount" \
    bash -u -c '
    source "$1"
    [[ "${BROWSER:-}" == "$HOME/.cache/customshell/windows-browser" ]] || exit 2
    expected="FAKE-MOUNT-RUNDLL32[url.dll,FileProtocolHandler]
FAKE-MOUNT-RUNDLL32[https://example.com/a&b]"
    [[ "$("$BROWSER" "https://example.com/a&b")" == "$expected" ]] || exit 3
' bash "$(dirname "${BASH_SOURCE[0]}")/../platform/wsl.sh" ||
    fail "BROWSER wrapper did not use the mounted Windows rundll32.exe"

# Without rundll32.exe the wrapper is not generated, because falling back to
# cmd.exe would corrupt URLs again. The empty-mount case below covers missing
# Windows command access altogether.
cmd_only_mount="$browser_root/cmdonly"
mkdir -p "$cmd_only_mount/c/Windows/System32"
cp "$win_mount/c/Windows/System32/cmd.exe" "$cmd_only_mount/c/Windows/System32/cmd.exe"
Blue="" HOME="$browser_root/home" PATH="/usr/bin:/bin" \
    USERPROFILE="$browser_root/home" CUSTOMSHELL_WINDOWS_MOUNT="$cmd_only_mount" \
    bash -u -c '
    source "$1"
    [[ -z "${BROWSER:-}" ]]
' bash "$(dirname "${BASH_SOURCE[0]}")/../platform/wsl.sh" ||
    fail "BROWSER was set without rundll32.exe"

# With neither cmd.exe on PATH nor a Windows mount, BROWSER is left unset.
mkdir -p "$browser_root/empty"
Blue="" HOME="$browser_root/home" PATH="/usr/bin:/bin" \
    USERPROFILE="$browser_root/home" CUSTOMSHELL_WINDOWS_MOUNT="$browser_root/empty" \
    bash -u -c '
    source "$1"
    [[ -z "${BROWSER:-}" ]]
' bash "$(dirname "${BASH_SOURCE[0]}")/../platform/wsl.sh" ||
    fail "BROWSER was set without Windows command access"

Blue="" HOME="$browser_root/home" PATH="$test_root/bin:$PATH" BROWSER=vim \
    bash -u -c '
    source "$1"
    [[ "$BROWSER" == vim ]]
' bash "$(dirname "${BASH_SOURCE[0]}")/../platform/wsl.sh" ||
    fail "existing BROWSER was overwritten"

# Shared cmd.exe discovery: the installer embeds the same executable in
# /usr/local/bin/cmd.exe, so it must work without a login shell, honor the
# mount root, and reject paths that cannot be embedded safely.
wsl_core="$(dirname "${BASH_SOURCE[0]}")/../core/wsl-interop.sh"

PATH=/usr/bin:/bin CUSTOMSHELL_WINDOWS_MOUNT="$win_mount" \
    bash -u -c 'source "$1"; [[ "$(customshell_find_cmd_exe)" == "$2/c/Windows/System32/cmd.exe" ]]' \
    bash "$wsl_core" "$win_mount" ||
    fail "cmd.exe discovery did not use the mounted Windows directory"

lower_mount="$browser_root/lowermount"
mkdir -p "$lower_mount/d/Windows/system32"
printf '#!/bin/sh\nexit 0\n' >"$lower_mount/d/Windows/system32/cmd.exe"
chmod +x "$lower_mount/d/Windows/system32/cmd.exe"

PATH=/usr/bin:/bin CUSTOMSHELL_WINDOWS_MOUNT="$lower_mount" \
    bash -u -c 'source "$1"; [[ "$(customshell_find_cmd_exe)" == "$2/d/Windows/system32/cmd.exe" ]]' \
    bash "$wsl_core" "$lower_mount" ||
    fail "cmd.exe discovery did not accept the lowercase system32 directory"

PATH=/usr/bin:/bin CUSTOMSHELL_WINDOWS_MOUNT="$browser_root/empty" \
    bash -u -c 'source "$1"; ! customshell_find_cmd_exe' bash "$wsl_core" ||
    fail "cmd.exe discovery reported a binary without a Windows mount"

# The override drives detection for tests and installer checks.
PATH=/usr/bin:/bin CUSTOMSHELL_IS_WSL=true \
    bash -u -c 'source "$1"; customshell_is_wsl' bash "$wsl_core" ||
    fail "WSL override did not report WSL"
PATH=/usr/bin:/bin CUSTOMSHELL_IS_WSL=false \
    bash -u -c 'source "$1"; ! customshell_is_wsl' bash "$wsl_core" ||
    fail "WSL override did not report native Linux"

# Paths with quotes or newlines cannot be embedded in the generated shim.
PATH=/usr/bin:/bin bash -u -c '
    source "$1"
    customshell_cmd_exe_usable "/mnt/c/Windows/System32/cmd.exe" || exit 2
    customshell_cmd_exe_usable "" && exit 3
    customshell_cmd_exe_usable "/mnt/c/a\"b/cmd.exe" && exit 4
    customshell_cmd_exe_usable $'"'"'/mnt/c/a\nb/cmd.exe'"'"' && exit 5
    exit 0
' bash "$wsl_core" || fail "cmd.exe path safety check is wrong"

# Once installed, the shim itself resolves on PATH; discovery must skip it and
# report the Windows binary behind the mount instead.
shim_path_dir="$browser_root/shimbin"
mkdir -p "$shim_path_dir"
printf '#!/bin/sh\nexit 0\n' >"$shim_path_dir/cmd.exe"
chmod +x "$shim_path_dir/cmd.exe"
PATH="$shim_path_dir:/usr/bin:/bin" CUSTOMSHELL_WINDOWS_MOUNT="$win_mount" \
    CUSTOMSHELL_SYSTEM_BIN_DIR="$shim_path_dir" \
    bash -u -c 'source "$1"; [[ "$(customshell_find_cmd_exe)" == "$2/c/Windows/System32/cmd.exe" ]]' \
    bash "$wsl_core" "$win_mount" ||
    fail "cmd.exe discovery returned the installed shim"

# An unrelated cmd.exe on PATH still wins, so existing wrappers are unchanged.
PATH="$test_root/bin:/usr/bin:/bin" CUSTOMSHELL_WINDOWS_MOUNT="$win_mount" \
    CUSTOMSHELL_SYSTEM_BIN_DIR="$browser_root/otherbin" \
    bash -u -c 'source "$1"; [[ "$(customshell_find_cmd_exe)" == "$2/bin/cmd.exe" ]]' \
    bash "$wsl_core" "$test_root" ||
    fail "cmd.exe discovery ignored a PATH binary"

echo "WSL tests passed"
