#!/usr/bin/env bash
# Install the reference-model tools into one removable folder.
#
# Everything goes into $TOOLS (default ~/riscv-tools). Nothing is added to
# .bashrc or PATH; the Makefile finds the tools there, and env.sh can be
# sourced for interactive use. System packages are installed only if missing,
# and each one installed here is written to $TOOLS/apt-installed.txt so that
# $TOOLS/uninstall.sh removes exactly those and nothing else.
#
#   Spike (riscv-isa-sim)   built from source, pinned commit
#   RISCOF                  Python virtual environment, pinned version
#   riscv-arch-test         shallow clone of a pinned release
set -euo pipefail

TOOLS="${TOOLS:-$HOME/riscv-tools}"
SPIKE_COMMIT=7df94dc089650d157b48cfb2f6bf935166fc6124
RISCOF_VERSION=1.25.3
ARCH_TEST_TAG=3.10.0
APT_PACKAGES=(device-tree-compiler)

mkdir -p "$TOOLS/src"
touch "$TOOLS/apt-installed.txt"

# ---------------------------------------------------------------- uninstaller
cat > "$TOOLS/uninstall.sh" <<EOF
#!/usr/bin/env bash
# Remove everything scripts/install_tools.sh installed.
set -euo pipefail
pkgs=\$(cat "$TOOLS/apt-installed.txt" 2>/dev/null || true)
if [ -n "\$pkgs" ]; then
  echo "Removing system packages installed by install_tools.sh: \$pkgs"
  sudo apt-get remove --purge -y \$pkgs
fi
rm -rf "$TOOLS"
echo "Removed $TOOLS. (The WSL disk file does not shrink by itself; compact it to reclaim the space on C:.)"
EOF
chmod +x "$TOOLS/uninstall.sh"

cat > "$TOOLS/env.sh" <<EOF
# source this file to put the tools on PATH in the current shell only
export PATH="$TOOLS/spike/bin:$TOOLS/riscof-venv/bin:\$PATH"
EOF

# ---------------------------------------------------------------- apt
for p in "${APT_PACKAGES[@]}"; do
  if dpkg -s "$p" > /dev/null 2>&1; then
    echo "apt: $p already installed, leaving it alone"
  else
    echo "apt: installing $p"
    sudo apt-get install -y --no-install-recommends "$p"
    grep -qx "$p" "$TOOLS/apt-installed.txt" || echo "$p" >> "$TOOLS/apt-installed.txt"
  fi
done

# ---------------------------------------------------------------- Spike
if [ ! -x "$TOOLS/spike/bin/spike" ]; then
  src="$TOOLS/src/riscv-isa-sim"
  rm -rf "$src"
  git init -q "$src"
  git -C "$src" remote add origin https://github.com/riscv-software-src/riscv-isa-sim.git
  git -C "$src" fetch -q --depth 1 origin "$SPIKE_COMMIT"
  git -C "$src" checkout -q FETCH_HEAD
  git -C "$src" submodule update -q --init --depth 1    # berkeley-softfloat-3
  mkdir -p "$src/build"
  (cd "$src/build" && ../configure --prefix="$TOOLS/spike" > configure.log 2>&1) \
    || { tail -30 "$src/build/configure.log"; exit 1; }
  grep -i "boost" "$src/build/configure.log" || true
  make -C "$src/build" -j"$(nproc)" > "$src/build/make.log" 2>&1 \
    || { tail -40 "$src/build/make.log"; exit 1; }
  make -C "$src/build" install > /dev/null
  rm -rf "$src"                                   # the build tree is not needed
  # Keep only spike and spike-dasm, stripped: unstripped, every Spike binary
  # and library is about 300 MB, and spike does not need the installed libs.
  ( cd "$TOOLS/spike" && \
    rm -f bin/xspike bin/termios-xspike bin/spike-log-parser bin/elf2hex && \
    rm -rf lib include && strip bin/spike bin/spike-dasm )
fi
echo "spike: $("$TOOLS/spike/bin/spike" --help 2>&1 | head -1)"

# ---------------------------------------------------------------- RISCOF
if [ ! -x "$TOOLS/riscof-venv/bin/riscof" ]; then
  python3 -m venv "$TOOLS/riscof-venv"
  "$TOOLS/riscof-venv/bin/pip" install -q --upgrade pip
  "$TOOLS/riscof-venv/bin/pip" install -q "riscof==$RISCOF_VERSION"
fi
echo "riscof: $("$TOOLS/riscof-venv/bin/riscof" --version 2>&1 | tail -1)"

# ---------------------------------------------------------------- riscv-arch-test
if [ ! -d "$TOOLS/riscv-arch-test/riscv-test-suite" ]; then
  git -c advice.detachedHead=false clone -q --depth 1 --branch "$ARCH_TEST_TAG" \
    https://github.com/riscv-non-isa/riscv-arch-test.git "$TOOLS/riscv-arch-test"
  # Keep only the suites this core can run (RV32 I, M, Zifencei, privilege).
  ( cd "$TOOLS/riscv-arch-test/riscv-test-suite" && rm -rf rv64i_m rv32e_m && \
    cd rv32i_m && for d in *; do
      case "$d" in I|M|Zifencei|privilege) ;; *) rm -rf "$d" ;; esac
    done )
fi
echo "riscv-arch-test: $ARCH_TEST_TAG"

echo
echo "Installed in $TOOLS ($(du -sh "$TOOLS" | cut -f1)). Remove with: bash $TOOLS/uninstall.sh"
