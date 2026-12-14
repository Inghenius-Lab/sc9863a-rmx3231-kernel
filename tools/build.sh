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
  # NOTE: no KCFLAGS=-D__ANDROID_COMMON_KERNEL__ (was copied from the 5.4 ref
  # build.sh; proven unused — zero hits in both C21Y and C11-2021 trees).
  make -C "$kernel" O="$out" ARCH=arm64 CC=clang LD=ld.lld \
    CLANG_TRIPLE=aarch64-linux-gnu- \
    CROSS_COMPILE=aarch64-linux-gnu- CROSS_COMPILE_COMPAT=arm-linux-gnueabi- "$@"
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

# Himax HX83112 sources: present natively in the C11-2021 tree
# (drivers/input/touchscreen/Himax/). The vendored copies under patches/
# exist only for the old C21Y tree, whose himax-ts/ dir lacks them
# (run 49373437453). Copy ONLY if a himax-ts/ dir exists and files are
# missing there (idempotent); never fail on trees using the Himax/ layout.
himax_dir="$kernel/drivers/input/touchscreen/himax-ts"
if [ -d "$himax_dir" ]; then
  for f in himax_ic_HX83112.c himax_ic_HX83112.h; do
    if [ -f "$root/patches/himax-ts/$f" ] && [ ! -f "$himax_dir/$f" ]; then
      cp "$root/patches/himax-ts/$f" "$himax_dir/$f"
      echo "vendored $f from patches/himax-ts/ (missing in this tree's himax-ts/)"
    fi
  done
fi
if grep -qx 'CONFIG_TOUCHSCREEN_HIMAX_IC_HX83112=y' "$root/device/rmx3231/config/running.config" \
   && [ ! -f "$himax_dir/himax_ic_HX83112.c" ] \
   && [ ! -f "$kernel/drivers/input/touchscreen/Himax/himax_ic_HX83112.c" ]; then
  echo "::error::himax_ic_HX83112.c missing in kernel tree (himax-ts/ and Himax/) and vendored copy unavailable" >&2
  exit 1
fi

# Exact stock kernel release for vermagic matching: vendor .ko vermagic is
# "4.14.193+-ab585 SMP preempt mod_unload modversions aarch64" (readelf
# .modinfo on backup/vendor-modules/*.ko). Without this, CI builds release
# as "4.14.193+" (setlocalversion scm-short "+" on the shallow CI clone).
# Why not .scmversion (tried run 49398748133, still released "4.14.193+"):
# in the CONFIG_LOCALVERSION_AUTO=n branch, setlocalversion appends only a
# literal "+" when scm_version --short is non-empty; the .scmversion file
# content is only used in full (AUTO=y) mode.
# Working method (AUTO=n): a `localversion*` file in srctree is prepended by
# collect_files, and if scm_version returns empty no "+" is appended.
# scm_version is empty when srctree is not a git repo root (rm -rf .git;
# parent checkout also yields non-empty --show-cdup, skipping the git block).
rm -rf "$kernel/.git"
rm -f "$kernel/.scmversion"
printf '+-ab585\n' > "$kernel/localversion"
echo "wrote srctree/localversion '+-ab585', removed kernel/.git (target release 4.14.193+-ab585)"

# mmzone zone_stat_item variant (ABI-fix iterations 9-10): __put_task_struct
# is the sole remaining CRC mismatch (stock 0xcf70b17d). Its CRC demonstrably
# depends on this enum (inserting IONCACHE moved it 0x37f3ccf7 -> 0x8affcd3d,
# run 49403635323). Upload-tree variants: C21Y/C31 = ION between CMA and
# HIGHATOMIC; C11-2021/C30 = no ION, HIGHATOMIC present; C21 (SC9863A
# AndroidR) = ION under OPLUS_FEATURE_HEALTHINFO and NO HIGHATOMIC enumerator.
# Iteration 10 tests the C21-style variant on the C11 tree: ION present,
# HIGHATOMIC enumerator removed. To keep C11 page_alloc.c compiling (it uses
# NR_FREE_HIGHATOMIC_PAGES in 5 places), alias it to NR_FREE_PAGES after the
# enum; vmstat_text slot label renamed to match. NR_VM_ZONE_STAT_ITEMS is
# unchanged (one enumerator swapped for another). Idempotent.
if ! grep -q 'NR_IONCACHE_PAGES' "$kernel/include/linux/mmzone.h" \
   && grep -q 'NR_FREE_CMA_PAGES' "$kernel/include/linux/mmzone.h"; then
  sed -i 's/^\(\s*NR_FREE_CMA_PAGES,\)$/\1\n\tNR_IONCACHE_PAGES,/' "$kernel/include/linux/mmzone.h"
  echo "patched mmzone.h: inserted NR_IONCACHE_PAGES after NR_FREE_CMA_PAGES"
