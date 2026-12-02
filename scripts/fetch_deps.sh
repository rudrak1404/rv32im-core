#!/usr/bin/env bash
# Fetch the third-party test suites at pinned commits (not stored in git).
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p third_party

RISCV_TESTS_COMMIT=fbf2e99730936310d54ed356467d2178d05d3328
RISCV_TEST_ENV_COMMIT=6de71edb142be36319e380ce782c3d1830c65d68

if [ ! -d third_party/riscv-tests/.git ]; then
  git clone --quiet https://github.com/riscv-software-src/riscv-tests.git third_party/riscv-tests
fi
git -C third_party/riscv-tests checkout --quiet "$RISCV_TESTS_COMMIT"
git -C third_party/riscv-tests submodule update --init --quiet env
git -C third_party/riscv-tests/env checkout --quiet "$RISCV_TEST_ENV_COMMIT"
echo "riscv-tests at $RISCV_TESTS_COMMIT (env $RISCV_TEST_ENV_COMMIT)"

# The reference core for the equivalence miters (verif/equiv): ultraembedded's
# RV32IM riscv_core, at the commit riscv-equivalence-checking verified.
ULTRA_COMMIT=7ae6f803e30f78c6ea3121e73c3adf50ff912730
if [ ! -d third_party/ultraembedded_riscv/.git ]; then
  git init --quiet third_party/ultraembedded_riscv
  git -C third_party/ultraembedded_riscv remote add origin https://github.com/ultraembedded/riscv.git
fi
git -C third_party/ultraembedded_riscv fetch --quiet --depth 1 origin "$ULTRA_COMMIT"
git -C third_party/ultraembedded_riscv checkout --quiet FETCH_HEAD
echo "ultraembedded riscv at $ULTRA_COMMIT"
