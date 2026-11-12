# shellcheck shell=sh
# Shared helpers for fm and its libexec/fm-* subcommands. Source, do not execute.
#
# Contract for later slices (see docs/interfaces.md):
#   - exit codes are the FM_E_* constants below
#   - configuration is read only through fm_load_config (parsed line by line, never sourced or evaluated)
#   - every remote word and ssh option is validated before it reaches ssh

# shellcheck disable=SC2034 # the full set is the shared contract for later slices
FM_E_OK=0
FM_E_FAIL=1       # unexpected failure
FM_E_USAGE=2      # bad arguments or bad/missing configuration
FM_E_REMOTE=3     # remote precondition failed (session not running, herdr missing)
FM_E_CONNECT=4    # SSH transport failure (ssh exit 255)
FM_E_DEP=5        # missing local dependency (ssh, Termux:API)
FM_E_UNSUPPORTED=6 # attach-only capability is unavailable
FM_E_COLLISION=7   # a destination name already exists; nothing was overwritten
FM_E_CANCEL=8      # the user cancelled a picker or share sheet

fm_die() {
  fm_code=$1
  shift
  printf 'fm: %s\n' "$*" >&2
  exit "$fm_code"
}

fm_config_path() {
  if [ "${FM_CONFIG+x}" ]; then
    [ -n "$FM_CONFIG" ] || fm_die "$FM_E_USAGE" "FM_CONFIG is empty"
    printf '%s\n' "$FM_CONFIG"
  else
    printf '%s\n' "${XDG_CONFIG_HOME:-${HOME:?HOME is not set}/.config}/fm/config"
  fi
}

# fm_trim VALUE: print VALUE without leading/trailing whitespace.
fm_trim() {
  fm_t=$1
  fm_t=${fm_t#"${fm_t%%[![:space:]]*}"}
  fm_t=${fm_t%"${fm_t##*[![:space:]]}"}
  printf '%s' "$fm_t"
}

# fm_unquote VALUE: drop one pair of matching surrounding quotes.
fm_unquote() {
  fm_u=$1
  case $fm_u in
    \"?*\") fm_u=${fm_u#\"}; fm_u=${fm_u%\"} ;;
    \'?*\') fm_u=${fm_u#\'}; fm_u=${fm_u%\'} ;;
  esac
  printf '%s' "$fm_u"
}

# fm_load_config: read the device-local config file (KEY=VALUE lines, parsed
# never sourced) and apply defaults. Environment variables win over the file.
# Only the keys listed in the case statement below are accepted so typos fail
# loudly. Missing required keys are left empty; fm_require_target checks them.
fm_load_config() {
  fm_cfg=$(fm_config_path) || exit "$?"
  fm_f_host='' fm_f_session='' fm_f_herdr='' fm_f_upload=''
  fm_route_hostname='' fm_route_user='' fm_route_key=''
  if [ -e "$fm_cfg" ]; then
    if [ ! -f "$fm_cfg" ] || [ ! -r "$fm_cfg" ]; then
      fm_die "$FM_E_USAGE" "config is not a readable file: $fm_cfg"
    fi
    fm_n=0
    while IFS= read -r fm_line || [ -n "$fm_line" ]; do
      fm_n=$((fm_n + 1))
      fm_line=$(fm_trim "$fm_line")
      case $fm_line in
        '' | '#'*) continue ;;
        *=*) ;;
        *) fm_die "$FM_E_USAGE" "$fm_cfg:$fm_n: expected KEY=VALUE" ;;
      esac
      fm_key=$(fm_trim "${fm_line%%=*}")
      fm_val=$(fm_unquote "$(fm_trim "${fm_line#*=}")")
      case $fm_key in
        FM_HOST) fm_f_host=$fm_val ;;
        FM_HOSTNAME) fm_route_hostname=$fm_val ;;
        FM_SSH_USER) fm_route_user=$fm_val ;;
        FM_KEY_NAME) fm_route_key=$fm_val ;;
        FM_SESSION) fm_f_session=$fm_val ;;
        FM_HERDR_BIN) fm_f_herdr=$fm_val ;;
        FM_UPLOAD_DIR) fm_f_upload=$fm_val ;;
        *) fm_die "$FM_E_USAGE" "$fm_cfg:$fm_n: unknown key '$fm_key'" ;;
      esac
    done <"$fm_cfg"
  fi
  if [ "${FM_HOSTNAME+x}" ] || [ "${FM_SSH_USER+x}" ] || [ "${FM_KEY_NAME+x}" ]; then
    fm_die "$FM_E_USAGE" "FM_HOSTNAME, FM_SSH_USER and FM_KEY_NAME must be set in the device config file, not the environment"
  fi
  FM_HOST=${FM_HOST-$fm_f_host}
  FM_SESSION=${FM_SESSION-$fm_f_session}
  FM_HERDR_BIN=${FM_HERDR_BIN-${fm_f_herdr:-herdr}}
  FM_UPLOAD_DIR=${FM_UPLOAD_DIR-$fm_f_upload}
  fm_validate_config
}

