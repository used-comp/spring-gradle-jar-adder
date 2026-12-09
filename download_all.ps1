# deps-full.csv 에 적힌 의존성의 POM/JAR/.module 을 Maven Central 에서 내려받습니다. (download_all.sh 의 Windows 판)
#
# 사용법:
#   .\download_all.ps1 <module> [OUT_DIR]     예) .\download_all.ps1 boot3   -> .\stash\boot3
#   .\download_all.ps1 <CSV_PATH> [OUT_DIR]   예) .\download_all.ps1 my.csv  -> .\stash
#
# "스크립트를 실행할 수 없습니다" 오류가 나면 이렇게 실행하세요:
#   powershell -ExecutionPolicy Bypass -File .\download_all.ps1 boot3
#
# CSV 에 적힌 항목을 전부 받습니다. Spring Boot 기본 구성(플러그인, BOM)을 포함할지는
# 목록을 추출할 때 정합니다: gradlew.bat :<module>:exportDepsWithPackaging -PwithSpringBoot
#
# 종료 코드 (download_all.sh 와 같습니다)
#   0 성공 | 1 입력 오류 | 2 필수 파일 없음(NOT_FOUND) | 3 HTTP_ERROR | 4 NETWORK_ERROR
#   5 TLS_ERROR | 6 LOCAL_IO_ERROR (저장 폴더 잠금 충돌 포함) | 7 INVALID_ARTIFACT
#
# 한 저장 폴더에는 한 번에 하나의 다운로드만 실행됩니다. (저장 폴더의 .jar-adder.lock)
#
# Windows PowerShell 5.1 호환을 유지합니다. 한글이 깨지지 않도록 이 파일은 UTF-8 BOM 으로 저장합니다.
param(
    [Parameter(Position = 0)][string]$Target,
    [Parameter(Position = 1)][string]$OutDir
)

$ErrorActionPreference = 'Stop'

# 파일을 찾는 저장소. 앞에서부터 순서대로 시도합니다. (gradle/export-deps.gradle.kts 의 pomRepos 와 같아야 합니다)
# HTTP 404 일 때만 다음 저장소로 넘어갑니다.
$Bases = @('https://repo1.maven.org/maven2', 'https://plugins.gradle.org/m2')
$Header = 'group,artifact,version,packaging,usage'
$HeaderOld = 'group,artifact,version,packaging'   # usage 열이 없는 예전 형식도 허용

$MaxAttempts = 3      # 429, 5xx, 네트워크 오류일 때 최대 시도 횟수 (재시도 2번)
$TimeoutSec = 30      # 연결/응답 대기 시간
$RetryDelaySec = 2    # 재시도 대기 기본값 (n 번째 재시도는 n 배)
$MaxRetryAfterSec = 30

$LockName = '.jar-adder.lock'        # 저장 폴더 잠금 파일 (download_all.sh 와 같음)
$PartPrefix = '.jar-adder-'          # 임시 파일: .jar-adder-<실행ID>.part
$PartPattern = '^\.jar-adder-[A-Za-z0-9]+\.part$'

$ExitCodes = @{
    'INPUT_ERROR' = 1; 'NOT_FOUND' = 2; 'HTTP_ERROR' = 3; 'NETWORK_ERROR' = 4
    'TLS_ERROR' = 5; 'LOCAL_IO_ERROR' = 6; 'INVALID_ARTIFACT' = 7
}
# 이 오류가 나면 남은 항목도 같은 이유로 실패할 가능성이 높으므로 즉시 멈춥니다.
$StopOn = @('NETWORK_ERROR', 'TLS_ERROR', 'LOCAL_IO_ERROR')

function Die([string]$Message) {
    [Console]::Error.WriteLine($Message)
    exit 1
}

# 실행 ID: 이 실행의 임시 파일 이름과 잠금 파일에 씁니다.
$RunId = [Guid]::NewGuid().ToString('N').Substring(0, 12)

# ---- 인자 해석 ---------------------------------------------------------------

if (-not $Target) {
    Die "사용법: .\download_all.ps1 <모듈|CSV_경로> [저장_폴더]   (모듈: boot2 | boot3 | boot4)"
}

