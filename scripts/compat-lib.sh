#!/usr/bin/env bash
#
# Shared steps for the compatibility checks, check-compat-esm.sh, check-compat-stdlib.sh,
# check-compat-node.sh, check-compat-bun.sh and check-compat-typescript.sh. A check sources this
# file, writes a jobs file and calls compat_run_jobs and compat_write_checklist.
#
# A compatibility check measures how much of a complete implementation jsn gives, so most of its
# checks are expected to fail until jsn grows. Unlike a smoke test, a failed check never makes the
# script fail: it ends with code 0 once the checklist is written, and with code 1 only when the
# check itself cannot run, such as when node is missing.
#
# Each line of a jobs file is one program to run, with tab-separated fields:
#
#   <mode>  <category>  <name>  <entry>  <expected>
#
# - mode `marker`: node and the jsn executable each run <entry>, and each passes when its standard
#   output has a line that is exactly PASS. jsn's executable must also end with exit code 0, or
#   with node's exit code, so a program that prints PASS and then crashes fails. node's result is
#   kept beside jsn's, so the checklist can say when node v26 fails a check too.
# - mode `compare`: node runs <entry> as the reference, and jsn passes when its executable writes
#   the same standard output and ends with the same exit code.
# - mode `typeof`: <expected> is a file of `<name> <tab> <result>` lines that node gave. The jsn
#   executable prints the same kind of line for each item, and each item is its own check, which
#   passes when jsn's line matches node's. <name> is unused, and is a dash.
# - mode `transpiled`: <entry> is a TypeScript file and <expected> the JavaScript that tsc made
#   from it. node runs <expected> as the reference, and jsn compiles <entry> and passes when its
#   executable writes the same standard output and ends with the same exit code. A program node
#   cannot load, or does not finish in time, is listed as one node fails too. A program node loads
#   and that then throws stays a check, which jsn passes by throwing too.
#
# Each program runs from the folder that holds it, with node v26 and with the executable jsn
# compiles from it, with a time limit. check-compat-bun.sh sets compat_reference, so Bun runs each
# program in node's place, and every mode above means Bun where it says node.
#

#
# The node major version the checks run against. Node is the reference for every check.
#
compat_node_major_version=26

#
# The command that runs every program as the reference, and its name in a failure's reason.
#
compat_reference=${compat_reference:-node}
compat_reference_name=${compat_reference_name:-node}

#
# The seconds a compile or a run may take. A program that takes longer fails.
#
compat_time_limit=${COMPAT_TIMEOUT:-10}

#
# Checks that node v26 and timeout are on the PATH. Prints FAIL with what is missing and
# returns 1 when one is not.
#
compat_require_tools() {
  if ! command -v node > /dev/null; then
    echo "FAIL: The compatibility checks run every program under node, and node is not on the" \
      "PATH. Install node v$compat_node_major_version (https://nodejs.org)." >&2
    return 1
  fi
  case "$(node --version)" in
    "v$compat_node_major_version".*) ;;
    *)
      echo "FAIL: The compatibility checks need node v$compat_node_major_version, and the node" \
        "on the PATH is $(node --version)." >&2
      return 1
      ;;
  esac
  local tool
  for tool in timeout; do
    if ! command -v "$tool" > /dev/null; then
      echo "FAIL: The compatibility checks need the $tool command." >&2
      return 1
    fi
  done
}

#
# Prints the first line of a file with tabs turned to spaces and cut to 200 characters, for a
# failure's reason.
#
compat_first_line() {
  head -n 1 "$1" 2> /dev/null | tr -d '\0' | tr '\t' ' ' | cut -c 1-200
}

#
# Runs one job and writes one result line for each check in it to <work-directory>/<index>.tsv,
# a file of its own, since lines that several jobs print to one pipe at once can interleave:
#
#   <index> <tab> <item> <tab> <PASS|FAIL> <tab> <node: PASS|FAIL|REF> <tab> <category> <tab>
#   <name> <tab> <reason>
#
# <index> is the job's line number and <item> the check's place in the job, so the results can be
# put back in the order of the jobs file.
#
#   $1  the job's line number, a tab and the job's line
#
compat_run_job() {
  local index mode category name entry expected
  IFS=$'\t' read -r index mode category name entry expected <<< "$1"
  compat_run_one_job "$index" "$mode" "$category" "$name" "$entry" "$expected" \
    > "$compat_work_directory/$index.tsv"
}

