#!/usr/bin/env bash
# VeroDotto's one shell entry point. The hooks module calls it through $.process.run;
# it is the only place that knows the cache layout.
#
#   verodotto.sh where                         the cache directory
#   verodotto.sh status                        ready | missing | stale | preparing, then ready's JSON
#   verodotto.sh setup                         uv, Python and the converters, once
#   verodotto.sh convert FILE [--max-sheet-cells N] [--max-sheet-rows N] [--max-tokens N] [--timeout S]
#                             [--images]       line 1: the conversion's folder TAB cached|new
#                                              then its meta.json; --images: its pictures
#                                              as files in the folder's images/, linked
#   verodotto.sh save DOCDIR DEST [--force [md|images|both]]
#                                              copy a conversion next to its original, its
#                                              pictures into DEST-without-.md.images/
#   verodotto.sh sibling ORIGINAL              fresh | stale | unknown: does ORIGINAL.md still match
#   verodotto.sh sizes                         docs, toolchain (KB) and the number of conversions
#   verodotto.sh clean [--days N] [--max-mb N] conversions: all, or the stale ones
#   verodotto.sh purge                         the whole cache directory
#
# Targets bash 3.2 (macOS): no mapfile, no fractional read -t, empty arrays expanded as
# ${a[@]+"${a[@]}"}, and no quote in a comment inside a multi-line $( ).
set -uo pipefail
# cd takes a name as given, never one found through CDPATH
unset CDPATH
# The cache holds the full text of converted documents: private to this user. A copy saved
# next to an original is made with the caller's own umask (cmd_save).
CALLER_UMASK="$(umask)"
umask 077
# A save ends at its own steps when INT, TERM or HUP arrives (cmd_save), from the start.
STOPPED=""
[ "${1:-}" != save ] || trap 'STOPPED=1' INT TERM HUP

# The pinned uv: release and the SHA-256 of each archive, values this script ships - never
# the .sha256 file next to the download.
UV_VERSION="0.12.24"
# A uv already on PATH is used when it is at least this.
UV_MIN="0.5.0"
PYTHON_VERSION="3.12"
LOCK_STALE_MIN=15

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CONVERT="$HERE/convert.py"

say() { printf '%s\n' "$*" >&2; }

TAB="$(printf '\t')"
NL="
"

# VAR= the line a command prints, less only the line break that ends it: $( ) drops every
# trailing line break, and with it the end of a name that has one of its own. Fails when
# the command does. Every path the script compares or deletes by is taken in so.
capture() {
  local _cap_var="$1" _cap_out
  shift
  _cap_out="$("$@" && printf x)" || return 1
  case "$_cap_out" in *x) ;; *) return 1 ;; esac
  _cap_out="${_cap_out%x}"
  printf -v "$_cap_var" '%s' "${_cap_out%"$NL"}"
}

# The physical path of a folder.
real_dir() { cd -- "$1" 2>/dev/null && pwd -P; }

# Where a path really is: every existing folder resolved (pwd -P), the part not there yet
# kept as written.
physical() {
  local path="$1" tail="" part
  while [ ! -d "$path" ]; do
    case "$path" in /|.|"") break ;; esac
    capture part basename -- "$path" || return 1
    tail="/$part$tail"
    capture path dirname -- "$path" || return 1
  done
  capture path real_dir "$path" || return 1
  printf '%s%s\n' "${path%/}" "$tail"
}

# The repository the working directory lies in: the nearest folder upwards that holds a
# .git entry (a folder, or the file a worktree or submodule has), found without running
# git. Nothing when there is none.
work_tree() {
  local dir
  capture dir pwd -P || return 1
  while :; do
    if [ -e "$dir/.git" ]; then printf '%s\n' "$dir"; return 0; fi
    case "$dir" in /|"") return 1 ;; esac
    capture dir dirname -- "$dir" || return 1
  done
}

