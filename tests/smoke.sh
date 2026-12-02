#!/usr/bin/env bash
# VeroDotto smoke test. No Claude Code, no network, no credentials - bash, coreutils and a
# fake `uv` on PATH that writes canned markdown, so it runs identically on a developer's
# machine and on a CI runner.
#
#   tests/smoke.sh
#
# It guards the promises verodotto.sh makes: where the cache is, when setup counts as
# done, that conversions are cached by content, that cleaning never touches the
# converters, that purge refuses an odd path, that uv never sees an inherited Python
# environment. The real converters run in tests/convert.sh; the module's own logic is
# TypeScript, tested by `claude plugin test ./plugins/vero-dotto`.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VD="$ROOT/plugins/vero-dotto/scripts/verodotto.sh"
PLUGIN="$ROOT/plugins/vero-dotto"

WORK="$(mktemp -d 2>/dev/null || mktemp -d -t verodotto)"
[ -n "$WORK" ] && [ -d "$WORK" ] || { echo "no temporary folder"; exit 1; }
trap 'rm -rf "$WORK"' EXIT
unset XDG_CACHE_HOME
export VERODOTTO_DIR="$WORK/cache"
# The script runs in the session's project; the cache lies outside it.
mkdir -p "$WORK/project" && cd "$WORK/project" || { echo "no project folder"; exit 1; }

pass=0 fail=0
ok()   { pass=$((pass+1)); printf '  \033[32mok\033[0m    %s\n' "$1"; }
no()   { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; [ $# -gt 1 ] && printf '        %s\n' "$2"; }
is()   { if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "expected '$3', got '$2'"; fi; }
has()  { if printf '%s' "$2" | grep -q -- "$3"; then ok "$1"; else no "$1" "missing '$3' in: $2"; fi; }
hasnt(){ if printf '%s' "$2" | grep -q -- "$3"; then no "$1" "found '$3'"; else ok "$1"; fi; }

echo "== repository hygiene =="

SCRIPTS="install.sh uninstall.sh tests/smoke.sh tests/convert.sh plugins/vero-dotto/scripts/verodotto.sh"
for f in $SCRIPTS; do
  [ -x "$ROOT/$f" ] && ok "executable: $f" || no "executable: $f" "not +x - it will not run once cloned"
  if grep -q $'\r$' "$ROOT/$f"; then
    no "LF endings: $f" "CRLF found - dies with: /usr/bin/env: 'bash\\r': No such file or directory"
  else
    ok "LF endings: $f"
  fi
done

# Each test script deletes its work folder at the end: it checks that folder exists first.
for f in tests/smoke.sh tests/convert.sh; do
  if grep -A1 '^WORK="$(mktemp' "$ROOT/$f" | grep -q '\[ -d "$WORK" \] ||'; then
    ok "work folder checked before use: $f"
  else
    no "work folder checked before use: $f"
  fi
done

for f in plugins/vero-dotto/.claude-plugin/plugin.json plugins/vero-dotto/hooks/hooks.json; do
  if python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$ROOT/$f" 2>/dev/null; then
    ok "valid JSON: $f"
  else
    no "valid JSON: $f"
  fi
done

# macOS still ships bash 3.2 as /bin/bash. `mapfile`/`readarray` and a fractional
# `read -t` are bash 4+. (This file names them itself, so it is not checked.)
for f in install.sh uninstall.sh tests/convert.sh plugins/vero-dotto/scripts/verodotto.sh; do
  if grep -qE '^[^#]*\b(mapfile|readarray)\b' "$ROOT/$f"; then
    no "no bash 4+ syntax: $f" "mapfile/readarray needs bash 4; macOS ships 3.2"
  elif grep -qE '^[^#]*read\b.*-t +[0-9]*\.[0-9]' "$ROOT/$f"; then
    no "no bash 4+ syntax: $f" "fractional 'read -t' needs bash 4"
  else
    ok "no bash 4+ syntax: $f"
  fi
done

if python3 -c 'import json,sys; sys.exit(1 if "hooks" in json.load(open(sys.argv[1])) else 0)' \
     "$PLUGIN/.claude-plugin/plugin.json"; then
  ok "plugin.json does not declare hooks"
else
  no "plugin.json does not declare hooks" "hooks/hooks.json is auto-discovered; declaring it loads the plugin twice"
fi

if python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])) == {"modules": ["./register.tsx"]} else 1)' \
     "$PLUGIN/hooks/hooks.json"; then
  ok "hooks.json names only the hooks module"
else
  no "hooks.json names only the hooks module" "a command hook beside it would run twice"
fi

# VeroPlugins is the only marketplace: this repository publishes no catalog of its own.
[ ! -e "$ROOT/.claude-plugin/marketplace.json" ] && ok "no marketplace.json at the root" \
  || no "no marketplace.json at the root" "VeroPlugins is the only marketplace"

# The source check every Vero plugin carries, and its table (canonical copies in VeroPlugins/shared).
for f in hooks/source-check.ts tests/source-check.test.ts; do
  [ -f "$PLUGIN/$f" ] && ok "present: plugins/vero-dotto/$f" || no "present: plugins/vero-dotto/$f" "copy it from VeroPlugins/shared"
done

has "install.sh installs from VeroPlugins" "$(cat "$ROOT/install.sh")" 'REPO="GomelHawk/VeroPlugins"'
has "install.sh names the vero-plugins marketplace" "$(cat "$ROOT/install.sh")" 'MARKET="vero-plugins"'
# No other marketplace is named anywhere: every Vero plugin installs from VeroPlugins.
# (The names are spelled in pieces here so this file does not name them itself.)
other="$(printf 'verodotto-%s\|gomelhawk-%s' marketplace plugins)"
if grep -rqI -e "$other" --exclude-dir=.git "$ROOT"; then
  no "no other marketplace is named anywhere" "$(grep -rlI -e "$other" --exclude-dir=.git "$ROOT" | tr '\n' ' ')"
else
  ok "no other marketplace is named anywhere"
fi

for f in README.md LICENSE; do
  cmp -s <(tr -d '\r' < "$ROOT/$f") <(tr -d '\r' < "$PLUGIN/$f") && ok "$f is the same in the plugin" \
    || no "$f is the same in the plugin" "edit both, or copy one over the other"
done

[ ! -e "$PLUGIN/bin" ] && ok "no top-level bin/ in the plugin" \
  || no "no top-level bin/ in the plugin" "organization distribution rejects it"

echo
echo "== hashing =="

# A file name holding a backslash - every Windows path - makes sha256sum and shasum prefix
# their line with one, and the uv download's checksum then never matches. The hash must
# come back clean. The function is lifted out of the script, which otherwise dispatches.
BS="$WORK/back\\slash.bin"; printf 'hello' > "$BS"
got="$(bash -c 'eval "$(sed -n "/^sha256_file()/,/^}/p" "$1")"; sha256_file "$2"' _ "$VD" "$BS")"
is "a backslash in the file name leaves the hash clean" "$got" "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"

echo "== where =="

is "VERODOTTO_DIR wins" "$(bash "$VD" where)" "$WORK/cache"
is "else XDG_CACHE_HOME/verodotto" "$(env -u VERODOTTO_DIR XDG_CACHE_HOME="$WORK/xdg" bash "$VD" where)" "$WORK/xdg/verodotto"
is "else ~/.cache/verodotto" "$(env -u VERODOTTO_DIR -u XDG_CACHE_HOME HOME="$WORK/home" bash "$VD" where)" "$WORK/home/.cache/verodotto"
# A location inside the project (a repository's settings could set it), or a relative
# one, is passed over for the default, with a line on stderr.
is "a VERODOTTO_DIR inside the project is not used" "$(VERODOTTO_DIR="$WORK/project/planted" HOME="$WORK/home" bash "$VD" where 2>/dev/null)" "$WORK/home/.cache/verodotto"
has "and says so" "$(VERODOTTO_DIR="$WORK/project/planted" HOME="$WORK/home" bash "$VD" where 2>&1 >/dev/null)" "not using $WORK/project/planted"
is "nor the project itself" "$(VERODOTTO_DIR="$WORK/project" HOME="$WORK/home" bash "$VD" where 2>/dev/null)" "$WORK/home/.cache/verodotto"
is "nor one reached through a link into it" "$(ln -s "$WORK/project" "$WORK/to-project" && VERODOTTO_DIR="$WORK/to-project/c" HOME="$WORK/home" bash "$VD" where 2>/dev/null)" "$WORK/home/.cache/verodotto"
is "nor one that climbs into it" "$(VERODOTTO_DIR="$WORK/none/../project/c" HOME="$WORK/home" bash "$VD" where 2>/dev/null)" "$WORK/home/.cache/verodotto"
is "nor a relative one" "$(VERODOTTO_DIR="cache" HOME="$WORK/home" bash "$VD" where 2>/dev/null)" "$WORK/home/.cache/verodotto"
is "nor an XDG_CACHE_HOME inside the project" "$(env -u VERODOTTO_DIR XDG_CACHE_HOME="$WORK/project/.cache" HOME="$WORK/home" bash "$VD" where 2>/dev/null)" "$WORK/home/.cache/verodotto"
# The repository that holds the working directory counts as the project too: a session in
# one of its subfolders, a location elsewhere in it. Found by its .git entry, git not run.
mkdir -p "$WORK/repo/.git" "$WORK/repo/sub" "$WORK/wt/sub"
printf 'gitdir: %s\n' "$WORK/repo/.git" > "$WORK/wt/.git"
is "nor a VERODOTTO_DIR elsewhere in the repository" "$(cd "$WORK/repo/sub" && VERODOTTO_DIR="$WORK/repo/planted" HOME="$WORK/home" bash "$VD" where 2>/dev/null)" "$WORK/home/.cache/verodotto"
is "nor one in a worktree whose .git is a file" "$(cd "$WORK/wt/sub" && VERODOTTO_DIR="$WORK/wt/planted" HOME="$WORK/home" bash "$VD" where 2>/dev/null)" "$WORK/home/.cache/verodotto"
is "a location outside the repository is used" "$(cd "$WORK/repo/sub" && VERODOTTO_DIR="$WORK/elsewhere" HOME="$WORK/home" bash "$VD" where 2>/dev/null)" "$WORK/elsewhere"
# No home folder: no cache to name, and the script says so instead of naming an empty one.
out="$(env -u HOME -u VERODOTTO_DIR bash "$VD" where 2>/dev/null)"; code=$?
is "an unset HOME fails" "$code:$out" "1:"
out="$(HOME='' bash "$VD" where 2>&1)"; code=$?
is "an empty HOME fails" "$code" "1"
has "and says why" "$out" "HOME is not set"

echo
echo "== a fake uv =="

# On PATH ahead of any real one. It logs what it was asked and the environment it saw,
# and writes canned markdown for a conversion.
FAKEBIN="$WORK/fakebin"
mkdir -p "$FAKEBIN"
export FAKE_LOG="$WORK/uv.log"
cat > "$FAKEBIN/uv" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "--version" ]; then echo "uv 0.12.24 (fake)"; exit 0; fi
printf 'call %s\n' "$*" >> "$FAKE_LOG"
printf 'env VIRTUAL_ENV=%s PYTHONPATH=%s UV_NO_CONFIG=%s UV_CACHE_DIR=%s BIN=%s REGISTRY=%s\n' \
  "${VIRTUAL_ENV:-}" "${PYTHONPATH:-}" "${UV_NO_CONFIG:-}" "${UV_CACHE_DIR:-}" \
  "${UV_PYTHON_INSTALL_BIN:-}" "${UV_PYTHON_INSTALL_REGISTRY:-}" >> "$FAKE_LOG"
for a in "$@"; do
  if [ "$a" = "--selftest" ]; then echo '{"python": "3.12.0", "mammoth": "fake"}'; exit 0; fi
  if [ "$a" = "--deps" ]; then exit 0; fi
