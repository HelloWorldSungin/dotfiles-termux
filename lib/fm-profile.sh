# shellcheck shell=sh
# fm profile: explicit, reversible Termux presets for ~/.termux/termux.properties.
#
#   fm profile list | show NAME | status | apply NAME | reset
#
# A preset is a static file under config/profiles/. Applying one writes it into the
# same marked block bootstrap.sh owns, preceded by a header that records the
# preset name and a checksum of the body. Ownership rules:
#   - preserve bytes outside the block except its separator boundary, described
#     in docs/profiles.md; settings Termux would also read must survive;
#   - a setting the preset also sets OUTSIDE the block is the user's: apply
#     refuses instead of overriding it, there is no force option;
#   - a block whose body no longer matches its recorded checksum was edited by
#     hand: apply and reset refuse instead of discarding the edit;
#   - a symlinked or non-regular file, damaged markers, or an XDG settings file
#     that Termux would stop reading are refused, never worked around.
# Nothing here selects a profile by itself: no hardware detection, no daemon.

set -u
. "${FM_ROOT:?run through bin/fm}/lib/fm-common.sh"

BEGIN_MARK='# >>> dotfiles-termux >>>'
END_MARK='# <<< dotfiles-termux <<<'
HDR_PREFIX='# fm-profile: '
BACKUP_SUFFIX='.dotfiles-termux.bak'

p_work=
p_cleanup() { [ -z "$p_work" ] || rm -rf "$p_work"; }

p_usage() {
  cat <<'USAGE'
usage: fm profile list
       fm profile show NAME
       fm profile status
       fm profile apply NAME
       fm profile reset

Explicit Termux presets for ~/.termux/termux.properties. apply and reset change
only the marked dotfiles-termux block and refuse (exit 7, nothing changed) when
that would override or discard anything of yours. status exits 7 for the states
apply would refuse. Run `fm profile list` for the preset names.
USAGE
}

p_valid_name() {
  case $1 in
    [a-z]*) ;;
    *) return 1 ;;
  esac
  case $1 in
    *[!a-z0-9-]*) return 1 ;;
  esac
  [ "${#1}" -le 32 ]
}

# p_source NAME: path of the preset file; refuses an unknown or malformed name.
p_source() {
  p_valid_name "$1" || fm_die "$FM_E_USAGE" "invalid profile name '$1' (see: fm profile list)"
  p_src=$FM_ROOT/config/profiles/$1.properties
  [ -f "$p_src" ] || fm_die "$FM_E_USAGE" "unknown profile '$1' (see: fm profile list)"
}

p_names() {
  for p_f in "$FM_ROOT"/config/profiles/*.properties; do
    [ -f "$p_f" ] || continue
    p_n=${p_f##*/}
    p_n=${p_n%.properties}
    p_valid_name "$p_n" && printf '%s\n' "$p_n"
  done
}

p_describe() {
  p_source "$1"
  sed -n "1s/^# $1: //p" "$p_src"
}

# p_body SOURCE: the preset text, newline-terminated.
p_body() { awk '{ print }' "$1"; }

# p_sum FILE: "crc size" of FILE.
p_sum() { cksum <"$1"; }

# p_render NAME: the complete marked block for a preset.
p_render() {
  p_source "$1"
  p_body "$p_src" >"$p_work/body" || return 1
  p_crc=$(p_sum "$p_work/body") || return 1
  printf '%s\n' "$BEGIN_MARK" &&
    printf '%s%s %s\n' "$HDR_PREFIX" "$1" "$p_crc" &&
    cat "$p_work/body" &&
    printf '%s\n' "$END_MARK"
}