# A cache location the environment names is used only when it is absolute, has no . or ..
# in it, and lies outside the project the script runs in - its working directory and the
# repository that holds it, all compared physically: a repository's own settings could
# otherwise point the cache at a folder it ships, and its files would be served as
# conversions.
is_usable_cache() {
  local dir="$1" real here top
  case "$dir" in /*|[A-Za-z]:[\\/]*) ;; *) return 1 ;; esac
  case "/$dir/" in */../*|*/./*) return 1 ;; esac
  if command -v cygpath >/dev/null 2>&1; then capture dir cygpath -u "$dir" || return 1; fi
  capture real physical "$dir" && capture here pwd -P || return 1
  case "$real/" in "${here%/}"/*) return 1 ;; esac
  if capture top work_tree; then
    case "$real/" in "${top%/}"/*) return 1 ;; esac
  fi
  return 0
}

# VERODOTTO_DIR, else XDG_CACHE_HOME/verodotto, else ~/.cache/verodotto: the first usable
# one, with a line on stderr for each passed over. The default is always used.
cache_dir() {
  local dir
  for dir in "${VERODOTTO_DIR:-}" "${XDG_CACHE_HOME:+$XDG_CACHE_HOME/verodotto}"; do
    [ -n "$dir" ] || continue
    if is_usable_cache "$dir"; then printf '%s\n' "$dir"; return 0; fi
    say "VeroDotto: not using $dir as its cache (relative, or inside this project); using $HOME/.cache/verodotto"
  done
  printf '%s\n' "$HOME/.cache/verodotto"
}
# Without a home folder there is no cache to name: fail, rather than name an empty one.
[ -n "${HOME:-}" ] || { say "VeroDotto: HOME is not set; no cache folder"; exit 1; }
capture DIR cache_dir
# One spelling for every comparison: on Windows a location named C:\... or C:/... is
# turned into Git Bash's own /c/..., the spelling cygpath -u gives every path taken in.
if command -v cygpath >/dev/null 2>&1; then capture DIR cygpath -u "$DIR" || { say "VeroDotto: cannot read the cache location"; exit 1; }; fi

# A path as Claude Code on Windows reads it: Git Bash says /c/Users/..., Read needs
# C:/Users/... . Elsewhere the path as it is.
native_path() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s\n' "$1"; fi
}

case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) IS_WINDOWS=1 ;; *) IS_WINDOWS="" ;; esac
is_windows() { [ -n "$IS_WINDOWS" ]; }

uv_sha() {
  case "$1" in
    x86_64-unknown-linux-gnu)   echo b4dfaef47d491a7296981f8374a4595f55dbf84e8937c8ecd2983574d8bb3da6 ;;
    aarch64-unknown-linux-gnu)  echo 5231be65f496304623895dacdbf1de8504fec90303684bdf05805aa34414dd21 ;;
    x86_64-unknown-linux-musl)  echo 48170bd200a5430298c18f3b264485a1f3a8605f01088277daf6e37633edf0f5 ;;
    aarch64-unknown-linux-musl) echo 7f9ab4726d743b6a92e310477a7840c8a8a7b3938cb3c4657d541342fca75011 ;;
    x86_64-apple-darwin)        echo 4fa82e37cb94767661f532b001e470b67a186c7260e305bd84ddb78fd545c0b6 ;;
    aarch64-apple-darwin)       echo 0c4346de7abdb49495b393b9ec809fe387aa43e586be20fecb972216c1e71732 ;;
    x86_64-pc-windows-msvc)     echo 7c38608c8a18ee137d748a1773053b07ec8f3a30fab49aebaa6f4e4efeceb019 ;;
    *) return 1 ;;
  esac
}

# --- hashing -------------------------------------------------------------------------

# sha256sum (Linux, Git Bash), else shasum (macOS). Both prefix the line with a backslash
# when the file's name holds one - every Windows path does (D:\a\_temp\...) - so the
# hash is read with that backslash dropped.
sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1 | sed 's/^\\//'
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1 | sed 's/^\\//'
  else return 1; fi
}
sha256_text() {
  if command -v sha256sum >/dev/null 2>&1; then printf '%s' "$1" | sha256sum | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1
  else return 1; fi
}

# Size and modification time, GNU stat or BSD stat.
size_mtime() {
  stat -c '%s %Y' "$1" 2>/dev/null || stat -f '%z %m' "$1" 2>/dev/null
}

# The dependency header of convert.py: what setup installs. A change means a new setup.
deps_hash() {
  sha256_text "$(sed -n '/^# \/\/\/ script$/,/^# \/\/\/$/p' "$CONVERT" | tr -d '\r')" | cut -c1-16
}

# --- uv ------------------------------------------------------------------------------

uv_name() { if is_windows; then echo uv.exe; else echo uv; fi; }

# 1 when version $1 >= $2, compared field by field.
version_ge() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    n = split(a, x, "."); m = split(b, y, ".")
    for (i = 1; i <= (n > m ? n : m); i++) {
      p = x[i] + 0; q = y[i] + 0
      if (p > q) { print 1; exit } if (p < q) { print 0; exit }
    }
    print 1 }'
}

uv_version_of() { "$1" --version 2>/dev/null | awk '{ print $2; exit }'; }

# The uv to run: ours in $DIR/bin, else one on PATH that is new enough. Prints nothing
# when there is none.
find_uv() {
  local own system ver
  own="$DIR/bin/$(uv_name)"
  if [ -x "$own" ]; then echo "$own"; return 0; fi
  system="$(command -v uv 2>/dev/null || true)"
  [ -n "$system" ] || return 0
  ver="$(uv_version_of "$system")"
  [ -n "$ver" ] && [ "$(version_ge "$ver" "$UV_MIN")" = 1 ] && echo "$system"
  return 0
}

# Every uv call goes through here, so the private cache and Python, and the cleared
# environment, are never forgotten: a VIRTUAL_ENV, PYTHONPATH or PYTHONHOME set by
# whoever started Claude Code would point uv at someone else's interpreter, and a user's
# uv.toml at someone else's index. Its Python is never linked into ~/.local/bin nor
# registered with Windows (UV_PYTHON_INSTALL_BIN, UV_PYTHON_INSTALL_REGISTRY): nothing
# outside the cache directory changes.
run_uv() {
  local uv="$1"; shift
  env -u VIRTUAL_ENV -u PYTHONPATH -u PYTHONHOME -u UV_SYSTEM_PYTHON -u UV_PYTHON \
    UV_CACHE_DIR="$DIR/uv-cache" \
    UV_PYTHON_INSTALL_DIR="$DIR/python" \
    UV_PYTHON_INSTALL_BIN=0 \
    UV_PYTHON_INSTALL_REGISTRY=0 \
    UV_PYTHON_PREFERENCE=only-managed \
    UV_NO_CONFIG=1 \
    UV_NO_PROGRESS=1 \
    "$uv" "$@"
}

uv_target() {
  local os arch libc
  os="$(uname -s 2>/dev/null)"; arch="$(uname -m 2>/dev/null)"
  case "$arch" in
    x86_64|amd64) arch=x86_64 ;;
    arm64|aarch64) arch=aarch64 ;;
    *) return 1 ;;
  esac
  case "$os" in
    Linux)
      libc=gnu
      if ldd --version 2>&1 | grep -qi musl; then libc=musl; fi
      echo "$arch-unknown-linux-$libc" ;;
    Darwin) echo "$arch-apple-darwin" ;;
    # Windows on ARM runs the x64 build under emulation; uv ships no other.
    MINGW*|MSYS*|CYGWIN*) echo "x86_64-pc-windows-msvc" ;;
    *) return 1 ;;
  esac
}

fetch() {
  if command -v curl >/dev/null 2>&1; then curl -fsSL --retry 2 -o "$2" "$1"
  elif command -v wget >/dev/null 2>&1; then wget -qO "$2" "$1"
  else say "neither curl nor wget is installed"; return 1; fi
}

download_uv() {
  local target want url archive got tmp found
  target="$(uv_target)" || { say "no uv build for $(uname -s) $(uname -m)"; return 1; }
  want="$(uv_sha "$target")" || { say "no pinned checksum for $target"; return 1; }
  tmp="$DIR/.uv-download.$$"
  rm -rf "$tmp"; mkdir -p "$tmp" "$DIR/bin"
  case "$target" in
    *windows*) archive="uv-$target.zip" ;;
    *) archive="uv-$target.tar.gz" ;;
  esac
  url="https://github.com/astral-sh/uv/releases/download/$UV_VERSION/$archive"
  fetch "$url" "$tmp/$archive" || { rm -rf "$tmp"; say "could not download $url"; return 1; }
  got="$(sha256_file "$tmp/$archive")"
  if [ "$got" != "$want" ]; then
    rm -rf "$tmp"; say "uv download checksum mismatch: got $got, expected $want"; return 1
  fi
  case "$archive" in
    *.zip)
      if command -v unzip >/dev/null 2>&1; then unzip -q "$tmp/$archive" -d "$tmp/x"
      else powershell -NoProfile -Command "Expand-Archive -Path '$tmp/$archive' -DestinationPath '$tmp/x'"
      fi ;;
    *) mkdir -p "$tmp/x" && tar -xzf "$tmp/$archive" -C "$tmp/x" ;;
  esac
  found="$(find "$tmp/x" -type f -name "$(uv_name)" | head -n 1)"
  [ -n "$found" ] || { rm -rf "$tmp"; say "uv archive holds no $(uv_name)"; return 1; }
  mv -f "$found" "$DIR/bin/$(uv_name)" && chmod +x "$DIR/bin/$(uv_name)"
  rm -rf "$tmp"
}

# --- status and setup ----------------------------------------------------------------

json_field() {
  local re="\"$2\":\"([^\"]*)\""
  [[ "$1" =~ $re ]] && printf '%s\n' "${BASH_REMATCH[1]}"
  return 0
}

# A setup in progress (or the lock LOCK held): the lock exists and the process that took
# it still runs. A session closed mid-setup takes its setup with it, and the next session
# starts again at once instead of waiting; without a pid (a lock from a crash between
# mkdir and the write, or one whose pid is being written) the lock counts until it is
# LOCK_STALE_MIN old.
lock_is_fresh() {
  local pid="" lock="${1:-$DIR/setup.lock}"
  [ -d "$lock" ] || return 1
  [ -f "$lock/pid" ] && pid="$(head -n 1 "$lock/pid" 2>/dev/null)"
  if [ -n "${pid:-}" ]; then
    case "$pid" in *[!0-9]*) return 1 ;; esac
    kill -0 "$pid" 2>/dev/null
    return
  fi
  [ -z "$(find "$lock" -maxdepth 0 -mmin +"$LOCK_STALE_MIN" 2>/dev/null)" ]
}

# Whether the run that holds LOCK is gone: the pid it names is no running process and the
# lock still names that pid afterwards. Read twice, because a run that gives the lock back
# and ends between the read and the check would otherwise have the next holder's lock
# taken from under it.
lock_is_dead() {
  local pid again
  pid="$(head -n 1 "$1/pid" 2>/dev/null)"
  [ -n "$pid" ] || return 1
  case "$pid" in *[!0-9]*) return 0 ;; esac
  kill -0 "$pid" 2>/dev/null && return 1
  again="$(head -n 1 "$1/pid" 2>/dev/null)"
  [ "$pid" = "$again" ]
}

# A lock with no pid in it that nothing has touched for over BARE_STALE_MIN minutes: its
# run was killed between making it and writing the pid. Age, never a count of looks: a
# lock is without its pid for a moment each time it is taken and each time it is given
# back, and under load a waiter can see only those moments.
BARE_STALE_MIN=1
lock_is_bare() { [ ! -s "$1/pid" ] && [ -n "$(find "$1" -maxdepth 0 -mmin +"$BARE_STALE_MIN" 2>/dev/null)" ]; }

# Take the lock LOCK (a folder: mkdir is atomic) for this run, writing its pid in it right
# after. One whose run is gone (lock_is_dead) or that was left without a pid (lock_is_bare)
# is taken over. A held one is waited for TRIES times 0.1 s; 0 answers at once. Fails when
# it stays taken.
lock_take() {
  local lock="$1" tries="$2" i=0
  while :; do
    if mkdir "$lock" 2>/dev/null; then
      printf '%s\n' "$$" > "$lock/pid"
      return 0
    fi
    if [ -d "$lock" ] && [ ! -L "$lock" ] && { lock_is_dead "$lock" || lock_is_bare "$lock"; }; then
      rm -f "$lock/pid" "$lock"/sha.*; rmdir "$lock" 2>/dev/null && continue
    fi
    [ "$i" -lt "$tries" ] || return 1
    sleep 0.1; i=$((i + 1))
  done
}
lock_drop() { rm -f "$1/pid" "$1"/sha.*; rmdir "$1" 2>/dev/null; return 0; }

# index.tsv is rewritten whole (read, change, rename): one run at a time, or a count
# another run added meanwhile is lost. A lock held longer than 30 s is ignored.
TSV_LOCK_TRIES=300
tsv_lock() { lock_take "$DIR/tsv.lock" "$TSV_LOCK_TRIES" && TSV_LOCKED=1; return 0; }
tsv_unlock() { [ -z "${TSV_LOCKED:-}" ] || lock_drop "$DIR/tsv.lock"; TSV_LOCKED=""; }

# ready: the marker matches this plugin's converters and its uv is still there.
cmd_status() {
  local ready uv src
  if [ ! -f "$DIR/ready" ]; then
    if lock_is_fresh; then echo preparing; else echo missing; fi
    return 0
  fi
  ready="$(tr -d '\r\n' < "$DIR/ready")"
  uv="$(find_uv)"
  src="$(json_field "$ready" uvSource)"
  if [ "$(json_field "$ready" expect)" != "$(deps_hash)" ] || [ -z "$uv" ] \
     || { [ "$src" = bundled ] && [ "$(json_field "$ready" uv)" != "$UV_VERSION" ]; } \
     || { [ "$src" = bundled ] && [ ! -x "$DIR/bin/$(uv_name)" ]; }; then
    if lock_is_fresh; then echo preparing; else echo stale; fi
  else
    echo ready
  fi
  printf '%s\n' "$ready"
}

release_lock() { rm -rf "$DIR/setup.lock"; }

fail() { echo "failed: $*"; exit 1; }

cmd_setup() {
  local uv src selftest waited=0
  mkdir -p "$DIR" || fail "cannot create $DIR"
  tighten_cache
  # One setup at a time: mkdir is atomic. A lock older than LOCK_STALE_MIN is a setup
  # that died; a fresh one is another session's, so wait for its marker.
  if ! mkdir "$DIR/setup.lock" 2>/dev/null; then
    if lock_is_fresh; then
      say "step: another Claude Code session is setting up; waiting for it"
      while lock_is_fresh && [ "$waited" -lt 600 ]; do sleep 2; waited=$((waited + 2)); done
      if [ "$(cmd_status | head -n 1)" = ready ]; then echo ready; return 0; fi
    fi
    rm -rf "$DIR/setup.lock"
    mkdir "$DIR/setup.lock" 2>/dev/null || fail "cannot take the setup lock in $DIR"
  fi
  printf '%s\n' "$$" > "$DIR/setup.lock/pid"
  # Closed mid-setup (the session ended, the plugin unloaded): the lock goes with it. What
  # uv finished downloading stays in its cache, so the next setup resumes from there.
  trap release_lock EXIT
  trap 'exit 130' INT TERM HUP

  uv="$(find_uv)"
  src=system
  case "$uv" in "$DIR/bin/"*) src=bundled ;; esac
  # Our own uv must be the pinned one; a system uv is used as it is.
  if [ "$src" = bundled ] && [ "$(uv_version_of "$uv")" != "$UV_VERSION" ]; then uv=""; fi
  # Progress for the person: each "step:" line on stderr is what the plugin shows above
  # the prompt while setup runs.
  if [ -z "$uv" ]; then
    say "step: 1/3 downloading uv $UV_VERSION (~40 MB)"
    download_uv || fail "could not download uv - check the network or a proxy (HTTPS_PROXY)"
    uv="$DIR/bin/$(uv_name)"; src=bundled
  else
    say "step: 1/3 using uv $(uv_version_of "$uv") from PATH"
  fi

  say "step: 2/3 installing Python $PYTHON_VERSION and the converters (~200 MB)"
  run_uv "$uv" run --quiet --python "$PYTHON_VERSION" --script "$CONVERT" --deps >&2 \
    || fail "could not install Python or the converters - check the network or a proxy (HTTPS_PROXY)"
  say "step: 3/3 checking each converter"
  selftest="$(run_uv "$uv" run --quiet --offline --python "$PYTHON_VERSION" --script "$CONVERT" --selftest)" \
    || fail "a converter failed its self-test"
  selftest="$(printf '%s' "$selftest" | tr -d '\r\n')"
  [ -n "$selftest" ] || selftest='{}'

  printf '{"expect":"%s","uv":"%s","uvSource":"%s","os":"%s","date":"%s","converters":%s}\n' \
    "$(deps_hash)" "$(uv_version_of "$uv")" "$src" "$(uname -s)-$(uname -m)" \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$selftest" > "$DIR/ready.$$" \
    && mv -f "$DIR/ready.$$" "$DIR/ready" || fail "cannot write $DIR/ready"
  echo ready
}

# --- convert -------------------------------------------------------------------------

memo_lookup() {
  [ -f "$DIR/memo.tsv" ] || return 0
  VD_P="$1" VD_S="$2" VD_M="$3" awk -F'\t' 'BEGIN { p = ENVIRON["VD_P"]; s = ENVIRON["VD_S"]; m = ENVIRON["VD_M"] }
    $4 == p && $2 == s && $3 == m { k = $1 } END { if (k != "") print k }' "$DIR/memo.tsv"
}

# index.tsv: key, last used (epoch), reads, est. tokens saved. Written by the plugin, never
# taken from atime, which noatime/relatime mounts do not keep.
index_bump() {
  local key="$1" saved="$2" now tmp
  now="$(date +%s)"; tmp="$DIR/index.tsv.$$"
  tsv_lock
  touch "$DIR/index.tsv"
  VD_K="$key" VD_T="$now" VD_S="$saved" awk -F'\t' -v OFS='\t' '
    BEGIN { k = ENVIRON["VD_K"]; t = ENVIRON["VD_T"]; s = ENVIRON["VD_S"] }
    $1 == k { $2 = t; $3 = $3 + 1; $4 = $4 + s; found = 1 }
    { print }
    END { if (!found) print k, t, 1, s }' "$DIR/index.tsv" > "$tmp" && mv -f "$tmp" "$DIR/index.tsv"
  tsv_unlock
}

# A file as this script names it: a POSIX path (Git Bash's on Windows), made absolute.
posix_abs() {
  local path="$1"
  if command -v cygpath >/dev/null 2>&1; then capture path cygpath -u "$path" || return 1; fi
  case "$path" in /*) printf '%s\n' "$path" ;; *) printf '%s\n' "$PWD/$path" ;; esac
}

# A path holding a line break or a tab, which would forge rows in a .tsv: never written to one.
is_row_safe() { case "$1" in *"$NL"*|*"$TAB"*) return 1 ;; *) return 0 ;; esac; }

# A file's SHA-256, hashed only after a cheap stat against the memo: re-reading a 50 MB
# PDF is a lookup. $1 must be absolute (posix_abs). A path a row cannot hold is hashed
# every time.
file_sha() {
  local abs="$1" sm size mtime sha=""
  sm="$(size_mtime "$abs")" || return 1
  size="${sm%% *}"; mtime="${sm##* }"
  is_row_safe "$abs" && sha="$(memo_lookup "$abs" "$size" "$mtime")"
  if [ -z "$sha" ]; then
    sha="$(sha256_file "$abs")" || return 1
    if is_row_safe "$abs"; then
      mkdir -p "$DIR"
      printf '%s\t%s\t%s\t%s\n' "$sha" "$size" "$mtime" "$abs" >> "$DIR/memo.tsv"
    fi
  fi
  printf '%s\n' "$sha"
}

# A finished conversion into docs/KEY. Two conversions of one file at once (two quick
# presses) swap one after the other under a lock: the second finds the first's folder
# complete and drops its own. A lock left by a killed run is waited out, then ignored.
swap_doc() {
  local tmp="$1" key="$2" lock="$DIR/docs/.lock-$2" waited=0 isLocked=""
  is_cache_dir "$DIR" || return 1
  while :; do
    if mkdir "$lock" 2>/dev/null; then isLocked=1; break; fi
    [ "$waited" -lt 30 ] || break
    sleep 1; waited=$((waited + 1))
  done
  if is_doc "$key"; then rm -rf "$tmp"; else remove_doc "$key"; mv -f "$tmp" "$DIR/docs/$key"; fi
  # only the lock this run took: one it waited out is another run's
  [ -z "$isLocked" ] || rmdir "$lock" 2>/dev/null
  return 0
}

# docs/KEY is a finished conversion: a folder, its doc.md and meta.json regular files,
# none of them a symbolic link - never a way to serve a file from somewhere else.
is_doc() {
  local doc="$DIR/docs/$1"
  [ -d "$doc" ] && [ ! -L "$doc" ] && [ -f "$doc/doc.md" ] && [ ! -L "$doc/doc.md" ] \
    && [ -f "$doc/meta.json" ] && [ ! -L "$doc/meta.json" ]
}

# A cache made before the script set umask 077 keeps looser modes: when it converts or
# sets up, it narrows its own folder, docs/ and its top-level files, once - never
# anything below them.
tighten_cache() {
  local mode f
  is_windows && return 0
  mode="$(stat -c '%a' "$DIR" 2>/dev/null || stat -f '%Lp' "$DIR" 2>/dev/null)"
  [ -n "$mode" ] && [ "$mode" != 700 ] || return 0
  is_cache_dir "$DIR" || return 0
  chmod 700 "$DIR" 2>/dev/null
  [ -d "$DIR/docs" ] && [ ! -L "$DIR/docs" ] && chmod 700 "$DIR/docs" 2>/dev/null
  for f in "$DIR"/*; do
    [ -f "$f" ] && [ ! -L "$f" ] && chmod 600 "$f" 2>/dev/null
  done
  return 0
}

cmd_convert() {
  local src="${1:-}" cells=5000 rows=20 tokens=50000 timeout=100 images="" uv sha key doc tmp abs status meta orig="" md="" re
  [ -n "$src" ] || { say "usage: convert FILE"; exit 2; }
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --max-sheet-cells) cells="$2"; shift ;;
      --max-sheet-rows) rows="$2"; shift ;;
      --max-tokens) tokens="$2"; shift ;;
      --timeout) timeout="$2"; shift ;;
      --images) images="|images" ;;
      *) say "unknown option: $1"; exit 2 ;;
    esac
    shift
  done
  capture abs posix_abs "$src" || { say "no such file: $src"; exit 2; }; src="$abs"
  [ -f "$src" ] || { say "no such file: $src"; exit 2; }
  [ "$(cmd_status | head -n 1)" = ready ] || { say "converters not ready"; exit 3; }
  tighten_cache
  uv="$(find_uv)"
  sha="$(file_sha "$abs")" || { say "no sha256sum or shasum"; exit 4; }
  # The key: the bytes, the converter's own code and the options that shape its output.
  # With pictures it is another key, so the two never share a folder.
  key="$(sha256_text "$sha|$(sha256_file "$CONVERT" | cut -c1-16)|$cells|$rows|$tokens$images")"
  doc="$DIR/docs/$key"
  status=cached
  if ! is_doc "$key"; then
    status=new
    tmp="$DIR/docs/.tmp-$$-${key:0:12}"
    rm -rf "$tmp"; mkdir -p "$tmp"
    # The links name the folder the conversion ends up in, not this temporary one.
    set -- --max-sheet-cells "$cells" --max-sheet-rows "$rows" --max-tokens "$tokens" --timeout "$timeout"
    [ -z "$images" ] || set -- "$@" --images "$(native_path "$doc")/images"
    if ! run_uv "$uv" run --quiet --offline --python "$PYTHON_VERSION" --script "$CONVERT" convert "$src" "$tmp" "$@" >&2; then
      rm -rf "$tmp"; say "conversion failed: $src"; exit 5
    fi
    # what it was made from: save checks it against the original then
    printf '%s\n' "$sha" > "$tmp/source.sha"
    swap_doc "$tmp" "$key" || { say "refused: $DIR is not a VeroDotto cache"; exit 6; }
    is_doc "$key" || { say "conversion failed: $src"; exit 5; }
  elif [ ! -e "$doc/source.sha" ] && [ ! -L "$doc/source.sha" ]; then
    printf '%s\n' "$sha" > "$doc/source.sha"
  fi
  meta="$(tr -d '\r\n' < "$doc/meta.json")"
  re='"origTokens": *([0-9]+)'; [[ "$meta" =~ $re ]] && orig="${BASH_REMATCH[1]}"
  re='"mdTokens": *([0-9]+)'; [[ "$meta" =~ $re ]] && md="${BASH_REMATCH[1]}"
  index_bump "$key" "$(( ${orig:-0} > ${md:-0} ? ${orig:-0} - ${md:-0} : 0 ))"
  printf '%s\t%s\n%s\n' "$(native_path "$doc")" "$status" "$meta"
}

# --- save, sizes, clean, purge -------------------------------------------------------

# A conversion with pictures is saved with them: each picture file into ORIGINAL.images/
# beside the copy, and each link to it in the copy made relative to that folder.
#
# Whoever can write in the original's folder can swap any name in it while Save runs, so
# nothing is written by a path. The script enters the copy's folder (cd -P) and works
# there by single names only: the working directory is the real folder and stays it; one
# whose real path holds a line break or a tab is refused. One save of a copy at a time: a
# lock in the cache, named by the real folder and the copy's name; a second answers
# `busy`. The original is opened once (orig_sha) and must be a regular file that is the
# very file under its name there, no link, whose checksum is the conversion's source.sha
# - that ties the folder to the document converted; a missing one answers `refused:
# original`, a different one `stale`. What exists is decided, and decided again right
# before the first write. Each file is created under a fresh random temporary name
# (save_tmpname), exclusively (noclobber; a name already taken is never opened), written
# through the descriptor that created it, with the caller's umask, renamed onto its name
# (place: a link there is replaced, never followed; a folder there refuses) and then
# checked to be the file written (placed). Pictures first, by a child process in
# ORIGINAL.images/ (made with the caller's umask, entered the same way and its real path
# checked), the copy last. Nothing else is written, moved or deleted. INT, TERM or HUP
# stops the save at its next step: the child is stopped and waited for, the temporary
# name held is removed from the folder it was made in, and the answer is `failed` - or
# `saved` once the copy is in place. Leftovers of a save killed outright (SIGKILL) are
# removed by a later save (sweep_tmp).
#
# DEST is overwritten only as far as the caller confirmed: --force alone is everything,
# --force md|images|both what the person was asked about; anything else that exists
# answers `exists md|images|both` and nothing is written.
SAVE_TMP=""
SAVE_LOCK=""
CHILD_PID=""
ORIG_SHA=""
SWEEP_MIN=10
# How long the original may take to open and hash, in steps of 0.05 s: a FIFO put at its
# name blocks the open until something writes to it.
HASH_STEPS=600
# A temporary name: .vd-save. and 12 random hex digits, one path component.
save_tmpname() { local h; h="$(od -An -N6 -tx1 /dev/urandom 2>/dev/null | tr -dc '0-9a-f')"; [ ${#h} -eq 12 ] || h="$(printf '%04x%04x%04x' "$RANDOM" "$RANDOM" "$RANDOM")"; printf '.vd-save.%s\n' "$h"; }
is_tmpname() { case "$1" in .vd-save.[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) return 0 ;; esac; return 1; }

# A new file under a temporary name in the working directory, open as descriptor 3. A name
# that exists is passed over: noclobber opens a missing name with O_EXCL, but an existing
# FIFO, device or link to one without it, so such a name is never handed to it. The name
# is held (SAVE_TMP) from before the open, so a stop right after it removes the file.
open_tmp() {
  local i=0 name
  while [ "$i" -lt 5 ]; do
    i=$((i + 1))
    name="$(save_tmpname)"
    is_tmpname "$name" || continue
    [ -e "./$name" ] || [ -L "./$name" ] && continue
    SAVE_TMP="$name"
    { exec 3> "./$name"; } 2>/dev/null && return 0
    SAVE_TMP=""
  done
  return 1
}

# The temporary name this process holds, removed from the folder it was made in.
drop_tmp() {
  exec 3>&- 2>/dev/null
  [ -z "$SAVE_TMP" ] || rm -f -- "./$SAVE_TMP"
  SAVE_TMP=""
}

# Rename the temporary name onto NAME in the working directory. A link at NAME is replaced,
# never followed into a folder it may name (plain mv moves into one): GNU mv (Linux, Git
# Bash) with -T, which also refuses a folder there; BSD mv (macOS) with -h, which moves
# into a real folder there - the caller checks for one right before, and placed() after.
place() {
  if mv --version >/dev/null 2>&1; then mv -fT -- "./$SAVE_TMP" "./$1"; else mv -fh -- "./$SAVE_TMP" "./$1"; fi \
    || return 1
  SAVE_TMP=""
}

# A file's device and inode, DEV:INO - of what PATH names itself, or with -L of what it
# leads to (/dev/fd/N: the file open as descriptor N). Nothing where stat cannot tell.
node_of() {
  local follow=""
  [ "$1" = -L ] && { follow=-L; shift; }
  if stat -c %i / >/dev/null 2>&1; then stat ${follow:+"$follow"} -c '%d:%i' -- "$1" 2>/dev/null
  else stat ${follow:+"$follow"} -f '%d:%i' -- "$1" 2>/dev/null; fi
}

# Whether NAME in the working directory is the file written under the temporary name: a
# regular file, no link, and - where stat tells (ID, from node_of) - that very file.
placed() {
  [ -f "./$1" ] && [ ! -L "./$1" ] || return 1
  [ -z "$2" ] || [ "$(node_of "./$1")" = "$2" ]
}

sha256_stdin() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 | cut -d' ' -f1
  else return 1; fi
}

# ORIG_SHA= the SHA-256 of the original NAME in the working directory, opened once: hashed
# from that descriptor, only when what was opened is a regular file and - where stat
# tells - the very file under NAME, which is no link. Empty otherwise. The open and the
# hash run in a child, written to the save's lock folder; a watcher kills it after
# HASH_STEPS (a FIFO swapped in would block the open for good), when the save stops it,
# or - should the save be killed outright - by itself.
orig_sha() {
  local out="$SAVE_LOCK/sha.$$"
  ORIG_SHA=""
  (
    (
      exec 4< "./$1" || exit 1
      [ -f /dev/fd/4 ] && [ ! -L "./$1" ] || exit 1
      opened="$(node_of -L /dev/fd/4)"
      if [ -n "$opened" ]; then [ "$opened" = "$(node_of "./$1")" ] || exit 1; fi
      sha256_stdin <&4 > "$out"
    ) 2>/dev/null &
    pid=$! i=0
    trap 'kill -KILL "$pid" 2>/dev/null; exit 1' TERM
    while kill -0 "$pid" 2>/dev/null; do
      [ "$i" -lt "$HASH_STEPS" ] || { kill -KILL "$pid" 2>/dev/null; exit 1; }
      sleep 0.05; i=$((i + 1))
    done
    wait "$pid"
  ) &
  CHILD_PID=$!
  wait_child "$CHILD_PID" && ORIG_SHA="$(head -n 1 "$out" 2>/dev/null)"
  CHILD_PID=""
  rm -f "$out"
}

# Temporary files of saves killed outright, in the working directory: regular files, no
# link, of this user, under exactly the name save_tmpname makes, older than SWEEP_MIN
# minutes so a save running beside this one keeps its own. Nothing else, nothing below.
sweep_tmp() {
  local f
  for f in ./.vd-save.*; do
    is_tmpname "${f#./}" && [ -f "$f" ] && [ ! -L "$f" ] && [ -O "$f" ] || continue
    [ -n "$(find "$f" -maxdepth 0 -mmin +"$SWEEP_MIN" 2>/dev/null)" ] || continue
    rm -f -- "$f" || return 1
  done
  return 0
}

# Whether what exists (md, images, both) is covered by what was confirmed.
is_confirmed() {
  case "$2" in all|both) return 0 ;; esac
  [ "$1" = "$2" ]
}

# What of the copy and its pictures is there (cmd_save's name, folder, names, confirmed),
# in the working directory: 0 when nothing is or what is was confirmed; 2 after
# `exists md|images|both`; 1 after a refusal - a copy's name that is a link or no file, a
# pictures folder that is a link or no folder, or a folder at a picture's name.
save_state() {
  local had="" n
  [ -L "./$name" ] && { echo "refused: symlink"; return 1; }
  [ ! -e "./$name" ] || [ -f "./$name" ] || { echo "refused: not a file"; return 1; }
  [ -e "./$name" ] && had=md
  if [ -n "$names" ]; then
    [ -L "./$folder" ] && { echo "refused: symlink"; return 1; }
    [ ! -e "./$folder" ] || [ -d "./$folder" ] || { echo "refused: not a folder"; return 1; }
    for n in $names; do
      [ -d "./$folder/$n" ] && [ ! -L "./$folder/$n" ] && { echo "refused: not a file"; return 1; }
    done
    if [ -e "./$folder" ]; then had="${had:+both}"; had="${had:-images}"; fi
  fi
  if [ -n "$had" ] && ! is_confirmed "$had" "$confirmed"; then echo "exists $had"; return 2; fi
  return 0
}

# A signal marks the save stopped (STOPPED); it ends at the next of these.
stop_point() { [ -z "$STOPPED" ] || { echo "failed"; exit 1; }; }

# The pictures, run as a child process of the save: it enters ORIGINAL.images/ (its real
# path checked) and writes each picture there. Exits 1 after printing its answer, 3 when
# stopped by a signal or when the save that started it is gone.
save_pictures() {
  local now id n
  trap drop_tmp EXIT
  trap 'STOPPED=1' INT TERM HUP
  cd -P -- "./$folder" 2>/dev/null || { echo "failed"; exit 1; }
  capture now pwd -P && [ "$now" = "${here%/}/$folder" ] || { echo "refused: symlink"; exit 1; }
  sweep_tmp || { echo "failed"; exit 1; }
  for n in $names; do
    # $$ is the save itself
    [ -z "$STOPPED" ] && kill -0 "$$" 2>/dev/null || exit 3
    open_tmp || { echo "failed"; exit 1; }
    cat -- "$doc/images/$n" >&3 || { echo "failed"; exit 1; }
    id="$(node_of -L /dev/fd/3)"
    exec 3>&-
    [ -z "$STOPPED" ] || exit 3
    [ -d "./$n" ] && [ ! -L "./$n" ] && { echo "refused: not a file"; exit 1; }
    place "$n" && placed "$n" "$id" || { echo "failed"; exit 1; }
  done
  exit 0
}

# Wait for the child PID with `wait`, which a signal interrupts: one meanwhile (STOPPED)
# sends the child TERM, and it is waited for. Its exit status; 3 when the save was stopped.
wait_child() {
  local rc
  while :; do
    wait "$1"; rc=$?
    kill -0 "$1" 2>/dev/null || break
    [ -n "$STOPPED" ] || continue
    kill -TERM "$1" 2>/dev/null
    while kill -0 "$1" 2>/dev/null; do wait "$1"; done
    break
  done
  [ -z "$STOPPED" ] || rc=3
  return "$rc"
}

# However the save ends: its child stopped and waited for, the temporary name removed,
# the lock given back.
save_exit() {
  if [ -n "$CHILD_PID" ]; then
    kill -TERM "$CHILD_PID" 2>/dev/null
    while kill -0 "$CHILD_PID" 2>/dev/null; do wait "$CHILD_PID"; done
  fi
  drop_tmp
  [ -z "$SAVE_LOCK" ] || lock_drop "$SAVE_LOCK"
}

cmd_save() {
  local doc="${1:-}" dest="${2:-}" confirmed="" key names="" n f made="" name orig folder dirpart here id from lock rc
  trap 'STOPPED=1' INT TERM HUP
  trap save_exit EXIT
  if [ "${3:-}" = --force ]; then
    confirmed="${4:-all}"
    case "$confirmed" in md|images|both|all) ;; *) say "usage: save DOCDIR DEST [--force [md|images|both]]"; exit 2 ;; esac
  fi
  if command -v cygpath >/dev/null 2>&1; then
    capture doc cygpath -u "$doc" && capture dest cygpath -u "$dest" || { echo "failed"; exit 1; }
  fi
  # both named in full: an empty or relative path would be read against the working directory
  case "$doc" in /*) ;; *) echo "refused: not a conversion"; exit 1 ;; esac
  case "$dest" in /*) ;; *) echo "refused: not an absolute path"; exit 1 ;; esac
  [ -f "$doc/doc.md" ] || { echo "missing"; exit 1; }
  case "$doc" in "$DIR/docs/"*) ;; *) echo "refused: not a conversion"; exit 1 ;; esac
  key="${doc#"$DIR/docs/"}"
  case "$key" in ""|*/*|.*) echo "refused: not a conversion"; exit 1 ;; esac
  is_doc "$key" || { echo "refused: not a conversion"; exit 1; }
  name="${dest##*/}"; orig="${name%.md}"
  case "$name" in ?*.md) ;; *) echo "refused: not a .md path"; exit 1 ;; esac
  # a path a row of saves.tsv cannot hold is not saved
  is_row_safe "$dest" || { echo "refused: name"; exit 1; }
  capture dirpart dirname -- "$dest" || { echo "failed"; exit 1; }
  # the conversion's own pictures: regular files under the names convert.py makes
  if [ -d "$doc/images" ] && [ ! -L "$doc/images" ]; then
    for f in "$doc"/images/image-[0-9][0-9][0-9].*; do
      [ -f "$f" ] && [ ! -L "$f" ] || continue
      n="${f##*/}"
      case "$n" in image-[0-9][0-9][0-9].png|image-[0-9][0-9][0-9].jpg|image-[0-9][0-9][0-9].gif|image-[0-9][0-9][0-9].webp) names="$names $n" ;; esac
    done
  fi
  folder="$orig.images"
  # a link names the folder by the original's name, inside <>: one CommonMark would read
  # otherwise (an entity, a space at either end, bytes that are no UTF-8), one a renderer
  # takes as a URL's fragment, query or escape, or one with a character that is not shown
  # as its bytes are (has_hidden) is refused
  if [ -n "$names" ]; then
    case "$orig" in *[[:cntrl:]\<\>\\\&\#\?%]*|" "*|*" ") echo "refused: name"; exit 1 ;; esac
    is_utf8 "$orig" && ! has_hidden "$orig" || { stop_point; echo "refused: name"; exit 1; }
  fi
  # what the conversion was made from; without the record it cannot be tied to the original
  [ -f "$doc/source.sha" ] && [ ! -L "$doc/source.sha" ] && made="$(head -n 1 "$doc/source.sha")"
  [ -n "$made" ] || { stop_point; echo stale; return 0; }
  cd -P -- "$dirpart" 2>/dev/null || { echo "refused: no such folder"; exit 1; }
  capture here pwd -P || { echo "failed"; exit 1; }
  # the real folder is compared by its path below
  is_row_safe "$here" || { echo "refused: name"; exit 1; }
  lock="$DIR/save-$(sha256_text "${here%/}/$name" | cut -c1-32).lock"
  # (a stop meanwhile may have cut its mkdir short)
  lock_take "$lock" 0 || { stop_point; echo "busy"; exit 1; }
  SAVE_LOCK="$lock"
  stop_point
  orig_sha "$orig"
  stop_point
  [ -n "$ORIG_SHA" ] || { echo "refused: original"; exit 1; }
  [ "$ORIG_SHA" = "$made" ] || { echo stale; exit 0; }
  save_state; rc=$?
  case "$rc" in 0) ;; 2) exit 0 ;; *) exit 1 ;; esac
  stop_point
  set -o noclobber
  umask "$CALLER_UMASK"
  sweep_tmp || { echo "failed"; exit 1; }
  # anything that appeared meanwhile is asked about, before the first write
  save_state; rc=$?
  case "$rc" in 0) ;; 2) exit 0 ;; *) exit 1 ;; esac
  if [ -n "$names" ]; then
    if [ ! -d "./$folder" ]; then
      # a folder the caller's umask would make unusable to its owner is never created
      [ $(( 0$CALLER_UMASK & 0700 )) -eq 0 ] || { echo "refused: umask"; exit 1; }
      mkdir -- "./$folder" 2>/dev/null || [ -d "./$folder" ] || { echo "failed"; exit 1; }
    fi
    stop_point
    save_pictures &
    CHILD_PID=$!
    wait_child "$CHILD_PID"; rc=$?
    CHILD_PID=""
    case "$rc" in 0) ;; 1) exit 1 ;; *) echo "failed"; exit 1 ;; esac
  fi
  stop_point
  open_tmp || { echo "failed"; exit 1; }
  capture from native_path "$DIR/docs/$key" || { echo "failed"; exit 1; }
  relink "$from/images" "$folder" "$names" < "$doc/doc.md" >&3 || { echo "failed"; exit 1; }
  id="$(node_of -L /dev/fd/3)"
  exec 3>&-
  stop_point
  [ -d "./$name" ] && [ ! -L "./$name" ] && { echo "refused: not a file"; exit 1; }
  place "$name" && placed "$name" "$id" || { echo "failed"; exit 1; }
  # the copy is in place: that is the answer, whatever arrives now
  set +o noclobber
  umask 077
  record_save "$dest" "$made"
  set -- $names
  if [ $# -gt 0 ]; then echo "saved $#"; else echo saved; fi
}

