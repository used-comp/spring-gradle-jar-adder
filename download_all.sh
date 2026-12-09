#!/usr/bin/env bash
# deps-full.csv 에 적힌 의존성의 POM/JAR/.module 을 Maven Central 에서 내려받습니다.
#
# 사용법:
#   ./download_all.sh <module> [OUT_DIR]     예) ./download_all.sh boot3   -> ./stash/boot3
#   ./download_all.sh <CSV_PATH> [OUT_DIR]   예) ./download_all.sh my.csv  -> ./stash
#
# CSV 에 적힌 항목을 전부 받습니다. Spring Boot 기본 구성(플러그인, BOM)을 포함할지는
# 목록을 추출할 때 정합니다: ./gradlew :<module>:exportDepsWithPackaging -PwithSpringBoot
#
# 종료 코드 (download_all.ps1 과 같습니다)
#   0 성공 | 1 입력 오류 | 2 필수 파일 없음(NOT_FOUND) | 3 HTTP_ERROR | 4 NETWORK_ERROR
#   5 TLS_ERROR | 6 LOCAL_IO_ERROR (저장 폴더 잠금 충돌 포함) | 7 INVALID_ARTIFACT
#
# 한 저장 폴더에는 한 번에 하나의 다운로드만 실행됩니다. (저장 폴더의 .jar-adder.lock)
#
# bash 3 (macOS 기본) 호환을 유지합니다.
set -euo pipefail

# 파일을 찾는 저장소. 앞에서부터 순서대로 시도합니다. (gradle/export-deps.gradle.kts 의 pomRepos 와 같아야 합니다)
# HTTP 404 일 때만 다음 저장소로 넘어갑니다.
BASES="https://repo1.maven.org/maven2 https://plugins.gradle.org/m2"
HEADER="group,artifact,version,packaging,usage"
HEADER_OLD="group,artifact,version,packaging"   # usage 열이 없는 예전 형식도 허용
ROOT="$(cd "$(dirname "$0")" && pwd)"
LOCK_NAME=".jar-adder.lock"          # 저장 폴더 잠금 파일 (download_all.ps1 과 같음)
PART_PREFIX=".jar-adder-"            # 임시 파일: .jar-adder-<실행ID>.part
PART_RE='^\.jar-adder-[A-Za-z0-9]+\.part$'

MAX_ATTEMPTS=3       # 429, 5xx, 네트워크 오류일 때 최대 시도 횟수 (재시도 2번)
TIMEOUT_SEC=30       # 연결/응답 대기 시간
RETRY_DELAY_SEC=2    # 재시도 대기 기본값 (n 번째 재시도는 n 배)
MAX_RETRY_AFTER_SEC=30

die() {
  echo "$*" >&2
  exit 1
}

# 실행 ID: 이 실행의 임시 파일 이름과 잠금 파일에 씁니다.
RUN_ID="$(od -An -N6 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')" || RUN_ID=""
if ! [[ "$RUN_ID" =~ ^[0-9a-f]{12}$ ]]; then RUN_ID="$(printf '%05d%05d%d' "$RANDOM" "$RANDOM" "$$")"; fi

exit_code_of() {
  case "$1" in
    NOT_FOUND) echo 2 ;; HTTP_ERROR) echo 3 ;; NETWORK_ERROR) echo 4 ;;
    TLS_ERROR) echo 5 ;; LOCAL_IO_ERROR) echo 6 ;; INVALID_ARTIFACT) echo 7 ;; *) echo 1 ;;
  esac
}

# ---- 인자 해석 ---------------------------------------------------------------

ARG="${1:-}"
OUT_ARG="${2:-}"
[[ -n "$ARG" ]] || die "사용법: $0 <모듈|CSV_경로> [저장_폴더]   (모듈: boot2 | boot3 | boot4)"