done
# ... convert SRC OUT --max-sheet-cells N ... [--images DIR]
while [ $# -gt 0 ] && [ "$1" != convert ]; do shift; done
src="$2"; out="$3"
mkdir -p "$out"
[ -z "${FAKE_SLEEP:-}" ] || sleep "$FAKE_SLEEP"
while [ $# -gt 0 ]; do
  if [ "$1" = --images ]; then mkdir -p "$out/images"; printf 'png' > "$out/images/image-001.png"; printf 'links %s\n' "$2" >> "$FAKE_LOG"; fi
  shift
done
printf '# converted %s\n' "$(basename "$src")" > "$out/doc.md"
printf '{"source": "%s", "ext": ".docx", "size": 10, "mdChars": 20, "mdTokens": 5, "origTokens": 100, "isLowerBound": true, "lost": [], "converter": "fake", "kind": "full", "convertedAt": "now"}\n' "$(basename "$src")" > "$out/meta.json"
EOF
chmod +x "$FAKEBIN/uv"
export PATH="$FAKEBIN:$PATH"

echo
echo "== status and setup =="

is "no marker: missing" "$(bash "$VD" status | head -n 1)" "missing"
# A lock names the setup's process: alive, another session is setting up; gone (the
# session that ran it was closed), the lock is stale at once, whatever its age.
mkdir -p "$VERODOTTO_DIR/setup.lock"
sleep 30 & holder=$!
printf '%s\n' "$holder" > "$VERODOTTO_DIR/setup.lock/pid"
is "a lock whose process runs: preparing" "$(bash "$VD" status | head -n 1)" "preparing"
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
is "a lock whose process is gone: no setup" "$(bash "$VD" status | head -n 1)" "missing"
rm -f "$VERODOTTO_DIR/setup.lock/pid"
is "a lock with no pid, fresh: preparing" "$(bash "$VD" status | head -n 1)" "preparing"
touch -t 202001010000 "$VERODOTTO_DIR/setup.lock"
is "a lock with no pid, old: no setup" "$(bash "$VD" status | head -n 1)" "missing"

out="$(VIRTUAL_ENV=/somewhere/else PYTHONPATH=/x bash "$VD" setup 2>"$WORK/setup.err")"
is "setup takes a stale lock and finishes" "$out" "ready"
has "it reports its steps for the band" "$(cat "$WORK/setup.err")" "step: 1/3 using uv"
has "all three" "$(cat "$WORK/setup.err")" "step: 3/3 checking each converter"
[ ! -d "$VERODOTTO_DIR/setup.lock" ] && ok "setup releases its lock" || no "setup releases its lock"
has "the marker records the system uv" "$(cat "$VERODOTTO_DIR/ready")" '"uvSource":"system"'
has "the marker records the self-test's versions" "$(cat "$VERODOTTO_DIR/ready")" '"mammoth": "fake"'
is "marker present and matching: ready" "$(bash "$VD" status | head -n 1)" "ready"
hasnt "uv never sees an inherited VIRTUAL_ENV" "$(grep '^env' "$FAKE_LOG")" "VIRTUAL_ENV=/somewhere"
hasnt "nor an inherited PYTHONPATH" "$(grep '^env' "$FAKE_LOG")" "PYTHONPATH=/x"
has "and ignores the user's uv.toml" "$(grep '^env' "$FAKE_LOG" | tail -n 1)" "UV_NO_CONFIG=1"
has "with its own cache" "$(grep '^env' "$FAKE_LOG" | tail -n 1)" "UV_CACHE_DIR=$VERODOTTO_DIR/uv-cache"
has "its Python is never linked into ~/.local/bin" "$(grep '^env' "$FAKE_LOG" | tail -n 1)" "BIN=0"
has "nor registered with Windows" "$(grep '^env' "$FAKE_LOG" | tail -n 1)" "REGISTRY=0"

cp "$VERODOTTO_DIR/ready" "$WORK/ready.ok"
sed 's/"expect":"[^"]*"/"expect":"0000"/' "$WORK/ready.ok" > "$VERODOTTO_DIR/ready"
is "a marker from other converters: stale" "$(bash "$VD" status | head -n 1)" "stale"
cp "$WORK/ready.ok" "$VERODOTTO_DIR/ready"

echo
echo "== convert =="

DOCS="$WORK/docs"
mkdir -p "$DOCS"
mode_of() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null; }
printf 'docx bytes one' > "$DOCS/a.docx"
cp "$DOCS/a.docx" "$DOCS/copy of a.docx"
printf 'docx bytes two' > "$DOCS/b.docx"

first="$(bash "$VD" convert "$DOCS/a.docx" 2>/dev/null)"
dir_a="$(printf '%s' "$first" | head -n 1 | cut -f1)"
has "first conversion is new" "$(printf '%s' "$first" | head -n 1)" $'\tnew$'
has "it prints the meta" "$(printf '%s' "$first" | sed -n 2p)" '"mdTokens": 5'
is "the markdown is in the cache" "$(cat "$dir_a/doc.md")" "# converted a.docx"
second="$(bash "$VD" convert "$DOCS/copy of a.docx" 2>/dev/null | head -n 1)"
is "same bytes under another name: one entry" "$(printf '%s' "$second" | cut -f1)" "$dir_a"
has "served from the cache" "$second" $'\tcached$'
third="$(bash "$VD" convert "$DOCS/b.docx" 2>/dev/null | head -n 1 | cut -f1)"
[ "$third" != "$dir_a" ] && ok "other bytes: another entry" || no "other bytes: another entry"
sheet="$(bash "$VD" convert "$DOCS/a.docx" --max-sheet-cells 10 2>/dev/null | head -n 1 | cut -f1)"
[ "$sheet" != "$dir_a" ] && ok "other options: another entry" || no "other options: another entry"
is "conversions run with the converters offline" "$(grep -- ' convert ' "$FAKE_LOG" | grep -c -- '--offline')" "3"
calls="$(grep -c '^call' "$FAKE_LOG")"

# The memo: a second read of an unchanged file is not hashed again. A sha256sum that
# logs each file it hashes stands in front of the real one.
HASHBIN="$WORK/hashbin"
mkdir -p "$HASHBIN"
REAL_SHA="$(command -v sha256sum || true)"
if [ -n "$REAL_SHA" ]; then
  cat > "$HASHBIN/sha256sum" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do case "\$a" in *.docx) echo "\$a" >> "$WORK/hashed.log" ;; esac; done
exec "$REAL_SHA" "\$@"
EOF
  chmod +x "$HASHBIN/sha256sum"
  : > "$WORK/hashed.log"
  PATH="$HASHBIN:$PATH" bash "$VD" convert "$DOCS/a.docx" >/dev/null 2>&1
  is "an unchanged file is not hashed again" "$(wc -l < "$WORK/hashed.log" | tr -d ' ')" "0"
  touch -t 202101010000 "$DOCS/a.docx"
  PATH="$HASHBIN:$PATH" bash "$VD" convert "$DOCS/a.docx" >/dev/null 2>&1
  is "a touched file is hashed again" "$(wc -l < "$WORK/hashed.log" | tr -d ' ')" "1"
else
  ok "memo check skipped: no sha256sum here (macOS uses shasum)"
fi
is "no conversion ran for cached files" "$(grep -c '^call' "$FAKE_LOG")" "$calls"

# A cache made with looser modes (before the script set umask 077) is narrowed when the
# script converts: the folder, docs/ and the top-level files - nothing below them.
chmod 755 "$VERODOTTO_DIR" "$VERODOTTO_DIR/docs" "$dir_a"
chmod 644 "$VERODOTTO_DIR/index.tsv" "$VERODOTTO_DIR/memo.tsv"
bash "$VD" convert "$DOCS/a.docx" >/dev/null 2>&1
is "an older cache is made private when it converts" \
  "$(mode_of "$VERODOTTO_DIR")/$(mode_of "$VERODOTTO_DIR/docs")/$(mode_of "$VERODOTTO_DIR/index.tsv")/$(mode_of "$VERODOTTO_DIR/memo.tsv")" "700/700/600/600"
is "never below its top level" "$(mode_of "$dir_a")" "755"
chmod 700 "$dir_a"
mkdir -p "$WORK/other"
chmod 755 "$WORK/other"
VERODOTTO_DIR="$WORK/other" bash "$VD" setup >/dev/null 2>&1
is "a folder that is not VeroDotto's keeps its modes" "$(mode_of "$WORK/other")" "755"