# Whether text holds a character that is not shown as its bytes are: a control character
# (U+0000-U+001F, U+007F, U+0080-U+009F), a line or paragraph separator (U+2028, U+2029),
# a bidi control or mark (U+061C, U+200E, U+200F, U+202A-U+202E, U+2066-U+2069), a
# zero-width or invisible one (U+200B-U+200D, U+2060-U+2064, U+FEFF) or a tag character
# (U+E0000-U+E007F). Compared as bytes under LC_ALL=C, on text that is valid UTF-8
# (is_utf8), where each character has one spelling.
has_hidden() {
  (LC_ALL=C
   case "$1" in
     *[[:cntrl:]]*|*$'\xc2'[$'\x80'-$'\x9f']*|*$'\xd8\x9c'*|*$'\xe2\x80'[$'\x8b'-$'\x8f']*|*$'\xe2\x80'[$'\xa8'-$'\xae']*) exit 0 ;;
     *$'\xe2\x81'[$'\xa0'-$'\xa4']*|*$'\xe2\x81'[$'\xa6'-$'\xa9']*|*$'\xef\xbb\xbf'*|*$'\xf3\xa0'[$'\x80'$'\x81']*) exit 0 ;;
   esac
   exit 1)
}

# Whether text is valid UTF-8: iconv gives it back unchanged (some - musl's, BusyBox's -
# drop invalid bytes and succeed), else plain ASCII only.
is_utf8() {
  if command -v iconv >/dev/null 2>&1; then [ "$(printf '%s' "$1" | iconv -f UTF-8 -t UTF-8 2>/dev/null; printf x)" = "${1}x" ]; return; fi
  ! (LC_ALL=C; case "$1" in *[!\ -~]*) exit 0 ;; esac; exit 1)
}

