#!/usr/bin/env sh
# bootstrap.sh - one-time, idempotent device setup for Android/Termux.
#
# Run it by hand on the device, from a checkout of this repository:
#     sh bootstrap.sh [--dry-run] [--dev] [--herdr] [--claude]
#
# What it does (and nothing else):
#   1. installs zsh, openssh, termux-api, jq, python from stock Termux repositories
#      (only missing packages; no explicit upgrades, sources untouched), then
#      verifies python3 can execute Python 3 code
#   2. makes zsh the Termux login shell (chsh -s zsh) if it is not already
#   3. adds a marked block to ~/.zshrc that puts bin/ on PATH
#   4. adds a marked block to ~/.termux/termux.properties (pinned extra keys);
#      a profile chosen with `fm profile apply` lives in that same block and is
#      left alone here
#   5. creates ~/.config/fm/config from config/fm.conf.example if it is absent
#   6. only with --dev: also installs shellcheck, git, make and clang from the
#      same repositories, and bats-core (not packaged for Termux) from its
#      upstream Git tag, verified against a pinned commit, into ~/.local, so
#      `make check` can run on the device
#   7. only with --herdr: installs starship and curl from the same
#      repositories, the official Herdr aarch64 binary (not packaged for
#      Termux) from its pinned release into ~/.local/bin after a SHA-256
#      check, config/starship.toml as ~/.config/starship.toml if absent, and
#      config/herdr.toml as ~/.config/herdr/config.toml if absent
#   8. only with --claude: installs Claude Code through the pinned
#      claude-code-termux release (a launcher package that downloads
#      Anthropic's linux-arm64 build and patches it for Termux's glibc). Both
#      its .deb and its install.sh are SHA-256 checked before anything runs.
#      This is the one step that changes package sources: the installer adds
#      Termux's glibc repository (the glibc-repo package) and the package
#      merges two keys into ~/.claude/settings.json.
#
# What it never does: install Android apps, create or copy SSH keys, edit
# ~/.ssh, touch any host, open ports, or run outside Termux.
# Existing files are preserved: only the marked block is replaced or removed, the first
# change to a file leaves a <file>.dotfiles-termux.bak copy, symlinked targets
# are skipped, and a second run changes nothing.

set -u

BEGIN_MARK='# >>> dotfiles-termux >>>'
END_MARK='# <<< dotfiles-termux <<<'
BACKUP_SUFFIX='.dotfiles-termux.bak'
PACKAGES='zsh openssh termux-api jq python'
# --dev only: what `make check` needs. bats-core has no Termux package, so it
# comes from a pinned upstream tag whose commit must match before installing.
DEV_PACKAGES='shellcheck git make clang'
BATS_REPO=https://github.com/bats-core/bats-core.git
BATS_TAG=v1.10.0
BATS_COMMIT=f7defb94362f2053a3e73d13086a167448ea9133
# --herdr only: the Herdr client for `herdr --remote`, plus the prompt. Herdr
# has no Termux package; its static Linux build is pinned by SHA-256. Keep the
# version in step with the host's Herdr and update all three lines together.
HERDR_PACKAGES='starship curl'
HERDR_VERSION=v0.9.5
HERDR_URL=https://github.com/herdrdev/herdr/releases/download/v0.9.5/herdr-linux-aarch64
HERDR_SHA256=17d7536f2da50859523680ef279dffcac8e4a235f4e46fe8da6c2ec44141897c
# --claude only: Claude Code through gtbuchanan/claude-code-termux. Its release
# .deb and the install.sh from the release's tag commit are pinned by SHA-256
# (this release ran Claude Code on the Galaxy Fold, 2026-11-19; the earlier
# v2026.11.85 broke grep and find in Claude Code's Bash tool, upstream issue
# #112). Update the version, both URLs and both checksums together after
# reviewing a release.
CLAUDE_PACKAGES='curl bash'
CLAUDE_TERMUX_VERSION=v2026.11.104
CLAUDE_DEB_URL=https://github.com/gtbuchanan/claude-code-termux/releases/download/v2026.11.104/claude-code-termux_2026.11.104_aarch64.deb
CLAUDE_DEB_SHA256=2ec95c145da5c193c7d41d8021e1f808c98e30f848859ade6818c1335a3a0945
CLAUDE_INSTALL_URL=https://raw.githubusercontent.com/gtbuchanan/claude-code-termux/e1e690d9d337896539b798b9a65758f1f27ba762/install.sh
CLAUDE_INSTALL_SHA256=fe31165565ec0c0bfefdbc2ac3503056cab570c282f74eefc4a3f70f32b858e9