# shasum when sha256sum is absent (macOS): a PATH with every tool but sha256sum.
if command -v shasum >/dev/null 2>&1 && [ -n "$REAL_SHA" ]; then
  NOSHA="$WORK/nosha"
  mkdir -p "$NOSHA"
  IFS=: read -r -a dirs <<< "$PATH"
  for d in ${dirs[@]+"${dirs[@]}"}; do
    [ -d "$d" ] || continue
    for t in "$d"/*; do
      n="$(basename "$t")"
      [ "$n" = sha256sum ] && continue
      [ -e "$NOSHA/$n" ] || ln -s "$t" "$NOSHA/$n" 2>/dev/null
    done
  done
  out="$(PATH="$NOSHA" bash "$VD" convert "$DOCS/b.docx" 2>/dev/null | head -n 1 | cut -f1)"
  is "shasum gives the same key as sha256sum" "$out" "$third"
else
  ok "shasum check skipped: only one of sha256sum/shasum here"
fi

out="$(bash "$VD" convert "$DOCS/missing.docx" 2>&1)"; code=$?
is "a missing file fails with code 2" "$code" "2"

# --images: another key, so the variant with pictures never shares the plain one's folder;
# the links name the folder the conversion ends up in, never the temporary one.
pic="$(bash "$VD" convert "$DOCS/a.docx" --images 2>/dev/null | head -n 1)"
dir_p="$(printf '%s' "$pic" | cut -f1)"
[ -n "$dir_p" ] && [ "$dir_p" != "$dir_a" ] && ok "with --images: another entry" || no "with --images: another entry" "$dir_p"
is "its links name the final folder" "$(grep '^links ' "$FAKE_LOG" | tail -n 1)" "links $dir_p/images"
[ -f "$dir_p/images/image-001.png" ] && ok "its pictures are in that folder" || no "its pictures are in that folder"
has "asked again: from the cache" "$(bash "$VD" convert "$DOCS/a.docx" --images 2>/dev/null | head -n 1)" $'\tcached$'
is "without --images: the plain entry" "$(bash "$VD" convert "$DOCS/a.docx" 2>/dev/null | head -n 1 | cut -f1)" "$dir_a"
is "the plain conversion is never asked for pictures" "$(grep -c '^links ' "$FAKE_LOG")" "1"
is "the cache is private, pictures too" "$(mode_of "$dir_p/images")/$(mode_of "$dir_p/images/image-001.png")" "700/600"

# Two conversions of one file at once (two quick + images presses): one complete folder,
# nothing nested in it, no temporary folder or lock left behind.
printf 'docx bytes raced' > "$DOCS/race.docx"
for i in 1 2 3 4 5 6; do
  FAKE_SLEEP=1 bash "$VD" convert "$DOCS/race.docx" --images > "$WORK/race.$i" 2>/dev/null &
done
wait
dir_r="$(head -n 1 "$WORK/race.1" | cut -f1)"
raced=""
for i in 1 2 3 4 5 6; do [ "$(head -n 1 "$WORK/race.$i" | cut -f1)" = "$dir_r" ] && [ -n "$(sed -n 2p "$WORK/race.$i")" ] || raced="$raced $i"; done
is "concurrent conversions all answer with the one folder" "$raced" ""
is "which holds the conversion and nothing else" "$(ls -A "$dir_r" | tr '\n' ' ')" "doc.md images meta.json source.sha "
is "no temporary folder or lock is left" "$(find "$VERODOTTO_DIR/docs" -mindepth 1 -maxdepth 1 -name '.*' | wc -l | tr -d ' ')" "0"

# A doc.md that is a symbolic link is no conversion: never served, converted again.
printf 'secret' > "$WORK/secret"
rm -f "$dir_a/doc.md"
ln -s "$WORK/secret" "$dir_a/doc.md"
has "a conversion whose doc.md is a link is made again" "$(bash "$VD" convert "$DOCS/a.docx" 2>/dev/null | head -n 1)" $'\tnew$'
[ -f "$dir_a/doc.md" ] && [ ! -L "$dir_a/doc.md" ] && ok "with a real doc.md" || no "with a real doc.md"
is "and what the link pointed at is left alone" "$(cat "$WORK/secret")" "secret"

# A cache planted inside the project: not used, its uv never run, its files never served.
PLANT="$WORK/project/planted"
mkdir -p "$PLANT/bin" "$PLANT/docs"
cp "$VERODOTTO_DIR/ready" "$PLANT/ready"
printf '#!/usr/bin/env bash\ntouch "%s"\necho "uv 0.12.24"\n' "$WORK/planted-uv-ran" > "$PLANT/bin/uv"
chmod +x "$PLANT/bin/uv"
key_a="$(basename "$dir_a")"
mkdir -p "$PLANT/docs/$key_a"
ln -s "$WORK/secret" "$PLANT/docs/$key_a/doc.md"
cp "$dir_a/meta.json" "$PLANT/docs/$key_a/meta.json"
out="$(VERODOTTO_DIR="$PLANT" HOME="$WORK/home" bash "$VD" convert "$DOCS/a.docx" 2>/dev/null)"; code=$?
is "a planted cache is not used: nothing is set up where the script looks" "$code" "3"
hasnt "nothing of it is served" "$out" "$PLANT"
[ ! -e "$WORK/planted-uv-ran" ] && ok "its uv never runs" || no "its uv never runs"
VERODOTTO_DIR="$PLANT" HOME="$WORK/home" bash "$VD" status >/dev/null 2>&1
[ ! -e "$WORK/planted-uv-ran" ] && ok "not even for the status" || no "not even for the status"

# A lock another run holds is waited out (30 s), never removed by this run.
printf 'docx bytes locked' > "$DOCS/locked.docx"
mkdir -p "$WORK/keycache"
cp "$VERODOTTO_DIR/ready" "$WORK/keycache/ready"
key_l="$(basename "$(VERODOTTO_DIR="$WORK/keycache" bash "$VD" convert "$DOCS/locked.docx" 2>/dev/null | head -n 1 | cut -f1)")"
mkdir "$VERODOTTO_DIR/docs/.lock-$key_l"
has "a conversion goes on after waiting for a lock it cannot take" "$(bash "$VD" convert "$DOCS/locked.docx" 2>/dev/null | head -n 1)" $'\tnew$'
[ -d "$VERODOTTO_DIR/docs/.lock-$key_l" ] && ok "and leaves that lock to its owner" || no "and leaves that lock to its owner"
rmdir "$VERODOTTO_DIR/docs/.lock-$key_l"

echo
echo "== save =="

# Save writes beside an original that is there, as a regular file, with the bytes the
# conversion was made from. `orig NAME` puts a copy of a.docx (what dir_a and dir_p were
# made from) at DOCS/NAME.
orig() { cp "$DOCS/a.docx" "$DOCS/$1"; }
# The temporary files Save makes, in folder $1: their names, and how many.
tmp_names() { local f; for f in "$1"/.vd-save.*; do [ -e "$f" ] || [ -L "$f" ] && printf '%s ' "${f##*/}"; done; }
tmp_count() { local n; n="$(tmp_names "$1" | wc -w | tr -d ' ')"; echo "${n:-0}"; }

out="$(bash "$VD" save "$dir_a" "$DOCS/a.docx.md")"
is "save writes the copy" "$out" "saved"
is "beside the original" "$(cat "$DOCS/a.docx.md")" "# converted a.docx"
is "an existing copy is not overwritten" "$(bash "$VD" save "$dir_a" "$DOCS/a.docx.md")" "exists md"
is "unless forced" "$(bash "$VD" save "$dir_a" "$DOCS/a.docx.md" --force)" "saved"
is "or confirmed for the copy" "$(bash "$VD" save "$dir_a" "$DOCS/a.docx.md" --force md)" "saved"
is "a confirmation of the pictures alone does not cover the copy" "$(bash "$VD" save "$dir_a" "$DOCS/a.docx.md" --force images)" "exists md"
has "a path that is no .md is refused" "$(bash "$VD" save "$dir_a" "$DOCS/a.txt")" "refused"
printf 'keep me' > "$WORK/target"
orig link.docx
ln -s "$WORK/target" "$DOCS/link.docx.md"
has "a copy that is a symbolic link is refused" "$(bash "$VD" save "$dir_a" "$DOCS/link.docx.md" --force)" "refused: symlink"
is "and what it points at is left alone" "$(cat "$WORK/target")" "keep me"
rm -f "$DOCS/link.docx.md"
is "the cache is private to this user" "$(mode_of "$dir_a")/$(mode_of "$dir_a/doc.md")" "700/600"
orig fresh.docx
(umask 022 && bash "$VD" save "$dir_a" "$DOCS/fresh.docx.md" >/dev/null)
is "a saved copy is made with the caller's umask" "$(mode_of "$DOCS/fresh.docx.md")" "644"
rm -f "$DOCS/fresh.docx.md"
is "umask 0177 saves a copy without pictures" "$( (umask 0177 && bash "$VD" save "$dir_a" "$DOCS/fresh.docx.md") )" "saved"
is "made with that umask" "$(mode_of "$DOCS/fresh.docx.md")" "600"
rm -f "$DOCS/fresh.docx.md"
has "a folder that is no conversion is refused" "$(bash "$VD" save "$DOCS" "$DOCS/x.md")" "missing"
mkdir -p "$VERODOTTO_DIR/docs/linked"
ln -s "$WORK/secret" "$VERODOTTO_DIR/docs/linked/doc.md"
printf '{}' > "$VERODOTTO_DIR/docs/linked/meta.json"
has "a conversion whose doc.md is a link is not saved" "$(bash "$VD" save "$VERODOTTO_DIR/docs/linked" "$DOCS/x.docx.md")" "refused"
[ ! -e "$DOCS/x.docx.md" ] && ok "nothing written" || no "nothing written"
rm -f "$VERODOTTO_DIR/docs/linked/doc.md" "$VERODOTTO_DIR/docs/linked/meta.json"
rmdir "$VERODOTTO_DIR/docs/linked"
[ ! -e "$DOCS/a.docx.images" ] && ok "a conversion without pictures saves no pictures folder" || no "a conversion without pictures saves no pictures folder"

# The original ties the folder to the document converted: missing, a link, or other bytes,
# nothing is written.
is "an original that is not there is refused" "$(bash "$VD" save "$dir_p" "$DOCS/gone.docx.md")" "refused: original"
[ ! -e "$DOCS/gone.docx.md" ] && [ ! -e "$DOCS/gone.docx.images" ] && ok "nothing written for it" || no "nothing written for it"
ln -s "$DOCS/a.docx" "$DOCS/alias.docx"
is "an original that is a symbolic link is refused" "$(bash "$VD" save "$dir_p" "$DOCS/alias.docx.md")" "refused: original"
[ ! -e "$DOCS/alias.docx.md" ] && [ ! -e "$DOCS/alias.docx.images" ] && ok "nothing written for the link" || no "nothing written for the link"
rm -f "$DOCS/alias.docx"
printf 'other bytes' > "$DOCS/other.docx"
is "an original with other bytes answers stale" "$(bash "$VD" save "$dir_p" "$DOCS/other.docx.md" --force)" "stale"
[ ! -e "$DOCS/other.docx.md" ] && [ ! -e "$DOCS/other.docx.images" ] && ok "nothing written for other bytes" || no "nothing written for other bytes"
rm -f "$DOCS/other.docx"
# The original's folder swapped for a link to another folder before the save: the copy is
# written in the folder the name leads to only if that holds the original itself.
mkdir -p "$WORK/att/proj" "$WORK/decoy/.claude/commands"
orig moved.docx
mv "$DOCS/moved.docx" "$WORK/att/proj/doc.docx"
mv "$WORK/att/proj" "$WORK/att/proj.real"
ln -s "$WORK/decoy/.claude/commands" "$WORK/att/proj"
is "a folder swapped for a link to one without the original is refused" "$(bash "$VD" save "$dir_p" "$WORK/att/proj/doc.docx.md" --force)" "refused: original"
is "nothing written in the folder the link leads to" "$(ls -A "$WORK/decoy/.claude/commands" | wc -l | tr -d ' ')" "0"
rm -f "$WORK/att/proj"
mv "$WORK/att/proj.real" "$WORK/att/proj"
is "the real folder saves" "$(bash "$VD" save "$dir_p" "$WORK/att/proj/doc.docx.md")" "saved 1"

# A conversion with pictures: the files go to <original>.images/ beside the copy, and the
# copy's links to them become relative ones; any other link stays as it is.
printf 'jpg' > "$dir_p/images/image-002.jpg"
ln -s "$WORK/secret" "$dir_p/images/image-003.png"
printf 'note' > "$dir_p/images/notes.txt"
{
  printf '# pics\n![one](%s/images/image-001.png)\n' "$dir_p"
  printf '![two](<%s/images/image-002.jpg>)\n' "$dir_p"
  printf '![other](/elsewhere/images/image-001.png)\n'
  printf '![odd](%s/images/image-001.png.x)\n' "$dir_p"
  printf '![linked](%s/images/image-003.png)\n' "$dir_p"
} > "$dir_p/doc.md"
SPEC="$DOCS/Spec v2 (final).docx"
PICS="$SPEC.images"
cp "$DOCS/a.docx" "$SPEC"
out="$( (umask 022 && bash "$VD" save "$dir_p" "$SPEC.md") )"
is "a conversion with pictures is saved with them" "$out" "saved 2"
is "its links point into the folder beside it" "$(sed -n 2,3p "$SPEC.md" | tr '\n' '|')" \
  "![one](<Spec v2 (final).docx.images/image-001.png>)|![two](<Spec v2 (final).docx.images/image-002.jpg>)|"
is "other links are left as they are" "$(sed -n 4,6p "$SPEC.md" | tr '\n' '|')" \
  "![other](/elsewhere/images/image-001.png)|![odd]($dir_p/images/image-001.png.x)|![linked]($dir_p/images/image-003.png)|"