fm_validate_config() {
  if [ -n "$FM_HOST" ]; then
    case $FM_HOST in
      [!A-Za-z0-9]* | *[!A-Za-z0-9._-]*)
        fm_die "$FM_E_USAGE" "FM_HOST must be an SSH alias (letters, digits, . _ -, starting with a letter or digit)" ;;
    esac
  fi
  if [ -n "$fm_route_hostname" ]; then
    case $fm_route_hostname in
      [!A-Za-z0-9]* | *[!A-Za-z0-9._:-]*)
        fm_die "$FM_E_USAGE" "FM_HOSTNAME must be a literal host address" ;;
    esac
  fi
  if [ -n "$fm_route_user" ]; then
    case $fm_route_user in
      [!A-Za-z0-9_]* | *[!A-Za-z0-9._-]*)
        fm_die "$FM_E_USAGE" "FM_SSH_USER must be a plain login name" ;;
    esac
  fi
  if [ -n "$fm_route_key" ]; then
    case $fm_route_key in
      [!A-Za-z0-9]* | *[!A-Za-z0-9._-]*)
        fm_die "$FM_E_USAGE" "FM_KEY_NAME must be a key filename under ~/.ssh" ;;
    esac
  fi
  if [ -n "$FM_SESSION" ]; then
    # Mirrors Herdr's session-name rule, and additionally refuses a leading
    # '-' or '.' so the name can never be parsed as an option or path.
    case $FM_SESSION in
      [!A-Za-z0-9]* | *[!A-Za-z0-9._-]*)
        fm_die "$FM_E_USAGE" "FM_SESSION may only contain letters, digits, . _ - and must start with a letter or digit" ;;
    esac
    [ "${#FM_SESSION}" -le 64 ] || fm_die "$FM_E_USAGE" "FM_SESSION is longer than 64 characters"
  fi
  if [ -n "${FM_UPLOAD_DIR:-}" ]; then
    fm_ud=$(printf '%s' "$FM_UPLOAD_DIR" | LC_ALL=C tr -d '[:cntrl:]')
    [ "$fm_ud" = "$FM_UPLOAD_DIR" ] || fm_die "$FM_E_USAGE" "FM_UPLOAD_DIR must not contain control characters"
  fi
  case $FM_HERDR_BIN in
    -* | '' | *[!A-Za-z0-9._/~+-]*)
      fm_die "$FM_E_USAGE" "FM_HERDR_BIN must be a plain command name or path (letters, digits, . _ / ~ + -)" ;;
  esac
}

fm_require_target() {
  cfg=$(fm_config_path) || exit "$?"
  [ -n "$FM_HOST" ] || fm_die "$FM_E_USAGE" "FM_HOST is not set (SSH alias for the host). Set it in $cfg - see config/fm.conf.example"
  [ -n "$FM_SESSION" ] || fm_die "$FM_E_USAGE" "FM_SESSION is not set (name of the existing Herdr session, 'default' for the default one). Set it in $cfg"
}

fm_require_cmd() {
  command -v "$1" >/dev/null 2>&1 || fm_die "$FM_E_DEP" "$1 not found. $2"
}