# The markdown on stdin with each link to one of NAMES in FROM (the folder the conversion's
# links name, spelt as convert wrote it) pointing into TO instead, as <TO/name>. Literal
# matching only, never a pattern made from a path; any other link is left as it is. Each
# line is split at every "](" once and each part looked at once, so a line of any length
# costs time in proportion to it; FROM itself may hold "](" (c of them): a link then
# spans c + 1 parts. Each part is written with print (ORS empty): BWK awk (macOS) spends
# far longer on a printf.
relink() {
  if [ -z "$3" ]; then cat; return; fi
  VD_FROM="$1/" VD_TO="$2/" VD_NAMES=" $3 " LC_ALL=C awk '
    BEGIN {
      from = ENVIRON["VD_FROM"]; to = ENVIRON["VD_TO"]; names = ENVIRON["VD_NAMES"]
      lf = length(from); t = from; c = gsub(/[]][(]/, "", t); ORS = ""
    }
    {
      n = split($0, part, /[]][(]/)
      print part[1]
      for (k = 2; k <= n; k++) {
        print "]("
        s = part[k]
        if (k + c > n) { print s; continue }
        for (j = 1; j <= c; j++) s = s "](" part[k + j]
        b = (substr(s, 1, 1) == "<"); p = b + 1
        if (substr(s, p, lf) != from) { print part[k]; continue }
        p += lf
        if (!match(substr(s, p, 14), /^image-[0-9][0-9][0-9]\.(png|jpg|gif|webp)/)) { print part[k]; continue }
        nm = substr(s, p, RLENGTH); p += RLENGTH
        shut = b ? ">)" : ")"
        if (substr(s, p, length(shut)) != shut || !index(names, " " nm " ")) { print part[k]; continue }
        print "<" to nm ">)" substr(s, p + length(shut))
        k += c
      }
      print "\n"
    }'
}

