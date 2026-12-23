# shellcheck shell=sh
#   - every remote word and ssh option is validated before it reaches ssh

# shellcheck disable=SC2034
FM_E_OK=0
FM_E_FAIL=1
FM_E_USAGE=2
FM_E_REMOTE=3
FM_E_CONNECT=4
FM_E_DEP=5
FM_E_UNSUPPORTED=6
FM_E_COLLISION=7
FM_E_REFUSED=7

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

fm_trim() {
  fm_t=$1
  fm_t=${fm_t#"${fm_t%%[![:space:]]*}"}
  fm_t=${fm_t%"${fm_t##*[![:space:]]}"}
  printf '%s' "$fm_t"
}

fm_unquote() {
  fm_u=$1
  case $fm_u in
    \"?*\") fm_u=${fm_u#\"}; fm_u=${fm_u%\"} ;;
    \'?*\') fm_u=${fm_u#\'}; fm_u=${fm_u%\'} ;;
  esac
  printf '%s' "$fm_u"
}

fm_load_config() {
  fm_cfg=$(fm_config_path) || exit "$?"
  fm_f_host='' fm_f_session='' fm_f_herdr='' fm_f_upload=''
  fm_route_hostname='' fm_route_user='' fm_route_key='' fm_route_keystore=''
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
        FM_KEY_KEYSTORE_ALIAS) fm_route_keystore=$fm_val ;;
        FM_SESSION) fm_f_session=$fm_val ;;
        FM_HERDR_BIN) fm_f_herdr=$fm_val ;;
        FM_UPLOAD_DIR) fm_f_upload=$fm_val ;;
        *) fm_die "$FM_E_USAGE" "$fm_cfg:$fm_n: unknown key '$fm_key'" ;;
      esac
    done <"$fm_cfg"
  fi
  if [ "${FM_HOSTNAME+x}" ] || [ "${FM_SSH_USER+x}" ] || [ "${FM_KEY_NAME+x}" ] || [ "${FM_KEY_KEYSTORE_ALIAS+x}" ]; then
    fm_die "$FM_E_USAGE" "FM_HOSTNAME, FM_SSH_USER, FM_KEY_NAME and FM_KEY_KEYSTORE_ALIAS must be set in the device config file, not the environment"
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
  if [ -n "$fm_route_keystore" ]; then
    case $fm_route_keystore in
      [!A-Za-z0-9]* | *[!A-Za-z0-9._-]*)
        fm_die "$FM_E_USAGE" "FM_KEY_KEYSTORE_ALIAS must be a Keystore alias (letters, digits, . _ -, starting with a letter or digit)" ;;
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

fm_is_termux() {
  [ "$(uname -o 2>/dev/null)" = Android ] || return 1
  case ${PREFIX:-} in
    */com.termux/files/usr) ;;
    *) return 1 ;;
  esac
  [ -d "$PREFIX/bin" ]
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
  if [ -n "$fm_route_keystore" ]; then
    fm_kp="$HOME/.ssh/$fm_route_key"
    [ "$(printf '%s' "$fm_kp" | LC_ALL=C wc -c | tr -d ' ')" -le 100 ] ||
      fm_die "$FM_E_USAGE" "device key path is longer than the 100 bytes OpenSSH shows in its passphrase prompt; use a shorter FM_KEY_NAME"
    fm_require_cmd termux-keystore "FM_KEY_KEYSTORE_ALIAS needs the Termux:API app and package (pkg install termux-api)"
  fi
}

fm_ssh_run() {
  if [ -n "${fm_route_keystore:-}" ]; then
    fm_askpass_preload
    if [ -n "$fm_preload" ]; then
      LD_PRELOAD=$fm_preload SSH_ASKPASS="${FM_ROOT:?}/bin/fm-askpass" SSH_ASKPASS_REQUIRE=force command ssh "$@"
    else
      SSH_ASKPASS="${FM_ROOT:?}/bin/fm-askpass" SSH_ASKPASS_REQUIRE=force command ssh "$@"
    fi
  else
    command ssh "$@"
  fi
}

fm_askpass_preload() {
  fm_preload=
  [ -z "${LD_PRELOAD:-}" ] || return 0
  [ ! -x "${FM_TEST_ENV_BIN:-/usr/bin/env}" ] || return 0
  [ -n "${PREFIX:-}" ] || return 0
  for fm_lib in libtermux-exec-ld-preload.so libtermux-exec.so; do
    if [ -f "$PREFIX/lib/$fm_lib" ]; then
      fm_preload=$PREFIX/lib/$fm_lib
      return 0
    fi
  done
}

# Callers must validate session words or shell-quote transfer paths before
# passing them here: ssh joins remote arguments into a shell command string.
fm_ssh() {
  fm_ssh_with -T "$@"
}

fm_ssh_pty() {
  fm_ssh_with -tt "$@"
}

