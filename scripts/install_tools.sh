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
#   SymbiYosys (sby)        the release that matches the installed Yosys
#   yices 2                 static binary release (SMT solver for sby)
#   riscv-formal            shallow clone of a pinned commit
#
# Week-5 testbench tools (remove only these with: uninstall.sh week5):
#
#   Verilator               built from source, pinned release; cocotb 2.x
#                           needs 5.036 or later, and the system Verilator
#                           (5.032) stays the one the rest of the flow uses
#   cocotb, pyuvm,          Python virtual environment verif-venv, pinned
#   cocotb-coverage         versions; riscv-dv's Python packages go there too
#   riscv-dv                shallow clone of a pinned commit (pygen, the
#                           Python instruction generator)
#
# Week-6 physical design (remove only these with: uninstall.sh week6):
#
#   docker.io               apt package (Docker engine in WSL)
#   OpenROAD-flow-scripts   the official openroad/orfs image, pinned tag:
#                           OpenROAD, Yosys, KLayout and the open PDKs
#                           (sky130, asap7, ...). Docker keeps the image in
#                           /var/lib/docker, outside $TOOLS.
set -euo pipefail

TOOLS="${TOOLS:-$HOME/riscv-tools}"
SPIKE_COMMIT=7df94dc089650d157b48cfb2f6bf935166fc6124
RISCOF_VERSION=1.25.3
ARCH_TEST_TAG=3.10.0
YICES_VERSION=2.8.0
RISCV_FORMAL_COMMIT=c992aa61fdfe0846c5ed90324c596202a1c69b76
# yosys is also the synthesis tool; boolector and z3 are extra solvers for sby
APT_PACKAGES=(device-tree-compiler yosys boolector z3)

# week 5; cocotb 2.1's own CI tests Verilator v5.046
VERILATOR_TAG=v5.046
COCOTB_VERSION=2.1.0
PYUVM_VERSION=5.0.0
COCOTB_COVERAGE_VERSION=2.0
RISCV_DV_COMMIT=f557b89ed6881a20515481a2585e9d004cd9642b
# riscv-dv pins these (requirements.txt); pyboolector is the first release
# with wheels for the Python this script runs with
RISCV_DV_PIP=(pyvsc==0.9.1.10086043874 pyucis==0.1.3.7162246580
              pyboolector==3.2.4.38488416565 bitstring tabulate PyYAML)
# to build Verilator
WEEK5_APT=(autoconf flex bison help2man libfl-dev zlib1g-dev)

# week 6
ORFS_IMAGE=openroad/orfs:26Q4-626-g58710a4b3
WEEK6_APT=(docker.io)

mkdir -p "$TOOLS/src"
touch "$TOOLS/apt-installed.txt"

