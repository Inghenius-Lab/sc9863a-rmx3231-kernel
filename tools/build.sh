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
  # 4.14.193 Android Makefile has NO LLVM=1 handling: CC defaults to
  # $(CROSS_COMPILE)gcc and clang is detected via `$(CC) -v` (Kbuild.include).
  # Official recipe in this tree (build.config.common / build.config.aarch64):
  #   CC=clang LD=ld.lld CLANG_TRIPLE=aarch64-linux-gnu- CROSS_COMPILE=aarch64-linux-gnu-
  # (LLVM=1/LLVM_IAS=1 is a 5.x-ism from the 5.4 reference build.sh; on 4.14 it
  #  was a no-op, CC stayed aarch64-linux-gnu-gcc which was not installed, and
  #  prepare-compiler-check failed — run 49358538252. Do not reintroduce.)
  make -C "$kernel" O="$out" ARCH=arm64 CC=clang LD=ld.lld \
    CLANG_TRIPLE=aarch64-linux-gnu- \
    CROSS_COMPILE=aarch64-linux-gnu- CROSS_COMPILE_COMPAT=arm-linux-gnueabi- \
    KCFLAGS=-D__ANDROID_COMMON_KERNEL__ "$@"
}

mkdir -p "$out"

{
  echo "### toolchain"
  echo "clang: $(command -v clang || echo MISSING)"
  clang --version 2>&1 | head -3 || true
  echo "ld.lld: $(command -v ld.lld || echo MISSING)"
  ld.lld --version 2>&1 | head -3 || true
  for t in aarch64-linux-gnu-elfedit aarch64-linux-gnu-as aarch64-linux-gnu-ld aarch64-linux-gnu-ar aarch64-linux-gnu-gcc arm-linux-gnueabi-gcc; do
    echo "$t: $(command -v "$t" || echo MISSING)"
  done
} | tee "$out/toolchain.log"

# realme 4.14 dtc backport bug (runs 49369628527 + 49371993233): scripts/dtc/Makefile
# sets HOSTLDLIBS_dtc=-lyaml, but 4.14 scripts/Makefile.host expands
# $(HOSTLOADLIBES_$(@F)) — so -lyaml never reached the dtc link and it died with
# undefined yaml_* references even with libyaml-dev installed. Patch the fetched
# tree (idempotent; CI fetches fresh each run). Requires libyaml-dev on host.
if grep -q '^HOSTLDLIBS_dtc' "$kernel/scripts/dtc/Makefile"; then
  sed -i 's/^HOSTLDLIBS_dtc/HOSTLOADLIBES_dtc/' "$kernel/scripts/dtc/Makefile"
  echo "patched scripts/dtc/Makefile: HOSTLDLIBS_dtc -> HOSTLOADLIBES_dtc"
fi
grep -n 'HOSTLOADLIBES_dtc\|HOSTLDLIBS_dtc' "$kernel/scripts/dtc/Makefile" || true

# Missing Himax HX83112 touch sources in C21Y tree (run 49373437453:
# "No rule to make target 'himax_ic_HX83112.o'"). Vendor the files from the
# realme C31/C35 AndroidR tree (4.14.199, same modular framework; see
# patches/himax-ts/README.provenance.txt). Copy only if missing (idempotent).
himax_dir="$kernel/drivers/input/touchscreen/himax-ts"
for f in himax_ic_HX83112.c himax_ic_HX83112.h; do
  if [ -f "$root/patches/himax-ts/$f" ] && [ ! -f "$himax_dir/$f" ]; then
    cp "$root/patches/himax-ts/$f" "$himax_dir/$f"
    echo "vendored $f from patches/himax-ts/ (missing in C21Y tree)"
  fi
done
if grep -qx 'CONFIG_TOUCHSCREEN_HIMAX_IC_HX83112=y' "$root/device/rmx3231/config/running.config" \
   && [ ! -f "$himax_dir/himax_ic_HX83112.c" ]; then
  echo "::error::himax_ic_HX83112.c missing in kernel tree and vendored copy unavailable" >&2
  exit 1
fi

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

# Config fixups required by inconsistencies in the C21Y tree vs RMX running.config:
# - sprd_panel.c (built-in, CONFIG_DRM_SPRD=y) calls sm5109_set_voltage() unconditionally;
#   provider drivers/regulator/sm5109-regulator.c is gated by CONFIG_REGULATOR_SM5109,
#   which RMX running.config lacks entirely and C21Y sprd_sharkl3_defconfig also omits
#   => vmlinux link "undefined symbol" (run 49376683629). Enable built-in (must be =y,
#   not =m, to satisfy built-in panel code). Inert if no SM5109 device on the bus.
{
  echo "### config fixups (C21Y tree inconsistencies)"
  "$kernel/scripts/config" --file "$out/.config" -e REGULATOR_SM5109
  echo "- CONFIG_REGULATOR_SM5109=y (forced: sprd_panel.c calls sm5109_set_voltage unconditionally; provider sm5109-regulator.c; run 49376683629 link failure)"
} > "$out/fixups.log"
kmake olddefconfig >> "$out/olddefconfig.log" 2>&1
grep -qx 'CONFIG_REGULATOR_SM5109=y' "$out/.config" || {
  echo "::error::CONFIG_REGULATOR_SM5109 did not stick after fixup" >&2
  grep SM5109 "$out/.config" || true
  exit 1
}

{
  cat "$out/toolchain.log"
  echo
  cat "$out/fixups.log"
  echo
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
  grep -nE 'error:|Error [0-9]' "$out/build.log" | head -40 || true
  echo "--- build.log tail ---"
  tail -n 60 "$out/build.log" || true
  exit 1
fi

python3 "$root/tools/modcrc.py" check "$out/Module.symvers" "$root/device/rmx3231/config/module_crcs.tsv" > "$out/abi.txt" || true
{ echo; echo '```'; cat "$out/abi.txt"; echo '```'; } >> "$out/report.md"
cat "$out/report.md"