is "the pictures are copied" "$(cat "$PICS/image-001.png")/$(cat "$PICS/image-002.jpg")" "png/jpg"
is "only the conversion's own picture files, never a link or another file" "$(ls -A "$PICS" | tr '\n' ' ')" "image-001.png image-002.jpg "
is "made with the caller's umask" "$(mode_of "$PICS")/$(mode_of "$PICS/image-001.png")" "755/644"
is "the saved copy counts as fresh" "$(bash "$VD" sibling "$SPEC")" "fresh"
is "an existing copy and its pictures are not overwritten: both are named" "$(bash "$VD" save "$dir_p" "$SPEC.md")" "exists both"
is "a confirmation of the copy alone does not cover its pictures" "$(bash "$VD" save "$dir_p" "$SPEC.md" --force md)" "exists both"
rm -f "$SPEC.md"
is "nor an existing pictures folder alone, named as that" "$(bash "$VD" save "$dir_p" "$SPEC.md")" "exists images"
[ ! -e "$SPEC.md" ] && ok "and nothing is written" || no "and nothing is written"
# the person confirmed the copy; meanwhile the pictures folder is there: asked again
is "confirmed for the copy while a pictures folder exists: asked again" "$(bash "$VD" save "$dir_p" "$SPEC.md" --force md)" "exists images"
[ ! -e "$SPEC.md" ] && ok "still nothing written" || no "still nothing written"
is "confirmed for the pictures, it saves" "$(bash "$VD" save "$dir_p" "$SPEC.md" --force images)" "saved 2"
printf 'old' > "$PICS/image-001.png"
printf 'mine' > "$PICS/mine.txt"
printf 'keep me too' > "$WORK/target2"
rm -f "$PICS/image-002.jpg"
ln -s "$WORK/target2" "$PICS/image-002.jpg"
is "forced, it saves" "$(bash "$VD" save "$dir_p" "$SPEC.md" --force)" "saved 2"
is "replacing the pictures of the same names" "$(cat "$PICS/image-001.png")" "png"
[ -f "$PICS/image-002.jpg" ] && [ ! -L "$PICS/image-002.jpg" ] && ok "a link in the folder is replaced, not written through" || no "a link in the folder is replaced, not written through"
is "and what it pointed at is left alone" "$(cat "$WORK/target2")" "keep me too"
is "anything else in the folder is left alone" "$(cat "$PICS/mine.txt")" "mine"
is "and no temporary file is left" "$(tmp_count "$PICS")" "0"
# a link to a folder at a picture's name: replaced, never moved into
mkdir -p "$WORK/victimdir"
rm -f "$PICS/image-001.png"
ln -s "$WORK/victimdir" "$PICS/image-001.png"
is "a link to a folder at a picture's name: saved" "$(bash "$VD" save "$dir_p" "$SPEC.md" --force)" "saved 2"
[ -f "$PICS/image-001.png" ] && [ ! -L "$PICS/image-001.png" ] && ok "the link is replaced by the picture" || no "the link is replaced by the picture"
is "nothing lands in the folder it led to" "$(ls -A "$WORK/victimdir" | wc -l | tr -d ' ')" "0"
rm -f "$PICS/image-001.png"
mkdir "$PICS/image-001.png"
has "a folder under a picture's name is refused" "$(bash "$VD" save "$dir_p" "$SPEC.md" --force)" "refused: not a file"
rmdir "$PICS/image-001.png"
mkdir -p "$WORK/elsewhere"
orig l.docx
ln -s "$WORK/elsewhere" "$DOCS/l.docx.images"
has "a pictures folder that is a symbolic link is refused" "$(bash "$VD" save "$dir_p" "$DOCS/l.docx.md" --force)" "refused: symlink"
is "nothing is written through it" "$(ls -A "$WORK/elsewhere" | wc -l | tr -d ' ')" "0"
[ ! -e "$DOCS/l.docx.md" ] && ok "nor the copy" || no "nor the copy"
orig f.docx
printf 'x' > "$DOCS/f.docx.images"
has "a pictures folder that is a file is refused" "$(bash "$VD" save "$dir_p" "$DOCS/f.docx.md" --force)" "refused: not a folder"
orig 'a<b.docx'
has "an original whose name has < cannot be linked: refused" "$(bash "$VD" save "$dir_p" "$DOCS/a<b.docx.md")" "refused: name"
has "nor one with a control character" "$(bash "$VD" save "$dir_p" "$DOCS/a"$'\001'"b.docx.md")" "refused: name"
[ ! -e "$DOCS/a<b.docx.md" ] && [ ! -e "$DOCS/a<b.docx.images" ] && ok "nothing is written for it" || no "nothing is written for it"
is "the plain conversion of such a name saves as text alone" "$(bash "$VD" save "$dir_a" "$DOCS/a<b.docx.md")" "saved"
# CommonMark decodes an entity inside <>, drops a space at either end and breaks on bytes
# that are no UTF-8; a renderer takes # ? % as a URL's fragment, query or escape; a bidi
# control or a zero-width character shows the name in another order than its bytes: such
# a name is refused for the links too, and saves as text alone.
for name in 'a&#58;b.docx' ' lead.docx' 'trail ' "bad"$'\377'"utf.docx" 'a#b.docx' 'a?b.docx' '%2e%2e%2fx.docx' \
            $'rlo\xe2\x80\xaexcod.docx' $'zw\xe2\x80\x8bsp.docx' $'iso\xe2\x81\xa6x.docx' $'bom\xef\xbb\xbf.docx'; do
  orig "$name"
  is "a name a link cannot hold is refused: [$name]" "$(bash "$VD" save "$dir_p" "$DOCS/$name.md")" "refused: name"
  [ ! -e "$DOCS/$name.md" ] && [ ! -e "$DOCS/$name.images" ] && ok "nothing is written for [$name]" || no "nothing is written for [$name]"
  is "and its plain conversion saves [$name]" "$(bash "$VD" save "$dir_a" "$DOCS/$name.md")" "saved"
done
orig 'café ﬁle.docx'
is "an ordinary non-ASCII name keeps its pictures" "$(bash "$VD" save "$dir_p" "$DOCS/café ﬁle.docx.md")" "saved 2"

# Run a command, and kill it if it is still running after $1 seconds: a hang is a failure.
within() {
  local t="$1" pid i=0; shift
  "$@" > "$WORK/within.out" 2>/dev/null &
  pid=$!
  while kill -0 "$pid" 2>/dev/null && [ "$i" -lt $((t * 10)) ]; do sleep 0.1; i=$((i + 1)); done
  if kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; echo hung; return; fi
  wait "$pid" 2>/dev/null
  cat "$WORK/within.out"
}
orig fifo.docx
mkfifo "$DOCS/fifo.docx.md"
is "a FIFO at the copy's name is refused, without hanging" "$(within 10 bash "$VD" save "$dir_p" "$DOCS/fifo.docx.md" --force)" "refused: not a file"
[ ! -e "$DOCS/fifo.docx.images" ] && ok "before any picture is written" || no "before any picture is written"
rm -f "$DOCS/fifo.docx.md"
orig dir.docx
mkdir "$DOCS/dir.docx.md"
is "a folder at the copy's name is refused" "$(within 10 bash "$VD" save "$dir_p" "$DOCS/dir.docx.md" --force)" "refused: not a file"
[ ! -e "$DOCS/dir.docx.images" ] && ok "before any picture is written, too" || no "before any picture is written, too"
rmdir "$DOCS/dir.docx.md"

# Each file is written under a temporary name and renamed onto its own: a link planted at
# the copy's name after the checks (a fake mv plants it right before the rename), or a
# hard link to a file elsewhere, is replaced; the file it led to is left as it was.
REALMKDIR="$(command -v mkdir)" REALMV="$(command -v mv)"
RACEBIN="$WORK/racebin"
"$REALMKDIR" -p "$RACEBIN"
cat > "$RACEBIN/mv" <<EOF
#!/usr/bin/env bash
case "\$*" in *"./\${RACE_LINK##*/}"*) ln -sfn "\$RACE_TO" "\$RACE_LINK" ;; esac
exec "$REALMV" "\$@"
EOF
cat > "$RACEBIN/mkdir" <<EOF
#!/usr/bin/env bash
"$REALMKDIR" "\$@" || exit
[ -z "\${RACE_SWAP:-}" ] || for a in "\$@"; do case "\$a" in *.images) "$REALMV" "\$a" "\$a.real" && ln -s "\$RACE_TO" "\$a" ;; esac; done
EOF
chmod +x "$RACEBIN/mv" "$RACEBIN/mkdir"
printf 'keep me' > "$WORK/target3"
orig raced.docx
out="$(PATH="$RACEBIN:$PATH" RACE_LINK="$DOCS/raced.docx.md" RACE_TO="$WORK/target3" bash "$VD" save "$dir_a" "$DOCS/raced.docx.md" --force)"
is "a link planted at the copy's name after the checks: saved" "$out" "saved"
[ -f "$DOCS/raced.docx.md" ] && [ ! -L "$DOCS/raced.docx.md" ] && ok "the link is replaced by the copy" || no "the link is replaced by the copy"
is "and the file it led to is left as it was" "$(cat "$WORK/target3")" "keep me"
"$REALMKDIR" -p "$WORK/victim3"
out="$(PATH="$RACEBIN:$PATH" RACE_LINK="$DOCS/raced.docx.md" RACE_TO="$WORK/victim3" bash "$VD" save "$dir_a" "$DOCS/raced.docx.md" --force)"
is "a link to a folder planted at the copy's name: saved" "$out" "saved"
[ -f "$DOCS/raced.docx.md" ] && [ ! -L "$DOCS/raced.docx.md" ] && ok "that link is replaced too" || no "that link is replaced too"
is "and nothing is moved into the folder it led to" "$(ls -A "$WORK/victim3" | wc -l | tr -d ' ')" "0"
printf 'keep me' > "$WORK/target4"
orig hard.docx
ln "$WORK/target4" "$DOCS/hard.docx.md"
is "a hard link at the copy's name, forced: saved" "$(bash "$VD" save "$dir_a" "$DOCS/hard.docx.md" --force)" "saved"
is "the other name of that file is left as it was" "$(cat "$WORK/target4")" "keep me"
is "the copy is a file of its own" "$(cat "$DOCS/hard.docx.md")" "# converted a.docx"
# The pictures folder is entered once and its real path checked: one swapped for a link
# after the checks (a fake mkdir swaps it as it makes it) is refused, nothing written there.
"$REALMKDIR" -p "$WORK/elsewhere2"
orig swapped.docx
out="$(PATH="$RACEBIN:$PATH" RACE_SWAP=1 RACE_TO="$WORK/elsewhere2" bash "$VD" save "$dir_p" "$DOCS/swapped.docx.md")"
is "a pictures folder swapped for a link after the checks is refused" "$out" "refused: symlink"
is "nothing is written where the link leads" "$(ls -A "$WORK/elsewhere2" | wc -l | tr -d ' ')" "0"
[ ! -e "$DOCS/swapped.docx.md" ] && ok "nor the copy, after the refusal" || no "nor the copy, after the refusal"
rm -f "$DOCS/swapped.docx.images"
rmdir "$DOCS/swapped.docx.images.real"

# A temporary name that is taken is never opened: the name generator made to give one
# planted name (a link to a file, a dangling link, a link to a folder, a folder, a FIFO)
# finds no free name and fails, and what was planted and what it leads to stay as they were.
STUB="$WORK/stub-verodotto.sh"
sed 's/^save_tmpname() {.*$/save_tmpname() { printf "%s\\n" ".vd-save.aaaaaaaaaaaa"; }/' "$VD" > "$STUB"
grep -q '^save_tmpname() { printf "%s\\n" ".vd-save.aaaaaaaaaaaa"; }$' "$STUB" && ok "the stub gives one name" || no "the stub gives one name"
TMPN=".vd-save.aaaaaaaaaaaa"
printf 'keep me' > "$WORK/target5"
"$REALMKDIR" -p "$WORK/victim5"
orig taken.docx
for kind in link dangling dirlink dir fifo; do
  case "$kind" in
    link) ln -s "$WORK/target5" "$DOCS/$TMPN" ;;
    dangling) ln -s "$WORK/nothing-here" "$DOCS/$TMPN" ;;
    dirlink) ln -s "$WORK/victim5" "$DOCS/$TMPN" ;;
    dir) "$REALMKDIR" "$DOCS/$TMPN" ;;
    fifo) mkfifo "$DOCS/$TMPN" ;;
  esac
  is "a taken temporary name fails, never opened [$kind]" "$(within 10 bash "$STUB" save "$dir_a" "$DOCS/taken.docx.md")" "failed"
  [ ! -e "$DOCS/taken.docx.md" ] && ok "no copy [$kind]" || no "no copy [$kind]"
  case "$kind" in
    link|dangling|dirlink) [ -L "$DOCS/$TMPN" ] && ok "the planted link stays [$kind]" || no "the planted link stays [$kind]"; rm -f "$DOCS/$TMPN" ;;
    dir) [ -d "$DOCS/$TMPN" ] && ok "the planted folder stays" || no "the planted folder stays"; rmdir "$DOCS/$TMPN" ;;
    fifo) [ -p "$DOCS/$TMPN" ] && ok "the planted FIFO stays" || no "the planted FIFO stays"; rm -f "$DOCS/$TMPN" ;;
  esac
