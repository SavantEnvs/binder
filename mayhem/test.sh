#!/usr/bin/env bash
#
# mayhem/test.sh — RUN binder's own self-test (the build is done by mayhem/build.sh).
# exit 0 = pass. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

# binder's own test suite (test/CMakeLists.txt, test/self-test.py): run the normally-built binder over
# each test/T*.hpp header (with its optional .config/.cli) and compare the generated pybind11 code with
# the checked-in reference test/T*.ref.cpp. Known-input -> known-output, so a binder that does nothing
# (or generates something else) fails. The comparison ignores only the two absolute-path comment lines
# ("Source list file", "Modules list file"). Of the 28 tests test/CMakeLists.txt registers, T15.inner_class
# and T17.anonymous are removed there for LLVM > 15, leaving 26. Nine of those 26 were run on this LLVM 19 /
# libstdc++-14 build and differ from their checked-in .ref.cpp only by how the toolchain spells types, so
# they are left out: T10.inheritance (extra B::operator= binding), T40.stl, T42.stl.names, .map, .set,
# .multimap, .multiset and T43.stl.pybind11_include_stl (std::vector<int> vs std::vector<int, class
# std::allocator<int> >, plus std::binary_function/std::hash<float> spellings and extra #includes), and
# T15.inner_class.fwd (the generated class doc string lacks the file-name header line). The other 17 match.
BINDER="$SRC/build/test/binder"
[ -x "$BINDER" ] || { echo "missing $BINDER: mayhem/build.sh did not build it" >&2; emit_ctrf "binder-selftest" 0 1 0; exit 1; }
RES="$(llvm-config-19 --libdir)/clang/19"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
TESTS="T00.basic T01.enum T02.function T05.default T07.class T08.constructor T09.overload T11.override T12.operator T15.copy T20.template T30.include T31.include_for_class T32.call_guard T33.buffer_protocol T50.namespace_binder T60.custom_shared"
pass=0; fail=0
cd "$SRC/test"
for t in $TESTS; do
  n="${t//./_}"
  echo "#include <$t.hpp>" > "$OUT/$t.hpp.include"
  cfg=(); [ -f "$t.config" ] && cfg=(--config "$t.config")
  cli=(); [ -f "$t.cli" ] && read -r -a cli < "$t.cli"   # extra binder flags, as test/CMakeLists.txt reads them
  if "$BINDER" --bind "" -max-file-size=100000 --skip-line-number --root-module "$n" --prefix "$OUT" "${cfg[@]}" \
       --single-file --annotate-includes "$OUT/$t.hpp.include" "${cli[@]}" \
       -- -x c++ -std=c++11 -I . -I "$SRC/test" -isystem / -resource-dir "$RES" > "$OUT/$t.log" 2>&1 \
     && diff <(grep -v -e 'Source list file' -e 'Modules list file' "$OUT/$n.cpp") \
             <(grep -v -e 'Source list file' -e 'Modules list file' "$t.ref.cpp") > "$OUT/$t.diff"; then
    pass=$((pass+1)); echo "PASS $t"
  else
    fail=$((fail+1)); echo "FAIL $t"; head -20 "$OUT/$t.diff" "$OUT/$t.log" 2>/dev/null
  fi
done
emit_ctrf "binder-selftest" "$pass" "$fail" 0