if [[ -f "$ROOT/$ARG/build.gradle.kts" ]]; then
  # 모듈명: <module>/build/deps-full.csv 를 읽고 stash/<module> 에 저장
  CSV="$ROOT/$ARG/build/deps-full.csv"
  OUT_DIR="${OUT_ARG:-./stash/$ARG}"
  [[ -f "$CSV" ]] || die "CSV 파일이 없습니다: $CSV
먼저 실행하세요: ./gradlew :$ARG:exportDepsWithPackaging"
else
  CSV="$ARG"
  OUT_DIR="${OUT_ARG:-./stash}"
  [[ -f "$CSV" ]] || die "CSV 파일이 없습니다: $CSV"
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/jar-adder.XXXXXX")"
OUT_DIR_ABS=""
LOCK=""
LOCK_HELD=0
# 일반 파일일 때만 지웁니다. (같은 이름의 폴더 등이 있어도 실패로 끝내지 않습니다)
remove_file() {
  local f
  for f in "$@"; do
    if [[ -f "$f" ]]; then rm -f "$f" 2>/dev/null || true; fi
  done
  return 0
}

cleanup() {
  # 정상 종료, 오류 종료, Ctrl+C(INT), TERM, HUP 모두 이 실행의 임시 파일과 잠금을 정리합니다.
  # (SIGKILL, 전원 차단처럼 정리할 기회가 없으면 남습니다. README 의 "비정상 종료 후 복구" 참고)
  if [[ -n "$OUT_DIR_ABS" ]]; then
    remove_file "$OUT_DIR_ABS/$PART_PREFIX$RUN_ID.part"
  fi
  if [[ "$LOCK_HELD" -eq 1 ]]; then
    # 이 실행이 만든 잠금일 때만 지웁니다.
    if grep -qxF "run_id=$RUN_ID" "$LOCK" 2>/dev/null; then remove_file "$LOCK"; fi
    LOCK_HELD=0
  fi
  rm -rf "$TMP_DIR" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# ---- CSV 검증 (다운로드 전에 전부 확인) -----------------------------------------

# UTF-8 BOM 과 CR 을 제거하므로 BOM, LF, CRLF 모두 허용합니다.
BOM="$(printf '\357\273\277')"
found="$(head -n1 "$CSV" | tr -d '\r')"
found="${found#"$BOM"}"
found="$(printf '%s' "$found" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
if [[ "$found" == "$HEADER" ]]; then
  MAX_COLS=5
elif [[ "$found" == "$HEADER_OLD" ]]; then
  MAX_COLS=4
else
  die "CSV 첫 줄(헤더)이 올바르지 않습니다.
  필요: $HEADER
  실제: $found"
fi

PARSED="$TMP_DIR/parsed.tsv"
tail -n +2 "$CSV" | tr -d '\r' | LC_ALL=C awk -F',' -v maxcols="$MAX_COLS" '
  function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
  function badtoken(s) { return s !~ /^[A-Za-z0-9_][A-Za-z0-9_.+-]*$/ || index(s, "..") > 0 }
  {
    lineno = NR + 1
    if ($0 ~ /^[ \t]*$/) next
    rows++
    if (NF < 3 || NF > maxcols) { print "ERR\t" lineno "행: 열 개수가 올바르지 않습니다 (" NF "열)"; next }
    g = trim($1); a = trim($2); v = trim($3); p = (NF >= 4) ? trim($4) : ""
    if (badtoken(g)) { print "ERR\t" lineno "행: group 값이 올바르지 않습니다: \"" g "\""; next }
    if (badtoken(a)) { print "ERR\t" lineno "행: artifact 값이 올바르지 않습니다: \"" a "\""; next }
    if (badtoken(v)) { print "ERR\t" lineno "행: version 값이 올바르지 않습니다: \"" v "\""; next }
    if (p != "" && p !~ /^[A-Za-z0-9_.-]+$/) { print "ERR\t" lineno "행: packaging 값이 올바르지 않습니다: \"" p "\""; next }
    key = g ":" a ":" v
    if (key in seen) {
      if (tolower(seen[key]) != tolower(p)) print "ERR\t" lineno "행: 같은 좌표의 packaging 이 다릅니다: " key " (" seen[key] " / " p ")"
      else print "DUP"
      next
    }
    seen[key] = p
    print "OK\t" g "\t" a "\t" v "\t" p
  }
  END { print "ROWS\t" rows + 0 }
' > "$PARSED"

input_rows="$(awk -F'\t' '$1 == "ROWS" { print $2 }' "$PARSED")"
duplicates="$(awk '$1 == "DUP"' "$PARSED" | wc -l | tr -d ' ')"
error_count="$(awk -F'\t' '$1 == "ERR"' "$PARSED" | wc -l | tr -d ' ')"
total="$(awk -F'\t' '$1 == "OK"' "$PARSED" | wc -l | tr -d ' ')"

if [[ "$error_count" -gt 0 ]]; then
  {
    echo "CSV 에 잘못된 행이 있어 다운로드를 시작하지 않았습니다. [INPUT_ERROR] (${error_count}건)"
    awk -F'\t' '$1 == "ERR" && n < 20 { print "  " $2; n++ }' "$PARSED"
    if [[ "$error_count" -gt 20 ]]; then echo "  ... 외 $((error_count - 20))건"; fi
  } >&2
  exit 1
fi

# ---- 저장 폴더와 잠금 ------------------------------------------------------------

mkdir -p "$OUT_DIR" 2>/dev/null && OUT_DIR="$(cd "$OUT_DIR" && pwd)" || {
  echo "저장 폴더를 만들 수 없습니다 [LOCAL_IO_ERROR]: $OUT_DIR" >&2
  exit 6
}

# 잠금 파일을 "없을 때만 만들기"(O_EXCL)로 원자적으로 만듭니다. 이미 있으면 다른 실행이 쓰는 중입니다.
# 잠금은 자동으로 빼앗지 않습니다. (PID 만으로 이전 실행이 끝났는지 판단할 수 없기 때문입니다)
LOCK="$OUT_DIR/$LOCK_NAME"
lock_body="tool=spring-gradle-jar-adder
run_id=$RUN_ID
impl=sh
pid=$$
host=${HOSTNAME:-unknown}
started=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
if ( set -o noclobber; printf '%s\n' "$lock_body" > "$LOCK" ) 2> "$TMP_DIR/lock.err"; then
  LOCK_HELD=1
  OUT_DIR_ABS="$OUT_DIR"
elif [[ -e "$LOCK" || -L "$LOCK" ]]; then
  {
    echo "이 저장 폴더는 다른 다운로드가 사용 중입니다 [LOCAL_IO_ERROR]: $OUT_DIR"
    echo "  잠금 파일: $LOCK"
    if [[ -f "$LOCK" ]]; then sed 's/^/    /' "$LOCK" 2>/dev/null | tr -d '\r'; fi
    echo "  같은 저장 폴더에는 다운로드를 하나만 실행할 수 있습니다. 실행 중인 다운로드가 끝난 뒤 다시 실행하거나 다른 저장 폴더를 지정하세요."
    echo "  실행 중인 다운로드가 없는데도 이 메시지가 나오면(강제 종료, 전원 차단 등) 이전 실행이 남긴 잠금입니다."
    echo "  잠금 정보의 host 에서 download_all 이 실행 중이 아님을 확인한 뒤 잠금 파일을 지우고 다시 실행하세요. (README 의 \"비정상 종료 후 복구\")"
  } >&2
  exit 6
else
  echo "잠금 파일을 만들 수 없습니다 [LOCAL_IO_ERROR]: $LOCK ($(head -n1 "$TMP_DIR/lock.err"))" >&2
  exit 6
fi

# 잠금을 얻었으므로 이 폴더를 쓰는 다른 실행은 없습니다. 이전 실행이 남긴 임시 파일을 정리합니다.
for f in "$OUT_DIR"/"$PART_PREFIX"*.part; do
  name="${f##*/}"
  if [[ -f "$f" && ! -L "$f" && "$name" =~ $PART_RE ]]; then
    if rm -f "$f"; then echo "이전 실행이 남긴 임시 파일을 지웠습니다: $name"; fi
  fi
done
# 예전 버전(잠금 없음)의 임시 파일은 그 버전이 실행 중일 수 있으므로 지우지 않고 알립니다.
if [[ -e "$OUT_DIR/.download.part" ]]; then
  echo "!! 예전 버전이 남긴 임시 파일이 있습니다: $OUT_DIR/.download.part (예전 버전 다운로드가 실행 중이 아니면 지우세요. Nexus 에 올리지 마세요)"
fi

# ---- 다운로드 ----------------------------------------------------------------

# 결과는 전역 변수로 돌려줍니다: STATUS, DETAIL, RETRY, RETRY_AFTER
fetch_once() { # url part
  local url="$1" part="$2" code rc=0 ra
  STATUS=""; DETAIL=""; RETRY=0; RETRY_AFTER=0
  code="$(curl -sS -L --max-redirs 10 --connect-timeout "$TIMEOUT_SEC" \
    --speed-limit 1 --speed-time "$TIMEOUT_SEC" -A 'spring-gradle-jar-adder' \
    -D "$TMP_DIR/headers" -o "$part" -w '%{http_code}' "$url" 2>"$TMP_DIR/curl.err" < /dev/null)" || rc=$?
  case "$rc" in
    0)
      case "$code" in
        200) STATUS=SUCCESS ;;
        404) STATUS=NOT_FOUND; DETAIL="HTTP 404" ;;
        429 | 5??)
          STATUS=HTTP_ERROR; DETAIL="HTTP $code"; RETRY=1
          ra="$(tr -d '\r' < "$TMP_DIR/headers" | awk 'tolower($1) == "retry-after:" { v = $2 } END { print v }')"
          if [[ "$ra" =~ ^[0-9]+$ ]]; then
            RETRY_AFTER="$ra"
            if [[ "$RETRY_AFTER" -gt "$MAX_RETRY_AFTER_SEC" ]]; then RETRY_AFTER="$MAX_RETRY_AFTER_SEC"; fi
          fi
          ;;
        *) STATUS=HTTP_ERROR; DETAIL="HTTP $code" ;;
      esac
      ;;
    23) STATUS=LOCAL_IO_ERROR; DETAIL="$(head -n1 "$TMP_DIR/curl.err")" ;;
    35 | 51 | 53 | 54 | 58 | 59 | 60 | 64 | 66 | 77 | 80 | 82 | 83 | 90 | 91 | 98)
      STATUS=TLS_ERROR; DETAIL="curl $rc: $(head -n1 "$TMP_DIR/curl.err")" ;;
    47) STATUS=HTTP_ERROR; DETAIL="curl $rc: $(head -n1 "$TMP_DIR/curl.err")" ;;
    *) STATUS=NETWORK_ERROR; DETAIL="curl $rc: $(head -n1 "$TMP_DIR/curl.err")"; RETRY=1 ;;
  esac
}