fm_ssh_with() {
  fm_tty=$1
  shift
  fm_require_route
  fm_ssh_run -F none "$fm_tty" \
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

fm_session_check() {
  command -v ssh >/dev/null 2>&1 || return "$FM_E_DEP"
  fm_require_route
  fm_out=$(fm_ssh "$FM_HERDR_BIN" session list --json)
  fm_rc=$?
  [ "$fm_rc" -ne 255 ] || return "$FM_E_CONNECT"
  [ "$fm_rc" -eq 0 ] || return "$FM_E_REMOTE"
  # shellcheck disable=SC2016 # $name is a jq variable
  if printf '%s' "$fm_out" | jq -e -s --arg name "$FM_SESSION" '
    if length == 1 and (.[0] | type == "object")
       and (.[0].sessions | type == "array")
    then .[0].sessions | any(.[];
      type == "object" and .name == $name
      and (.default | type == "boolean") and .running == true)
    else false end
  ' >/dev/null 2>&1; then
    return 0
  fi
  return "$FM_E_REMOTE"
}

fm_explain_check() {
  case $1 in
    "$FM_E_REMOTE") printf 'Herdr session "%s" on %s is not running (or herdr could not be queried). fm never starts or creates sessions; ask the host owner to check it.' "$FM_SESSION" "$FM_HOST" ;;
    "$FM_E_CONNECT") printf 'could not reach %s over SSH' "$FM_HOST" ;;
    "$FM_E_DEP") printf 'ssh not found (Termux: pkg install openssh)' ;;
    *) printf 'unexpected error (%s)' "$1" ;;
  esac
}

fm_check_path() {
  [ -n "$2" ] || fm_die "$FM_E_USAGE" "internal: fm_check_path needs PATH and LABEL"
  [ -n "$1" ] || fm_die "$FM_E_USAGE" "$2 is empty"
  fm_cp=$(printf '%s' "$1" | LC_ALL=C tr -d '[:cntrl:]')
  [ "$fm_cp" = "$1" ] || fm_die "$FM_E_USAGE" "$2 contains control characters and cannot be transferred safely"
}

fm_no_dash() {
  case $1 in
    -*) printf './%s' "$1" ;;
    *) printf '%s' "$1" ;;
  esac
}

fm_shq() {
  printf '%s' "$1" | sed "s/'/'\\\\''/g"
}

fm_publish_code() {
  cat <<'PYCODE'
import errno, os, sys
try:
    import ctypes
    if sys.platform not in ("linux", "android"):
        raise AttributeError("Linux renameat2 is required")
    rename = ctypes.CDLL(None, use_errno=True).renameat2
except (ImportError, AttributeError, OSError) as error:
    print("fm: strict atomic no-replace publication unavailable: " + str(error), file=sys.stderr)
    sys.exit(12)
rename.argtypes = (ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint)
rename.restype = ctypes.c_int
result = rename(-100, os.fsencode(sys.argv[1]), -100, os.fsencode(sys.argv[2]), 1)
if result:
    error = ctypes.get_errno()
    if error == errno.EEXIST:
        sys.exit(10)
    print("fm: strict atomic no-replace publication failed: " + os.strerror(error), file=sys.stderr)
    sys.exit(12 if error in (errno.ENOSYS, errno.EOPNOTSUPP, errno.EINVAL) else 11)
PYCODE
}

fm_publish_one() {
  if ! command -v python3 >/dev/null 2>&1; then
    printf 'fm: strict atomic no-replace publication requires an existing python3 runtime\n' >&2
    return 12
  fi
  python3 -c "$(fm_publish_code)" "$1" "$2"
}

fm_remote_upload_cmd() {
  fm_u_dst=$(fm_shq "$(fm_no_dash "$1")")
  fm_u_tmp=$(fm_shq "$(fm_no_dash "$2")")
  printf "command -v python3 >/dev/null 2>&1 || { printf 'fm: strict atomic no-replace publication requires an existing python3 runtime\\n' >&2; exit 12; }; fm_tmp=\$(mktemp '%s') || exit 11; if cat > \"\$fm_tmp\" && fm_sum=\"\$(cksum < \"\$fm_tmp\")\" && test \"\$fm_sum\" = '%s'; then python3 -c '%s' \"\$fm_tmp\" '%s'; fm_rc=\$?; else fm_rc=11; fi; rm -f \"\$fm_tmp\" || exit 11; exit \"\$fm_rc\"" \
    "$fm_u_tmp" "$(fm_shq "$3")" "$(fm_shq "$(fm_publish_code)")" "$fm_u_dst"
}

fm_remote_read_cmd() {
  printf "cat '%s'" "$(fm_shq "$(fm_no_dash "$1")")"
}

fm_upload_one() {
  fm_require_cmd cksum "Termux: pkg install coreutils"
  fm_up_sum=$(cksum <"$1") || return 11
  fm_up_dir=${2%/*}
  [ "$fm_up_dir" = "$2" ] && fm_up_dir=.
  fm_up_cmd=$(fm_remote_upload_cmd "$2" "$fm_up_dir/.fm-XXXXXX" "$fm_up_sum")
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

fm_run_api() {
  if command -v timeout >/dev/null 2>&1; then
    timeout 300 "$@"
  else
    "$@"
  fi
}
