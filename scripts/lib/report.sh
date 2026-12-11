# Shared reporting for the bash smoke tests (Linux, macOS).
# Kept compatible with bash 3.2 (macOS default shell).
#
# record <name> <PASS|FAIL> <detail> [seconds]
# write_reports <os> <installer> <out-dir>   -> summary.json + junit.xml; returns #failures

NAMES=(); RESULTS=(); DETAILS=(); DURATIONS=()

record() {
  NAMES+=("$1"); RESULTS+=("$2"); DETAILS+=("$3"); DURATIONS+=("${4:-0}")
  echo "[$2] $1 — $3"
}

now() { date +%s; }

_json_escape() { local s="${1//\\/\\\\}"; printf '%s' "${s//\"/\\\"}"; }
_xml_escape()  { local s="${1//&/&amp;}"; s="${s//</&lt;}"; s="${s//>/&gt;}"; printf '%s' "${s//\"/&quot;}"; }

write_reports() {
  local os="$1" installer="$2" out="$3" failed=0 i last=$(( ${#NAMES[@]} - 1 ))
  for i in "${!RESULTS[@]}"; do [ "${RESULTS[$i]}" = PASS ] || failed=$((failed+1)); done
  {
    echo '{'
    echo "  \"os\": \"$os\", \"installer\": \"$(_json_escape "$(basename "$installer")")\","
    echo "  \"passed\": $([ $failed = 0 ] && echo true || echo false),"
    echo '  "checks": ['
    for i in "${!NAMES[@]}"; do
      printf '    {"name": "%s", "result": "%s", "seconds": %s, "detail": "%s"}%s\n' \
        "${NAMES[$i]}" "${RESULTS[$i]}" "${DURATIONS[$i]}" "$(_json_escape "${DETAILS[$i]}")" \
        "$([ "$i" -lt "$last" ] && echo ,)"
    done
    echo '  ]'
    echo '}'
  } > "$out/summary.json"
  {
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo "<testsuite name=\"studio-smoke-$os\" tests=\"${#NAMES[@]}\" failures=\"$failed\">"
    for i in "${!NAMES[@]}"; do
      echo "  <testcase classname=\"$os\" name=\"${NAMES[$i]}\" time=\"${DURATIONS[$i]}\">"
      [ "${RESULTS[$i]}" = PASS ] || echo "    <failure message=\"$(_xml_escape "${DETAILS[$i]}")\"/>"
      echo '  </testcase>'
    done
    echo '</testsuite>'
  } > "$out/junit.xml"
  return $failed
}