fm_require_route() {
  if [ -z "$fm_f_host" ] || [ "$FM_HOST" != "$fm_f_host" ]; then
    fm_die "$FM_E_USAGE" "FM_HOST must match the one alias in the device config file"
  fi
  [ -n "$fm_route_hostname" ] || fm_die "$FM_E_USAGE" "FM_HOSTNAME is not set in the device config file"
  [ -n "$fm_route_user" ] || fm_die "$FM_E_USAGE" "FM_SSH_USER is not set in the device config file"
  [ -n "$fm_route_key" ] || fm_die "$FM_E_USAGE" "FM_KEY_NAME is not set in the device config file"
  [ -n "${HOME:-}" ] || fm_die "$FM_E_USAGE" "HOME is not set; cannot select the device key"
  if [ ! -f "$HOME/.ssh/$fm_route_key" ] || [ ! -r "$HOME/.ssh/$fm_route_key" ]; then
    fm_die "$FM_E_USAGE" "configured device key file is missing or unreadable: $HOME/.ssh/$fm_route_key"
  fi
}

# fm_ssh REMOTE_WORD...
# Session-command SSH invocation; tunnels follow docs/interfaces.md's fm port
# contract instead. Flags that matter:
#   --                       the host can never be parsed as an ssh option
#   ClearAllForwardings=yes  no SSH forwarding is enabled
# Remote words are limited to the validated charsets above, so ssh's
# space-joined remote command string cannot be split or injected into.
fm_ssh() {
  fm_require_route
  command ssh -F none -T \
    -o ClearAllForwardings=yes \
    -o CanonicalizeHostname=no \
    -o ConnectTimeout=10 \
    -o ServerAliveInterval=15 \
    -o ServerAliveCountMax=3 \
    -o HostName="$fm_route_hostname" \
    -o IdentitiesOnly=yes \
    -o IdentityAgent=none \
    -l "$fm_route_user" \
    -i "$HOME/.ssh/$fm_route_key" \
    -- "$FM_HOST" "$@"
}

# fm_session_check: ask the host (read-only) whether FM_SESSION is running.
# Prints nothing. Returns 0 running, 3 not running or unusable answer,
# 4 SSH transport failure, 5 no ssh binary.
#
# `herdr session list --json` reads the session directory and probes the API
# socket. The answer is parsed fail-closed: anything that is not a clear
# "running":true for this exact session name is a refusal.
fm_session_check() {
  command -v ssh >/dev/null 2>&1 || return "$FM_E_DEP"
  fm_require_route
  # stderr is left on the terminal on purpose: ssh auth/host-key errors and a
  # missing remote herdr are the diagnostics the user needs.
  fm_out=$(fm_ssh "$FM_HERDR_BIN" session list --json)
  fm_rc=$?
  [ "$fm_rc" -ne 255 ] || return "$FM_E_CONNECT"
  [ "$fm_rc" -eq 0 ] || return "$FM_E_REMOTE"
  fm_re=$(printf '%s' "$FM_SESSION" | sed 's/\./\\./g')
  if printf '%s' "$fm_out" | tr -d ' \t\r\n' |
    grep -Eq "\"name\":\"$fm_re\",\"default\":(true|false),\"running\":true[,}]"; then
    return 0
  fi
  return "$FM_E_REMOTE"
}

# fm_explain_check CODE: human message for a fm_session_check result.
fm_explain_check() {
  case $1 in
    "$FM_E_REMOTE") printf 'Herdr session "%s" on %s is not running (or herdr could not be queried). fm never starts or creates sessions; ask the host owner to check it.' "$FM_SESSION" "$FM_HOST" ;;
    "$FM_E_CONNECT") printf 'could not reach %s over SSH' "$FM_HOST" ;;
    "$FM_E_DEP") printf 'ssh not found (Termux: pkg install openssh)' ;;
    *) printf 'unexpected error (%s)' "$1" ;;
  esac
}

# --- file transfer helpers (files and photos slice) -----------------------
#
# Transfers stream one file at a time through fm_ssh stdin/stdout. The remote
# side uses only the standard remote shell, cat, ln, rm and test: no remote
# helper, no daemon, no sftp subsystem. Every remote command is ONE argument
# built here from validated paths, so it is a single remote word for ssh.

# fm_check_path PATH LABEL: a transfer path must be non-empty and free of
# control characters (newline, tab, ...). Spaces, Unicode and a leading '-'
# are fine. The check compares the string before and after deleting all
# control bytes, because line-oriented tools cannot see an embedded newline.
# Fails closed with exit 2.
fm_check_path() {
  [ -n "$2" ] || fm_die "$FM_E_USAGE" "internal: fm_check_path needs PATH and LABEL"
  [ -n "$1" ] || fm_die "$FM_E_USAGE" "$2 is empty"
  fm_cp=$(printf '%s' "$1" | LC_ALL=C tr -d '[:cntrl:]')
  [ "$fm_cp" = "$1" ] || fm_die "$FM_E_USAGE" "$2 contains control characters and cannot be transferred safely"
}