if (Test-Path -LiteralPath (Join-Path (Join-Path $PSScriptRoot $Target) 'build.gradle.kts') -PathType Leaf) {
    # 모듈명: <module>\build\deps-full.csv 를 읽고 stash\<module> 에 저장
    $Csv = Join-Path (Join-Path (Join-Path $PSScriptRoot $Target) 'build') 'deps-full.csv'
    if (-not $OutDir) { $OutDir = Join-Path 'stash' $Target }
    if (-not (Test-Path -LiteralPath $Csv -PathType Leaf)) {
        Die "CSV 파일이 없습니다: $Csv`n먼저 실행하세요: gradlew.bat :${Target}:exportDepsWithPackaging"
    }
} else {
    $Csv = $Target
    if (-not $OutDir) { $OutDir = 'stash' }
    if (-not (Test-Path -LiteralPath $Csv -PathType Leaf)) {
        Die "CSV 파일이 없습니다: $Csv"
    }
}

# 상대 경로를 현재 위치 기준의 절대 경로로 바꿉니다. (.NET 은 PowerShell 의 현재 위치를 모릅니다)
$OutDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir)
$CsvFull = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Csv)

# ---- CSV 검증 (다운로드 전에 전부 확인) -----------------------------------------

# UTF-8 BOM 은 ReadAllText 가 제거합니다. LF / CRLF 모두 허용합니다.
$lines = [IO.File]::ReadAllText($CsvFull, [Text.Encoding]::UTF8) -split "`r?`n"
$found = $lines[0].Trim()
if ($found -ne $Header -and $found -ne $HeaderOld) {
    Die "CSV 첫 줄(헤더)이 올바르지 않습니다.`n  필요: $Header`n  실제: $found"
}
$maxCols = if ($found -eq $Header) { 5 } else { 4 }

$TokenPattern = '^[A-Za-z0-9_][A-Za-z0-9_.+-]*$'
$entries = New-Object 'Collections.Generic.List[object]'
$seen = New-Object 'Collections.Generic.Dictionary[string,object]'   # 대소문자 구분
$errors = New-Object 'Collections.Generic.List[string]'
$inputRows = 0
$duplicates = 0