done
is "the file a link led to is left as it was" "$(cat "$WORK/target5")" "keep me"
is "nothing lands in the folder a link led to" "$(ls -A "$WORK/victim5" | wc -l | tr -d ' ')" "0"
is "with a free name the stub saves" "$(bash "$STUB" save "$dir_a" "$DOCS/taken.docx.md")" "saved"

# Leftovers of a save killed outright: a later save removes its own old temporary files
# beside the copy and in the pictures folder - regular files, no link, of this user, under
# the exact name pattern, old - and nothing else.
orig sweep.docx
"$REALMKDIR" -p "$DOCS/sweep.docx.images"
for d in "$DOCS" "$DOCS/sweep.docx.images"; do
  printf 'old' > "$d/.vd-save.0123456789ab"; touch -t 202001010000 "$d/.vd-save.0123456789ab"
  printf 'new' > "$d/.vd-save.00000000000f"
  printf 'old' > "$d/.vd-save.notours"; touch -t 202001010000 "$d/.vd-save.notours"
  printf 'old' > "$d/.vd-save.0123456789abc"; touch -t 202001010000 "$d/.vd-save.0123456789abc"
  "$REALMKDIR" "$d/.vd-save.aaaaaaaaaaab"; touch -t 202001010000 "$d/.vd-save.aaaaaaaaaaab"
  printf 'keep' > "$WORK/sweep-target"; touch -t 202001010000 "$WORK/sweep-target"
  ln -s "$WORK/sweep-target" "$d/.vd-save.aaaaaaaaaaac"
done
is "a save beside leftovers saves" "$(bash "$VD" save "$dir_p" "$DOCS/sweep.docx.md" --force)" "saved 2"
for d in "$DOCS" "$DOCS/sweep.docx.images"; do
  [ ! -e "$d/.vd-save.0123456789ab" ] && ok "an old leftover of its own is removed [${d##*/}]" || no "an old leftover of its own is removed [${d##*/}]"
  is "a fresh one, another pattern, a folder and a link stay [${d##*/}]" \
    "$(tmp_names "$d")" ".vd-save.00000000000f .vd-save.0123456789abc .vd-save.aaaaaaaaaaab .vd-save.aaaaaaaaaaac .vd-save.notours "
  rm -f "$d/.vd-save.00000000000f" "$d/.vd-save.notours" "$d/.vd-save.0123456789abc" "$d/.vd-save.aaaaaaaaaaac"
  rmdir "$d/.vd-save.aaaaaaaaaaab"
done
is "what the link led to is left alone" "$(cat "$WORK/sweep-target")" "keep"

# A path holding a line break or a tab would forge rows in saves.tsv or memo.tsv: never
# saved, never written to either, on the plain save too.
rows_before="$(cat "$VERODOTTO_DIR/saves.tsv" "$VERODOTTO_DIR/memo.tsv" 2>/dev/null | wc -l | tr -d ' ')"
for name in "nl"$'\n'"x.docx" "tab"$'\t'"x.docx"; do
  is "a copy whose path holds a line break or tab is refused" "$(bash "$VD" save "$dir_a" "$DOCS/$name.md")" "refused: name"
  [ ! -e "$DOCS/$name.md" ] && ok "and not written" || no "and not written"
  cp "$DOCS/b.docx" "$DOCS/$name"
  [ -n "$(bash "$VD" convert "$DOCS/$name" 2>/dev/null | head -n 1)" ] && ok "such a file still converts" || no "such a file still converts"
  rm -f "$DOCS/$name"
done
is "no row is written for it" "$(cat "$VERODOTTO_DIR/saves.tsv" "$VERODOTTO_DIR/memo.tsv" 2>/dev/null | wc -l | tr -d ' ')" "$rows_before"
is "every row has its fields" "$(awk -F'\t' 'NF != 2' "$VERODOTTO_DIR/saves.tsv" | wc -l | tr -d ' ')/$(awk -F'\t' 'NF != 4' "$VERODOTTO_DIR/memo.tsv" | wc -l | tr -d ' ')" "0/0"

# Paths that differ only in backslashes are rows of their own: awk is handed them as they
# are, never with \\ read as one backslash.
"$REALMKDIR" -p "$DOCS/a\\b" "$DOCS/a\\\\b"
printf 'docx bytes back' > "$DOCS/a\\b/doc.docx"
printf 'docx bytes BACK' > "$DOCS/a\\\\b/doc.docx"
touch -t 202001010000 "$DOCS/a\\b/doc.docx" "$DOCS/a\\\\b/doc.docx"
bs2="$(bash "$VD" convert "$DOCS/a\\\\b/doc.docx" 2>/dev/null | head -n 1 | cut -f1)"
bs1="$(bash "$VD" convert "$DOCS/a\\b/doc.docx" 2>/dev/null | head -n 1 | cut -f1)"
[ -n "$bs1" ] && [ "$bs1" != "$bs2" ] && ok "two such files get conversions of their own" || no "two such files get conversions of their own" "$bs1 / $bs2"
sha_of() { { sha256sum 2>/dev/null || shasum -a 256; } < "$1" | cut -d' ' -f1; }
is "each records its own bytes" "$(head -n 1 "$bs1/source.sha")/$(head -n 1 "$bs2/source.sha")" "$(sha_of "$DOCS/a\\b/doc.docx")/$(sha_of "$DOCS/a\\\\b/doc.docx")"
is "one saves" "$(bash "$VD" save "$bs1" "$DOCS/a\\b/doc.docx.md")" "saved"
is "the other saves" "$(bash "$VD" save "$bs2" "$DOCS/a\\\\b/doc.docx.md")" "saved"
printf 'docx bytes edit' > "$DOCS/a\\\\b/doc.docx"
is "an edit of one makes that one stale" "$(bash "$VD" sibling "$DOCS/a\\\\b/doc.docx")" "stale"
is "and leaves the other fresh" "$(bash "$VD" sibling "$DOCS/a\\b/doc.docx")" "fresh"

# A conversion folder named with .. is no conversion, whatever lies there.
"$REALMKDIR" -p "$WORK/outside/x"
printf 'planted' > "$WORK/outside/x/doc.md"
printf '{}' > "$WORK/outside/x/meta.json"
is "a conversion folder that climbs out of docs/ is refused" "$(bash "$VD" save "$VERODOTTO_DIR/docs/../../outside/x" "$DOCS/out.docx.md")" "refused: not a conversion"
[ ! -e "$DOCS/out.docx.md" ] && ok "nothing written for it" || no "nothing written for it"

# A umask that would leave a pictures folder its owner cannot use: nothing is made.
orig um.docx
is "umask 0777 is refused where a pictures folder is made" "$( (umask 0777 && bash "$VD" save "$dir_p" "$DOCS/um.docx.md") )" "refused: umask"
is "and umask 0177" "$( (umask 0177 && bash "$VD" save "$dir_p" "$DOCS/um.docx.md") )" "refused: umask"
[ ! -e "$DOCS/um.docx.md" ] && [ ! -e "$DOCS/um.docx.images" ] && ok "before anything is made" || no "before anything is made"

# A conversion made before the original changed is not saved as if it were fresh.
cp "$DOCS/b.docx" "$DOCS/later.docx"
dir_l="$(bash "$VD" convert "$DOCS/later.docx" 2>/dev/null | head -n 1 | cut -f1)"
printf 'edited since' > "$DOCS/later.docx"
is "a conversion of the original before its edit answers stale" "$(bash "$VD" save "$dir_l" "$DOCS/later.docx.md")" "stale"
[ ! -e "$DOCS/later.docx.md" ] && ok "and writes nothing" || no "and writes nothing"
dir_l="$(bash "$VD" convert "$DOCS/later.docx" 2>/dev/null | head -n 1 | cut -f1)"
is "the conversion of the original as it is saves" "$(bash "$VD" save "$dir_l" "$DOCS/later.docx.md")" "saved"
is "and counts as fresh" "$(bash "$VD" sibling "$DOCS/later.docx")" "fresh"
# a conversion with no record of what it was made from: stale until converted again (from
# the cache), which adds the record
rm -f "$dir_l/source.sha" "$DOCS/later.docx.md"
is "a conversion with no record of its source answers stale" "$(bash "$VD" save "$dir_l" "$DOCS/later.docx.md")" "stale"
bash "$VD" convert "$DOCS/later.docx" >/dev/null 2>&1
is "converted again, it saves" "$(bash "$VD" save "$dir_l" "$DOCS/later.docx.md")" "saved"