EX_OK=0
EX_FAIL=1
EX_USAGE=2
EX_NOT_TERMUX=3

dry_run=0
dev=0
herdr=0
claude=0
work=
skipped=0
shell_failed=0

usage() {
  cat <<'USAGE'
usage: sh bootstrap.sh [--dry-run] [--dev] [--herdr] [--claude]

Termux-only device setup. --dry-run prints what would change and changes nothing.
--dev also installs the check tools (shellcheck, git, make, clang, and bats
from its pinned upstream tag into ~/.local) so `make check` runs on the device.
--herdr also installs starship, curl, the pinned Herdr client into ~/.local/bin
(SHA-256 checked), and starship and Herdr configs if you have none.
--claude also installs Claude Code through the pinned claude-code-termux
release (SHA-256 checked). It enables Termux's glibc package repository.
Exit codes: 0 ok, 1 failure, 2 usage, 3 not running inside Termux (nothing was touched).
USAGE
}

say() { printf 'bootstrap: %s\n' "$*"; }
note() { say "$@"; }
warn() { printf 'bootstrap: warning: %s\n' "$*" >&2; }
die() {
  code=$1
  shift
  printf 'bootstrap: %s\n' "$*" >&2
  exit "$code"
}

cleanup() {
  [ -z "$work" ] || rm -rf "$work"
}

# act DESCRIPTION CMD...: run CMD unless --dry-run.
act() {
  desc=$1
  shift
  if [ "$dry_run" -eq 1 ]; then
    say "[dry-run] would: $desc"
  else
    say "$desc"
    "$@"
  fi
}

is_termux() {
  [ "$(uname -o 2>/dev/null)" = Android ] || return 1
  case ${PREFIX:-} in
    */com.termux/files/usr) ;;
    *) return 1 ;;
  esac
  [ -d "$PREFIX/bin" ]
}

# sh_quote VALUE: print VALUE single-quoted for safe use in a shell file.
sh_quote() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

# fingerprint FILE: checksum of FILE, or "none" if it does not exist.
fingerprint() {
  if [ -f "$1" ]; then cksum <"$1"; else echo none; fi
}