# saves.tsv: a copy VeroDotto saved, and the checksum of the original its conversion was
# made from, so "the original changed" means its content changed - not a touch or a save
# without edits. A path a row cannot hold is not recorded. Each save adds one row, in
# one write, so saves at once lose none; the last row of a copy is the one that counts
# (cmd_sibling).
record_save() {
  local dest sha="$2"
  capture dest posix_abs "$1" || return 0
  [ -n "$sha" ] && is_row_safe "$dest" || return 0
  printf '%s\t%s\n' "$dest" "$sha" >> "$DIR/saves.tsv"
}

# Whether the copy beside ORIGINAL (ORIGINAL.md) still matches it: fresh, stale, or
# unknown for a copy VeroDotto never saved (the plugin then compares file dates).
cmd_sibling() {
  local orig dest saved now
  capture orig posix_abs "${1:-}" || { echo unknown; return 0; }; dest="$orig.md"
  [ -f "$orig" ] && [ -f "$dest" ] || { echo unknown; return 0; }
  saved="$( [ -f "$DIR/saves.tsv" ] && VD_D="$dest" awk -F'\t' '$1 == ENVIRON["VD_D"] { s = $2 } END { print s }' "$DIR/saves.tsv")"
  [ -n "$saved" ] || { echo unknown; return 0; }
  now="$(file_sha "$orig")" || { echo unknown; return 0; }
  if [ "$now" = "$saved" ]; then echo fresh; else echo stale; fi
}