# ---------------------------------------------------------------- uninstaller
{
  echo '#!/usr/bin/env bash'
  echo "TOOLS=\"$TOOLS\""
  cat <<'EOF'
# Remove what scripts/install_tools.sh installed.
#
#   bash uninstall.sh          everything: the whole tools folder and the
#                              system packages the script installed
#   bash uninstall.sh week5    only the week-5 testbench tools (Verilator,
#                              cocotb/pyuvm venv, riscv-dv) and the packages
#                              installed to build Verilator
#   bash uninstall.sh week6    only the physical-design tools: the ORFS Docker
#                              image and Docker itself (if this script
#                              installed it)
set -euo pipefail

purge() {
  if [ -n "$1" ]; then
    echo "Removing system packages installed by install_tools.sh: $1"
    sudo apt-get remove --purge -y $1
  fi
}

# remove a group's packages and forget them in the full list
purge_group() {
  local list="$TOOLS/apt-$1.txt"
  local pkgs
  pkgs=$(cat "$list" 2>/dev/null || true)
  purge "$pkgs"
  if [ -n "$pkgs" ]; then
    grep -vxF -f "$list" "$TOOLS/apt-installed.txt" > "$TOOLS/apt.tmp" || true
    mv "$TOOLS/apt.tmp" "$TOOLS/apt-installed.txt"
  fi
  rm -f "$list"
}

remove_week6() {
  if [ -f "$TOOLS/orfs-image.txt" ] && command -v docker > /dev/null; then
    for img in $(cat "$TOOLS/orfs-image.txt"); do sudo docker rmi -f "$img" || true; done
  fi
  rm -f "$TOOLS/orfs-image.txt"
  if grep -qx docker.io "$TOOLS/apt-week6.txt" 2>/dev/null; then
    purge_group week6
    # Docker was installed by install_tools.sh, so its data is ours too
    sudo rm -rf /var/lib/docker /var/lib/containerd
  fi
}

if [ "${1:-}" = week5 ]; then
  purge_group week5
  rm -rf "$TOOLS/verilator" "$TOOLS/verif-venv" "$TOOLS/riscv-dv"
  echo "Removed the week-5 tools from $TOOLS; the rest is still there."
  exit 0
fi
if [ "${1:-}" = week6 ]; then
  remove_week6
  echo "Removed the week-6 tools (ORFS image, Docker if installed here); the rest is still there."
  exit 0
fi

remove_week6
purge "$(cat "$TOOLS/apt-installed.txt" 2>/dev/null || true)"
rm -rf "$TOOLS"
echo "Removed $TOOLS. (The WSL disk file does not shrink by itself; compact it to reclaim the space on C:.)"
EOF
} > "$TOOLS/uninstall.sh"
chmod +x "$TOOLS/uninstall.sh"

cat > "$TOOLS/env.sh" <<EOF
# source this file to put the tools on PATH in the current shell only
export PATH="$TOOLS/spike/bin:$TOOLS/riscof-venv/bin:$TOOLS/formal/bin:\$PATH"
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

# ---------------------------------------------------------------- SymbiYosys
# sby releases are tagged with the Yosys version they go with.
YOSYS_VER=$(yosys -V | grep -oE '[0-9]+\.[0-9]+' | head -1)
if [ ! -x "$TOOLS/formal/bin/sby" ]; then
  src="$TOOLS/src/sby"
  rm -rf "$src"
  git -c advice.detachedHead=false clone -q --depth 1 --branch "v$YOSYS_VER" \
    https://github.com/YosysHQ/sby.git "$src"
  make -C "$src" install PREFIX="$TOOLS/formal" > /dev/null
  rm -rf "$src"
fi
echo "sby: v$YOSYS_VER for yosys $YOSYS_VER"

# ---------------------------------------------------------------- yices
if [ ! -x "$TOOLS/formal/bin/yices-smt2" ]; then
  tmp=$(mktemp -d)
  curl -sSL -o "$tmp/yices.tgz" \
    "https://github.com/SRI-CSL/yices2/releases/download/yices-$YICES_VERSION/yices-$YICES_VERSION-x86_64-pc-linux-gnu-static-gmp.tar.gz"
  tar -xzf "$tmp/yices.tgz" -C "$tmp"
  mkdir -p "$TOOLS/formal/bin"
  cp "$tmp"/yices-"$YICES_VERSION"/bin/yices-smt2 "$TOOLS/formal/bin/"
  rm -rf "$tmp"
fi
echo "yices: $("$TOOLS/formal/bin/yices-smt2" --version | head -1)"

# ---------------------------------------------------------------- riscv-formal
if [ ! -f "$TOOLS/riscv-formal/checks/genchecks.py" ]; then
  dst="$TOOLS/riscv-formal"
  rm -rf "$dst"
  git init -q "$dst"
  git -C "$dst" remote add origin https://github.com/YosysHQ/riscv-formal.git
  git -C "$dst" fetch -q --depth 1 origin "$RISCV_FORMAL_COMMIT"
  git -C "$dst" checkout -q FETCH_HEAD
  rm -rf "$dst/.git"
fi
echo "riscv-formal: $RISCV_FORMAL_COMMIT"