step_packages() {
  wanted=$PACKAGES
  [ "$dev" -eq 0 ] || wanted="$wanted $DEV_PACKAGES"
  [ "$herdr" -eq 0 ] || wanted="$wanted $HERDR_PACKAGES"
  [ "$claude" -eq 0 ] || wanted="$wanted $CLAUDE_PACKAGES"
  set --
  for pkg_name in $wanted; do
    if ! dpkg -s "$pkg_name" 2>/dev/null | grep -q '^Status: install ok installed'; then
      set -- "$@" "$pkg_name"
    fi
  done
  if [ $# -eq 0 ]; then
    note "packages already installed: $wanted"
    return 0
  fi
  act "installing packages: $*" pkg install -y "$@" || die "$EX_FAIL" "pkg install failed"
}

step_python() {
  if [ "$dry_run" -eq 1 ]; then
    note "[dry-run] would verify python3 readiness"
    return 0
  fi
  python3 -I -c 'import sys; sys.exit(0 if sys.version_info.major == 3 else 1)' >/dev/null 2>&1 ||
    die "$EX_FAIL" "python3 is missing or unusable after package setup; repair the Termux python package and PATH, then rerun sh bootstrap.sh"
  note "python3 is ready"
}

# step_bats: --dev only. Installs bats-core from BATS_TAG into ~/.local after
# checking the tag resolves to BATS_COMMIT. An existing ~/.local/bin/bats is
# kept: reported when it is the pinned version, otherwise left alone.
step_bats() {
  [ "$dev" -eq 1 ] || return 0
  bats_bin=$HOME/.local/bin/bats
  if [ -e "$bats_bin" ] || [ -L "$bats_bin" ]; then
    if [ "$("$bats_bin" --version 2>/dev/null)" = "Bats ${BATS_TAG#v}" ]; then
      note "bats ${BATS_TAG#v} is already installed at $bats_bin"
    else
      warn "$bats_bin exists and is not Bats ${BATS_TAG#v}; leaving it alone"
      skipped=$((skipped + 1))
    fi
    return 0
  fi
  if [ "$dry_run" -eq 1 ]; then
    say "[dry-run] would install bats $BATS_TAG (commit $BATS_COMMIT) from $BATS_REPO into $HOME/.local"
    return 0
  fi
  command -v git >/dev/null 2>&1 || die "$EX_FAIL" "git is missing after package setup; bats was not installed"
  command -v bash >/dev/null 2>&1 || die "$EX_FAIL" "bash is missing; bats was not installed"
  say "fetching bats $BATS_TAG from $BATS_REPO"
  git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$BATS_TAG" "$BATS_REPO" "$work/bats-core" ||
    die "$EX_FAIL" "could not fetch bats $BATS_TAG; nothing was installed"
  bats_head=$(git -C "$work/bats-core" rev-parse HEAD) ||
    die "$EX_FAIL" "could not read the fetched bats commit; nothing was installed"
  [ "$bats_head" = "$BATS_COMMIT" ] ||
    die "$EX_FAIL" "bats $BATS_TAG resolved to commit $bats_head, expected $BATS_COMMIT; nothing was installed"
  bash "$work/bats-core/install.sh" "$HOME/.local" >/dev/null ||
    die "$EX_FAIL" "installing bats into $HOME/.local failed"
  say "installed bats ${BATS_TAG#v} at $bats_bin"
}

# step_herdr: --herdr only. Installs the pinned Herdr client into ~/.local/bin
# when its SHA-256 matches HERDR_SHA256; an existing ~/.local/bin/herdr is
# kept (reported when it is the pinned build, otherwise left alone).
step_herdr() {
  [ "$herdr" -eq 1 ] || return 0
  herdr_bin=$HOME/.local/bin/herdr
  if [ -e "$herdr_bin" ] || [ -L "$herdr_bin" ]; then
    if [ -f "$herdr_bin" ] && [ ! -L "$herdr_bin" ] &&
      [ "$(sha256sum <"$herdr_bin" 2>/dev/null | cut -d' ' -f1)" = "$HERDR_SHA256" ]; then
      note "herdr $HERDR_VERSION is already installed at $herdr_bin"
    else
      warn "$herdr_bin exists and is not the pinned herdr $HERDR_VERSION; leaving it alone"
      skipped=$((skipped + 1))
    fi
    return 0
  fi
  herdr_arch=$(uname -m 2>/dev/null)
  if [ "$herdr_arch" != aarch64 ]; then
    warn "herdr $HERDR_VERSION is pinned for aarch64, this device is ${herdr_arch:-unknown}; herdr was not installed"
    skipped=$((skipped + 1))
    return 0
  fi
  if [ "$dry_run" -eq 1 ]; then
    say "[dry-run] would install herdr $HERDR_VERSION (sha256 $HERDR_SHA256) from $HERDR_URL into $herdr_bin"
    return 0
  fi
  command -v curl >/dev/null 2>&1 || die "$EX_FAIL" "curl is missing after package setup; herdr was not installed"
  say "fetching herdr $HERDR_VERSION from $HERDR_URL"
  curl -fsSL --proto '=https' --tlsv1.2 -o "$work/herdr" "$HERDR_URL" ||
    die "$EX_FAIL" "could not download herdr $HERDR_VERSION; nothing was installed"
  herdr_sum=$(sha256sum <"$work/herdr" | cut -d' ' -f1) ||
    die "$EX_FAIL" "could not checksum the herdr download; nothing was installed"
  [ "$herdr_sum" = "$HERDR_SHA256" ] ||
    die "$EX_FAIL" "herdr download has sha256 $herdr_sum, expected $HERDR_SHA256; nothing was installed"
  mkdir -p "$HOME/.local/bin" || die "$EX_FAIL" "cannot create $HOME/.local/bin"
  herdr_tmp=$(mktemp "$HOME/.local/bin/.herdr.XXXXXX") || die "$EX_FAIL" "cannot stage herdr in $HOME/.local/bin"
  if cat "$work/herdr" >"$herdr_tmp" && chmod 755 "$herdr_tmp" && [ ! -e "$herdr_bin" ] && mv "$herdr_tmp" "$herdr_bin"; then
    say "installed herdr $HERDR_VERSION at $herdr_bin"
  else
    rm -f "$herdr_tmp"
    die "$EX_FAIL" "installing herdr into $herdr_bin failed"
  fi
}

# fetch_pinned URL FILE SHA256 WHAT: download URL into FILE over HTTPS and
# succeed only when its SHA-256 is SHA256.
fetch_pinned() {
  say "fetching $4 from $1"
  curl -fsSL --proto '=https' --tlsv1.2 -o "$2" "$1" ||
    die "$EX_FAIL" "could not download $4; nothing was installed"
  fetched_sum=$(sha256sum <"$2" | cut -d' ' -f1) ||
    die "$EX_FAIL" "could not checksum $4; nothing was installed"
  [ "$fetched_sum" = "$3" ] ||
    die "$EX_FAIL" "$4 has sha256 $fetched_sum, expected $3; nothing was installed"
}

# step_claude: --claude only. Installs the pinned claude-code-termux release
# when both its .deb and its install.sh match their pins; an installed
# claude-code-termux package is left alone (update it with
# claude-code-termux-update).
step_claude() {
  [ "$claude" -eq 1 ] || return 0
  if dpkg -s claude-code-termux 2>/dev/null | grep -q '^Status: install ok installed'; then
    note "claude-code-termux is already installed; update it with claude-code-termux-update"
    return 0
  fi
  claude_arch=$(uname -m 2>/dev/null)
  if [ "$claude_arch" != aarch64 ]; then
    warn "claude-code-termux $CLAUDE_TERMUX_VERSION is for aarch64, this device is ${claude_arch:-unknown}; Claude Code was not installed"
    return 0
  fi
  case ${TERMUX_VERSION:-} in
    googleplay.*)
      warn "the Google Play build of Termux cannot run Claude Code; install Termux from F-Droid or GitHub. Claude Code was not installed"
      return 0 ;;
  esac
  if [ "$dry_run" -eq 1 ]; then
    say "[dry-run] would install claude-code-termux $CLAUDE_TERMUX_VERSION (deb sha256 $CLAUDE_DEB_SHA256, install.sh sha256 $CLAUDE_INSTALL_SHA256); it enables the glibc-repo package source"
    return 0
  fi
  command -v curl >/dev/null 2>&1 || die "$EX_FAIL" "curl is missing after package setup; Claude Code was not installed"
  claude_deb=$work/${CLAUDE_DEB_URL##*/}
  fetch_pinned "$CLAUDE_DEB_URL" "$claude_deb" "$CLAUDE_DEB_SHA256" "claude-code-termux $CLAUDE_TERMUX_VERSION"
  fetch_pinned "$CLAUDE_INSTALL_URL" "$work/claude-install.sh" "$CLAUDE_INSTALL_SHA256" "the claude-code-termux install.sh"
  say "installing claude-code-termux $CLAUDE_TERMUX_VERSION (adds the glibc-repo package source; downloads Claude Code from Anthropic)"
  CLAUDE_CODE_DEB=$claude_deb bash "$work/claude-install.sh" ||
    die "$EX_FAIL" "the claude-code-termux installer failed; see its output above"
  say "installed claude-code-termux $CLAUDE_TERMUX_VERSION; run claude to sign in"
}

# copy_config_if_absent SRC DEST: copies config/SRC to DEST (mode 600) when
# DEST does not exist; an existing file or link is never touched.
copy_config_if_absent() {
  if [ -e "$2" ] || [ -L "$2" ]; then
    note "$2 exists; leaving it untouched"
    return 0
  fi
  if [ "$dry_run" -eq 1 ]; then
    say "[dry-run] would create $2 from config/$1"
    return 0
  fi
  (umask 077 && mkdir -p "$(dirname "$2")" && cp "$root/config/$1" "$2") ||
    die "$EX_FAIL" "could not create $2"
  say "created $2"
}

# step_herdr_configs: --herdr only. The starship prompt config, and the Herdr
# config at the path Herdr itself reads (HERDR_CONFIG_PATH, else
# $XDG_CONFIG_HOME/herdr/config.toml, else ~/.config/herdr/config.toml).
step_herdr_configs() {
  [ "$herdr" -eq 1 ] || return 0
  copy_config_if_absent starship.toml "${XDG_CONFIG_HOME:-$HOME/.config}/starship.toml"
  copy_config_if_absent herdr.toml "${HERDR_CONFIG_PATH:-${XDG_CONFIG_HOME:-$HOME/.config}/herdr/config.toml}"
}

step_login_shell() {
  current=$(readlink "$HOME/.termux/shell" 2>/dev/null || true)
  if [ "$current" = "$PREFIX/bin/zsh" ] && [ -x "$current" ]; then
    note "login shell is already zsh"
    return 0
  fi
  if [ ! -x "$PREFIX/bin/chsh" ]; then
    warn "chsh not found; run 'pkg install termux-tools' then 'chsh -s zsh'"
    shell_failed=1
    return 0
  fi
  if ! act "setting login shell to zsh" "$PREFIX/bin/chsh" -s zsh; then
    warn "chsh failed; run 'chsh -s zsh' yourself"
    shell_failed=1
    return 0
  fi
  if [ "$dry_run" -eq 0 ]; then
    current=$(readlink "$HOME/.termux/shell" 2>/dev/null || true)
    if [ "$current" != "$PREFIX/bin/zsh" ] || [ ! -x "$current" ]; then
      warn "chsh did not set an executable zsh login shell; run 'chsh -s zsh' yourself"
      shell_failed=1
    fi
  fi
}

# apply_block FILE BLOCKFILE
# Insert or replace the marked block in FILE with the contents of BLOCKFILE
# (which includes the markers). Prints one status line. Returns 0 on success
# or deliberate skip, 1 on a real failure.
apply_block() {
  target=$1
  block=$2
  name=$(basename "$target")
  cand=$work/$name.candidate

  if [ -L "$target" ]; then
    warn "$target is a symlink; leaving it alone. Add the block from $block yourself."
    skipped=$((skipped + 1))
    return 0
  fi
  if [ -e "$target" ] && [ ! -f "$target" ]; then
    warn "$target is not a regular file; skipping"
    skipped=$((skipped + 1))
    return 0
  fi

  if [ ! -e "$target" ]; then
    cp "$block" "$cand"
  else
    nb=$(grep -c -x -F -e "$BEGIN_MARK" "$target" || true)
    ne=$(grep -c -x -F -e "$END_MARK" "$target" || true)
    if [ "$nb" -eq 1 ] && [ "$ne" -eq 1 ]; then
      bl=$(grep -n -x -F -e "$BEGIN_MARK" "$target" | cut -d: -f1)
      el=$(grep -n -x -F -e "$END_MARK" "$target" | cut -d: -f1)
      if [ "$bl" -ge "$el" ]; then
        warn "$target has misordered markers; leaving it untouched. Fix or delete the block by hand."
        skipped=$((skipped + 1))
        return 0
      fi
    elif [ "$nb" -ne 0 ] || [ "$ne" -ne 0 ]; then
      warn "$target has unbalanced dotfiles-termux markers; leaving it untouched. Fix or delete the block by hand."
      skipped=$((skipped + 1))
      return 0
    fi
    if [ "$nb" -eq 0 ]; then
      {
        cat "$target"
        if [ -s "$target" ]; then
          [ -z "$(tail -c1 "$target")" ] || printf '\n'
          printf '\n'
        fi
        cat "$block"
      } >"$cand"
    else
      awk -v b="$BEGIN_MARK" -v e="$END_MARK" -v blk="$block" '
        $0 == b && !done { while ((getline l < blk) > 0) print l; skipping = 1; next }
        skipping { if ($0 == e) { skipping = 0; done = 1 } ; next }
        { print }
      ' "$target" >"$cand" || return 1
    fi
  fi

  if [ -f "$target" ] && cmp -s "$cand" "$target"; then
    note "$target is up to date"
    return 0
  fi
  if [ "$dry_run" -eq 1 ]; then
    say "[dry-run] would update $target"
    return 0
  fi

  dir=$(dirname "$target")
  mkdir -p "$dir" || return 1
  if [ -f "$target" ] && [ ! -e "$target$BACKUP_SUFFIX" ]; then
    cp -p "$target" "$target$BACKUP_SUFFIX" || return 1
    note "saved original as $target$BACKUP_SUFFIX"
  fi
  tmp=$(mktemp "$dir/.$name.XXXXXX") || return 1
  if [ -f "$target" ]; then
    cp -p "$target" "$tmp" 2>/dev/null || true
  fi
  if cat "$cand" >"$tmp" && mv "$tmp" "$target"; then
    say "updated $target"
  else
    rm -f "$tmp"
    return 1
  fi
}

step_zshrc() {
  blk=$work/zshrc.block
  {
    printf '%s\n' "$BEGIN_MARK"
    printf '%s\n' '# Managed by dotfiles-termux bootstrap.sh; edits between the markers are overwritten.'
    printf 'export DOTFILES_TERMUX_DIR=%s\n' "$(sh_quote "$root")"
    # shellcheck disable=SC2016 # literal text for the generated file
    printf '%s\n' '[ -r "$DOTFILES_TERMUX_DIR/config/zshrc" ] && . "$DOTFILES_TERMUX_DIR/config/zshrc"'
    printf '%s\n' "$END_MARK"
  } >"$blk"
  apply_block "$HOME/.zshrc" "$blk" || die "$EX_FAIL" "could not update ~/.zshrc"
}

step_properties() {
  FM_ROOT=$root
  . "$root/lib/fm-profile.sh"
  p_work=$work
  p_inspect
  props=$p_tgt
  case $p_state in
    absent | intact | conflict) ;;
    edited | modified | unknown | outdated)
      note "$props has a managed block that is not the intact bootstrap layout; leaving it untouched"
      return 0 ;;
    *)
      warn "$p_detail; leaving it untouched"
      skipped=$((skipped + 1))
      return 0 ;;
  esac
  if [ "$p_have_block" -eq 1 ] && [ "$p_profile" != default ]; then
    note "$props has a managed block that is not the intact bootstrap layout; leaving it untouched"
    return 0
  fi
  props_conflicts=$(p_find_conflicts "$root/config/termux.properties") || die "$EX_FAIL" "could not check unmanaged settings; nothing was changed"
  if [ -n "$props_conflicts" ]; then
    if [ "$p_have_block" -eq 0 ]; then
      warn "$props already sets a conflicting option outside the managed block; keeping yours, not adding ours"
      skipped=$((skipped + 1))
    else
      warn "$props already sets a conflicting option outside the managed block; removing ours and keeping yours"
      if [ "$dry_run" -eq 1 ]; then
        say "[dry-run] would update $props"
      else
        (p_do_reset) || die "$EX_FAIL" "could not remove the legacy properties block"
      fi
    fi
    return 0
  fi
  if [ "$p_have_block" -eq 1 ]; then
    note "$props is up to date"
    return 0
  fi
  blk=$work/termux.properties.block
  {
    printf '%s\n' "$BEGIN_MARK" &&
    cat "$root/config/termux.properties" &&
    printf '%s\n' "$END_MARK"
  } >"$blk" || die "$EX_FAIL" "could not read bootstrap properties layout"
  before=$(fingerprint "$props")
  apply_block "$props" "$blk" || die "$EX_FAIL" "could not update ~/.termux/termux.properties"
  after=$(fingerprint "$props")
  if [ "$dry_run" -eq 0 ] && [ "$before" != "$after" ] && command -v termux-reload-settings >/dev/null 2>&1; then
    termux-reload-settings || warn "termux-reload-settings failed; restart Termux to apply"
  fi
}