# A save that fails or is killed midway leaves no temporary file.
FAILBIN="$WORK/failbin"
"$REALMKDIR" -p "$FAILBIN"
printf '#!/usr/bin/env bash\nexit 1\n' > "$FAILBIN/mv"
chmod +x "$FAILBIN/mv"
orig failing.docx
is "a move that fails: failed" "$(PATH="$FAILBIN:$PATH" bash "$VD" save "$dir_p" "$DOCS/failing.docx.md")" "failed"
is "no temporary file is left in the pictures folder" "$(ls -A "$DOCS/failing.docx.images" | wc -l | tr -d ' ')" "0"
orig failing2.docx
is "a failed copy (no pictures): failed" "$(PATH="$FAILBIN:$PATH" bash "$VD" save "$dir_a" "$DOCS/failing2.docx.md")" "failed"
is "and no temporary file beside it" "$(tmp_count "$DOCS")" "0"
KILLBIN="$WORK/killbin"
"$REALMKDIR" -p "$KILLBIN"
printf '#!/usr/bin/env bash\necho "$PPID $$" > "%s"\nexec sleep 30\n' "$WORK/cat.pids" > "$KILLBIN/cat"
chmod +x "$KILLBIN/cat"
rm -f "$WORK/cat.pids"
orig killed.docx
PATH="$KILLBIN:$PATH" bash "$VD" save "$dir_p" "$DOCS/killed.docx.md" > /dev/null 2>&1 &
saver=$!
i=0; while [ ! -s "$WORK/cat.pids" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
sub="" sleeper=""
[ -s "$WORK/cat.pids" ] && read -r sub sleeper < "$WORK/cat.pids"
[ -n "$sub" ] && ok "the save was caught while it wrote a picture" || no "the save was caught while it wrote a picture" "it never ran cat"
kill -TERM ${sub:+"$sub"} ${sleeper:+"$sleeper"} "$saver" 2>/dev/null
wait "$saver" 2>/dev/null
i=0; while [ -n "$sub" ] && kill -0 "$sub" 2>/dev/null && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
is "a save killed while it writes leaves no temporary file" "$(ls -A "$DOCS/killed.docx.images" | wc -l | tr -d ' ')/$(tmp_count "$DOCS")" "0/0"
[ ! -e "$DOCS/killed.docx.md" ] && ok "and no copy" || no "and no copy"

# A real folder whose path ends with a line break, reached through a link: $( ) would drop
# that line break and compare the pictures folder against the folder of the same name
# without it. It is refused before anything is made; nothing lands in the other folder,
# though a fake mkdir swaps the new pictures folder for a link into it.
NLD="$WORK/nld"
"$REALMKDIR" -p "$NLD/private/x.docx.images" "$NLD/private"$'\n'
cp "$DOCS/a.docx" "$NLD/private"$'\n'"/x.docx"
ln -s "private"$'\n' "$NLD/link"
out="$(PATH="$RACEBIN:$PATH" RACE_SWAP=1 RACE_TO="$NLD/private/x.docx.images" bash "$VD" save "$dir_p" "$NLD/link/x.docx.md")"
is "a real folder whose path holds a line break is refused" "$out" "refused: name"
is "nothing lands in the folder of the same name without it" "$(ls -A "$NLD/private/x.docx.images" | wc -l | tr -d ' ')" "0"
[ ! -e "$NLD/private"$'\n'"/x.docx.md" ] && [ ! -e "$NLD/private/x.docx.md" ] && ok "and no copy" || no "and no copy"
# A cache named with a trailing line break is that folder, not the one without it.
"$REALMKDIR" -p "$WORK/nlp/verodotto"$'\n'
printf 'keep me' > "$WORK/nlp/verodotto"$'\n'"/file"
has "a folder named verodotto and a line break is no cache: purge refuses" "$(VERODOTTO_DIR="$WORK/nlp/verodotto"$'\n' bash "$VD" purge)" "refused"
[ -f "$WORK/nlp/verodotto"$'\n'"/file" ] && ok "and keeps it" || no "and keeps it"

# Named in full: an empty or relative path is never read against the working directory.
is "a relative copy's path is refused" "$(bash "$VD" save "$dir_a" "docs/rel.docx.md")" "refused: not an absolute path"
is "an empty conversion folder is refused" "$(bash "$VD" save "" "$DOCS/rel.docx.md")" "refused: not a conversion"
is "a relative conversion folder is refused" "$(bash "$VD" save "docs/x" "$DOCS/rel.docx.md")" "refused: not a conversion"

# The original is opened once, and only a regular file that is the very file under its
# name counts: a FIFO there answers without hanging (the open is given up, a stub makes
# that quick), a link to a device is refused, and one swapped for a link to a file with
# the same bytes after it was opened (a fake stat swaps it) is refused too.
STUB3="$WORK/stub3-verodotto.sh"
sed 's/^HASH_STEPS=600$/HASH_STEPS=20/' "$VD" > "$STUB3"
grep -q '^HASH_STEPS=20$' "$STUB3" && ok "the stub waits 1 s for the original" || no "the stub waits 1 s for the original"
mkfifo "$DOCS/fifoorig.docx"
is "an original that is a FIFO: refused, without hanging" "$(within 10 bash "$STUB3" save "$dir_p" "$DOCS/fifoorig.docx.md")" "refused: original"
[ ! -e "$DOCS/fifoorig.docx.md" ] && [ ! -e "$DOCS/fifoorig.docx.images" ] && ok "nothing written for it" || no "nothing written for it"
# TERM while the open waits is answered at once, and nothing of the save is left running;
# after KILL, the watcher of the open still ends it.
bash "$VD" save "$dir_p" "$DOCS/fifoorig.docx.md" > "$WORK/fifo.out" 2>/dev/null &
saver=$!
sleep 0.5
kill -TERM "$saver"
i=0; while kill -0 "$saver" 2>/dev/null && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
is "TERM while the original's open waits: failed at once" "$(kill -0 "$saver" 2>/dev/null && echo running || cat "$WORK/fifo.out")" "failed"
wait "$saver" 2>/dev/null
running() { pgrep -f "save $1 $2" | wc -l | tr -d ' '; }
is "and nothing of it is left running" "$(running "$dir_p" "$DOCS/fifoorig.docx.md")" "0"
bash "$STUB3" save "$dir_p" "$DOCS/fifoorig.docx.md" > /dev/null 2>&1 &
saver=$!
sleep 0.3
kill -KILL "$saver"
wait "$saver" 2>/dev/null
i=0; while [ "$(running "$dir_p" "$DOCS/fifoorig.docx.md")" != 0 ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
is "KILL while it waits: the open is ended all the same" "$(running "$dir_p" "$DOCS/fifoorig.docx.md")" "0"
rm -f "$DOCS/fifoorig.docx"
is "the next save of it is not kept waiting by the lock the killed one left" "$(bash "$VD" save "$dir_p" "$DOCS/fifoorig.docx.md")" "refused: original"
ln -s /dev/zero "$DOCS/zero.docx"
is "an original that is a link to a device: refused" "$(within 10 bash "$VD" save "$dir_a" "$DOCS/zero.docx.md")" "refused: original"
rm -f "$DOCS/zero.docx"
REALSTAT="$(command -v stat)"
STATBIN="$WORK/statbin"
"$REALMKDIR" -p "$STATBIN"
cat > "$STATBIN/stat" <<EOF
#!/usr/bin/env bash
case "\$*" in *"/dev/fd/4"*) [ -e "\$RACE_ORIG.keep" ] || { "$REALMV" "\$RACE_ORIG" "\$RACE_ORIG.keep" && ln -s "\$RACE_TO" "\$RACE_ORIG"; } ;; esac
exec "$REALSTAT" "\$@"
EOF
chmod +x "$STATBIN/stat"
cp "$DOCS/a.docx" "$WORK/samebytes"
orig opened.docx
out="$(PATH="$STATBIN:$PATH" RACE_ORIG="$DOCS/opened.docx" RACE_TO="$WORK/samebytes" bash "$VD" save "$dir_a" "$DOCS/opened.docx.md")"
[ -L "$DOCS/opened.docx" ] && ok "the fake stat swapped the original" || no "the fake stat swapped the original"
is "an original swapped for a link after it was opened: refused" "$out" "refused: original"
[ ! -e "$DOCS/opened.docx.md" ] && ok "and no copy" || no "and no copy"
rm -f "$DOCS/opened.docx"; "$REALMV" "$DOCS/opened.docx.keep" "$DOCS/opened.docx"

# Characters not shown as their bytes are, refused for the links in any locale - here C,
# where [[:cntrl:]] knows no C1 control - and bytes that are no UTF-8 (an overlong
# spelling, a surrogate), which some iconv drop without failing; neighbours that are
# ordinary text keep their pictures.
for name in $'alm\xd8\x9cx.docx' $'wj\xe2\x81\xa0x.docx' $'ip\xe2\x81\xa4x.docx' $'tag\xf3\xa0\x80\x81x.docx' $'tag\xf3\xa0\x81\xbfx.docx' \
            $'nel\xc2\x85x.docx' $'apc\xc2\x9fx.docx' $'ls\xe2\x80\xa8x.docx' $'ps\xe2\x80\xa9x.docx' $'del\x7fx.docx' \
            $'over\xc0\xafx.docx' $'rlo4\xf0\x82\x80\xaex.docx' $'sur\xed\xa0\x80x.docx'; do
  orig "$name"
  is "refused for the links under LC_ALL=C: [$name]" "$(LC_ALL=C bash "$VD" save "$dir_p" "$DOCS/$name.md")" "refused: name"
  [ ! -e "$DOCS/$name.images" ] && ok "no pictures folder for [$name]" || no "no pictures folder for [$name]"
done
for name in $'nbsp\xc2\xa0x.docx' $'nnbsp\xe2\x80\xafx.docx' $'dash\xe2\x80\x94x.docx'; do
  orig "$name"
  is "ordinary text keeps its pictures under LC_ALL=C: [$name]" "$(LC_ALL=C bash "$VD" save "$dir_p" "$DOCS/$name.md")" "saved 2"
done

# Many saves at once: each adds its row to saves.tsv in one write, and index.tsv is
# rewritten one run at a time, so none of their rows is lost.
for i in $(seq 1 40); do orig "par$i.docx"; done
for i in $(seq 1 40); do bash "$VD" save "$dir_a" "$DOCS/par$i.docx.md" > "$WORK/par.$i" 2>/dev/null & done
wait
is "40 saves at once: each saved" "$(cat "$WORK"/par.* | sort | uniq -c | tr -s ' ')" " 40 saved"
is "40 rows in saves.tsv" "$(awk -F'\t' '$1 ~ /\/par[0-9]+\.docx\.md$/' "$VERODOTTO_DIR/saves.tsv" | wc -l | tr -d ' ')" "40"
dir_b="$(bash "$VD" convert "$DOCS/b.docx" 2>/dev/null | head -n 1 | cut -f1)"
reads_of() { VD_K="${dir_b##*/}" awk -F'\t' '$1 == ENVIRON["VD_K"] { print $3 }' "$VERODOTTO_DIR/index.tsv"; }
before="$(reads_of)"
for i in $(seq 1 40); do bash "$VD" convert "$DOCS/b.docx" >/dev/null 2>&1 & done
wait
is "40 conversions at once: 40 more reads in index.tsv" "$(reads_of)" "$((before + 40))"

# One save of a copy at a time: a second one while the first writes answers busy; a lock
# its save left when killed outright is taken over.
SLOWBIN="$WORK/slowbin"
"$REALMKDIR" -p "$SLOWBIN"
printf '#!/usr/bin/env bash\necho "$PPID $$" >> "%s"\nsleep "${SLOW:-1}"\nexec "%s" "$@"\n' "$WORK/slow.pids" "$(command -v cat)" > "$SLOWBIN/cat"
chmod +x "$SLOWBIN/cat"
wait_slow() { local i=0; while [ ! -s "$WORK/slow.pids" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done; head -n 1 "$WORK/slow.pids" 2>/dev/null; }
orig busy.docx
rm -f "$WORK/slow.pids"
PATH="$SLOWBIN:$PATH" SLOW=2 bash "$VD" save "$dir_p" "$DOCS/busy.docx.md" > "$WORK/busy.out" 2>/dev/null &
first=$!
[ -n "$(wait_slow)" ] && ok "the first save is writing" || no "the first save is writing"
is "a second save of the same copy meanwhile: busy" "$(bash "$VD" save "$dir_p" "$DOCS/busy.docx.md" --force)" "busy"
orig busy2.docx
is "a save of another copy meanwhile: saved" "$(bash "$VD" save "$dir_p" "$DOCS/busy2.docx.md")" "saved 2"
wait "$first"
is "the first save finishes" "$(cat "$WORK/busy.out")" "saved 2"
lock_of() { printf '%s' "$(cd "$DOCS" && pwd -P)/$1" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-32; }
orig stale.docx
STALE="$VERODOTTO_DIR/save-$(lock_of stale.docx.md).lock"
"$REALMKDIR" "$STALE"
true & gone=$!; wait "$gone"
printf '%s\n' "$gone" > "$STALE/pid"
is "a lock whose save is gone is taken over" "$(bash "$VD" save "$dir_a" "$DOCS/stale.docx.md")" "saved"
[ ! -e "$STALE" ] && ok "and given back" || no "and given back"
"$REALMKDIR" "$STALE"
is "a lock without a pid, just made, is another save at work: busy" "$(bash "$VD" save "$dir_a" "$DOCS/stale.docx.md" --force)" "busy"
touch -t 202001010000 "$STALE"
is "a lock without a pid, long untouched (its save killed right after making it) is taken over" "$(bash "$VD" save "$dir_a" "$DOCS/stale.docx.md" --force)" "saved"
[ ! -e "$STALE" ] && ok "and given back too" || no "and given back too"

# What exists is decided again right before the first write: a pictures folder that
# appears after the copy was confirmed (a fake find, run while old leftovers are swept,
# makes it) is asked about, and nothing is written.
FINDBIN="$WORK/findbin"
"$REALMKDIR" -p "$FINDBIN"
printf '#!/usr/bin/env bash\n[ -z "${RACE_PLANT:-}" ] || "%s" -p "$RACE_PLANT"\nexec "%s" "$@"\n' "$REALMKDIR" "$(command -v find)" > "$FINDBIN/find"
chmod +x "$FINDBIN/find"
orig late.docx
printf 'old copy' > "$DOCS/late.docx.md"
printf 'x' > "$DOCS/.vd-save.0000000000aa"
out="$(PATH="$FINDBIN:$PATH" RACE_PLANT="$DOCS/late.docx.images" bash "$VD" save "$dir_p" "$DOCS/late.docx.md" --force md)"
is "a pictures folder that appears before the first write is asked about" "$out" "exists both"
is "the copy is left as it was" "$(cat "$DOCS/late.docx.md")" "old copy"
is "and the folder that appeared stays empty" "$(ls -A "$DOCS/late.docx.images" | wc -l | tr -d ' ')" "0"
rm -f "$DOCS/.vd-save.0000000000aa"

# After each rename the name is checked to be the file written: a link put there right
# after it (a fake mv), or another file put under the temporary name right before it, is
# reported as failed, and no row says it was saved.
SWAPBIN="$WORK/swapbin"
"$REALMKDIR" -p "$SWAPBIN"
cat > "$SWAPBIN/mv" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *"./\$RACE_NAME") case "\$RACE_HOW" in
    before) "$REALMV" "\$3" "\$3.theirs" && printf 'theirs' > "\$3" ;;
  esac ;;
