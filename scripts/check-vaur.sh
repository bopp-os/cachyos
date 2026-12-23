#!/bin/bash
# Warn-only VAUR check: looks up the image's [chaotic-aur] packages on VAUR (https://vaur.butterfly.so), an AUR mirror
# that rates each PKGBUILD for safety and leaves out the ones it finds unsafe. Chaotic builds from the AUR itself, not
# from VAUR, and VAUR rates a PKGBUILD version that may not be the one Chaotic built, so this is an extra signal for a
# human to look at, never a gate: it always exits 0 once its argument is valid, and network errors only warn.
#
# Usage: check-vaur.sh <chaotic-aur-packages.txt> [label]
#   The list is "name version" lines, as generate-package-list.sh writes to /usr/share/boppos/chaotic-aur-packages.txt.
#   label names the image in the messages (default: image).
# Environment: VAUR_URL (default https://vaur.butterfly.so), VAUR_NOTICE_SCORE (default 5: reviewed packages scoring
#   this or more get a notice), VAUR_MAX_PAGES (default 150: package pages fetched for names the RPC doesn't return).
#   Writes a report to $GITHUB_STEP_SUMMARY when it is set, else to stdout.
#
# Only package names, versions and numbers from VAUR's answers are printed, each checked against a strict pattern, so
# nothing VAUR returns (descriptions, findings text) can reach the workflow-command or summary output.
set -uo pipefail

if [ $# -lt 1 ] || [ ! -r "$1" ]; then
  echo "usage: $0 <chaotic-aur-packages.txt> [label]" >&2
  exit 64
fi
LIST=$1
LIST_NAME=$(basename "$LIST")
LABEL=${2:-image}
VAUR_URL=${VAUR_URL:-https://vaur.butterfly.so}
NOTICE_SCORE=${VAUR_NOTICE_SCORE:-5}
MAX_PAGES=${VAUR_MAX_PAGES:-150}
BATCH=100
NAME_RE='^[a-z0-9@._+-]+$'
VER_RE='^[A-Za-z0-9.:+_~-]+$'
CURL=(curl -sS --max-time 30 --retry 2 --retry-delay 2 -A 'bopp-os-ci-vaur-check')

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
SUMMARY=${GITHUB_STEP_SUMMARY:-/dev/stdout}

declare -A LOCAL_VER
NAMES=()
while read -r name ver _; do
  [ -n "${name:-}" ] || continue
  if [[ ! $name =~ $NAME_RE ]] || [[ ! ${ver:-} =~ $VER_RE ]]; then
    echo "::warning title=VAUR check::Skipping a malformed line in $LIST_NAME"
    continue
  fi
  LOCAL_VER[$name]=$ver
  NAMES+=("$name")
done < "$LIST"

if [ "${#NAMES[@]}" -eq 0 ]; then
  echo "VAUR check ($LABEL): no Chaotic-AUR packages listed, nothing to check."
  exit 0
fi
echo "::group::VAUR check for $LABEL (${#NAMES[@]} Chaotic-AUR packages)"

# 1. RPC (AUR RPC v5 compatible) in batches. It returns the packages VAUR serves, with their score and findings; the
#    ones it rates unsafe, hasn't reviewed or doesn't know are left out.
INCOMPLETE=0
: > "$WORK/rpc.tsv"
for ((i = 0; i < ${#NAMES[@]}; i += BATCH)); do
  args=()
  for n in "${NAMES[@]:i:BATCH}"; do args+=(--data-urlencode "arg[]=$n"); done
  if ! "${CURL[@]}" -f -G "$VAUR_URL/rpc/v5/info" "${args[@]}" -o "$WORK/rpc.json" ||
     ! jq -e '.type == "multiinfo"' "$WORK/rpc.json" >/dev/null 2>&1; then
    INCOMPLETE=1
    echo "::warning title=VAUR check::The VAUR RPC did not answer for $LABEL; the check is incomplete"
    break
  fi
  jq -r '.results[] | [.Name, .Version, (.Score // "" | tostring), ((.Findings // []) | length | tostring)] | @tsv' \
    "$WORK/rpc.json" >> "$WORK/rpc.tsv"
done

declare -A VAUR_VER VAUR_SCORE VAUR_FINDINGS VAUR_STATUS
while IFS=$'\t' read -r name ver score findings; do
  [[ $name =~ $NAME_RE ]] && [ -n "${LOCAL_VER[$name]:-}" ] || continue
  [[ $ver =~ $VER_RE ]] || ver='?'
  [[ $score =~ ^[0-9]+$ ]] || score='?'
  [[ $findings =~ ^[0-9]+$ ]] || findings=0
  VAUR_VER[$name]=$ver VAUR_SCORE[$name]=$score VAUR_FINDINGS[$name]=$findings VAUR_STATUS[$name]=safe
done < "$WORK/rpc.tsv"

# 2. Names the RPC left out: the package page says whether VAUR rated it (e.g. unsafe) or doesn't list it (404: not an
#    AUR package, or not reviewed yet).
PAGES=0
if [ "$INCOMPLETE" -eq 0 ]; then
  for name in "${NAMES[@]}"; do
    [ -z "${VAUR_STATUS[$name]:-}" ] || continue
    if [ "$PAGES" -ge "$MAX_PAGES" ]; then
      INCOMPLETE=1
      echo "::warning title=VAUR check::Stopped after $MAX_PAGES package pages for $LABEL; the check is incomplete"
      break
    fi
    PAGES=$((PAGES + 1))
    code=$("${CURL[@]}" -o "$WORK/page.html" -w '%{http_code}' "$VAUR_URL/packages/$name") || code=000
    case $code in
      404) VAUR_STATUS[$name]=unlisted ;;
      200)
        # The page embeds the package record as escaped JSON: \"Status\":\"unsafe\" ... \"Score\":9
        status=$(grep -oE 'Status\\":\\"[a-z]+' "$WORK/page.html" | head -n1 | sed 's/.*"//')
        score=$(grep -oE 'Score\\":[0-9]+' "$WORK/page.html" | head -n1 | sed 's/.*://')
        ver=$(grep -oE 'Version\\":\\"[A-Za-z0-9.:+_~-]+' "$WORK/page.html" | head -n1 | sed 's/.*"//')
        VAUR_STATUS[$name]=${status:-unknown}
        VAUR_SCORE[$name]=${score:-?}
        VAUR_VER[$name]=${ver:-?}
        ;;
      *)
        VAUR_STATUS[$name]=error
        INCOMPLETE=1
        ;;
    esac
    sleep 0.2
  done
fi

# 3. Report.
FLAGGED=() UNLISTED=() ERRORS=() SAFE=0
for name in "${NAMES[@]}"; do
  status=${VAUR_STATUS[$name]:-error}
  score=${VAUR_SCORE[$name]:-?}
  link="$VAUR_URL/packages/$name"
  case $status in
    safe)
      SAFE=$((SAFE + 1))
      findings=${VAUR_FINDINGS[$name]:-0}
      if { [[ $score =~ ^[0-9]+$ ]] && [ "$score" -ge "$NOTICE_SCORE" ]; } || [ "$findings" -gt 0 ]; then
        echo "::notice title=VAUR: review suggested::$name ${LOCAL_VER[$name]} in $LABEL is served by VAUR with score $score and $findings finding(s): $link"
        FLAGGED+=("$name|safe, $findings finding(s)|$score")
      fi
      ;;
    unlisted) UNLISTED+=("$name") ;;
    error) ERRORS+=("$name") ;;
    *)
      echo "::warning title=VAUR: $status package::$name ${LOCAL_VER[$name]} in $LABEL (from chaotic-aur) is rated $status by VAUR (score $score): $link"
      FLAGGED+=("$name|**$status**|$score")
      ;;
  esac