fi
if grep -q '^\s*NR_FREE_HIGHATOMIC_PAGES,' "$kernel/include/linux/mmzone.h"; then
  sed -i '/^\s*NR_FREE_HIGHATOMIC_PAGES,/d' "$kernel/include/linux/mmzone.h"
  sed -i 's/^\(.*NR_VM_ZONE_STAT_ITEMS };\)$/\1\n#define NR_FREE_HIGHATOMIC_PAGES NR_FREE_PAGES/' "$kernel/include/linux/mmzone.h"
  echo "patched mmzone.h: removed NR_FREE_HIGHATOMIC_PAGES enumerator, added compatibility #define"
fi
if grep -q '"nr_high_atomic"' "$kernel/mm/vmstat.c"; then
  sed -i 's/"nr_high_atomic"/"nr_ioncache_pages"/' "$kernel/mm/vmstat.c"
  echo "patched mm/vmstat.c: vmstat_text slot label nr_high_atomic -> nr_ioncache_pages"
fi
grep -n 'NR_IONCACHE_PAGES\|NR_FREE_HIGHATOMIC_PAGES\|NR_VM_ZONE_STAT_ITEMS' "$kernel/include/linux/mmzone.h" | head -8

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

# Config fixups required by tree inconsistencies vs RMX running.config:
# - SM5109: ONLY on trees whose sprd_panel.c calls sm5109_set_voltage()
#   unconditionally while REGULATOR_SM5109 exists but is unset (that was the
#   C21Y tree, run 49376683629 link failure). The exact C11-2021 tree has no
#   such reference and no such symbol — forcing it there would be dropped by
#   olddefconfig. Hence: apply only when both conditions hold on this tree.
fixup_sm5109=0
if grep -q '^config REGULATOR_SM5109' "$kernel/drivers/regulator/Kconfig" \
   && grep -q 'sm5109_set_voltage' "$kernel/drivers/gpu/drm/sprd/sprd_panel.c"; then
  fixup_sm5109=1
fi
{
  echo "### config fixups (tree inconsistencies)"
  if [ "$fixup_sm5109" = "1" ]; then
    "$kernel/scripts/config" --file "$out/.config" -e REGULATOR_SM5109
    echo "- CONFIG_REGULATOR_SM5109=y (forced: sprd_panel.c calls sm5109_set_voltage unconditionally; provider sm5109-regulator.c; run 49376683629 link failure)"
  else
    echo "- SM5109 fixup not needed on this tree (no REGULATOR_SM5109 symbol and/or panel does not reference sm5109_set_voltage)"
  fi
  echo "- kernel release via srctree/localversion '+-ab585' + no .git (exact stock vermagic release 4.14.193+-ab585; see top of build.sh)"
  echo "- mmzone.h zone_stat_item: NR_IONCACHE_PAGES count=$(grep -c 'NR_IONCACHE_PAGES,' "$kernel/include/linux/mmzone.h") enumerator, HIGHATOMIC enumerator count=$(grep -c '^[[:space:]]*NR_FREE_HIGHATOMIC_PAGES,' "$kernel/include/linux/mmzone.h") (C21-style variant; __put_task_struct CRC hypothesis, ABI-fix iter 10)"
} > "$out/fixups.log"
kmake olddefconfig >> "$out/olddefconfig.log" 2>&1
if [ "$fixup_sm5109" = "1" ]; then
  grep -qx 'CONFIG_REGULATOR_SM5109=y' "$out/.config" || {
    echo "::error::CONFIG_REGULATOR_SM5109 did not stick after fixup" >&2
    grep SM5109 "$out/.config" || true
    exit 1
  }
fi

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

{
  echo
  echo "### kernel release / vermagic (must match stock: 4.14.193+-ab585 SMP preempt mod_unload modversions aarch64)"
  echo "kernel.release: $(cat "$out/include/config/kernel.release" 2>/dev/null || echo MISSING)"
  strings "$out/arch/arm64/boot/Image" | grep -m1 'Linux version' || true
  strings "$out/arch/arm64/boot/Image" | grep -m1 -E '^[0-9]+\.[0-9]+\.[0-9]+.*SMP preempt' || true
} >> "$out/report.md"

python3 "$root/tools/modcrc.py" check "$out/Module.symvers" "$root/device/rmx3231/config/module_crcs.tsv" > "$out/abi.txt" || true
{ echo; echo '```'; cat "$out/abi.txt"; echo '```'; } >> "$out/report.md"
cat "$out/report.md"