esac
"$REALMV" "\$@" || exit
case "\$*" in *"./\$RACE_NAME") [ "\$RACE_HOW" != after ] || { rm -f "./\$RACE_NAME"; ln -s "\$RACE_TO" "./\$RACE_NAME"; } ;; esac
exit 0
EOF
chmod +x "$SWAPBIN/mv"
printf 'keep me' > "$WORK/target6"
for how in after before; do
  orig "n2$how.docx"
  out="$(PATH="$SWAPBIN:$PATH" RACE_NAME="n2$how.docx.md" RACE_HOW="$how" RACE_TO="$WORK/target6" bash "$VD" save "$dir_a" "$DOCS/n2$how.docx.md")"
  is "a copy that is not the file written once renamed: failed [$how]" "$out" "failed"
  is "no row for it [$how]" "$(grep -c "/n2$how\.docx\.md	" "$VERODOTTO_DIR/saves.tsv")" "0"
done
is "what the link leads to is left alone" "$(cat "$WORK/target6")" "keep me"
for f in "$DOCS"/.vd-save.*.theirs; do rm -f "$f"; done
orig n2pic.docx
out="$(PATH="$SWAPBIN:$PATH" RACE_NAME="image-002.jpg" RACE_HOW=after RACE_TO="$WORK/target6" bash "$VD" save "$dir_p" "$DOCS/n2pic.docx.md")"
is "a picture that is not the file written once renamed: failed" "$out" "failed"
[ ! -e "$DOCS/n2pic.docx.md" ] && ok "and no copy after it" || no "and no copy after it"

# BSD mv -h (macOS) moves into a real folder at the target: a fake one does so, and plants
# that folder right before the rename. The save is reported as failed; the temporary file
# is then inside that folder, where the save does not reach for it.
BSDBIN="$WORK/bsdbin"
"$REALMKDIR" -p "$BSDBIN"
cat > "$BSDBIN/mv" <<EOF
#!/usr/bin/env bash
[ "\$1" = --version ] && exit 1
[ "\$1" = -fh ] || exec "$REALMV" "\$@"
[ -z "\${RACE_DIR:-}" ] || "$REALMKDIR" -p "\$4"
if [ -d "\$4" ] && [ ! -L "\$4" ]; then exec "$REALMV" -f "\$3" "\$4/"; fi
exec "$REALMV" -fT "\$3" "\$4"
EOF
chmod +x "$BSDBIN/mv"
orig bsd.docx
is "with BSD mv the copy saves" "$(PATH="$BSDBIN:$PATH" bash "$VD" save "$dir_p" "$DOCS/bsd.docx.md")" "saved 2"
rm -f "$DOCS/bsd.docx.md"
is "a folder planted at the copy's name as it is renamed: failed" "$(PATH="$BSDBIN:$PATH" RACE_DIR=1 bash "$VD" save "$dir_a" "$DOCS/bsd.docx.md")" "failed"
is "the temporary file is inside that folder" "$(tmp_count "$DOCS/bsd.docx.md")" "1"
for f in "$DOCS/bsd.docx.md"/.vd-save.*; do rm -f "$f"; done
rmdir "$DOCS/bsd.docx.md"

# A failure after some pictures were placed is a failure: those pictures stay, no copy.
FAIL2BIN="$WORK/fail2bin"
"$REALMKDIR" -p "$FAIL2BIN"
printf '#!/usr/bin/env bash\ncase "$*" in *image-002*) exit 1 ;; esac\nexec "%s" "$@"\n' "$REALMV" > "$FAIL2BIN/mv"
chmod +x "$FAIL2BIN/mv"
orig half.docx
is "the second picture fails: failed" "$(PATH="$FAIL2BIN:$PATH" bash "$VD" save "$dir_p" "$DOCS/half.docx.md")" "failed"
is "the first picture stays, no temporary file" "$(ls -A "$DOCS/half.docx.images" | tr '\n' ' ')" "image-001.png "
[ ! -e "$DOCS/half.docx.md" ] && ok "and no copy" || no "and no copy"

# A temporary file is held from before it is opened: a TERM right after the open (a stub
# sends it there) leaves none, beside the copy or among the pictures.
STUB2="$WORK/stub2-verodotto.sh"
sed 's/^    { exec 3> "\.\/\$name"; } 2>\/dev\/null && return 0$/    { exec 3> ".\/$name"; } 2>\/dev\/null \&\& { kill -TERM $$; return 0; }/' "$VD" > "$STUB2"
grep -q 'kill -TERM \$\$; return 0; }$' "$STUB2" && ok "the stub signals right after the open" || no "the stub signals right after the open"
for d in dir_a dir_p; do
  orig "held$d.docx"
  is "TERM right after the open: failed [$d]" "$(within 10 bash "$STUB2" save "${!d}" "$DOCS/held$d.docx.md")" "failed"
  is "no temporary file left [$d]" "$(tmp_count "$DOCS")/$(tmp_count "$DOCS/held$d.docx.images")" "0/0"
  [ ! -e "$DOCS/held$d.docx.md" ] && ok "no copy [$d]" || no "no copy [$d]"
done