step_fm_config() {
  cfg=${XDG_CONFIG_HOME:-$HOME/.config}/fm/config
  if [ -e "$cfg" ] || [ -L "$cfg" ]; then
    note "$cfg exists; leaving it untouched"
    return 0
  fi
  if [ "$dry_run" -eq 1 ]; then
    say "[dry-run] would create $cfg from config/fm.conf.example"
    return 0
  fi
  cfg_dir=$(dirname "$cfg")
  (umask 077 && mkdir -p "$cfg_dir" && cp "$root/config/fm.conf.example" "$cfg") ||
    die "$EX_FAIL" "could not create $cfg"
  say "created $cfg (set the CT110 route and FM_SESSION; it stays on this device, untracked)"
}

next_steps() {
  config_dir=${XDG_CONFIG_HOME:-$HOME/.config}/fm
  cat <<NEXT

Manual steps this script cannot do (see README.md and docs/tracer.md):
  - Install Termux and Termux:API from the same source (F-Droid or the official
    GitHub releases); mixing sources breaks the add-on. Install the Twingate
    Android app and sign in.
  - Edit $config_dir/config: set FM_HOST, FM_HOSTNAME, FM_SSH_USER,
    FM_KEY_NAME and FM_SESSION. No general SSH config is inherited.
  - Create a device key and have it enrolled on the host. This script does not
    generate keys and the host-side enrollment needs separate authorization.
  - Optional: pick a device preset with 'fm profile list' and 'fm profile apply
    NAME'. List widget shortcuts with 'fm shortcut list' and install each
    chosen shortcut with 'fm shortcut install ID'
    (docs/profiles.md; the add-ons they need are installed by hand).
  - Run the on-device tracer in docs/tracer.md and record the results.
NEXT
  if [ "$dev" -eq 1 ]; then
    # shellcheck disable=SC2016 # literal command for the user to type
    printf '  - Run the source checks: PATH="$HOME/.local/bin:$PATH" make check\n'
  fi
  if [ "$herdr" -eq 1 ]; then
    cat <<'HERDR'
  - herdr --remote reads ~/.ssh/config, which this script never edits. Add a
    Host entry for the host (HostName, User, IdentityFile, IdentitiesOnly yes,
    ForwardAgent no) yourself, then open a new shell and run:
    herdr --remote <host>. It is launch-or-attach: answer no to any offer to
    install, update, restart or hand off the server.
HERDR
  fi
  if [ "$claude" -eq 1 ]; then
    cat <<'CLAUDE'
  - Run claude and sign in. Update it with claude-code-termux-update, never
    Claude Code's own updater (the package sets autoUpdates to false). For a
    new device, follow docs/new-device.md.
CLAUDE
  fi
}

