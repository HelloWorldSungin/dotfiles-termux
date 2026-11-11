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
FM_E_CONNECT=4    # SSH transport failure (ssh exit 255) after the retry budget
FM_E_DEP=5        # missing local dependency (ssh, Termux:API)

fm_warn() {
  printf 'fm: %s\n' "$*" >&2
}

fm_die() {
  fm_code=$1
  shift
  printf 'fm: %s\n' "$*" >&2
  exit "$fm_code"
}

fm_config_path() {
  if [ -n "${FM_CONFIG:-}" ]; then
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
  fm_cfg=$(fm_config_path)
  fm_f_host='' fm_f_session='' fm_f_herdr='' fm_f_ct='' fm_f_ki='' fm_f_kc='' fm_f_ra='' fm_f_rd=''
  if [ -e "$fm_cfg" ]; then
    [ -f "$fm_cfg" ] && [ -r "$fm_cfg" ] || fm_die "$FM_E_USAGE" "config is not a readable file: $fm_cfg"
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
        FM_SESSION) fm_f_session=$fm_val ;;
        FM_HERDR_BIN) fm_f_herdr=$fm_val ;;
        FM_CONNECT_TIMEOUT) fm_f_ct=$fm_val ;;
        FM_KEEPALIVE_INTERVAL) fm_f_ki=$fm_val ;;
        FM_KEEPALIVE_COUNT) fm_f_kc=$fm_val ;;
        FM_RECONNECT_ATTEMPTS) fm_f_ra=$fm_val ;;
        FM_RECONNECT_DELAY) fm_f_rd=$fm_val ;;
        *) fm_die "$FM_E_USAGE" "$fm_cfg:$fm_n: unknown key '$fm_key'" ;;
      esac
    done <"$fm_cfg"
  fi
  FM_HOST=${FM_HOST:-$fm_f_host}
  FM_SESSION=${FM_SESSION:-$fm_f_session}
  FM_HERDR_BIN=${FM_HERDR_BIN:-${fm_f_herdr:-herdr}}
  FM_CONNECT_TIMEOUT=${FM_CONNECT_TIMEOUT:-${fm_f_ct:-10}}
  FM_KEEPALIVE_INTERVAL=${FM_KEEPALIVE_INTERVAL:-${fm_f_ki:-15}}
  FM_KEEPALIVE_COUNT=${FM_KEEPALIVE_COUNT:-${fm_f_kc:-3}}
  FM_RECONNECT_ATTEMPTS=${FM_RECONNECT_ATTEMPTS:-${fm_f_ra:-5}}
  FM_RECONNECT_DELAY=${FM_RECONNECT_DELAY:-${fm_f_rd:-3}}
  fm_validate_config
}

# fm_check_int NAME VALUE MIN MAX
fm_check_int() {
  case $2 in
    '' | *[!0-9]*) fm_die "$FM_E_USAGE" "$1 must be a whole number, got '$2'" ;;
  esac
  [ "${#2}" -le 4 ] && [ "$2" -ge "$3" ] && [ "$2" -le "$4" ] ||
    fm_die "$FM_E_USAGE" "$1 must be between $3 and $4, got '$2'"
}

fm_validate_config() {
  if [ -n "$FM_HOST" ]; then
    case $FM_HOST in
      [!A-Za-z0-9]* | *[!A-Za-z0-9._@-]*)
        fm_die "$FM_E_USAGE" "FM_HOST must be an SSH alias or user@host (letters, digits, . _ @ -, starting with a letter or digit)" ;;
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
  case $FM_HERDR_BIN in
    -* | '' | *[!A-Za-z0-9._/~+-]*)
      fm_die "$FM_E_USAGE" "FM_HERDR_BIN must be a plain command name or path (letters, digits, . _ / ~ + -)" ;;
  esac
  fm_check_int FM_CONNECT_TIMEOUT "$FM_CONNECT_TIMEOUT" 1 120
  fm_check_int FM_KEEPALIVE_INTERVAL "$FM_KEEPALIVE_INTERVAL" 1 300
  fm_check_int FM_KEEPALIVE_COUNT "$FM_KEEPALIVE_COUNT" 1 20
  fm_check_int FM_RECONNECT_ATTEMPTS "$FM_RECONNECT_ATTEMPTS" 0 50
  fm_check_int FM_RECONNECT_DELAY "$FM_RECONNECT_DELAY" 1 60
}

fm_require_target() {
  cfg=$(fm_config_path)
  [ -n "$FM_HOST" ] || fm_die "$FM_E_USAGE" "FM_HOST is not set (SSH alias for the host). Set it in $cfg - see config/fm.conf.example"
  [ -n "$FM_SESSION" ] || fm_die "$FM_E_USAGE" "FM_SESSION is not set (name of the existing Herdr session, 'default' for the default one). Set it in $cfg"
}

fm_require_cmd() {
  command -v "$1" >/dev/null 2>&1 || fm_die "$FM_E_DEP" "$1 not found. $2"
}

# fm_ssh tty|notty REMOTE_WORD...
# Single place where ssh is invoked for the host. Flags that matter:
#   --                       the host can never be parsed as an ssh option
#   ClearAllForwardings=yes  a Local/Remote/DynamicForward in the user's ssh
#                            config can never turn this into a tunnel
# Remote words are limited to the validated charsets above, so ssh's
# space-joined remote command string cannot be split or injected into.
fm_ssh() {
  fm_mode=$1
  shift
  if [ "$fm_mode" = tty ]; then fm_tty=-t; else fm_tty=-T; fi
  command ssh "$fm_tty" \
    -o ClearAllForwardings=yes \
    -o ConnectTimeout="$FM_CONNECT_TIMEOUT" \
    -o ServerAliveInterval="$FM_KEEPALIVE_INTERVAL" \
    -o ServerAliveCountMax="$FM_KEEPALIVE_COUNT" \
    -- "$FM_HOST" "$@"
}

# fm_session_check: ask the host (read-only) whether FM_SESSION is running.
# Prints nothing. Returns 0 running, 3 not running or unusable answer,
# 4 SSH transport failure, 5 no ssh binary.
#
# Why this exists: `herdr session attach <name>` is launch-or-attach in Herdr
# 0.9.x (it starts a server for a stopped session). `herdr session list --json`
# only reads the session directory and probes the API socket, so it is the
# safe existence check. The answer is parsed fail-closed: anything that is not
# a clear "running":true for this exact session name is a refusal.
fm_session_check() {
  command -v ssh >/dev/null 2>&1 || return "$FM_E_DEP"
  # stderr is left on the terminal on purpose: ssh auth/host-key errors and a
  # missing remote herdr are the diagnostics the user needs.
  fm_out=$(fm_ssh notty "$FM_HERDR_BIN" session list --json)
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
    "$FM_E_REMOTE") printf 'Herdr session "%s" on %s is not running (or herdr could not be queried). fm never starts or creates sessions; start it on the host first.' "$FM_SESSION" "$FM_HOST" ;;
    "$FM_E_CONNECT") printf 'could not reach %s over SSH' "$FM_HOST" ;;
    "$FM_E_DEP") printf 'ssh not found (Termux: pkg install openssh)' ;;
    *) printf 'unexpected error (%s)' "$1" ;;
  esac
}