#
# Sets compat_folder to the folder of a path, as dirname prints it, without starting a process.
#
compat_folder_of() {
  if [[ "$1" == */* ]]; then
    compat_folder=${1%/*}
    compat_folder=${compat_folder:-/}
  else
    compat_folder=.
  fi
}

#
# Returns whether the file named by the second argument has a line that is exactly the first
# argument, as grep -qx does for plain text, without starting a process.
#
compat_has_line() {
  local line
  while IFS= read -r line || [ -n "$line" ]; do
    if [ "$line" = "$1" ]; then
      return 0
    fi
  done < "$2"
  return 1
}

#
# Runs one job and prints its result lines, as compat_run_job describes. It starts as few
# processes as it can: the folders and names come from the shell's own expansions, each run
# changes into its folder without a subshell, and a marker program's PASS is found by the shell,
# since starting a process takes far longer on Windows and macOS, where the TypeScript checklist's
# 2,377 programs ran past its target time on 29 December 2026 while each started about 22.
#
compat_run_one_job() {
  local index=$1 mode=$2 category=$3 name=$4 entry=$5 expected=$6
  local folder entry_name
  compat_folder_of "$entry"
  folder=$compat_folder
  entry_name=${entry##*/}
  local work="$compat_work_directory/$index"
  mkdir -p "$work"

  local node_code=0 compile_code=0 run_code=0
  local node_entry=$entry
  if [ "$mode" = "transpiled" ]; then
    node_entry=$expected
  fi
  local node_entry_name=${node_entry##*/}
  if [ "$mode" != "typeof" ]; then
    compat_folder_of "$node_entry"
    { cd "$compat_folder" &&
      timeout "$compat_time_limit" "$compat_reference" "$node_entry_name" \
      > "$work/node.out" 2> "$work/node.err" < /dev/null; } || node_code=$?
  fi
  { cd "$folder" && timeout "$compat_time_limit" "$compat_compiler" "$entry_name" \
    "$work/program" > "$work/compile.out" 2>&1; } || compile_code=$?
  if [ "$compile_code" -eq 0 ]; then
    { cd "$folder" && timeout "$compat_time_limit" "$work/program" \
      > "$work/jsn.out" 2> "$work/jsn.err" < /dev/null; } || run_code=$?
  else
    : > "$work/jsn.out"
    : > "$work/jsn.err"
  fi

  local reason=""
  if [ "$compile_code" -ne 0 ]; then
    reason="jsn could not compile it: $(compat_first_line "$work/compile.out")"
  elif [ "$run_code" -eq 124 ]; then
    reason="timed out after $compat_time_limit s"
  fi

  case "$mode" in
    marker)
      local status=FAIL node_status=FAIL
      if compat_has_line PASS "$work/node.out"; then
        node_status=PASS
      fi
      if [ -z "$reason" ] && compat_has_line PASS "$work/jsn.out" && { [ "$run_code" -eq 0 ] ||
        [ "$run_code" -eq "$node_code" ]; }; then
        status=PASS
      elif [ -z "$reason" ]; then
        reason="exit code $run_code: $( (grep -v '^PASS$' "$work/jsn.out"; cat "$work/jsn.err") |
          compat_first_line /dev/stdin)"
      fi
      printf '%s\t1\t%s\t%s\t%s\t%s\t%s\n' "$index" "$status" "$node_status" "$category" "$name" \
        "$reason"
      ;;
    compare | transpiled)
      local status=FAIL node_status=REF
      if [ "$mode" = "transpiled" ]; then
        #
        # A program node cannot load, because it does not parse or link, or that node does not
        # finish in time, is one node fails too. A program that node loads and that then throws
        # is still a check: jsn must throw too, with the same output before it and the same exit
        # code. Node's stack trace tells the two apart, since only an error thrown by the
        # program's own code has a frame in the program's file.
        #
        node_status=PASS
        if [ "$node_code" -eq 124 ]; then
          node_status=FAIL
        elif [ "$node_code" -ne 0 ] &&
          ! grep -q "^ *at .*$node_entry_name:[0-9]" "$work/node.err"; then
          node_status=FAIL
        fi
      fi
      if [ -z "$reason" ]; then
        if [ "$run_code" -ne "$node_code" ]; then
          reason="exit code $run_code, $compat_reference_name's $node_code: $(compat_first_line "$work/jsn.err")"
        elif ! cmp -s "$work/node.out" "$work/jsn.out"; then
          reason="standard output differs from $compat_reference_name's at line $(cmp "$work/node.out" \
            "$work/jsn.out" 2>&1 | sed -n 's/.* line \([0-9]*\).*/\1/p' | head -n 1)"
        else
          status=PASS
        fi
      fi
      printf '%s\t1\t%s\t%s\t%s\t%s\t%s\n' "$index" "$status" "$node_status" "$category" \
        "$name" "$reason"
      ;;
    typeof)
      #
      # Each line node gave is one check. jsn's line for the same item must match it.
      #
      awk -F '\t' -v index_="$index" -v reason="$reason" -v category="$category" \
        -v reference="$compat_reference_name" '
        NR == FNR { got[$1] = $2; seen[$1] = 1; next }
        {
          item++
          if (!($1 in seen)) {
            status = "FAIL"
            why = (reason != "") ? reason : "the program stopped before this check"
          } else if (got[$1] == $2) {
            status = "PASS"; why = ""
          } else {
            status = "FAIL"; why = "gave " got[$1] ", " reference " " $2
          }
          printf "%s\t%d\t%s\tREF\t%s\t%s\t%s\n", index_, item, status, category, $1, why
        }' "$work/jsn.out" "$expected"
      ;;
  esac
  rm -rf "$work"
}

