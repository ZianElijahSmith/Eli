#!/usr/bin/env bash
# Installs Eli in Termux on Android.
#
#   curl -fsSL https://raw.githubusercontent.com/ZianElijahSmith/Eli/main/install/termux.sh -o eli-termux.sh
#   bash eli-termux.sh
#
# or, from a copy of the Eli source:  bash install/termux.sh
#
# It is safe to run again: it updates Eli and changes nothing that already works.
#
#   1. installs Elixir (with Erlang) and git with pkg
#   2. checks that Erlang starts. Some Termux builds (the Google Play one, for
#      example) cannot run scripts whose first line is #!/system/bin/sh, and
#      Erlang's launcher scripts have that line. If Erlang fails this way, the
#      script points them at Termux's own sh and adds a pkg hook that does it
#      again whenever Erlang is upgraded.
#   3. gets Eli: uses the copy this script is in, or git clone into ~/src/eli
#      (an existing clone is updated with git pull)
#   4. puts eli on the PATH and builds it
#
# Settings: ELI_DIR (where to clone, default ~/src/eli), ELI_BRANCH (default main).

set -u
branch=${ELI_BRANCH:-main}
repo=https://github.com/ZianElijahSmith/Eli.git

step() { printf '\n== %s\n' "$*"; }
fail() { printf '\neli install: FAILED: %s\n' "$*" >&2; exit 1; }

if [ "$(uname -o 2>/dev/null)" != Android ] || [ -z "${PREFIX:-}" ] || ! command -v pkg >/dev/null; then
  fail "this script is for Termux on Android; elsewhere see the README"
fi

step "1/4 Installing Elixir, Erlang and git"
pkg install -y elixir git || fail "pkg install elixir git"
for tool in tty stty find; do command -v "$tool" >/dev/null || fail "$tool is missing (pkg install coreutils findutils)"; done

step "2/4 Checking that Erlang starts"
erl_starts() { erl -noshell -eval 'halt().' >/dev/null 2>&1; }
if erl_starts; then
  echo "Erlang starts: nothing to fix"
else
  echo "Erlang does not start; pointing its launcher scripts at Termux's sh"
  fixer=$HOME/.termux/fix-erlang-shebang.sh
  mkdir -p "$HOME/.termux"
  cat > "$fixer" <<FIX
#!$PREFIX/bin/sh
# Written by Eli's install/termux.sh. Erlang's launcher scripts start with
# #!/system/bin/sh, which some Termux builds cannot run; use Termux's sh instead.
# Run again after every pkg/apt install by $PREFIX/etc/apt/apt.conf.d/99-fix-erlang-shebang
P=$PREFIX
n=0
for f in "\$P"/lib/erlang/bin/* "\$P"/lib/erlang/erts-*/bin/*; do
  [ -f "\$f" ] && [ ! -h "\$f" ] || continue
  if [ "\$(head -c 16 "\$f" 2>/dev/null)" = "#!/system/bin/sh" ]; then
    sed -i "1s|^#!/system/bin/sh|#!\$P/bin/sh|" "\$f" && n=\$((n+1))
  fi
done
[ "\$n" -gt 0 ] && echo "fix-erlang-shebang: fixed \$n Erlang launcher script(s)"
exit 0
FIX
  chmod +x "$fixer"
  sh "$fixer"
  mkdir -p "$PREFIX/etc/apt/apt.conf.d"
  echo "DPkg::Post-Invoke {\"sh $fixer || true\";};" > "$PREFIX/etc/apt/apt.conf.d/99-fix-erlang-shebang"
  erl_starts || fail "Erlang still does not start (try: erl -noshell -eval 'halt().')"
  echo "Erlang starts now (the fix is applied again after every pkg upgrade)"
fi
elixir --version | tail -n 1 || fail "elixir does not start"

step "3/4 Getting Eli"
here=
[ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ] && here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if [ -n "$here" ] && [ -f "$here/../bin/eli" ] && [ -f "$here/../mix.exs" ]; then
  src=$(cd "$here/.." && pwd)
  echo "using the Eli source this script is in: $src"
else
  src=${ELI_DIR:-$HOME/src/eli}
  if [ -d "$src/.git" ]; then
    echo "updating $src ($branch)"
    git -C "$src" fetch --quiet origin "$branch" && git -C "$src" checkout --quiet "$branch" &&
      git -C "$src" merge --ff-only --quiet FETCH_HEAD || fail "git update of $src (local changes?)"
  else
    if [ -e "$src" ]; then
      old=$src.old.$(date +%Y%m%d%H%M%S)
      mv "$src" "$old" && echo "kept the existing $src as $old"
    fi
    mkdir -p "$(dirname "$src")"
    git clone --quiet --branch "$branch" "$repo" "$src" || fail "git clone $repo"
    echo "cloned into $src"
  fi
fi

step "4/4 Putting eli on the PATH and building it"
chmod +x "$src/bin/eli"
ln -sf "$src/bin/eli" "$PREFIX/bin/eli" || fail "linking $PREFIX/bin/eli"
# Android does not let apps make hard links, which Mix uses to lock a build.
(cd "$src" && MIX_OS_CONCURRENCY_LOCK=0 MIX_ENV=prod mix compile) || fail "building Eli"

printf '\n== Done. Type: eli    (leave with exit, or Ctrl-D on an empty line)\n'
printf 'To update later, run this script again.\n'
printf 'Using mix yourself on Android? Add to ~/.bashrc:  export MIX_OS_CONCURRENCY_LOCK=0\n'