# 429, 5xx, 네트워크 오류는 제한된 횟수만 다시 시도합니다.
fetch() { # url part
  local attempt=1 delay
  while :; do
    fetch_once "$1" "$2"
    if [[ "$RETRY" -eq 0 || "$attempt" -ge "$MAX_ATTEMPTS" ]]; then return 0; fi
    if [[ "$RETRY_AFTER" -gt 0 ]]; then delay="$RETRY_AFTER"; else delay=$((RETRY_DELAY_SEC * attempt)); fi
    echo "재시도 $attempt/$((MAX_ATTEMPTS - 1)) (${delay}초 후) [$STATUS $DETAIL]: $1"
    sleep "$delay"
    attempt=$((attempt + 1))
  done
}

# 내려받은 파일이 기대한 형식인지 기본 확인만 합니다.
valid_artifact() { # path kind
  [[ -s "$1" ]] || return 1
  case "$2" in
    pom) grep -q '<project' "$1" ;;
    module) grep -q '"formatVersion"' "$1" ;;
    jar) [[ "$(head -c 2 "$1")" == "PK" ]] ;;   # zip 시그니처
    *) return 1 ;;
  esac
}

# 상대경로 -> OUT_DIR 아래 같은 경로에 저장. 임시 파일에 받아 확인한 뒤 최종 이름으로 옮깁니다.
# 실패하면 기존 파일은 그대로 두고 임시 파일만 지웁니다. 결과는 STATUS, DETAIL.
# 임시 파일은 저장 폴더 바로 아래에 이 실행의 이름(.jar-adder-<실행ID>.part)으로 둡니다.
# 최종 경로 옆에 두면 경로가 길어져 Windows 의 260자 경로 제한에 먼저 걸리기 때문입니다. (download_all.ps1 과 같은 방식)
get_artifact() { # rel kind
  local rel="$1" kind="$2" dest part base
  dest="$OUT_DIR/$rel"
  part="$OUT_DIR/$PART_PREFIX$RUN_ID.part"
  if ! mkdir -p "$(dirname "$dest")" 2>"$TMP_DIR/mkdir.err"; then
    STATUS=LOCAL_IO_ERROR; DETAIL="$(head -n1 "$TMP_DIR/mkdir.err")"; return 0
  fi
  if [[ -d "$dest" ]]; then STATUS=LOCAL_IO_ERROR; DETAIL="같은 이름의 폴더가 있습니다: $dest"; return 0; fi
  STATUS=NOT_FOUND; DETAIL="HTTP 404"
  for base in $BASES; do
    fetch "$base/$rel" "$part"
    if [[ "$STATUS" == NOT_FOUND ]]; then remove_file "$part"; continue; fi
    if [[ "$STATUS" != SUCCESS ]]; then break; fi
    if ! valid_artifact "$part" "$kind"; then
      STATUS=INVALID_ARTIFACT; DETAIL="$kind 형식이 아닙니다: $base/$rel"; break
    fi
    if ! mv -f "$part" "$dest" 2>"$TMP_DIR/mv.err"; then
      STATUS=LOCAL_IO_ERROR; DETAIL="$(head -n1 "$TMP_DIR/mv.err")"; break
    fi
    echo "받음: $base/$rel"
    break
  done
  remove_file "$part"
  return 0
}