for arg in "$@"; do
  case $arg in
    --dry-run) dry_run=1 ;;
    --dev) dev=1 ;;
    --herdr) herdr=1 ;;
    --claude) claude=1 ;;
    -h | --help) usage; exit "$EX_OK" ;;
    *) usage >&2; exit "$EX_USAGE" ;;
  esac
done

# Refuse everywhere except Termux before any side effect, including mktemp.
is_termux || die "$EX_NOT_TERMUX" "this script only runs inside Termux on Android (nothing was changed)"
if [ -z "${HOME:-}" ] || [ ! -d "$HOME" ]; then
  die "$EX_FAIL" "HOME is not set to a directory"
fi

root=$(cd -P "$(dirname "$0")" >/dev/null 2>&1 && pwd -P) || die "$EX_FAIL" "cannot resolve repository directory"
for required in config/zshrc config/termux.properties config/fm.conf.example config/starship.toml config/herdr.toml lib/fm-common.sh lib/fm-profile.sh; do
  [ -f "$root/$required" ] || die "$EX_FAIL" "incomplete checkout: $required is missing"
done

work=$(mktemp -d "${TMPDIR:-${PREFIX}/tmp}/dotfiles-termux.XXXXXX") || die "$EX_FAIL" "cannot create a temporary directory"
trap cleanup EXIT
trap 'exit 130' INT TERM

[ "$dry_run" -eq 0 ] || say "[dry-run] no changes will be made"
step_packages
step_python
step_bats
step_herdr
step_claude
step_herdr_configs
step_login_shell
step_zshrc
step_properties
step_fm_config
if [ "$skipped" -gt 0 ]; then
  warn "$skipped file(s) were skipped; see the warnings above"
fi
[ "$shell_failed" -eq 0 ] || die "$EX_FAIL" "zsh login setup incomplete; fix chsh as described above, then rerun sh bootstrap.sh"
next_steps