#
# Runs every job in a jobs file, as many at once as the machine has processors, and writes the
# result of every check to the results file in the order of the jobs file.
#
#   $1  the compiler
#   $2  the jobs file
#   $3  the results file
#   $4  a scratch directory for the programs and their output
#
compat_run_jobs() {
  compat_compiler=$1
  local jobs_file=$2
  local results_file=$3
  compat_work_directory=$4
  rm -rf "$compat_work_directory"
  mkdir -p "$compat_work_directory"
  export compat_compiler compat_work_directory compat_time_limit compat_reference
  export compat_reference_name
  export -f compat_run_job compat_run_one_job compat_first_line compat_folder_of compat_has_line

  local parallel_count
  parallel_count=$(getconf _NPROCESSORS_ONLN)
  echo "Running $(wc -l < "$jobs_file") programs, $parallel_count at a time..."
  local started=$SECONDS
  awk '{ printf "%d\t%s%c", NR, $0, 0 }' "$jobs_file" |
    xargs -0 -n 1 -P "$parallel_count" bash -c 'compat_run_job "$1"' _
  # How long the programs took, apart from listing and writing them, so a slow machine shows
  # which part of the checklist is slow.
  echo "Ran them in $((SECONDS - started)) s."
  find "$compat_work_directory" -maxdepth 1 -name '*.tsv' -exec cat {} + |
    sort -t "$(printf '\t')" -k1,1n -k2,2n > "$results_file"
  rm -rf "$compat_work_directory"
}