# p_scan FILE USEMARKS: "LINE<TAB>KEY" for properties outside the managed block
# when USEMARKS=1. Match Android's java.util.Properties for supported input;
# refuse unsupported whitespace and ambiguous continuations rather than miss
# a user-owned key. See docs/profiles.md for the refusal boundaries.
p_scan() {
  LC_ALL=C awk -F'\t' -v b="$BEGIN_MARK" -v e="$END_MARK" -v usemarks="$2" '
    function hexval(h,   i, c, v, d) {
      v = 0
      for (i = 1; i <= length(h); i++) {
        c = tolower(substr(h, i, 1)); d = index("0123456789abcdef", c) - 1
        if (d < 0) return -1
        v = v * 16 + d
      }
      return v
    }
    function keyof(s,   i, n, c, k, nx, hv) {
      k = ""; n = length(s); i = 1
      while (i <= n) {
        c = substr(s, i, 1)
        if (c == "\\") {
          nx = substr(s, i + 1, 1)
          if (nx == "") break
          if (nx == "u" && i + 5 <= n && (hv = hexval(substr(s, i + 2, 4))) >= 0) {
            k = k ((hv > 0 && hv < 128) ? sprintf("%c", hv) : "?"); i += 6; continue
          }
          if (nx == "t" || nx == "n" || nx == "r" || nx == "f") { k = k "?"; i += 2; continue }
          k = k nx; i += 2; continue
        }
        if (c == "=" || c == ":" || c == " " || c == "\t" || c == "\f") break
        k = k c; i++
      }
      return k
    }
    function emit(line, ln,   t) {
      t = line; sub(/^[ \t\f]+/, "", t)
      if (t == "") return
      print ln "\t" keyof(t)
    }
    BEGIN {
      cr = sprintf("%c", 13)
      # Literal UTF-8 byte sequences only: Termux gawk rejects bracketed
      # ranges of non-ASCII bytes ("invalid range endpoint") in every locale.
      unsupported = "[\013\034\035\036\037]|\341\232\200|\342\200\200|\342\200\201|\342\200\202|\342\200\203|\342\200\204|\342\200\205|\342\200\206|\342\200\210|\342\200\211|\342\200\212|\342\200\250|\342\200\251|\342\201\237|\343\200\200"
    }
    {
      if ($0 ~ unsupported) { pend_on = 0; exit 8 }
      raw = $0
      if (substr(raw, length(raw)) == cr) raw = substr(raw, 1, length(raw) - 1)
      if (usemarks && (raw == b || raw == e)) {
        if (pend_on) exit 7
        inb = (raw == b); next
      }
      if (pend_on) {
        sub(/^[ \t\f]+/, "", raw)
        if (raw == "") exit 7
        cur = pend raw; ln = pln
      }
      else {
        cur = raw; ln = NR
        t = cur; sub(/^[ \t\f]+/, "", t)
        if (substr(t, 1, 1) == "#" || substr(t, 1, 1) == "!") next
      }
      m = length(cur); n = 0
      while (n < m && substr(cur, m - n, 1) == "\\") n++
      if (n % 2 == 1) {
        pend = substr(cur, 1, m - 1)
        if (pend ~ /^[ \t\f]*$/) exit 7
        pln = ln; pend_on = 1; next
      }
      pend_on = 0; pend = ""
      if (!inb) emit(cur, ln)
    }
    END {
      if (usemarks && pend_on) exit 7
      if (pend_on) emit(pend, pln)
    }
  ' "$1"
}

# p_inside FILE: the lines between the markers (header included).
p_inside() {
  awk -v b="$BEGIN_MARK" -v e="$END_MARK" '
    $0 == b { inb = 1; next }
    $0 == e { inb = 0; next }
    inb { print }
  ' "$1"
}

