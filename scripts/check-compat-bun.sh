#!/usr/bin/env bash
#
# Checks how much of Bun's standard library jsn gives, and writes the result as a collapsible
# checklist. The checks come from two places:
#
# - Bun's own type definitions, the bun-types package of the release scripts/install-bun.sh pins:
#   every function, constant, class and member they declare for the Bun global, the bun:* modules,
#   import.meta and the global object, as scripts/bun-api.mjs lists them. One program per part of
#   the API reads every name and prints its typeof, or for a member of an instance whether the
#   instance or its class's prototype has it. Bun runs each program first, and a name Bun itself
#   does not give a running program is left out. So is what the definitions mark @deprecated, and
#   what jsn bans, which removed.tsv counts. node v26 then runs the programs of the names that are
#   not Bun's alone, and every name node has is left out too, since the Node.js and JavaScript
#   checklists are where node's names count.
# - The behaviour checks in compat/bun, one program per check, whose output Bun gives as the
#   reference. jsn passes one when its executable prints the same output and exit code.
#
# A failed check never fails the script: it ends with code 0 once the checklist is written, and
# with code 1 only when the check cannot run. compat-lib.sh holds the steps it shares with
# check-compat-esm.sh, check-compat-stdlib.sh, check-compat-node.sh and check-compat-typescript.sh.
#

set -euo pipefail

# Records the target's what-changed baseline as the last step of a full run that passed.
source "$(dirname "$0")/baseline-lib.sh"

if [ "$#" -ne 2 ]; then
  echo "Usage: scripts/check-compat-bun.sh <compiler> <result-directory>" >&2
  echo "Checks <compiler> against the API that Bun's type definitions declare and the behaviour" >&2
  echo "checks in compat/bun, and writes the checklist and the results to <result-directory>." >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
compat_reference="$repository_root/tmp/bun/bun"
compat_reference_name=Bun
source "$repository_root/scripts/compat-lib.sh"
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
mkdir -p "$2"
result_directory=$(cd "$2" && pwd)

compat_require_tools || exit 1
if [ ! -x "$compiler" ]; then
  echo "FAIL: The compiler $compiler does not exist. Build it with zig build." >&2
  exit 1
fi
bash "$repository_root/scripts/install-bun.sh" "$repository_root/tmp/bun"
bun_version=$("$compat_reference" --version)
typescript_directory="$repository_root/tmp/node-tools/node_modules/typescript"
if [ ! -d "$typescript_directory" ]; then
  bash "$repository_root/scripts/install-typescript.sh" "$repository_root/tmp/node-tools" > /dev/null
fi

programs_directory="$result_directory/programs"
jobs_file="$result_directory/jobs.tsv"
results_file="$result_directory/results.tsv"
rm -rf "$programs_directory"
mkdir -p "$programs_directory"
printf '{\n  "type": "module"\n}\n' > "$programs_directory/package.json"

echo "Listing the API that Bun $bun_version's type definitions declare..."
node "$repository_root/scripts/bun-api.mjs" "$typescript_directory" \
  "$repository_root/tmp/bun/bun-types" "$programs_directory"

#
# Runs one listed program under the command given and keeps its output beside it.
#
#   $1  the program
#   $2  the command, tmp/bun/bun or node
#   $3  the ending of the output file
#
read_api() {
  (cd "$(dirname "$1")" && timeout "$compat_time_limit" "$2" "$(basename "$1")" \
    > "${1%.js}.$3" 2> /dev/null < /dev/null) || true
}

#
# Prints the lines of an output file whose name the program could reach: its type is not undefined,
# reading it does not throw, and its class or instance has it.
#
reached() {
  awk -F '\t' 'NF == 2 && $2 != "undefined" && $2 != "throws" && $2 != "false"' "$1"
}