# A signal to the save alone (not its children) is answered by the state it left: TERM
# while a picture is copied stops the child and leaves nothing new; after KILL the child
# stops by itself at its next picture; TERM once the copy is in place answers saved.
orig term.docx
rm -f "$WORK/slow.pids"
PATH="$SLOWBIN:$PATH" SLOW=1 bash "$VD" save "$dir_p" "$DOCS/term.docx.md" > "$WORK/term.out" 2>/dev/null &
saver=$!
sub="$(wait_slow)"; sub="${sub%% *}"
kill -TERM "$saver"
wait "$saver"
is "TERM to the save while a picture is copied: failed" "$(cat "$WORK/term.out")" "failed"
kill -0 "$sub" 2>/dev/null && no "its child is gone once it answered" || ok "its child is gone once it answered"
is "nothing new is left: no picture, no temporary file" "$(ls -A "$DOCS/term.docx.images" | wc -l | tr -d ' ')/$(tmp_count "$DOCS")" "0/0"
[ ! -e "$DOCS/term.docx.md" ] && ok "and no copy" || no "and no copy"
orig kill.docx
rm -f "$WORK/slow.pids"
PATH="$SLOWBIN:$PATH" SLOW=1 bash "$VD" save "$dir_p" "$DOCS/kill.docx.md" > /dev/null 2>&1 &
saver=$!
sub="$(wait_slow)"; sub="${sub%% *}"
kill -KILL "$saver"
wait "$saver" 2>/dev/null
i=0; while [ -n "$sub" ] && kill -0 "$sub" 2>/dev/null && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
kill -0 "$sub" 2>/dev/null && no "KILL to the save: its child stops by itself" || ok "KILL to the save: its child stops by itself"
is "after the picture it was copying, no other" "$(ls -A "$DOCS/kill.docx.images" | tr '\n' ' ')/$(tmp_count "$DOCS")" "image-001.png /0"
[ ! -e "$DOCS/kill.docx.md" ] && ok "and no copy" || no "and no copy"
is "the next save of it takes over the lock the killed one left" "$(bash "$VD" save "$dir_p" "$DOCS/kill.docx.md" --force)" "saved 2"
TERMBIN="$WORK/termbin"
"$REALMKDIR" -p "$TERMBIN"
printf '#!/usr/bin/env bash\n"%s" "$@" || exit\ncase "$*" in *.md) kill -TERM "$PPID" ;; esac\n' "$REALMV" > "$TERMBIN/mv"
chmod +x "$TERMBIN/mv"
orig placed.docx
is "TERM once the copy is in place: saved" "$(PATH="$TERMBIN:$PATH" bash "$VD" save "$dir_a" "$DOCS/placed.docx.md")" "saved"
is "and it is recorded" "$(bash "$VD" sibling "$DOCS/placed.docx")" "fresh"
rm -f "$TERMBIN/mv"
printf '#!/usr/bin/env bash\ncase "$*" in *VD_FROM*) kill -TERM "$PPID" ;; esac\nexec "%s" "$@"\n' "$(command -v awk)" > "$TERMBIN/awk"
chmod +x "$TERMBIN/awk"
orig writing.docx
is "TERM while the copy is written: failed" "$(PATH="$TERMBIN:$PATH" bash "$VD" save "$dir_p" "$DOCS/writing.docx.md")" "failed"
is "its temporary file is removed; the pictures before it stay" "$(tmp_count "$DOCS")/$(ls -A "$DOCS/writing.docx.images" | tr '\n' ' ')" "0/image-001.png image-002.jpg "
[ ! -e "$DOCS/writing.docx.md" ] && ok "and no copy" || no "and no copy"
locks=0; for f in "$VERODOTTO_DIR"/*.lock; do [ -e "$f" ] && locks=$((locks + 1)); done
is "no lock is left behind" "$locks" "0"

# Links are rewritten in time proportional to the line: one line of thousands of links,
# and a cache folder whose path holds "](" itself.
sed -n '/^relink() {/,/^}/p' "$VD" > "$WORK/relink.sh"
# shellcheck source=/dev/null
. "$WORK/relink.sh"
line="$(for i in $(seq 1 3000); do printf '![p](/c/docs/k/images/image-001.png) '; done)tail"
want="$(for i in $(seq 1 3000); do printf '![p](<a.docx.images/image-001.png>) '; done)tail"
is "a line of 3000 links: each rewritten" "$(printf '%s\n' "$line" | relink /c/docs/k/images a.docx.images ' image-001.png')" "$want"
is "a folder holding \"](\" in its path" \
  "$(printf '%s\n' '![a](/c](x/docs/k/images/image-001.png) ![b](</c](x/docs/k/images/image-001.png>) ![c](/c](x/docs/k/images/image-009.png) x](' | relink '/c](x/docs/k/images' a.docx.images ' image-001.png')" \
  '![a](<a.docx.images/image-001.png>) ![b](<a.docx.images/image-001.png>) ![c](/c](x/docs/k/images/image-009.png) x]('
is "an empty line, and one of nothing but \"](\"" "$(printf '\n](\n' | relink /c a ' image-001.png' | tr '\n' '|')" "|](|"

# Git Bash with the cache named in Windows spelling: every comparison uses one spelling. A
# fake cygpath maps W:\ to a folder here and back.
WBIN="$WORK/wbin"
"$REALMKDIR" -p "$WBIN" "$WORK/wdrive"
cat > "$WBIN/cygpath" <<EOF
#!/usr/bin/env bash
p="\$2"
case "\$1" in
  -u) case "\$p" in W:[\\\\/]*) printf '%s\n' "$WORK/wdrive\$(printf '%s' "\${p#W:}" | tr '\\\\\\\\' '/')" ;; *) printf '%s\n' "\$p" ;; esac ;;
  -m) case "\$p" in "$WORK/wdrive"/*) printf 'W:%s\n' "\${p#"$WORK/wdrive"}" ;; *) printf '%s\n' "\$p" ;; esac ;;
esac
EOF
chmod +x "$WBIN/cygpath"
is "the fake cygpath maps W:\\" "$(PATH="$WBIN:$PATH" cygpath -u 'W:\wc\x')" "$WORK/wdrive/wc/x"
WKEY="$(basename "$dir_a")"
"$REALMKDIR" -p "$WORK/wdrive/wc/docs/$WKEY"
cp "$dir_a/doc.md" "$dir_a/meta.json" "$dir_a/source.sha" "$WORK/wdrive/wc/docs/$WKEY/"
is "where: the cache in Windows spelling" "$(PATH="$WBIN:$PATH" VERODOTTO_DIR='W:\wc' bash "$VD" where)" "W:/wc"
orig win.docx
for spelt in 'W:\wc' 'W:/wc'; do
  is "a conversion named as where gives it saves [$spelt]" "$(PATH="$WBIN:$PATH" VERODOTTO_DIR="$spelt" bash "$VD" save "W:/wc/docs/$WKEY" "$DOCS/win.docx.md" --force)" "saved"
done
mv "$WORK/wdrive/wc" "$WORK/wdrive/verodotto"
is "clean works on it too" "$(PATH="$WBIN:$PATH" VERODOTTO_DIR='W:\verodotto' bash "$VD" clean)" "removed 1"

echo
echo "== sibling =="

is "a copy VeroDotto saved matches its original" "$(bash "$VD" sibling "$DOCS/a.docx")" "fresh"
touch -t 202201010000 "$DOCS/a.docx"
is "a touch is no change" "$(bash "$VD" sibling "$DOCS/a.docx")" "fresh"
printf 'docx bytes one, edited' > "$DOCS/a.docx"
is "an edit is" "$(bash "$VD" sibling "$DOCS/a.docx")" "stale"
dir_e="$(bash "$VD" convert "$DOCS/a.docx" 2>/dev/null | head -n 1 | cut -f1)"
bash "$VD" save "$dir_e" "$DOCS/a.docx.md" --force >/dev/null
is "saving again makes it fresh" "$(bash "$VD" sibling "$DOCS/a.docx")" "fresh"
printf '# by hand\n' > "$DOCS/b.docx.md"
is "a copy written by hand: unknown, dates decide" "$(bash "$VD" sibling "$DOCS/b.docx")" "unknown"
is "no copy at all: unknown" "$(bash "$VD" sibling "$DOCS/copy of a.docx")" "unknown"
rm -f "$DOCS/b.docx.md"
printf 'docx bytes one' > "$DOCS/a.docx"

echo
echo "== clean =="

mkdir -p "$VERODOTTO_DIR/bin" "$VERODOTTO_DIR/python"
printf 'x' > "$VERODOTTO_DIR/python/marker"
key_a="$(basename "$dir_a")"
now="$(date +%s)"
# a's conversion unused for 40 days, everything else used now
awk -F'\t' -v OFS='\t' -v k="$key_a" -v old=$((now - 40 * 86400)) '$1 == k { $2 = old } { print }' \
  "$VERODOTTO_DIR/index.tsv" > "$WORK/i" && mv "$WORK/i" "$VERODOTTO_DIR/index.tsv"
out="$(bash "$VD" clean --days 30 --max-mb 100)"
has "clean --days removes the stale conversion" "$out" "removed 1"
[ ! -d "$dir_a" ] && ok "it is gone" || no "it is gone"
[ -d "$(printf '%s' "$third")" ] && ok "a recent one stays" || no "a recent one stays"
[ -f "$VERODOTTO_DIR/python/marker" ] && ok "the toolchain is never touched" || no "the toolchain is never touched"

# --max-mb: a 2 MB conversion over a 1 MB cap goes, oldest first
big="$VERODOTTO_DIR/docs/bigone"
mkdir -p "$big"
dd if=/dev/zero of="$big/doc.md" bs=1024 count=2048 2>/dev/null
printf '{}' > "$big/meta.json"
printf 'bigone\t1\t1\t0\n' >> "$VERODOTTO_DIR/index.tsv"
bash "$VD" clean --max-mb 1 >/dev/null
[ ! -d "$big" ] && ok "clean --max-mb removes the least recently used past the cap" || no "clean --max-mb removes the least recently used past the cap"

# A symbolic link in docs/ to a folder elsewhere: clean leaves the link and the folder alone.
mkdir -p "$WORK/decoy/inner"
printf 'keep me' > "$WORK/decoy/inner/file"
ln -s "$WORK/decoy" "$VERODOTTO_DIR/docs/zz-link"
ln -s "$WORK/decoy" "$VERODOTTO_DIR/docs/.tmp-link"
out="$(bash "$VD" clean)"
has "clean with no options removes every conversion" "$out" "removed"
[ -f "$WORK/decoy/inner/file" ] && ok "a linked folder's contents survive clean" || no "a linked folder's contents survive clean"
rm -f "$VERODOTTO_DIR/docs/zz-link" "$VERODOTTO_DIR/docs/.tmp-link"

# A folder of the person's that is no cache, but has docs/: nothing in it is deleted.
mkdir -p "$WORK/mine/docs/precious"
printf 'keep me' > "$WORK/mine/docs/precious/file"
touch -t 202001010000 "$WORK/mine/docs/precious"
out="$(VERODOTTO_DIR="$WORK/mine" bash "$VD" clean)"; code=$?
is "clean refuses a folder that is no VeroDotto cache" "$code/$out" "1/refused: $WORK/mine is not a VeroDotto cache"
VERODOTTO_DIR="$WORK/mine" bash "$VD" clean --days 0 --max-mb 0 >/dev/null 2>&1
VERODOTTO_DIR="$WORK/mine" bash "$VD" convert "$DOCS/b.docx" >/dev/null 2>&1
[ -f "$WORK/mine/docs/precious/file" ] && ok "nor do the daily prune and a conversion touch it" || no "nor do the daily prune and a conversion touch it"
is "none left" "$(bash "$VD" sizes | grep count | cut -f2)" "0"
[ ! -e "$dir_p" ] && ok "a conversion's pictures go with it" || no "a conversion's pictures go with it"
is "status is still ready: the converters stay" "$(bash "$VD" status | head -n 1)" "ready"

echo
echo "== convert.py's pictures, without the converters =="

# The standard library parts of convert.py, under the system Python: the picture caps
# and the picture counting that also runs with pictures off.
if python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' 2>/dev/null; then
  cat > "$WORK/pictures.py" <<'EOF'
import importlib.util, io, pathlib, sys
spec = importlib.util.spec_from_file_location("convert", sys.argv[1])
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)
work = pathlib.Path(sys.argv[2])
PNG = b"\x89PNG\r\n\x1a\n"
opened = []
def opener(data):
    def f():
        opened.append(data)
        return io.BytesIO(data)
    return f
c.MAX_PICTURES = 2
p = c.Pictures(work / "count" / "images", "/links")
for i in range(3):
    p.add(opener(PNG + bytes([i])), "", 9)
print("count", len(opened), p.left)
c.MAX_PICTURES, c.MAX_PICTURES_BYTES = 200, 20
opened.clear()
p = c.Pictures(work / "total" / "images", "/links")
for i in range(2):
    p.add(opener(PNG + bytes([i]) * 5), "", 13)
print("total", len(opened), p.left)
class BrokenPage:
    @property
    def images(self):
        raise ValueError("broken")
class BrokenImage:
    def getAttribute(self, name):
        raise ValueError("broken")
print("counting", c.pdf_pictures(BrokenPage(), c.Pictures()), c.odf_pictures(None, [BrokenImage()], c.Pictures(), set()), c.xlsx_pictures(work, c.Pictures()))
EOF
  mkdir -p "$WORK/pics"
  out="$(python3 -I -B "$WORK/pictures.py" "$PLUGIN/scripts/convert.py" "$WORK/pics" 2>&1)"
  has "past the count cap a picture is left out before it is read" "$out" "count 2 {'limit': 1}"
  has "past the total cap too" "$out" "total 1 {'limit': 1}"
  has "a failure in picture counting costs the pictures, never the conversion" "$out" "counting \[\] \[\] \[\]"
else
  ok "convert.py checks skipped: Python 3.10 or newer is not on PATH"
fi

echo
echo "== uninstall --purge =="

# With no terminal to ask on and no -y, the cache is kept. A fake claude stands in for the CLI.
printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKEBIN/claude"
chmod +x "$FAKEBIN/claude"
mkdir -p "$WORK/ucache" "$WORK/uhome"
cp "$VERODOTTO_DIR/ready" "$WORK/ucache/ready"
out="$(VERODOTTO_DIR="$WORK/ucache" HOME="$WORK/uhome" bash "$ROOT/uninstall.sh" --purge < /dev/null 2>&1)"; code=$?
is "--purge with no terminal and no -y stops" "$code" "1"
has "and says how to go on" "$out" "Kept: there is no terminal to ask on. To delete it, run again with --purge -y."
[ -f "$WORK/ucache/ready" ] && ok "the cache is kept" || no "the cache is kept"
VERODOTTO_DIR="$WORK/ucache" HOME="$WORK/uhome" bash "$ROOT/uninstall.sh" --purge -y < /dev/null >/dev/null 2>&1
[ ! -e "$WORK/ucache" ] && ok "with -y it is deleted" || no "with -y it is deleted"

echo
echo "== purge =="

out="$(VERODOTTO_DIR="$WORK/notacache" bash "$VD" purge)"
has "nothing there: nothing to do" "$out" "nothing at"
mkdir -p "$WORK/precious"
printf 'keep me' > "$WORK/precious/file"
out="$(VERODOTTO_DIR="$WORK/precious" bash "$VD" purge)"; code=$?
has "a folder VeroDotto did not make is refused" "$out" "refused"
[ -f "$WORK/precious/file" ] && ok "and left alone" || no "and left alone"
mkdir -p "$WORK/precious/docs"
out="$(VERODOTTO_DIR="$WORK/precious" bash "$VD" purge)"
has "a folder that merely has docs/ is refused" "$out" "refused"
printf 'not the marker\n' > "$WORK/precious/ready"
out="$(VERODOTTO_DIR="$WORK/precious" bash "$VD" purge)"
has "a ready file that is not the marker is refused" "$out" "refused"
[ -f "$WORK/precious/file" ] && ok "and left alone" || no "and left alone"
out="$(VERODOTTO_DIR=/ bash "$VD" purge)"
has "the root is refused" "$out" "refused"
out="$(VERODOTTO_DIR=// bash "$VD" purge)"
has "the root under another spelling is refused" "$out" "refused"
mkdir -p "$WORK/home/.cache" "$WORK/home/docs"
cp "$VERODOTTO_DIR/ready" "$WORK/home/ready"
out="$(VERODOTTO_DIR="$WORK/home" HOME="$WORK/home" bash "$VD" purge)"
has "the home folder is refused" "$out" "refused"
out="$(VERODOTTO_DIR="$WORK/home/." HOME="$WORK/home" bash "$VD" purge)"
hasnt "the home folder under another spelling is not removed" "$out" "removed"
mkdir -p "$WORK/real"
ln -s "$WORK/real" "$WORK/verodotto"
out="$(VERODOTTO_DIR="$WORK/verodotto/" bash "$VD" purge)"
has "a symbolic link is refused" "$out" "refused"
[ -d "$WORK/real" ] && [ -L "$WORK/verodotto" ] && ok "and left alone" || no "and left alone"
[ -d "$WORK/home" ] && ok "the home folder is still there" || no "the home folder is still there"
out="$(bash "$VD" purge)"
has "the cache itself is removed" "$out" "removed"
[ ! -e "$VERODOTTO_DIR" ] && ok "gone, converters and all" || no "gone, converters and all"

echo
echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
