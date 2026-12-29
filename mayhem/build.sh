#!/usr/bin/env bash
#
# mayhem/build.sh — build binder (a clang LibTooling tool) three ways, plus the fuzz harnesses:
#   * fuzz objects (ASan+UBSan+SanCov) -> /mayhem/binder_config (+ -standalone): libFuzzer, Config::read
#   * AFL objects (afl-clang-fast, ASan+UBSan)  -> /mayhem/binder_afl: the real CLI, file input
#   * test objects (normal flags)               -> /mayhem/build/test/binder: used by mayhem/test.sh
# LLVM/Clang come from the image's apt packages (llvm-19-dev, libclang-19-dev), linked dynamically and
# uninstrumented; binder's own sources are what is instrumented. No network is used.
set -euo pipefail

[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"
LLVM_INC="$(llvm-config-19 --includedir)"
LLVM_LIBS="-L$(llvm-config-19 --libdir) -lclang-cpp -lLLVM-19"
VERSION_DEF='-DBINDER_VERSION_STRING="1.4.1"'
# binder needs exceptions + RTTI (its CMake strips -fno-exceptions); the apt libclang-cpp has RTTI.
COMMON="-std=c++17 -fexceptions -frtti -I$SRC/source -I$LLVM_INC -D__STDC_CONSTANT_MACROS -D__STDC_FORMAT_MACROS -D__STDC_LIMIT_MACROS -w $VERSION_DEF"
LIBS_SRC="binder class config context enum function options type util"   # source/<n>.cpp
ALL_SRC="$LIBS_SRC main"

# build_set <dir> <compiler> <flags…>: compile every binder source (incl. main.cpp, fmt) into <dir>/*.o
build_set() {
  local dir="$1" cxx="$2"; shift 2
  mkdir -p "$dir"
  local pids=() f o
  for f in $(for n in $ALL_SRC; do echo "source/$n.cpp"; done) source/fmt/format.cc source/fmt/os.cc; do
    o="${f#source/}"; o="$dir/$(echo "${o%.*}" | tr '/' '_').o"
    while [ "$(jobs -rp | wc -l)" -ge "$MAYHEM_JOBS" ]; do wait -n; done
    "$cxx" "$@" -c "$f" -o "$o" &
  done
  wait
}
build_set_checked() {
  build_set "$@"
  local dir="$1" f
  for f in $(for n in $ALL_SRC; do echo "$n"; done) fmt_format fmt_os; do
    [ -s "$dir/$f.o" ] || { echo "missing object $dir/$f.o" >&2; exit 1; }
  done
}

# 1) test build: normal flags, no sanitizers (project's own functional oracle; mayhem/test.sh runs it)
build_set_checked "$SRC/build/test" "$CXX" $COMMON -O1 $COVERAGE_FLAGS
$CXX $COMMON -O1 $COVERAGE_FLAGS "$SRC"/build/test/*.o $LLVM_LIBS -o "$SRC/build/test/binder"

# 2) libFuzzer objects: sanitized + coverage, DWARF 3
build_set_checked "$SRC/build/fuzz" "$CXX" $COMMON $SANITIZER_FLAGS $DEBUG_FLAGS -fsanitize=fuzzer-no-link
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -c mayhem/lsan_off.cc -o "$SRC/build/lsan_off.o"
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$SRC/build/standalone_main.o"
$CXX $COMMON $SANITIZER_FLAGS $DEBUG_FLAGS -fsanitize=fuzzer-no-link -c mayhem/fuzz_config.cpp -o "$SRC/build/fuzz_config.o"
LIBOBJS=$(ls "$SRC"/build/fuzz/*.o | grep -v '/main\.o$')
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$SRC/build/fuzz_config.o" $LIBOBJS "$SRC/build/lsan_off.o" $LLVM_LIBS -o "$SRC/binder_config"
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS "$SRC/build/fuzz_config.o" "$SRC/build/standalone_main.o" $LIBOBJS "$SRC/build/lsan_off.o" $LLVM_LIBS -o "$SRC/binder_config-standalone"

# 3) AFL build of the real CLI (main.cpp unchanged), sanitized, DWARF 3
build_set_checked "$SRC/build/afl" afl-clang-fast++ $COMMON $SANITIZER_FLAGS $DEBUG_FLAGS
afl-clang-fast++ $SANITIZER_FLAGS $DEBUG_FLAGS "$SRC"/build/afl/*.o "$SRC/build/lsan_off.o" $LLVM_LIBS -o "$SRC/binder_afl"