FAILURES="$TMP_DIR/failures"
: > "$FAILURES"
first_failure=""
pom_count=0; jar_count=0; module_count=0; pom_only=0; optional_missing=0
processed=0
stopped=0

add_failure() { # status what
  echo "[$1] $2" >> "$FAILURES"
  if [[ -z "$first_failure" ]]; then first_failure="$1"; fi
  echo "!! 실패 [$1] $2" >&2
}

is_stop_status() { # 이 오류가 나면 남은 항목도 같은 이유로 실패할 가능성이 높으므로 즉시 멈춥니다.
  case "$1" in NETWORK_ERROR | TLS_ERROR | LOCAL_IO_ERROR) return 0 ;; *) return 1 ;; esac
}

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

if [[ "$total" -eq 0 ]]; then echo "다운로드 대상이 0건입니다 (CSV 에 헤더만 있습니다)."; fi

while IFS=$'\t' read -r kind group artifact version packaging; do
  [[ "$kind" == OK ]] || continue
  processed=$((processed + 1))
  gav="$group:$artifact:$version"
  file="$(printf '%s' "$group" | tr '.' '/')/$artifact/$version/$artifact-$version"

  # POM 은 항상 필요합니다.
  get_artifact "$file.pom" pom
  if [[ "$STATUS" != SUCCESS ]]; then
    add_failure "$STATUS" "POM $gav ($DETAIL)"
    if is_stop_status "$STATUS"; then stopped=1; break; fi
    continue
  fi
  pom_count=$((pom_count + 1))
  pom_path="$OUT_DIR/$file.pom"
  pom_packaging="$(awk 'match($0, /<packaging>[ \t]*[^< \t\r]*[ \t]*<\/packaging>/) { s = substr($0, RSTART + 11, RLENGTH - 23); gsub(/[ \t\r]/, "", s); print s; exit }' "$pom_path")"
  pom_packaging="$(lower "${pom_packaging:-jar}")"

  # Gradle 메타데이터로 배포된 아티팩트는 .module 파일도 필요합니다.
  module_lists_jar=""
  if grep -q "published-with-gradle-metadata" "$pom_path"; then
    get_artifact "$file.module" module
    if [[ "$STATUS" != SUCCESS ]]; then
      add_failure "$STATUS" ".module $gav ($DETAIL)"
      if is_stop_status "$STATUS"; then stopped=1; break; fi
      continue
    fi
    module_count=$((module_count + 1))
    module_lists_jar=no
    if grep -o '"url"[[:space:]]*:[[:space:]]*"[^"]*"' "$OUT_DIR/$file.module" \
      | sed 's/.*"\([^"]*\)"$/\1/' | grep -xF "$artifact-$version.jar" > /dev/null; then
      module_lists_jar=yes
    fi
  fi

  # JAR 이 필요한지 판단합니다.
  #   packaging=pom (CSV 또는 POM)     -> 받지 않음
  #   .module 에 JAR 이 있음            -> 필수
  #   .module 이 있는데 JAR 이 없음     -> 선택 (있으면 받음)
  #   packaging=jar/bundle/maven-plugin -> 필수 (비어 있으면 POM 의 packaging 을 따름)
  #   그 밖의 packaging                 -> 선택 (있으면 받음)
  csv_packaging="$(lower "$packaging")"
  if [[ "$csv_packaging" == pom || "$pom_packaging" == pom ]]; then
    echo "JAR 생략 (pom 전용): $gav"
    pom_only=$((pom_only + 1))
    continue
  fi
  effective="${csv_packaging:-$pom_packaging}"
  if [[ -n "$module_lists_jar" ]]; then
    required="$module_lists_jar"
  else
    case "$effective" in jar | bundle | maven-plugin) required=yes ;; *) required=no ;; esac
  fi

  get_artifact "$file.jar" jar
  if [[ "$STATUS" == SUCCESS ]]; then jar_count=$((jar_count + 1)); continue; fi
  if [[ "$STATUS" == NOT_FOUND && "$required" == no ]]; then
    echo "!! 선택 아티팩트 없음 (packaging=$effective, 계속 진행): $gav"
    optional_missing=$((optional_missing + 1))
    continue
  fi
  add_failure "$STATUS" "JAR $gav ($DETAIL)"
  if is_stop_status "$STATUS"; then stopped=1; break; fi