done
echo "::endgroup::"

{
  echo "### VAUR check: $LABEL"
  echo
  echo "Chaotic-AUR packages: ${#NAMES[@]}. Served by VAUR: $SAFE. Flagged: ${#FLAGGED[@]}. Not listed on VAUR: ${#UNLISTED[@]}.$([ "$INCOMPLETE" -eq 1 ] && echo " **Incomplete**: VAUR did not answer for every package.")"
  echo
  echo "Warn-only. VAUR rates the AUR PKGBUILD, which Chaotic builds from but may be at another version."
  if [ "${#FLAGGED[@]}" -gt 0 ]; then
    echo
    echo "| Package | Image version | VAUR version | VAUR status | Score |"
    echo "|---|---|---|---|---|"
    for f in "${FLAGGED[@]}"; do
      IFS='|' read -r name st score <<< "$f"
      echo "| [$name]($VAUR_URL/packages/$name) | ${LOCAL_VER[$name]} | ${VAUR_VER[$name]:-?} | $st | $score |"
    done
  fi
  if [ "${#UNLISTED[@]}" -gt 0 ]; then
    echo
    echo "<details><summary>Not listed on VAUR (${#UNLISTED[@]}): not an AUR package, or not reviewed yet</summary>"
    echo
    printf '%s\n' "${UNLISTED[@]}" | sed 's/^/- /'
    echo
    echo "</details>"
  fi
  echo
} >> "$SUMMARY"
exit 0