#
# Runs one stub probe, a program scripts/stub-probe.js starts, compiled with jsn, and writes the
# stubs it finds to <probe>.stubs and the names it could not probe to <probe>.unprobed. A probe that
# does not reach its end is run again without the name it stopped at, up to five times, so one bad
# call does not hide the rest of its module.
#
#   $1  the probe, in the probes folder of the programs directory that holds its category
#
compat_run_probe() {
  local probe=$1 category attempt output stopped
  category=$(cat "${probe%/probes/*}/$(basename "${probe%.js}").category")
  output="${probe%.js}.out"
  for attempt in 1 2 3 4 5; do
    (cd "$(dirname "$probe")" &&
      timeout "$compat_time_limit" "$compat_compiler" "$(basename "$probe")" "${probe%.js}.bin" \
      > /dev/null 2>&1 &&
      timeout "$compat_time_limit" "${probe%.js}.bin" > "$output" 2> /dev/null < /dev/null) || true
    if grep -qx 'DONE' "$output" 2> /dev/null || [ ! -s "$output" ]; then
      break
    fi
    stopped=$(grep '^TRY' "$output" | tail -n 1 | cut -f 2)
    printf '%s\t%s\n' "$category" "$stopped"
    # Written to a new file, since the `sed -i` of macOS and that of GNU take different arguments.
    sed "s|^const skip = new Set(\[|const skip = new Set([\"$stopped\", |" "$probe" > "$probe.part"
    mv "$probe.part" "$probe"
    if [ "$attempt" -eq 5 ]; then
      : > "$output"
    fi
  done > "${probe%.js}.unprobed"
  if ! grep -qx 'DONE' "$output" 2> /dev/null; then
    printf '%s\t%s\n' "$category" "the whole module: its probe did not run" >> \
      "${probe%.js}.unprobed"
  fi
  grep '^STUB' "$output" 2> /dev/null | cut -f 2 | sed "s|^|$category\t|" > "${probe%.js}.stubs" ||
    true
  rm -f "${probe%.js}.bin"
}