kb_of() { if [ -e "$1" ]; then du -sk "$1" 2>/dev/null | awk '{ print $1 }'; else echo 0; fi; }

cmd_sizes() {
  local n=0 d tool
  for d in "$DIR"/docs/*/; do [ -f "${d}meta.json" ] && n=$((n + 1)); done
  tool=$(( $(kb_of "$DIR/bin") + $(kb_of "$DIR/python") + $(kb_of "$DIR/uv-cache") ))
  printf 'docs\t%s\ntoolchain\t%s\ncount\t%s\n' "$(kb_of "$DIR/docs")" "$tool" "$n"
}

remove_doc() {
  case "$1" in ""|*/*|.*) return 0 ;; esac
  is_cache_dir "$DIR" || return 1
  rm -rf "${DIR:?}/docs/$1"
}

# Drop index rows whose conversion is gone, and the memo (it is only a shortcut).
tidy_index() {
  local tmp="$DIR/index.tsv.$$"
  [ -f "$DIR/index.tsv" ] || return 0
  tsv_lock
  while IFS="$(printf '\t')" read -r key rest; do
    [ -d "$DIR/docs/$key" ] && printf '%s\t%s\n' "$key" "$rest"
  done < "$DIR/index.tsv" > "$tmp"
  mv -f "$tmp" "$DIR/index.tsv"
  tsv_unlock
}

