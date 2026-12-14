#!/usr/bin/env bash
# RMX3231 kernel build: stock running.config (+ optional docker fragment),
# checks vendor module CRC compatibility against the dumped stock CRC list.
#   tools/build.sh <rmx-stock|rmx-docker>
set -euo pipefail

variant=${1:?usage: tools/build.sh rmx-stock|rmx-docker}
root=$(cd "$(dirname "$0")/.." && pwd)
kernel=${KERNEL_DIR:-$root/kernel}
out=$root/out/$variant
export PATH="${CLANG_DIR:-$root/clang}/bin:$PATH"

kmake() {
  make -C "$kernel" O="$out" ARCH=arm64 LLVM=1 LLVM_IAS=1 \
    CROSS_COMPILE=aarch64-linux-gnu- CROSS_COMPILE_COMPAT=arm-linux-gnueabi- \
    KCFLAGS=-D__ANDROID_COMMON_KERNEL__ "$@"
}

mkdir -p "$out"
cp "$root/device/rmx3231/config/running.config" "$out/.config"

fragargs=()
case "$variant" in
  rmx-stock) ;;
  rmx-docker) fragargs=("$root/configs/rmx3231-docker.fragment") ;;
  *) echo "unknown variant: $variant" >&2; exit 2 ;;
esac

if ! "$kernel/scripts/kconfig/merge_config.sh" -m -O "$out" "$out/.config" "${fragargs[@]}" > "$out/merge.log" 2>&1; then
  echo "merge_config failed; falling back to sprd_sharkl3_defconfig"
  kmake sprd_sharkl3_defconfig > "$out/merge.log" 2>&1
  if [ ${#fragargs[@]} -gt 0 ]; then
    "$kernel/scripts/kconfig/merge_config.sh" -m -O "$out" "$out/.config" "${fragargs[@]}" >> "$out/merge.log" 2>&1
  fi
fi
kmake olddefconfig > "$out/olddefconfig.log" 2>&1

{
  echo "### $variant"
  echo "Options that did not stick:"
  if [ ${#fragargs[@]} -gt 0 ]; then
    cat "${fragargs[@]}" | { grep -E '^(CONFIG_|# CONFIG_.* is not set$)' || true; } | while IFS= read -r opt; do
      grep -qx "$opt" "$out/.config" || echo "- \`$opt\`"
    done
  else
    echo "- (baseline stock variant, no fragment)"
  fi
} > "$out/report.md"

if ! kmake -j"${JOBS:-$(nproc)}" Image modules > "$out/build.log" 2>&1; then
  grep -nE 'error:|Error [0-9]' "$out/build.log" | head -20 || true
  exit 1
fi

python3 "$root/tools/modcrc.py" check "$out/Module.symvers" "$root/device/rmx3231/config/module_crcs.tsv" > "$out/abi.txt" || true
{ echo; echo '```'; cat "$out/abi.txt"; echo '```'; } >> "$out/report.md"
cat "$out/report.md"