#
# Runs the stub probe of each program with jsn, never the reference, and fails every name it finds
# that throws ERR_NOT_IMPLEMENTED, which otherwise passes for having the reference's name and type.
# Call it after compat_run_jobs. It writes the stubs to stubs.tsv and the names no probe reached to
# unprobed.tsv in the result directory, and sets compat_stub_count.
#
#   $1  the programs directory, whose probes folder holds the probes
#   $2  the results file, which it changes
#   $3  the result directory
#
compat_probe_stubs() {
  local programs_directory=$1 results_file=$2 result_directory=$3
  local probes_directory="$programs_directory/probes"
  local stubs_file="$result_directory/stubs.tsv"
  local unprobed_file="$result_directory/unprobed.tsv"
  echo "Probing the API for stubs that throw ERR_NOT_IMPLEMENTED..."
  cp "$programs_directory/package.json" "$probes_directory/package.json"
  export -f compat_run_probe
  export compat_compiler compat_time_limit
  find "$probes_directory" -maxdepth 1 -name '[0-9]*.js' -print0 |
    xargs -0 -n 1 -P "$(getconf _NPROCESSORS_ONLN)" bash -c 'compat_run_probe "$1"' _
  cat "$probes_directory"/*.stubs > "$stubs_file" 2> /dev/null || true
  cat "$probes_directory"/*.unprobed > "$unprobed_file" 2> /dev/null || true
  awk -F '\t' -v OFS='\t' -v reference="$compat_reference_name" '
    FILENAME == ARGV[1] { stub[$1 "\t" $2] = 1; next }
    $3 == "PASS" && ($5 "\t" $6) in stub {
      $3 = "FAIL"
      $7 = "a stub: jsn gives it with " reference "\047s name and type, but it throws" \
        " ERR_NOT_IMPLEMENTED"
    }
    { print }' "$stubs_file" "$results_file" > "$results_file.part"
  mv "$results_file.part" "$results_file"
  compat_stub_count=$(wc -l < "$stubs_file" | tr -d ' ')
  echo "Found $compat_stub_count stubs that throw ERR_NOT_IMPLEMENTED, now counted as failures."
  if [ -s "$unprobed_file" ]; then
    echo "These names stopped their probe, so they were not probed:"
    sed 's/^/  /' "$unprobed_file"
  fi
}

#
# Prints the address of a path in the repository on GitHub when the script runs in GitHub Actions,
# so a link in the run summary opens it, and the path itself otherwise.
#
#   $1  the path from the repository's root, such as compat/esm
#
compat_repository_url() {
  if [ -n "${GITHUB_SERVER_URL:-}" ] && [ -n "${GITHUB_REPOSITORY:-}" ] &&
    [ -n "${GITHUB_SHA:-}" ]; then
    echo "$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/tree/$GITHUB_SHA/$1"
  else
    echo "$1"
  fi
}

#
# Escapes a checklist item's name for Markdown, so names such as `__proto__` or `<T>` show as
# written.
#
compat_escape_markdown() {
  sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/[\\`*_[\]|]/\\&/g'
}

#
# Writes the checklist of a results file as Markdown: a heading, a line with how many checks jsn
# passes, the source of the checks, then one collapsible line, closed, that opens to a collapsible
# line per category, which opens to a ticked or unticked box for each check. It prints the
# checklist, and also appends it to $GITHUB_STEP_SUMMARY when that is set, so the same checklist
# shows in a local run, in the job log and on the run page. It also prints each failed check with
# its reason.
#
#   $1  the title
#   $2  one or more lines that say what the checks cover and where they come from
#   $3  the results file
#
compat_write_checklist() {
  local title=$1
  local description=$2
  local results_file=$3
  local checklist_file="$results_file.md"

  local total passed counted node_failed
  total=$(wc -l < "$results_file")
  passed=$(awk -F '\t' '$3 == "PASS"' "$results_file" | wc -l)
  node_failed=$(awk -F '\t' '$4 == "FAIL"' "$results_file" | wc -l)
  counted=$((total - node_failed))
  local counted_passed
  counted_passed=$(awk -F '\t' '$3 == "PASS" && $4 != "FAIL"' "$results_file" | wc -l)
  local percent=0
  if [ "$counted" -gt 0 ]; then
    percent=$((counted_passed * 100 / counted))
  fi

  {
    echo "### $title"
    echo
    echo "jsn passes **$counted_passed of $counted** checks ($percent%)."
    if [ "$node_failed" -gt 0 ]; then
      echo "Node v$compat_node_major_version fails $node_failed more checks itself, so they are" \
        "listed but not counted. jsn passes $((passed - counted_passed)) of them."
    fi
    echo
    echo "$description"
    echo
    echo "<details>"
    echo "<summary>Checklist: $counted_passed of $counted pass</summary>"
    echo
    awk -F '\t' '!seen[$5]++ { print $5 }' "$results_file" | while IFS= read -r category; do
      local category_passed category_total mark
      category_total=$(awk -F '\t' -v c="$category" '$5 == c && $4 != "FAIL"' "$results_file" |
        wc -l)
      category_passed=$(awk -F '\t' -v c="$category" '$5 == c && $4 != "FAIL" && $3 == "PASS"' \
        "$results_file" | wc -l)
      if [ "$category_total" -eq 0 ]; then
        mark="⚪"
      elif [ "$category_passed" -eq "$category_total" ]; then
        mark="✅"
      elif [ "$category_passed" -gt 0 ]; then
        mark="🟡"
      else
        mark="❌"
      fi
      echo "<details>"
      echo "<summary>$mark $(printf '%s' "$category" | compat_escape_markdown)" \
        "($category_passed of $category_total)</summary>"
      echo
      awk -F '\t' -v c="$category" '$5 == c {
          box = ($3 == "PASS") ? "[x]" : "[ ]"
          note = ($4 == "FAIL") ? " (node v26 fails this too)" : ""
          print box "\t" $6 "\t" note
        }' "$results_file" | while IFS=$'\t' read -r box name note; do
        echo "- $box $(printf '%s' "$name" | compat_escape_markdown)$note"
      done
      echo
      echo "</details>"
      echo
    done
    echo "</details>"
    echo
  } > "$checklist_file"

  echo
  echo "Failed checks:"
  awk -F '\t' '$3 == "FAIL" { print "  " $5 " > " $6 ": " $7 }' "$results_file"
  echo
  cat "$checklist_file"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    cat "$checklist_file" >> "$GITHUB_STEP_SUMMARY"
  fi
  echo "jsn passes $counted_passed of $counted checks ($percent%). Results: $results_file"
}