#
# Runs each program under Bun, which gives the expected result of each name, and keeps the names
# Bun gives. A program with a .shared file holds names that node may have too, so node runs it as
# well, and the names node gives are left out and listed in shared.txt. Adds one `typeof` job for
# each program that has a name left.
#
echo "Reading the API with Bun and node..."
: > "$jobs_file"
absent_file="$result_directory/absent.txt"
shared_file="$result_directory/shared.txt"
: > "$absent_file"
: > "$shared_file"
for program in "$programs_directory"/*.js; do
  base=${program%.js}
  read_api "$program" "$compat_reference" bun
  if [ "$(wc -l < "$base.bun")" -ne "$(cat "$base.count")" ]; then
    echo "FAIL: Bun stopped before the end of $program, so its names cannot be checked." >&2
    exit 1
  fi
  reached "$base.bun" > "$base.expected"
  awk -F '\t' 'NR == FNR { given[$1] = 1; next } !($1 in given) { print $1 }' \
    "$base.expected" "$base.bun" >> "$absent_file"
  if [ -f "$base.shared" ]; then
    read_api "$program" node node
    reached "$base.node" > "$base.also"
    awk -F '\t' -v shared="$shared_file" 'FILENAME == ARGV[1] { also[$1] = 1; next }
      $1 in also { print $1 >> shared; next } { print }' "$base.also" "$base.expected" \
      > "$base.part"
    mv "$base.part" "$base.expected"
  fi
  if [ -s "$base.expected" ]; then
    printf 'typeof\t%s\t-\t%s\t%s\n' "$(cat "$base.category")" "$program" "$base.expected" \
      >> "$jobs_file"
  fi
done
absent_count=$(wc -l < "$absent_file" | tr -d ' ')
shared_count=$(wc -l < "$shared_file" | tr -d ' ')
deprecated_count=$(wc -l < "$programs_directory/deprecated.txt" | tr -d ' ')
echo "Left out $absent_count names Bun does not give a running program and $shared_count that node" \
  "has too."

#
# Runs each banned feature's program under Bun the same way, and writes to removed.tsv each
# feature with the number of its names Bun gives, the checks taken out of the checklist.
#
removed_file="$result_directory/removed.tsv"
: > "$removed_file"
for program in "$programs_directory"/removed/*.js; do
  read_api "$program" "$compat_reference" bun
  printf '%s\t%s\n' "$(cat "${program%.js}.feature")" \
    "$(reached "${program%.js}.bun" | wc -l | tr -d ' ')" >> "$removed_file"
done
removed_count=$(awk -F '\t' '{ total += $2 } END { print total + 0 }' "$removed_file")

#
# Adds one `compare` job for each behaviour check in compat/bun, in the category of the folder it
# is in, named by its first line, a `// ` comment.
#
for entry in "$repository_root"/compat/bun/*/*.js; do
  folder=$(basename "$(dirname "$entry")")
  case "$folder" in
    bun) category="Bun" ;;
    bun-*) category="bun:${folder#bun-}" ;;
    globals) category="Globals" ;;
    import-meta) category="import.meta" ;;
    imports) category="Imports of other kinds of file" ;;
    *)
      echo "FAIL: compat/bun/$folder has no category in this script." >&2
      exit 1
      ;;
  esac
  name=$(head -n 1 "$entry" | sed 's|^// *||')
  printf 'compare\t%s\t%s\t%s\n' "$category" "$name" "$entry" >> "$jobs_file"
done

#
# Takes the checks of the features the maintainer postponed out of the jobs and writes each to
# postponed.tsv, its category and its name, so the checklist lists them without counting them.
# docs/future-features.md lists the same features. A category here is postponed whole; a name is a
# postponed feature's own name in another category, and `#` stands before a behaviour check's file.
#
postponed_categories='bun:test bun:sqlite bun:jsc HTMLRewriter Bun.$ Bun.RedisClient Bun.SQL
  Bun.SavepointSQL Bun.TransactionSQL Bun.S3Client Bun.S3File Bun.Server Bun.ServerWebSocket
  Bun.BunRequest Bun.Cookie Bun.CookieMap Bun.Socket Bun.TCPSocketListener Bun.UnixSocketListener
  Bun.udp Bun.Image Bun.WebView Bun.hash Bun.password Bun.CryptoHasher Bun.MD4 Bun.MD5 Bun.SHA1
  Bun.SHA224 Bun.SHA256 Bun.SHA384 Bun.SHA512 Bun.SHA512_256'
postponed_names='HTMLRewriter Bun.$ Bun.RedisClient Bun.redis Bun.SQL Bun.sql Bun.S3Client Bun.s3
  Bun.serve Bun.Cookie Bun.CookieMap Bun.listen Bun.connect Bun.udpSocket Bun.Image Bun.WebView
  Bun.hash Bun.password Bun.sha Bun.CryptoHasher Bun.MD4 Bun.MD5 Bun.SHA1 Bun.SHA224 Bun.SHA256
  Bun.SHA384 Bun.SHA512 Bun.SHA512_256 #bun/cookies.js #bun/crypto-hasher.js #bun/hash.js
  #bun/image.js #bun/password.js #bun/redis-client.js #bun/s3-client.js #bun/serve-cookies.js
  #bun/serve-routes.js #bun/serve-websocket.js #bun/shell.js #bun/sql-sqlite.js
  #bun/tcp-sockets.js #bun/udp-sockets.js #globals/html-rewriter.js #imports/html.js
  #imports/sqlite.js'