for ($i = 1; $i -lt $lines.Count; $i++) {
    $line = $lines[$i]
    if ($line.Trim() -eq '') { continue }
    $inputRows++
    $lineNo = $i + 1
    $cols = @($line.Split(',') | ForEach-Object { $_.Trim() })
    if ($cols.Count -lt 3 -or $cols.Count -gt $maxCols) {
        $errors.Add("${lineNo}행: 열 개수가 올바르지 않습니다 ($($cols.Count)열)"); continue
    }
    $group, $artifact, $version = $cols[0], $cols[1], $cols[2]
    $packaging = if ($cols.Count -gt 3) { $cols[3] } else { '' }
    $bad = $null
    foreach ($field in @(@('group', $group), @('artifact', $artifact), @('version', $version))) {
        if ($field[1] -cnotmatch $TokenPattern -or $field[1].Contains('..')) { $bad = "$($field[0]) 값이 올바르지 않습니다: `"$($field[1])`""; break }
    }
    if (-not $bad -and $packaging -and $packaging -cnotmatch '^[A-Za-z0-9_.-]+$') { $bad = "packaging 값이 올바르지 않습니다: `"$packaging`"" }
    if ($bad) { $errors.Add("${lineNo}행: $bad"); continue }

    $key = "${group}:${artifact}:${version}"
    if ($seen.ContainsKey($key)) {
        if ($seen[$key].Packaging -ine $packaging) {
            $errors.Add("${lineNo}행: 같은 좌표의 packaging 이 다릅니다: $key ($($seen[$key].Packaging) / $packaging)")
        } else {
            $duplicates++
        }
        continue
    }
    $entry = [pscustomobject]@{ Group = $group; Artifact = $artifact; Version = $version; Packaging = $packaging }
    $seen[$key] = $entry
    $entries.Add($entry)
}

if ($errors.Count -gt 0) {
    [Console]::Error.WriteLine("CSV 에 잘못된 행이 있어 다운로드를 시작하지 않았습니다. [INPUT_ERROR] ($($errors.Count)건)")
    $errors | Select-Object -First 20 | ForEach-Object { [Console]::Error.WriteLine("  $_") }
    if ($errors.Count -gt 20) { [Console]::Error.WriteLine("  ... 외 $($errors.Count - 20)건") }
    exit 1
}

function Result([string]$Status, [string]$Detail, [bool]$Retry = $false, [int]$RetryAfter = 0) {
    [pscustomobject]@{ Status = $Status; Detail = $Detail; Retry = $Retry; RetryAfter = $RetryAfter }
}

# PowerShell 이 감싼 예외(MethodInvocationException 등)를 벗겨 실제 예외를 돌려줍니다.
function Unwrap($ex) {
    while ($ex -and -not ($ex -is [Net.WebException]) -and $ex.InnerException) { $ex = $ex.InnerException }
    $ex
}

# ---- 다운로드 ----------------------------------------------------------------

# Windows PowerShell 5.1 은 기본으로 TLS 1.2 를 쓰지 않을 수 있습니다.
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

function Classify-WebException([Net.WebException]$ex) {
    switch ($ex.Status.ToString()) {
        'ProtocolError' {
            $resp = [Net.HttpWebResponse]$ex.Response
            $code = [int]$resp.StatusCode
            $retryAfter = 0
            $ra = $resp.Headers['Retry-After']
            if ($ra -match '^\d+$') { $retryAfter = [Math]::Min([int]$ra, $MaxRetryAfterSec) }
            $resp.Close()
            if ($code -eq 404) { return Result 'NOT_FOUND' 'HTTP 404' }
            if ($code -eq 429 -or $code -ge 500) { return Result 'HTTP_ERROR' "HTTP $code" $true $retryAfter }
            return Result 'HTTP_ERROR' "HTTP $code"
        }
        'TrustFailure' { return Result 'TLS_ERROR' $ex.Message }
        'SecureChannelFailure' { return Result 'TLS_ERROR' $ex.Message }
        default { return Result 'NETWORK_ERROR' "$($ex.Status): $($ex.Message)" $true }
    }
}

# URL 하나를 Part 파일로 한 번 내려받습니다.
function Invoke-FetchOnce([string]$Url, [string]$Part) {
    try {
        $req = [Net.HttpWebRequest]::Create($Url)
        $req.Timeout = $TimeoutSec * 1000
        $req.ReadWriteTimeout = $TimeoutSec * 1000
        $req.AllowAutoRedirect = $true
        $req.UserAgent = 'spring-gradle-jar-adder'
        $resp = $req.GetResponse()
    } catch {
        $ex = Unwrap $_.Exception
        if ($ex -is [Net.WebException]) { return Classify-WebException $ex }
        return Result 'NETWORK_ERROR' $ex.Message $true
    }
    try {
        $code = [int]$resp.StatusCode
        if ($code -ne 200) { return Result 'HTTP_ERROR' "HTTP $code" }
        $expected = $resp.ContentLength
        $in = $resp.GetResponseStream()
        try {
            $out = [IO.File]::Open($Part, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
        } catch {
            return Result 'LOCAL_IO_ERROR' (Unwrap $_.Exception).Message
        }
        $buffer = New-Object byte[] 65536
        $total = 0
        try {
            while ($true) {
                try { $n = $in.Read($buffer, 0, $buffer.Length) } catch { return Result 'NETWORK_ERROR' "전송 중단: $((Unwrap $_.Exception).Message)" $true }
                if ($n -le 0) { break }
                try { $out.Write($buffer, 0, $n) } catch { return Result 'LOCAL_IO_ERROR' (Unwrap $_.Exception).Message }
                $total += $n
            }
        } finally {
            $out.Dispose()
        }
        if ($expected -ge 0 -and $total -ne $expected) { return Result 'NETWORK_ERROR' "불완전 전송 ($total / $expected 바이트)" $true }
        return Result 'SUCCESS' ''
    } finally {
        $resp.Close()
    }
}

# 429, 5xx, 네트워크 오류는 제한된 횟수만 다시 시도합니다.
function Invoke-Fetch([string]$Url, [string]$Part) {
    for ($attempt = 1; ; $attempt++) {
        $r = Invoke-FetchOnce $Url $Part
        if (-not $r.Retry -or $attempt -ge $MaxAttempts) { return $r }
        $delay = if ($r.RetryAfter -gt 0) { $r.RetryAfter } else { $RetryDelaySec * $attempt }
        Write-Host "재시도 $attempt/$($MaxAttempts - 1) (${delay}초 후) [$($r.Status) $($r.Detail)]: $Url"
        Start-Sleep -Seconds $delay
    }
}

# 내려받은 파일이 기대한 형식인지 기본 확인만 합니다.
function Test-Artifact([string]$Path, [string]$Kind) {
    if ((Get-Item -LiteralPath $Path).Length -eq 0) { return $false }
    switch ($Kind) {
        'pom' { return [bool](Select-String -LiteralPath $Path -SimpleMatch '<project' -Quiet) }
        'module' { return [bool](Select-String -LiteralPath $Path -SimpleMatch '"formatVersion"' -Quiet) }
        'jar' {
            $fs = [IO.File]::OpenRead($Path)
            try { $b0 = $fs.ReadByte(); $b1 = $fs.ReadByte() } finally { $fs.Dispose() }
            return ($b0 -eq 0x50 -and $b1 -eq 0x4B)   # zip 시그니처 "PK"
        }
    }
    $false
}

function Remove-Part([string]$Part) {
    if ($Part -and (Test-Path -LiteralPath $Part -PathType Leaf)) { Remove-Item -LiteralPath $Part -Force -ErrorAction SilentlyContinue }
}

# 상대경로 -> OutDir 아래 같은 경로에 저장. 임시 파일에 받아 확인한 뒤 최종 이름으로 옮깁니다.
# 실패하면 기존 파일은 그대로 두고 임시 파일만 지웁니다.
# 임시 파일은 저장 폴더 바로 아래에 이 실행의 이름(.jar-adder-<실행ID>.part)으로 둡니다. 최종 경로 옆에 두면
# 경로가 길어져 Windows 의 260자 경로 제한(LongPathsEnabled=0)에 먼저 걸리기 때문입니다. 다운로드는 하나씩 진행합니다.
function Get-Artifact([string]$Rel, [string]$Kind) {
    $dest = Join-Path $OutDir ($Rel -replace '/', [IO.Path]::DirectorySeparatorChar)
    $part = Join-Path $OutDir "$PartPrefix$RunId.part"
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dest) | Out-Null
    } catch {
        return Result 'LOCAL_IO_ERROR' (Unwrap $_.Exception).Message
    }
    if (Test-Path -LiteralPath $dest -PathType Container) { return Result 'LOCAL_IO_ERROR' "같은 이름의 폴더가 있습니다: $dest" }
    try {
        $last = Result 'NOT_FOUND' 'HTTP 404'
        foreach ($base in $Bases) {
            $r = Invoke-Fetch "$base/$Rel" $part
            if ($r.Status -eq 'NOT_FOUND') { $last = $r; Remove-Part $part; continue }
            if ($r.Status -ne 'SUCCESS') { return $r }
            if (-not (Test-Artifact $part $Kind)) { return Result 'INVALID_ARTIFACT' "$Kind 형식이 아닙니다: $base/$Rel" }
            try {
                if (Test-Path -LiteralPath $dest -PathType Leaf) {
                    [IO.File]::Replace($part, $dest, [NullString]::Value)
                } else {
                    [IO.File]::Move($part, $dest)
                }
            } catch {
                return Result 'LOCAL_IO_ERROR' (Unwrap $_.Exception).Message
            }
            Write-Host "받음: $base/$Rel"
            return Result 'SUCCESS' ''
        }
        return $last
    } finally {
        Remove-Part $part
    }
}

$script:LockHeld = $false
$LockPath = Join-Path $OutDir $LockName

# 이 실행이 만든 잠금과 임시 파일만 정리합니다. 정상 종료, 오류 종료, Ctrl+C 에서 실행됩니다.
# (프로세스 강제 종료, 전원 차단처럼 정리할 기회가 없으면 남습니다. README 의 "비정상 종료 후 복구" 참고)
function Clear-RunState {
    if ($script:LockHeld) {
        Remove-Part (Join-Path $OutDir "$PartPrefix$RunId.part")
        try {
            $text = [IO.File]::ReadAllText($LockPath)
            if (($text -split "`r?`n") -ccontains "run_id=$RunId") { [IO.File]::Delete($LockPath) }
        } catch { }
        $script:LockHeld = $false
    }
}

# 여기서부터 끝까지 try/finally 로 감싸 어떤 경로로 끝나도 Clear-RunState 를 실행합니다.
try {

# ---- 저장 폴더와 잠금 ------------------------------------------------------------

try {
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
} catch {
    [Console]::Error.WriteLine("저장 폴더를 만들 수 없습니다 [LOCAL_IO_ERROR]: $OutDir`n  $((Unwrap $_.Exception).Message)")
    exit 6
}

# 잠금 파일을 "없을 때만 만들기"(CreateNew)로 원자적으로 만듭니다. 이미 있으면 다른 실행이 쓰는 중입니다.
# 잠금은 자동으로 빼앗지 않습니다. (PID 만으로 이전 실행이 끝났는지 판단할 수 없기 때문입니다)
$lockBody = (@(
    'tool=spring-gradle-jar-adder'
    "run_id=$RunId"
    'impl=ps1'
    "pid=$PID"
    "host=$([Environment]::MachineName)"
    "started=$([DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'))"
) -join "`n") + "`n"
$lockError = $null
try {
    $fs = [IO.File]::Open($LockPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::Read)
} catch {
    $lockError = (Unwrap $_.Exception).Message
}
if ($lockError) {
    if (Test-Path -LiteralPath $LockPath) {
        $err = [Console]::Error
        $err.WriteLine("이 저장 폴더는 다른 다운로드가 사용 중입니다 [LOCAL_IO_ERROR]: $OutDir")
        $err.WriteLine("  잠금 파일: $LockPath")
        try {
            foreach ($l in ([IO.File]::ReadAllText($LockPath) -split "`r?`n")) { if ($l) { $err.WriteLine("    $l") } }
        } catch { }
        $err.WriteLine('  같은 저장 폴더에는 다운로드를 하나만 실행할 수 있습니다. 실행 중인 다운로드가 끝난 뒤 다시 실행하거나 다른 저장 폴더를 지정하세요.')
        $err.WriteLine('  실행 중인 다운로드가 없는데도 이 메시지가 나오면(강제 종료, 전원 차단 등) 이전 실행이 남긴 잠금입니다.')
        $err.WriteLine('  잠금 정보의 host 에서 download_all 이 실행 중이 아님을 확인한 뒤 잠금 파일을 지우고 다시 실행하세요. (README 의 "비정상 종료 후 복구")')
        exit 6
    }
    [Console]::Error.WriteLine("잠금 파일을 만들 수 없습니다 [LOCAL_IO_ERROR]: $LockPath ($lockError)")
    exit 6
}
$script:LockHeld = $true
try {
    $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes($lockBody)
    $fs.Write($bytes, 0, $bytes.Length)
} finally {
    $fs.Dispose()
}

# 잠금을 얻었으므로 이 폴더를 쓰는 다른 실행은 없습니다. 이전 실행이 남긴 임시 파일을 정리합니다.
foreach ($f in @(Get-ChildItem -LiteralPath $OutDir -Force -File -ErrorAction SilentlyContinue)) {
    if ($f.Name -cmatch $PartPattern -and -not ($f.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        try {
            [IO.File]::Delete($f.FullName)
            Write-Host "이전 실행이 남긴 임시 파일을 지웠습니다: $($f.Name)"
        } catch { }
    }
}
# 예전 버전(잠금 없음)의 임시 파일은 그 버전이 실행 중일 수 있으므로 지우지 않고 알립니다.
$legacyPart = Join-Path $OutDir '.download.part'
if (Test-Path -LiteralPath $legacyPart) {
    Write-Host "!! 예전 버전이 남긴 임시 파일이 있습니다: $legacyPart (예전 버전 다운로드가 실행 중이 아니면 지우세요. Nexus 에 올리지 마세요)"
}

$pomCount = 0; $jarCount = 0; $moduleCount = 0; $pomOnly = 0; $optionalMissing = 0
$failures = New-Object 'Collections.Generic.List[string]'
$firstFailure = $null
$processed = 0
$stopped = $false

function Add-Failure([string]$Status, [string]$What) {
    $msg = "[$Status] $What"
    $failures.Add($msg)
    if (-not $script:firstFailure) { $script:firstFailure = $Status }
    [Console]::Error.WriteLine("!! 실패 $msg")
}

if ($entries.Count -eq 0) { Write-Host "다운로드 대상이 0건입니다 (CSV 에 헤더만 있습니다)." }

foreach ($e in $entries) {
    $processed++
    $gav = "$($e.Group):$($e.Artifact):$($e.Version)"
    $file = "$($e.Group -replace '\.', '/')/$($e.Artifact)/$($e.Version)/$($e.Artifact)-$($e.Version)"

    # POM 은 항상 필요합니다.
    $r = Get-Artifact "$file.pom" 'pom'
    if ($r.Status -ne 'SUCCESS') {
        Add-Failure $r.Status "POM $gav ($($r.Detail))"
        if ($StopOn -contains $r.Status) { $stopped = $true; break }
        continue
    }
    $pomCount++
    $pomPath = Join-Path $OutDir ("$file.pom" -replace '/', [IO.Path]::DirectorySeparatorChar)
    $pomText = [IO.File]::ReadAllText($pomPath)
    $m = [regex]::Match($pomText, '<packaging>\s*([^<\s]*)\s*</packaging>')
    $pomPackaging = if ($m.Success) { $m.Groups[1].Value } else { 'jar' }

    # Gradle 메타데이터로 배포된 아티팩트는 .module 파일도 필요합니다.
    $moduleListsJar = $null
    if ($pomText.Contains('published-with-gradle-metadata')) {
        $r = Get-Artifact "$file.module" 'module'
        if ($r.Status -ne 'SUCCESS') {
            Add-Failure $r.Status ".module $gav ($($r.Detail))"
            if ($StopOn -contains $r.Status) { $stopped = $true; break }
            continue
        }
        $moduleCount++
        $modulePath = Join-Path $OutDir ("$file.module" -replace '/', [IO.Path]::DirectorySeparatorChar)
        $jarName = "$($e.Artifact)-$($e.Version).jar"
        $moduleListsJar = $false
        foreach ($u in [regex]::Matches([IO.File]::ReadAllText($modulePath), '"url"\s*:\s*"([^"]*)"')) {
            if ($u.Groups[1].Value -ceq $jarName) { $moduleListsJar = $true; break }
        }
    }

    # JAR 이 필요한지 판단합니다.
    #   packaging=pom (CSV 또는 POM)     -> 받지 않음
    #   .module 에 JAR 이 있음            -> 필수
    #   .module 이 있는데 JAR 이 없음     -> 선택 (있으면 받음)
    #   packaging=jar/bundle/maven-plugin -> 필수 (비어 있으면 POM 의 packaging 을 따름)
    #   그 밖의 packaging                 -> 선택 (있으면 받음)
    $csvPackaging = $e.Packaging.ToLowerInvariant()
    if ($csvPackaging -eq 'pom' -or $pomPackaging.ToLowerInvariant() -eq 'pom') {
        Write-Host "JAR 생략 (pom 전용): $gav"
        $pomOnly++
        continue
    }
    $effective = if ($csvPackaging) { $csvPackaging } else { $pomPackaging.ToLowerInvariant() }
    if ($null -ne $moduleListsJar) { $required = $moduleListsJar }
    else { $required = @('jar', 'bundle', 'maven-plugin') -contains $effective }

    $r = Get-Artifact "$file.jar" 'jar'
    if ($r.Status -eq 'SUCCESS') { $jarCount++; continue }
    if ($r.Status -eq 'NOT_FOUND' -and -not $required) {
        Write-Host "!! 선택 아티팩트 없음 (packaging=$effective, 계속 진행): $gav"
        $optionalMissing++
        continue
    }
    Add-Failure $r.Status "JAR $gav ($($r.Detail))"
    if ($StopOn -contains $r.Status) { $stopped = $true; break }
}

# ---- 요약 --------------------------------------------------------------------

$status = if ($failures.Count -eq 0) { 'SUCCESS' } else { "FAILURE ($firstFailure)" }
Write-Host "== 요약 =="
Write-Host "  CSV 행: ${inputRows}건 (빈 줄 제외) / 유효 좌표: $($entries.Count)건 / 중복 제거: ${duplicates}건"
Write-Host "  받은 파일: POM ${pomCount}건, JAR ${jarCount}건 (pom 전용 생략 ${pomOnly}건), module ${moduleCount}건"
Write-Host "  선택 아티팩트 없음: ${optionalMissing}건 / 실패: $($failures.Count)건"
Write-Host "  저장 경로: $OutDir"
Write-Host "  상태: $status"

if ($failures.Count -gt 0) {
    if ($stopped) { [Console]::Error.WriteLine("  [$firstFailure] 오류로 중단했습니다. 처리하지 못한 좌표: $($entries.Count - $processed)건") }
    [Console]::Error.WriteLine("== 다운로드 실패: 실패 $($failures.Count)건 -> $OutDir ==")
    $failures | ForEach-Object { [Console]::Error.WriteLine("  $_") }
    exit $ExitCodes[$firstFailure]
}
Write-Host "== 다운로드 완료: $($entries.Count)건 -> $OutDir =="

} finally {
    Clear-RunState
}
