Vendored Himax HX83112 touch IC driver files (himax_ic_HX83112.c/.h).

Why: the pinned base tree (realme C21Y AndroidR @ 3e85eafa) ships
drivers/input/touchscreen/himax-ts/Makefile referencing himax_ic_HX83112.o
(CONFIG_TOUCHSCREEN_HIMAX_IC_HX83112, selected by RMX3231 running.config)
but the .c/.h sources are absent from that tree (only HX83102 present),
so any RMX-stock-config build dies: "No rule to make target
'himax_ic_HX83112.o'" (CI run 49373437453).

Provenance: realme-kernel-opensource/realme_C31_C35_narzo50A-Prime-AndroidR-kernel-source
@ 79c7c8b238a20393a78ee5f1110991bd4280e143 (master HEAD at fetch time),
drivers/input/touchscreen/Himax/himax_ic_HX83112.{c,h} — a 4.14.199 Unisoc
tree using the identical Himax modular (kp_*/himax_modular.h) framework as
C21Y's himax-ts. Compatibility was checked symbol-by-symbol against C21Y
himax-{common,ic_core,platform,modular,modular_table}.h (all kp_ symbols,
pic_op/pfw_op fields, g_core_fp callbacks used by the file exist in C21Y),
and its probe/module_init registration matches C21Y's HX83102 exactly.

sha256:
  himax_ic_HX83112.c 4ca907c10e06e43f08eff0bec07f6ae8fd4b78bff033ae2dc5295868662494dd
  himax_ic_HX83112.h b02dfa07d9082dec6dc7cb5d78884be678efe6651b683c0471d07a23dc36d7dd

Files are copied verbatim by tools/build.sh into the fetched kernel tree
only if missing there. License headers in the files (GPL-2.0, Himax 2019).