postponed_file="$result_directory/postponed.tsv"
: > "$postponed_file"

#
# Returns whether a word is in a list of words.
#
#   $1  the word
#   $2  the list
#
is_listed() {
  printf '%s\n' $2 | grep -qxF -- "$1"
}

while IFS=$'\t' read -r kind category name program expected; do
  if [ "$kind" = compare ]; then
    file="#$(basename "$(dirname "$program")")/$(basename "$program")"
    if is_listed "$category" "$postponed_categories" || is_listed "$file" "$postponed_names"; then
      printf '%s\t%s\n' "$category" "$name" >> "$postponed_file"
      continue
    fi
  elif is_listed "$category" "$postponed_categories"; then
    awk -F '\t' -v c="$category" '{ print c "\t" $1 }' "$expected" >> "$postponed_file"
    continue
  else
    awk -F '\t' -v c="$category" -v names="$postponed_names" -v out="$postponed_file" '
      BEGIN { split(names, list, /[ \n]+/); for (i in list) { postponed[list[i]] = 1 } }
      $1 in postponed { print c "\t" $1 >> out; next } { print }' "$expected" > "$expected.part"
    mv "$expected.part" "$expected"
    if [ ! -s "$expected" ]; then
      continue
    fi
  fi
  printf '%s\t%s\t%s\t%s%s\n' "$kind" "$category" "$name" "$program" "${expected:+$'\t'$expected}"
done < "$jobs_file" > "$jobs_file.part"
mv "$jobs_file.part" "$jobs_file"
postponed_count=$(wc -l < "$postponed_file" | tr -d ' ')
echo "Left out $postponed_count checks of features the maintainer postponed."

compat_run_jobs "$compiler" "$jobs_file" "$results_file" "$result_directory/work"
compat_probe_stubs "$programs_directory" "$results_file" "$result_directory"

types_url="https://www.npmjs.com/package/bun-types/v/$bun_version"
scope_url=$(compat_repository_url docs/scope.md)
description="The checks are every function, constant, class and member that"
description+=" [Bun $bun_version's own type definitions]($types_url) declare for the \`Bun\` global,"
description+=" the \`bun:*\` modules, \`import.meta\` and the global object, each checked to exist with"
description+=" the same type as in Bun, and the behaviour checks in"
description+=" [compat/bun]($(compat_repository_url compat/bun)), whose output and exit code must match"
description+=" Bun's. $shared_count names that node v$compat_node_major_version has too are left out,"
description+=" since the Node.js and JavaScript checklists are where node's names count, and so are"
description+=" $deprecated_count names the definitions mark deprecated and $absent_count that Bun"
description+=" itself does not give a running program. The checks of $removed_count names that jsn"
description+=" bans, such as \`bun:ffi\`, are taken out too, as [scope.md]($scope_url) explains. A name"
description+=" passes only when it works: $compat_stub_count names that jsn gives with Bun's name and"
description+=" type but that throw \`ERR_NOT_IMPLEMENTED\` when called fail, as a probe that calls each"
description+=" function with no arguments in jsn finds."
description+=" The checks of the [features the maintainer postponed]"
description+="($(compat_repository_url docs/future-features.md)#postponed-features) are listed at the end"
description+=" and not counted, $postponed_count in all."
compat_write_checklist "Bun standard library compatibility" "$description" "$results_file"
{
  echo
  echo "<details>"
  echo "<summary>Postponed, not counted: $postponed_count checks</summary>"
  echo
  awk -F '\t' '{ if (!($1 in names)) { order[++count] = $1 }
      names[$1] = names[$1] (names[$1] == "" ? "" : ", ") "`" $2 "`"; number[$1]++ }
    END { for (i = 1; i <= count; i++) {
      print "- **" order[i] " (" number[order[i]] "):** " names[order[i]] } }' "$postponed_file"
  echo
  echo "</details>"
} >> "$results_file.md"
record_baseline compat-bun "$compiler"
