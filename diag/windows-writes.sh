#!/usr/bin/env bash
#
# Diagnoses the Windows smoke failures where a program writing both streams to one file now and
# then exits with code 1 or loses a line. Runs three examples many times, in parallel for load,
# in several ways, and prints how often each way differed from node and the exit codes seen.
#
set -uo pipefail
work=tmp/diag
mkdir -p "$work"
examples="examples/async/promise-combinators/combinators.js examples/language/arrow-functions/callbacks.js examples/builtins/object-extras/symbol-extras.js"
for example in $examples; do
  name=$(basename "$example" .js)
  zig-out/bin/jsn "$example" "$work/$name.exe" || exit 1
  (cd "$(dirname "$example")" && node "$(basename "$example")" < /dev/null > "$OLDPWD/$work/$name.both.node" 2>&1)
  (cd "$(dirname "$example")" && node "$(basename "$example")" < /dev/null > "$OLDPWD/$work/$name.out.node" 2> /dev/null)
done
printf '@echo off\r\ncd /d "%%~3"\r\n"%%~1" < NUL > "%%~2" 2>&1\r\necho %%ERRORLEVEL%%\r\n' > "$work/run.cmd"
root=$(pwd)

# $1 mode  $2 example  $3 worker
worker() {
  local mode=$1 example=$2 id=$3 name dir file code i
  name=$(basename "$example" .js)
  dir=$(dirname "$example")
  for i in $(seq 1 25); do
    file="$root/$work/out.$mode.$name.$id.$i"
    code=0
    case $mode in
      bash-both-timeout) (cd "$dir" && timeout 60 "$root/$work/$name.exe" < /dev/null > "$file" 2>&1) || code=$? ;;
      bash-both) (cd "$dir" && "$root/$work/$name.exe" < /dev/null > "$file" 2>&1) || code=$? ;;
      bash-stdout) (cd "$dir" && "$root/$work/$name.exe" < /dev/null > "$file" 2> /dev/null) || code=$? ;;
      cmd-both) code=$(MSYS_NO_PATHCONV=1 cmd /c "$(cygpath -w "$root/$work/run.cmd")" "$(cygpath -w "$root/$work/$name.exe")" "$(cygpath -w "$file")" "$(cygpath -w "$root/$dir")" | tr -d '\r') ;;
    esac
    local expected="$root/$work/$name.both.node"
    [ "$mode" = bash-stdout ] && expected="$root/$work/$name.out.node"
    if cmp -s "$expected" "$file"; then same=same; else same=DIFF; fi
    echo "$mode $name $code $same $file"
  done
}

: > "$work/results"
for mode in bash-both-timeout bash-both bash-stdout cmd-both; do
  for example in $examples; do
    for id in 1 2 3 4; do
      worker "$mode" "$example" "$id" >> "$work/results" &
    done
  done
done
wait
echo "=== runs per mode, example, exit code and output"
awk '{ print $1, $2, "exit=" $3, $4 }' "$work/results" | sort | uniq -c
echo "=== differing outputs"
awk '$4 == "DIFF" || $3 != "0"' "$work/results" | head -8 | while read -r mode name code same file; do
  expected="$work/$name.both.node"
  [ "$mode" = bash-stdout ] && expected="$work/$name.out.node"
  echo "--- $mode $name exit $code"
  diff "$expected" "$file" | head -15
  od -c "$file" | tail -3
done