# No options: every conversion, now. --days/--max-mb: those unused for DAYS, then the
# least recently used until the conversions fit in MB. The toolchain is never touched.
cmd_clean() {
  local days="" maxmb="" now cutoff removed=0 key last d name kept
  while [ $# -gt 0 ]; do
    case "$1" in
      --days) days="$2"; shift ;;
      --max-mb) maxmb="$2"; shift ;;
      *) say "unknown option: $1"; exit 2 ;;
    esac
    shift
  done
  [ -d "$DIR/docs" ] || { echo "removed 0"; return 0; }
  is_cache_dir "$DIR" && [ ! -L "$DIR/docs" ] || { echo "refused: $DIR is not a VeroDotto cache"; exit 1; }
  if [ -z "$days" ] && [ -z "$maxmb" ]; then
    # each entry as it is: a symbolic link is left alone, never followed
    for d in "$DIR"/docs/* "$DIR"/docs/.tmp-*; do
      [ -d "$d" ] && [ ! -L "$d" ] || continue
      name="${d##*/}"
      case "$name" in
        .tmp-*) rm -rf "${DIR:?}/docs/$name" ;;
        *) remove_doc "$name" ;;
      esac
      removed=$((removed + 1))
    done
    rm -f "$DIR/index.tsv" "$DIR/memo.tsv"
    echo "removed $removed"
    return 0
  fi
  now="$(date +%s)"
  touch "$DIR/index.tsv"
  # A conversion the index does not know (an interrupted run) counts as used now.
  for d in "$DIR"/docs/*/; do
    [ -d "$d" ] || continue
    name="${d%/}"; name="${name##*/}"
    VD_K="$name" awk -F'\t' '$1 == ENVIRON["VD_K"] { f = 1 } END { exit !f }' "$DIR/index.tsv" \
      || printf '%s\t%s\t0\t0\n' "$name" "$now" >> "$DIR/index.tsv"
  done
  # Leftovers of a conversion that died midway.
  find "$DIR/docs" -maxdepth 1 -type d -name '.tmp-*' -mmin +60 -exec rm -rf {} +
  if [ -n "$days" ]; then
    cutoff=$((now - days * 86400))
    while IFS="$(printf '\t')" read -r key last _; do
      if [ "${last:-0}" -lt "$cutoff" ] && [ -d "$DIR/docs/$key" ]; then
        remove_doc "$key"; removed=$((removed + 1))
      fi
    done < "$DIR/index.tsv"
    tidy_index
  fi
  if [ -n "$maxmb" ]; then
    for key in $(sort -t "$(printf '\t')" -k2,2n "$DIR/index.tsv" | cut -f1); do
      [ "$(kb_of "$DIR/docs")" -gt $((maxmb * 1024)) ] || break
      if [ -d "$DIR/docs/$key" ]; then remove_doc "$key"; removed=$((removed + 1)); fi
    done
    tidy_index
  fi
  rm -f "$DIR/memo.tsv"
  kept=0
  for d in "$DIR"/docs/*/; do [ -d "$d" ] && kept=$((kept + 1)); done
  echo "removed $removed, kept $kept"
}

# Only a directory VeroDotto made: named verodotto, or holding the ready marker setup
# writes. Resolved first, so / and the home folder are refused under any spelling, and a
# symbolic link is never followed. Never rm -rf a path just because a variable said so.
is_cache_dir() {
  local path="$1" real home=""
  while :; do case "$path" in */) path="${path%/}" ;; *) break ;; esac; done
  case "$path" in /*|[A-Za-z]:*) ;; *) return 1 ;; esac
  [ -L "$path" ] && return 1
  capture real real_dir "$path" || return 1
  [ -n "${HOME:-}" ] && capture home real_dir "$HOME"
  case "$real" in /|"$home") return 1 ;; esac
  [ "${real##*/}" = verodotto ] && return 0
  head -n 1 "$real/ready" 2>/dev/null | grep -q '^{"expect":"[0-9a-f]\{16\}","uv":"'
}

cmd_purge() {
  if [ ! -e "$DIR" ]; then echo "nothing at $DIR"; return 0; fi
  is_cache_dir "$DIR" || { echo "refused: $DIR is not a VeroDotto cache"; exit 1; }
  rm -rf "$DIR" || { echo "failed: could not delete $DIR"; exit 1; }
  echo "removed $DIR"
}

case "${1:-}" in
  where) native_path "$DIR" ;;
  status) cmd_status ;;
  setup) cmd_setup ;;
  convert) shift; cmd_convert "$@" ;;
  save) shift; cmd_save "$@" ;;
  sibling) shift; cmd_sibling "$@" ;;
  sizes) cmd_sizes ;;
  clean) shift; cmd_clean "$@" ;;
  purge) cmd_purge ;;
  *) say "usage: verodotto.sh where|status|setup|convert|save|sizes|clean|purge"; exit 2 ;;
esac