done < "$PARSED"

# ---- 요약 --------------------------------------------------------------------

failure_count="$(wc -l < "$FAILURES" | tr -d ' ')"
if [[ "$failure_count" -eq 0 ]]; then status=SUCCESS; else status="FAILURE ($first_failure)"; fi
echo "== 요약 =="
echo "  CSV 행: ${input_rows}건 (빈 줄 제외) / 유효 좌표: ${total}건 / 중복 제거: ${duplicates}건"
echo "  받은 파일: POM ${pom_count}건, JAR ${jar_count}건 (pom 전용 생략 ${pom_only}건), module ${module_count}건"
echo "  선택 아티팩트 없음: ${optional_missing}건 / 실패: ${failure_count}건"
echo "  저장 경로: $OUT_DIR"
echo "  상태: $status"

if [[ "$failure_count" -gt 0 ]]; then
  {
    if [[ "$stopped" -eq 1 ]]; then echo "  [$first_failure] 오류로 중단했습니다. 처리하지 못한 좌표: $((total - processed))건"; fi
    echo "== 다운로드 실패: 실패 ${failure_count}건 -> $OUT_DIR =="
    sed 's/^/  /' "$FAILURES"
  } >&2
  exit "$(exit_code_of "$first_failure")"
fi
echo "== 다운로드 완료: ${total}건 -> $OUT_DIR =="