# p_inspect: examine the target and set
#   p_tgt, p_state (absent intact outdated edited modified unknown conflict
#   damaged unsafe shadowed), p_profile, p_detail, p_have_block, p_bl, p_el, p_conflicts
# without changing anything.
p_inspect() {
  p_tgt=${HOME:?HOME is not set}/.termux/termux.properties
  p_state=absent p_profile=none p_detail='' p_have_block=0 p_bl='' p_el='' p_conflicts=''
  if [ -L "$p_tgt" ]; then
    p_state=unsafe p_detail="$p_tgt is a symlink; Termux does not follow it and fm will not write through it"
    return 0
  fi
  if [ ! -e "$p_tgt" ]; then
    if [ -e "$HOME/.config/termux/termux.properties" ] || [ -L "$HOME/.config/termux/termux.properties" ]; then
      p_state=shadowed p_detail="Termux reads only the first of ~/.termux/termux.properties and ~/.config/termux/termux.properties; creating the first would hide your existing second file. Merge them by hand first"
    fi
    return 0
  fi
  if [ ! -f "$p_tgt" ] || [ ! -r "$p_tgt" ]; then
    p_state=unsafe p_detail="$p_tgt is not a readable regular file"
    return 0
  fi
  if ! LC_ALL=C awk '{ sub(/\r$/, ""); if (index($0, "\r")) exit 1 }' "$p_tgt"; then
    p_state=damaged p_detail="$p_tgt contains standalone carriage returns; fm cannot safely edit this file"
    return 0
  fi
  p_scan "$p_tgt" 1 >"$p_work/target.keys" || {
    p_scan_rc=$?
    if [ "$p_scan_rc" -eq 7 ]; then
      p_state=damaged p_detail="$p_tgt has an unsafe property continuation with an empty prefix or at a blank line, managed-block boundary or end of file"
      return 0
    fi
    if [ "$p_scan_rc" -eq 8 ]; then
      p_state=damaged p_detail="$p_tgt contains Android whitespace unsupported by fm; nothing was changed"
      return 0
    fi
    fm_die "$FM_E_FAIL" "cannot scan $p_tgt; nothing was changed"
  }
  p_nb=$(grep -c -x -F -e "$BEGIN_MARK" "$p_tgt" || true)
  p_ne=$(grep -c -x -F -e "$END_MARK" "$p_tgt" || true)
  # A marker with a carriage return (an editor converted the file to CRLF) is
  # not recognized as ours; refuse rather than treat the block as unmanaged text.
  p_nb_lf=$(tr -d '\r' <"$p_tgt" | grep -c -x -F -e "$BEGIN_MARK" || true)
  p_ne_lf=$(tr -d '\r' <"$p_tgt" | grep -c -x -F -e "$END_MARK" || true)
  if [ "$p_nb_lf" -ne "$p_nb" ] || [ "$p_ne_lf" -ne "$p_ne" ]; then
    p_state=damaged p_detail="$p_tgt has dotfiles-termux markers with Windows line endings; convert the file back to LF or delete the block by hand"
    return 0
  fi
  if [ "$p_nb" -eq 0 ] && [ "$p_ne" -eq 0 ]; then
    p_conflicts=$(p_find_conflicts "$FM_ROOT"/config/profiles/*.properties) || fm_die "$FM_E_FAIL" "cannot check unmanaged settings; nothing was changed"
    [ -z "$p_conflicts" ] || p_state=conflict
    return 0
  fi
  if [ "$p_nb" -ne 1 ] || [ "$p_ne" -ne 1 ]; then
    p_state=damaged p_detail="$p_tgt has unbalanced dotfiles-termux markers; fix or delete the block by hand"
    return 0
  fi
  p_bl=$(grep -n -x -F -e "$BEGIN_MARK" "$p_tgt" | cut -d: -f1)
  p_el=$(grep -n -x -F -e "$END_MARK" "$p_tgt" | cut -d: -f1)
  if [ "$p_bl" -ge "$p_el" ]; then
    p_state=damaged p_detail="$p_tgt has misordered dotfiles-termux markers; fix or delete the block by hand"
    return 0
  fi
  p_have_block=1
  p_inside "$p_tgt" >"$p_work/inside" || fm_die "$FM_E_FAIL" "cannot read managed block; nothing was changed"
  p_first=$(sed -n 1p "$p_work/inside") || fm_die "$FM_E_FAIL" "cannot read managed header; nothing was changed"
  p_current=$(sed -n "${p_bl},${p_el}p" "$p_tgt") || fm_die "$FM_E_FAIL" "cannot read managed block; nothing was changed"
  case $p_first in
    "$HDR_PREFIX"*)
      p_rest=${p_first#"$HDR_PREFIX"}
      # shellcheck disable=SC2086 # deliberate word split of "NAME CRC SIZE"
      set -- $p_rest
      if [ $# -ne 3 ] || ! p_valid_name "$1"; then
        p_state=modified p_profile=unknown p_detail="the managed block has a malformed fm-profile header; edit or delete the block by hand"
        return 0
      fi
      case $2$3 in
        '' | *[!0-9]*)
          p_state=modified p_profile=unknown p_detail="the managed block has a malformed fm-profile header; edit or delete the block by hand"
          return 0 ;;
      esac
      p_profile=$1
      sed 1d "$p_work/inside" >"$p_work/body" || fm_die "$FM_E_FAIL" "cannot read managed body; nothing was changed"
      p_body_sum=$(p_sum "$p_work/body") || fm_die "$FM_E_FAIL" "cannot checksum managed body; nothing was changed"
      if [ "$p_body_sum" != "$2 $3" ]; then
        p_state=edited p_detail="the managed block ($p_profile) was edited after it was written; fm will not discard your edit. Move your changes outside the block, or delete the block by hand"
        return 0
      fi
      if [ ! -f "$FM_ROOT/config/profiles/$p_profile.properties" ]; then
        p_state=unknown p_detail="the managed block names profile '$p_profile', which this checkout does not have"
        return 0
      fi
      p_expected=$(p_render "$p_profile") || fm_die "$FM_E_FAIL" "cannot render profile; nothing was changed"
      if [ "$p_expected" = "$p_current" ]; then
        p_state=intact
      else
        p_state=outdated
      fi
      ;;
    *)
      p_profile=default
      p_expected=$(printf '%s\n' "$BEGIN_MARK" && p_body "$FM_ROOT/config/termux.properties" && printf '%s\n' "$END_MARK") || fm_die "$FM_E_FAIL" "cannot render bootstrap layout; nothing was changed"
      if [ "$p_expected" = "$p_current" ]; then
        p_state=intact
      else
        p_state=modified p_detail="the managed block is not this checkout's default layout (edited by hand, or written by another checkout). Move your changes outside the block, or delete the block by hand"
      fi
      ;;
  esac
  case $p_state in
    intact | outdated)
      if [ "$p_profile" = default ]; then p_src=$FM_ROOT/config/termux.properties; else p_source "$p_profile"; fi
      p_conflicts=$(p_find_conflicts "$p_src") || fm_die "$FM_E_FAIL" "cannot check unmanaged settings; nothing was changed"
      [ -z "$p_conflicts" ] || p_state=conflict
      ;;
  esac
  return 0
}

# p_find_conflicts PRESET: "LINE<TAB>KEY" for settings the preset also sets that
# appear in the target outside the managed block.
p_find_conflicts() {
  [ -f "$p_tgt" ] || return 0
  for p_scan_src in "$@"; do p_scan "$p_scan_src" 0 || return 1; done >"$p_work/preset.keys" || return 1
  awk -F'\t' 'NR == FNR { pk[$2] = 1; next } $2 in pk' "$p_work/preset.keys" "$p_work/target.keys"
}

p_say() { printf 'fm profile: %s\n' "$*"; }
p_warn() { printf 'fm: warning: %s\n' "$*" >&2; }

# p_refuse_state: turn an unusable inspected state into a refusal.
p_refuse_state() {
  case $p_state in
    unsafe | damaged | shadowed | edited | modified | unknown)
      fm_die "$FM_E_REFUSED" "$p_detail" ;;
  esac
}

# p_commit CANDIDATE: write CANDIDATE over the target atomically, saving the
# first-change copy <file>.dotfiles-termux.bak like bootstrap.sh (never
# overwritten later; fm has no restore command, see docs/profiles.md).
p_commit() {
  p_dir=${p_tgt%/*}
  mkdir -p "$p_dir" || fm_die "$FM_E_FAIL" "cannot create $p_dir"
  if [ -f "$p_tgt" ] && [ ! -e "$p_tgt$BACKUP_SUFFIX" ] && [ ! -L "$p_tgt$BACKUP_SUFFIX" ]; then
    cp -p "$p_tgt" "$p_tgt$BACKUP_SUFFIX" || fm_die "$FM_E_FAIL" "cannot save $p_tgt$BACKUP_SUFFIX; nothing was changed"
    p_say "saved original as $p_tgt$BACKUP_SUFFIX"
  fi
  p_tmp=$(mktemp "$p_dir/.termux.properties.XXXXXX") || fm_die "$FM_E_FAIL" "cannot create a temporary file in $p_dir; nothing was changed"
  if [ -f "$p_tgt" ]; then
    cp -p "$p_tgt" "$p_tmp" || {
      rm -f "$p_tmp"
      fm_die "$FM_E_FAIL" "cannot preserve $p_tgt permissions; nothing was changed"
    }
  fi
  if cat "$1" >"$p_tmp" && mv "$p_tmp" "$p_tgt"; then
    :
  else
    rm -f "$p_tmp"
    fm_die "$FM_E_FAIL" "could not write $p_tgt; nothing was changed"
  fi
}

p_reload() {
  if command -v termux-reload-settings >/dev/null 2>&1; then
    termux-reload-settings || p_warn "termux-reload-settings failed; restart Termux to apply"
  else
    p_say "run termux-reload-settings (or restart Termux) to apply"
  fi
}

p_need_termux() {
  fm_is_termux || fm_die "$FM_E_UNSUPPORTED" "fm profile apply/reset only runs inside Termux on Android (nothing was changed)"
}

p_start() {
  p_tmp_root=${TMPDIR:-${PREFIX:+$PREFIX/tmp}}
  p_work=$(mktemp -d "${p_tmp_root:-/tmp}/fm-profile.XXXXXX") || fm_die "$FM_E_FAIL" "cannot create a temporary directory"
  trap p_cleanup EXIT
  trap 'exit 130' INT TERM
}

p_do_apply() {
  p_name=$1
  p_source "$p_name"
  p_need_termux
  p_start
  p_inspect
  p_refuse_state
  p_source "$p_name"
  p_cf=$(p_find_conflicts "$p_src") || fm_die "$FM_E_FAIL" "cannot check unmanaged settings; nothing was changed"
  if [ -n "$p_cf" ]; then
    p_msg=
    while IFS="$(printf '\t')" read -r p_ln p_key; do
      p_msg="$p_msg${p_msg:+,} line $p_ln ($p_key)"
    done <<EOF
$p_cf
EOF
    fm_die "$FM_E_REFUSED" "$p_tgt:$p_msg set the same options as profile $p_name outside the managed block; fm will not override your settings. Remove them yourself, or keep them and skip this profile (fm profile show $p_name prints what it would write)"
  fi
  p_render "$p_name" >"$p_work/block" || fm_die "$FM_E_FAIL" "cannot stage profile; nothing was changed"
  p_cand=$p_work/candidate
  if [ "$p_have_block" -eq 1 ]; then
    {
      head -n "$((p_bl - 1))" "$p_tgt" &&
        cat "$p_work/block" &&
        tail -n "+$((p_el + 1))" "$p_tgt"
    } >"$p_cand" || fm_die "$FM_E_FAIL" "cannot stage settings; nothing was changed"
  elif [ -f "$p_tgt" ]; then
    {
      cat "$p_tgt" || fm_die "$FM_E_FAIL" "cannot stage existing settings; nothing was changed"
      if [ -s "$p_tgt" ]; then
        p_last=$(tail -c1 "$p_tgt") || fm_die "$FM_E_FAIL" "cannot read settings boundary; nothing was changed"
        if [ -n "$p_last" ]; then
          printf '\n' || fm_die "$FM_E_FAIL" "cannot stage separator; nothing was changed"
        fi
        printf '\n' || fm_die "$FM_E_FAIL" "cannot stage separator; nothing was changed"
      fi
      cat "$p_work/block"
    } >"$p_cand" || fm_die "$FM_E_FAIL" "cannot stage settings; nothing was changed"
  else
    cp "$p_work/block" "$p_cand" || fm_die "$FM_E_FAIL" "cannot stage settings; nothing was changed"
  fi
  if [ -f "$p_tgt" ] && cmp -s "$p_cand" "$p_tgt"; then
    p_say "profile $p_name is already applied ($p_tgt is up to date)"
    return 0
  fi
  p_commit "$p_cand"
  p_say "applied profile $p_name to $p_tgt"
  p_reload
}

p_do_reset() {
  p_need_termux
  p_start
  p_inspect
  p_refuse_state
  if [ "$p_have_block" -eq 0 ]; then
    p_say "no managed block in $p_tgt; nothing to reset"
    return 0
  fi
  # Drop the block and the one blank separator line apply put in front of it.
  p_skip_from=$p_bl
  if [ "$p_bl" -gt 1 ]; then
    p_previous=$(sed -n "$((p_bl - 1))p" "$p_tgt") || fm_die "$FM_E_FAIL" "cannot read settings boundary; nothing was changed"
    [ -n "$p_previous" ] || p_skip_from=$((p_bl - 1))
  fi
  {
    head -n "$((p_skip_from - 1))" "$p_tgt" &&
      tail -n "+$((p_el + 1))" "$p_tgt"
  } >"$p_work/candidate" || fm_die "$FM_E_FAIL" "cannot stage settings; nothing was changed"
  p_commit "$p_work/candidate"
  p_say "removed the managed block ($p_profile) from $p_tgt; your other settings are unchanged"
  p_reload
}

p_do_status() {
  p_start
  p_inspect
  printf 'file: %s\n' "$p_tgt"
  printf 'profile: %s\n' "$p_profile"
  printf 'state: %s\n' "$p_state"
  case $p_state in
    conflict)
      while IFS="$(printf '\t')" read -r p_ln p_key; do
        printf 'conflict: line %s sets %s outside the managed block\n' "$p_ln" "$p_key"
      done <<EOF
$p_conflicts
EOF
      exit "$FM_E_REFUSED" ;;
    outdated) printf 'note: this checkout has a newer preset; fm profile apply %s refreshes it\n' "$p_profile" ;;
    absent | intact) ;;
    *)
      printf 'note: %s\n' "$p_detail"
      exit "$FM_E_REFUSED" ;;
  esac
}