# ================================================================ week 5
# ---------------------------------------------------------------- apt
# Record every package that apt adds (dependencies included), so that
# uninstall.sh week5 can take exactly those away again.
installed() { dpkg-query -W -f='${Status} ${Package}\n' | awk '$3 == "installed" { print $4 }' | sort; }
missing=()
for p in "${WEEK5_APT[@]}"; do dpkg -s "$p" > /dev/null 2>&1 || missing+=("$p"); done
if [ ${#missing[@]} -gt 0 ]; then
  echo "apt: installing ${missing[*]} (to build Verilator)"
  before=$(installed)
  sudo apt-get install -y --no-install-recommends "${missing[@]}"
  comm -13 <(echo "$before") <(installed) | tee -a "$TOOLS/apt-week5.txt" >> "$TOOLS/apt-installed.txt"
fi

# ---------------------------------------------------------------- Verilator
if [ ! -x "$TOOLS/verilator/bin/verilator" ]; then
  src="$TOOLS/src/verilator"
  rm -rf "$src"
  git -c advice.detachedHead=false clone -q --depth 1 --branch "$VERILATOR_TAG" \
    https://github.com/verilator/verilator.git "$src"
  ( cd "$src" && autoconf && ./configure --prefix="$TOOLS/verilator" > configure.log 2>&1 ) \
    || { tail -30 "$src/configure.log"; exit 1; }
  make -C "$src" -j"$(nproc)" > "$src/make.log" 2>&1 || { tail -40 "$src/make.log"; exit 1; }
  make -C "$src" install > /dev/null
  rm -rf "$src"
  strip "$TOOLS"/verilator/bin/verilator_bin* 2> /dev/null || true
fi
echo "verilator (testbench): $("$TOOLS/verilator/bin/verilator" --version)"

# ---------------------------------------------------------------- Python
if [ ! -x "$TOOLS/verif-venv/bin/cocotb-config" ]; then
  python3 -m venv "$TOOLS/verif-venv"
  "$TOOLS/verif-venv/bin/pip" install -q --upgrade pip
  "$TOOLS/verif-venv/bin/pip" install -q "cocotb==$COCOTB_VERSION" "pyuvm==$PYUVM_VERSION" \
    "cocotb-coverage==$COCOTB_COVERAGE_VERSION" "${RISCV_DV_PIP[@]}"
fi
# pyucis 0.1.3 (riscv-dv's pin) imports Structure, pointer and byref from the
# private _ctypes module, which Python 3.14 no longer exports; the public
# ctypes module has the same names. (Later pyucis releases fix it but pull in
# a large dependency tree.)
sed -i 's/^from _ctypes import/from ctypes import/' \
  "$TOOLS"/verif-venv/lib/python3*/site-packages/ucis/lib/*.py
# pyvsc 0.9.1 reads solver options as pyboolector.BTOR_OPT_*; the pyboolector
# with wheels for this Python keeps them in the BtorOption enum.
sed -i 's/pyboolector\.BTOR_OPT_/pyboolector.BtorOption.BTOR_OPT_/g' \
  "$TOOLS"/verif-venv/lib/python3*/site-packages/vsc/model/randomizer.py
echo "cocotb $("$TOOLS/verif-venv/bin/cocotb-config" --version), pyuvm $PYUVM_VERSION, cocotb-coverage $COCOTB_COVERAGE_VERSION"

# ---------------------------------------------------------------- riscv-dv
if [ ! -f "$TOOLS/riscv-dv/run.py" ]; then
  dst="$TOOLS/riscv-dv"
  rm -rf "$dst"
  git init -q "$dst"
  git -C "$dst" remote add origin https://github.com/chipsalliance/riscv-dv.git
  git -C "$dst" fetch -q --depth 1 origin "$RISCV_DV_COMMIT"
  git -C "$dst" checkout -q FETCH_HEAD
  rm -rf "$dst/.git"
  # Two patches to pygen (each checked to apply exactly once):
  # - it imports pandas only to log its configuration as a table; print the
  #   same table with tabulate instead of installing pandas and numpy (~30 MB)
  # - its load/store streams pick the base register without the constraint
  #   that keeps it off x0 and the reserved registers (commented out upstream,
  #   "TODO Getting pyvsc error"); re-pick it in post_randomize instead
  python3 - "$dst/pygen/pygen_src" <<'PY'
import os, sys
src = sys.argv[1]

def patch(name, pairs):
    p = os.path.join(src, name)
    s = open(p).read()
    for old, new in pairs:
        assert s.count(old) == 1, f"{name} changed upstream"
        s = s.replace(old, new)
    open(p, "w").write(s)

patch("riscv_utils.py", [
    ("import pandas as pd\n", ""),
    ("    df = pd.DataFrame(data, columns=['Name', 'Type', 'Size', 'Value'])\n"
     "    df['Value'] = df['Value'].apply(str)\n"
     "    logging.info('\\n' + tabulate(df, headers='keys', tablefmt='psql'))\n",
     "    rows = [[n, t, z, str(v)] for n, t, z, v in data]\n"
     "    logging.info('\\n' + tabulate(rows, headers=['Name', 'Type', 'Size', 'Value'],\n"
     "                                  tablefmt='psql'))\n")])
patch("riscv_load_store_instr_lib.py", [
    ("    def post_randomize(self):\n        self.randomize_offset()\n",
     "    def post_randomize(self):\n"
     "        # patched by install_tools.sh: the rs1_c constraint is commented out\n"
     "        avoid = ({int(riscv_reg_t.ZERO)} | {int(r) for r in cfg.reserved_regs}\n"
     "                 | {int(r) for r in self.reserved_rd})\n"
     "        if int(self.rs1_reg) in avoid:\n"
     "            self.rs1_reg = riscv_reg_t(random.choice(\n"
     "                [v for v in range(1, 32) if v not in avoid]))\n"
     "        self.randomize_offset()\n")])
PY
fi
echo "riscv-dv: $RISCV_DV_COMMIT"

# ================================================================ week 6
missing=()
for p in "${WEEK6_APT[@]}"; do dpkg -s "$p" > /dev/null 2>&1 || missing+=("$p"); done
if [ ${#missing[@]} -gt 0 ]; then
  echo "apt: installing ${missing[*]} (Docker, for the ORFS image)"
  before=$(installed)
  sudo apt-get install -y --no-install-recommends "${missing[@]}"
  comm -13 <(echo "$before") <(installed) | tee -a "$TOOLS/apt-week6.txt" >> "$TOOLS/apt-installed.txt"
fi
sudo systemctl enable --now docker > /dev/null 2>&1 || sudo service docker start
if ! sudo docker image inspect "$ORFS_IMAGE" > /dev/null 2>&1; then
  sudo docker pull -q "$ORFS_IMAGE"
fi
# The image has no KLayout, which ORFS uses to merge the final GDS and for
# the DRC and LVS decks: a local image adds it (Ubuntu's package, the image
# runs Ubuntu 26.04 too). make pnr uses this one.
RV_IMAGE="rv32im-orfs:${ORFS_IMAGE##*:}"
if ! sudo docker image inspect "$RV_IMAGE" > /dev/null 2>&1; then
  printf 'FROM %s\nRUN apt-get update -q && apt-get install -y -q --no-install-recommends klayout && rm -rf /var/lib/apt/lists/*\n' \
    "$ORFS_IMAGE" | sudo docker build -q -t "$RV_IMAGE" - > /dev/null
fi
printf '%s\n%s\n' "$RV_IMAGE" "$ORFS_IMAGE" > "$TOOLS/orfs-image.txt"
echo "ORFS: $ORFS_IMAGE + KLayout $(sudo docker run --rm "$RV_IMAGE" klayout -v 2>/dev/null | awk '{print $2}') as $RV_IMAGE"

echo
echo "Installed in $TOOLS ($(du -sh "$TOOLS" | cut -f1))."
echo "Remove everything with: bash $TOOLS/uninstall.sh"
echo "Remove only the week-5 tools with: bash $TOOLS/uninstall.sh week5"
echo "Remove only the week-6 tools with: bash $TOOLS/uninstall.sh week6"