# fm_no_dash PATH: print PATH prefixed "./" when it starts with '-', so it can
# never be parsed as an option by a file utility on either side.
fm_no_dash() {
  case $1 in
    -*) printf './%s' "$1" ;;
    *) printf '%s' "$1" ;;
  esac
}

# fm_shq WORD: print WORD single-quoted for the remote POSIX shell. Every '
# inside WORD becomes '\''. The result contains no unquoted metacharacters,
# so command substitution, globbing and ;&|>< can never take effect remotely.
fm_shq() {
  printf '%s' "$1" | sed "s/'/'\\\\''/g"
}

# fm_remote_tmpname: unique remote temp name for an atomic upload. Random from
# /dev/urandom plus the pid, so two devices pushing at the same moment can
# never share a temp file (and never delete each other's in-flight temp).
fm_remote_tmpname() {
  fm_r=$(od -An -N4 -tu4 /dev/urandom 2>/dev/null | tr -d ' \t\n')
  case $fm_r in
    '' | *[!0-9]*) fm_r=0 ;;
  esac
  printf '.fm-%s-%s' "$fm_r" "$$"
}

# fm_remote_upload_cmd DST TMP: build the single remote word that uploads one
# file. Semantics, in order:
#   test ! -e DST || exit 10   advisory fast collision report (the exclusive
#                              create below is what actually protects DST)
#   set -C                     noclobber: creations refuse existing names
#   cat > TMP && ln TMP DST    stream into a hidden temp, then promote with ln,
#                              which is an atomic create-that-fails-if-DST-exists
#   && rm TMP                  drop the temp after a successful promote
#   || { rm -f TMP; exit 11; } on any failure clean up our temp and report 11
# A connection that dies mid-stream leaves at most a hidden .fm-* temp; the
# final name is only ever created whole, and never over anything existing.
fm_remote_upload_cmd() {
  fm_u_dst=$(fm_shq "$(fm_no_dash "$1")")
  fm_u_tmp=$(fm_shq "$(fm_no_dash "$2")")
  printf "test ! -e '%s' || exit 10; set -C; cat > '%s' && ln '%s' '%s' && rm '%s' || { rm -f '%s'; exit 11; }" \
    "$fm_u_dst" "$fm_u_tmp" "$fm_u_tmp" "$fm_u_dst" "$fm_u_tmp" "$fm_u_tmp"
}

# fm_remote_read_cmd SRC: build the single remote word that streams one file
# back. A missing or unreadable file makes cat fail non-zero with its message
# on stderr (which ssh forwards), and no local file is created.
fm_remote_read_cmd() {
  printf "cat '%s'" "$(fm_shq "$(fm_no_dash "$1")")"
}

# fm_upload_one SRC DST: stream local file SRC to exact remote path DST over
# fm_ssh. The remote temp lives in DST's own directory so the ln promote stays
# on one filesystem. Returns ssh's exit status: 0 uploaded, 10 DST already
# exists, 11 remote write failed or the stream was interrupted, 255 transport
# failure. SRC is only ever read; DST is never overwritten.
fm_upload_one() {
  fm_up_dir=${2%/*}
  [ "$fm_up_dir" = "$2" ] && fm_up_dir=.
  fm_up_cmd=$(fm_remote_upload_cmd "$2" "$fm_up_dir/$(fm_remote_tmpname)")
  fm_ssh "$fm_up_cmd" <"$1"
  return $?
}

# fm_cleanup_on_signal TMP: arm traps so an interrupted transfer removes
# its own local temp file. EXIT covers normal failure paths too. The path is
# kept in a fixed global and referenced from single-quoted traps, so nothing
# from the path is ever interpolated into a command string.
fm_cleanup_on_signal() {
  FM_CLEANUP_FILE=$1
  trap 'rm -f "$FM_CLEANUP_FILE"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM HUP
}

# fm_run_api CMD...: run a Termux:API command with a generous timeout (the
# picker and share sheet wait for a human), or without timeout if absent.
fm_run_api() {
  if command -v timeout >/dev/null 2>&1; then
    timeout 300 "$@"
  else
    "$@"
  fi
}
