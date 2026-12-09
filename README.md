# spring-gradle-jar-adder

폐쇄망(내부망) Nexus에 올릴 **JAR/POM을 한 번에 모아 주는 도구**입니다.

필요한 라이브러리를 적어 두면, 폐쇄망에서 Gradle 빌드가 실제로 돌아가는 데 필요한 파일을 모두 찾아서 내려받습니다.

이 도구가 하는 일은 **의존성 목록 추출과 다운로드**입니다. 애플리케이션을 빌드하거나 패키징(`bootJar` 등)하는 도구가 아닙니다. 받은 파일로 폐쇄망 프로젝트를 빌드하는 것은 그 프로젝트의 Gradle이 합니다. ([폐쇄망 프로젝트의 Gradle 버전](#폐쇄망-프로젝트의-gradle-버전))

## 빠른 시작

### 1. 모듈 고르기

폐쇄망 프로젝트가 쓰는 Spring Boot 버전에 맞는 모듈을 고릅니다.

| 모듈 | Spring Boot | 의존성을 적는 파일 | 지금 적혀 있는 의존성 (기본값) |
| --- | --- | --- | --- |
| `boot2` | 2.7.18 | `boot2/build.gradle.kts` | `org.yaml:snakeyaml:2.2` |
| `boot3` | 3.3.13 | `boot3/build.gradle.kts` | `springdoc-openapi-starter-webmvc-ui:2.6.0`, `spring-boot-starter-batch` |
| `boot4` | 4.2.0 | `boot4/build.gradle.kts` | `springdoc-openapi-starter-webmvc-ui:3.2.1`, `spring-boot-starter-batch` |

기본값은 동작 확인용입니다. 실제로 반입할 라이브러리로 바꿔 적으세요.

### 2. 필요한 라이브러리 적기

고른 모듈의 `build.gradle.kts`에서 `dependencies { }` 블록만 수정합니다. 아래는 **작성 예시**입니다. (저장소에 기본으로 적혀 있는 값과는 다릅니다)

```kotlin
dependencies {
    implementation("org.springframework.boot:spring-boot-starter-batch")
    implementation("org.springdoc:springdoc-openapi-starter-webmvc-ui:2.6.0")
    compileOnly("org.projectlombok:lombok")
    annotationProcessor("org.projectlombok:lombok")
    testImplementation("org.springframework.boot:spring-boot-starter-test")
}
```

폐쇄망 프로젝트의 `dependencies { }`를 그대로 옮겨 적으면 됩니다. Spring Boot가 버전을 관리하는 라이브러리는 버전을 생략해도 됩니다.

### 3. 목록 추출하고 내려받기

`boot3` 기준 예시입니다. 다른 모듈은 이름만 바꾸면 됩니다.

**Windows (PowerShell)**

```powershell
.\gradlew.bat :boot3:exportDepsWithPackaging   # 목록 추출 → boot3\build\deps-full.csv
.\download_all.ps1 boot3                       # 다운로드 → stash\boot3\
```

**macOS / Linux**

```bash
./gradlew :boot3:exportDepsWithPackaging   # 목록 추출 → boot3/build/deps-full.csv
./download_all.sh boot3                    # 다운로드 → stash/boot3/
```

#### Nexus에 Spring Boot가 아직 없다면: `-PwithSpringBoot`

기본으로는 **적어 둔 라이브러리와 그 하위 의존성만** 받습니다. Spring Boot 플러그인과 BOM은 Nexus에 이미 올라가 있는 경우가 많기 때문입니다.

폐쇄망에 Spring Boot를 처음 반입하거나 Spring Boot 버전을 올리는 경우에는, 목록을 추출할 때 `-PwithSpringBoot`를 붙여 Spring Boot 기본 구성까지 함께 받습니다.

```powershell
.\gradlew.bat :boot3:exportDepsWithPackaging -PwithSpringBoot
```

| | 기본 | `-PwithSpringBoot` |
| --- | --- | --- |
| 적어 둔 라이브러리와 하위 의존성 | 받음 | 받음 |
| 그 라이브러리들의 부모 POM, BOM, `.module` | 받음 | 받음 |
| Spring Boot Gradle 플러그인과 그 의존성 | 받지 않음 | 받음 |
| `io.spring.dependency-management` 플러그인 | 받지 않음 | 받음 |
| Spring Boot BOM과 그 안에서 `import`하는 BOM | 받지 않음 | 받음 |

다운로드 스크립트는 CSV에 적힌 것을 전부 받으므로, 다운로드 명령은 두 경우 모두 같습니다.

#### 두 모드의 결과를 따로 보관하려면

두 모드는 **같은 CSV 파일**(`<모듈>/build/deps-full.csv`)에 쓰고, 다운로드도 **같은 기본 폴더**(`stash/<모듈>`)에 받습니다. 마지막으로 추출한 모드의 CSV만 남고, 같은 폴더에 받으면 두 결과가 합쳐집니다.

따로 보관하려면 다운로드할 때 저장 폴더를 지정하세요.

```powershell
.\gradlew.bat :boot3:exportDepsWithPackaging
.\download_all.ps1 boot3 .\stash\boot3-libs

.\gradlew.bat :boot3:exportDepsWithPackaging -PwithSpringBoot
.\download_all.ps1 boot3 .\stash\boot3-with-spring-boot
```

### 4. Nexus에 올리기

다운로드가 `== 다운로드 완료 ... ==`로 끝났는지(종료 코드 0) 확인한 뒤, `stash/boot3/` 폴더를 **통째로** 폐쇄망으로 반입해 Nexus에 업로드합니다. 폴더가 Maven 저장소 구조 그대로이며, 정상 종료했다면 `.pom`, `.jar`, `.module` 외의 파일(임시 파일, 잠금 파일, 체크섬 파일)은 남지 않습니다.

```
stash/boot3/
└── org/springframework/boot/spring-boot-starter/3.3.13/
    ├── spring-boot-starter-3.3.13.pom
    ├── spring-boot-starter-3.3.13.module
    └── spring-boot-starter-3.3.13.jar
```

폐쇄망 Nexus는 외부에서 부족한 파일을 가져올 수 없으므로, 직접 쓰는 라이브러리뿐 아니라 하위 의존성·POM·`.module`까지 전부 올려야 빌드가 됩니다. 일부만 골라 올리면 빌드 시 `Could not find ...` 오류가 납니다. 다운로드가 실패로 끝났다면(종료 코드가 0이 아니면) 그 폴더를 올리지 말고, 원인을 해결한 뒤 다시 실행하세요.

이후 폐쇄망 프로젝트에서 의존성 저장소(`repositories`)와 플러그인 저장소(`pluginManagement`)를 모두 내부 Nexus로 바꿉니다.

```kotlin
// settings.gradle.kts
pluginManagement {
    repositories { maven { url = uri("https://nexus.example.com/repository/maven-releases/") } }
}

// build.gradle.kts
repositories {
    maven { url = uri("https://nexus.example.com/repository/maven-releases/") }
}
```

## 준비물

- **JDK 17 이상 (JRE 아님)**: `JAVA_HOME`이 JDK 17 이상이어야 합니다. 더 낮으면 어떤 모듈을 실행하든 Gradle이 실패합니다. 다운로드 스크립트도 받은 파일을 검사할 때 이 JDK(`javac`, `java`)를 씁니다. `JAVA_HOME`이 없으면 `PATH`의 `javac`/`java`를 씁니다. 찾지 못하면 아무것도 받지 않고 종료 코드 1로 끝납니다.
- **Gradle**: 따로 설치하지 않습니다. 포함된 Gradle Wrapper(`gradlew`, `gradlew.bat`)가 Gradle 9.9.3을 사용합니다.
- **외부망 접속**: `repo1.maven.org`(Maven Central)와 `plugins.gradle.org`(Gradle 플러그인 포털)에 접근할 수 있어야 합니다. 처음 실행할 때는 Gradle 9.9.3 배포본도 `services.gradle.org`에서 내려받으며(`github.com`, `release-assets.githubusercontent.com`으로 리다이렉트됨), 받은 파일은 SHA-256으로 검증합니다.
- **다운로드 스크립트 실행 환경**
  - Windows: Windows PowerShell 5.1 이상 (Windows 10/11 기본 포함)
  - macOS / Linux: bash 3.2 이상 + curl
  - 그 밖에 Python, jq, unzip 같은 도구는 필요 없습니다.

### 지원 플랫폼과 검증 상태

아래는 이 버전(2026-12-09)에서 실제로 확인한 범위입니다. "미검증"은 동작하지 않는다는 뜻이 아니라 확인하지 못했다는 뜻입니다.

| 환경 | 다운로드 스크립트 | 자동 테스트 | Boot 2/3/4 × 두 모드 실제 다운로드 | 상태 |
| --- | --- | --- | --- | --- |
| Windows 11, Windows PowerShell 5.1 | `download_all.ps1` | 65개 통과 | 6개 조합 성공 | 검증됨 |
| Windows 11, Git Bash (bash 5.2) | `download_all.sh` | 65개 통과 | 6개 조합 성공 | 검증됨 |
| Windows, PowerShell 7 (`pwsh`) | `download_all.ps1` | - | - | **미검증** (`python tests/download/run_tests.py --impl pwsh`로 확인 가능) |
| Linux AMD64 (Docker, Ubuntu, bash 5.3) | `download_all.sh` | 64개 통과, 1개 SKIP(PowerShell 필요) | 6개 조합 성공 | 검증됨 |
| bash 3.2 (Docker `bash:3.2`, Alpine) | `download_all.sh` | 64개 통과, 1개 SKIP | - | bash 3.2 문법만 검증 |
| macOS (bash 3.2, BSD 명령어) | `download_all.sh` | - | - | **미검증** |
| Linux ARM64 | `download_all.sh` | - | - | **미검증** |

- Windows는 `LongPathsEnabled=0`(260자 경로 제한) 환경에서 확인했습니다. 저장 경로에 공백·한글이 있는 경우와 최종 파일 경로가 258자인 경우도 확인했습니다.
- bash 3.2 Docker 이미지는 macOS가 아닙니다. macOS의 BSD `sed`/`awk`/`od`/`mktemp` 동작은 확인하지 않았습니다.

### Windows에서 "스크립트를 실행할 수 없습니다" 오류가 날 때

PowerShell 실행 정책 때문입니다. 아래처럼 실행하면 이번 한 번만 허용됩니다. 시스템 설정은 바뀌지 않습니다.

```powershell
powershell -ExecutionPolicy Bypass -File .\download_all.ps1 boot3
```

GitHub에서 ZIP으로 내려받아 압축을 푼 경우에도 같은 방법으로 실행할 수 있습니다.

### Windows에서 Gradle 캐시 위치

`gradlew.bat`은 Gradle 캐시를 사용자 폴더(`%USERPROFILE%\.gradle`)가 아니라 프로젝트의 `.gradle-home` 폴더에 둡니다. 다른 위치를 쓰려면 실행 전에 `GRADLE_USER_HOME` 환경 변수를 지정하세요.

## 폐쇄망 프로젝트의 Gradle 버전

이 도구가 쓰는 Gradle(9.9.3)과 **폐쇄망 프로젝트가 쓰는 Gradle은 서로 관계가 없습니다.** 이 도구는 파일 목록을 만들고 내려받을 때만 Gradle을 씁니다.

폐쇄망 프로젝트는 그 프로젝트가 쓰는 **Spring Boot 버전이 공식 지원하는 Gradle 버전**을 써야 합니다. 지원 범위는 각 Spring Boot 버전의 공식 문서(Spring Boot Gradle Plugin Reference)에서 확인하세요.

- Spring Boot 2.7 프로젝트를 Gradle 9로 빌드하면 `bootJar`가 `NoSuchMethodError: ... LenientConfiguration.getFiles()`로 실패합니다. Spring Boot 2.7 플러그인이 Gradle 9에서 제거된 API를 쓰기 때문이며, 이 도구로 받은 파일이 부족해서가 아닙니다. (의존성 해석, `compileJava`, `jar`는 Gradle 9에서도 동작함을 확인했습니다)
- 따라서 `boot2`로 받은 파일은 Spring Boot 2.7이 지원하는 Gradle 버전을 쓰는 프로젝트에서 사용하세요. 이 도구 자체의 Gradle(9.9.3)이나 `boot2`의 Spring Boot 플러그인 버전은 바꾸지 않습니다. `boot2`에서 하는 일은 목록 추출(`exportDepsWithPackaging`)뿐이며 `bootJar`를 실행하지 않기 때문입니다.

#### 폐쇄망 소비 프로젝트 빌드 확인 결과

이 도구로 받은 파일**만** 저장소로 쓰는 소비 프로젝트를, 네트워크를 끊은 컨테이너(`docker run --network none`, JDK 17, 빈 `GRADLE_USER_HOME`)에서 `gradle build resolveAll`로 빌드해 확인했습니다. 플러그인 저장소(`pluginManagement`)와 의존성 저장소 모두 로컬 폴더만 지정했습니다.

| 소비 프로젝트 | Gradle | 저장소 | 결과 |
| --- | --- | --- | --- |
| Spring Boot 2.7.18 | 7.6.4 | `-PwithSpringBoot` 결과 | 성공 (`bootJar` 포함) |
| Spring Boot 2.7.18 | 7.6.4 | 기본 결과 + Spring Boot 구성이 이미 있는 Nexus를 흉내 낸 폴더 | 성공 (`bootJar` 포함) |
| Spring Boot 3.3.13 | 8.14.3 | `-PwithSpringBoot` 결과 | 성공 |
| Spring Boot 3.3.13 | 8.14.3 | 기본 결과 + Spring Boot 구성 | 성공 |
| Spring Boot 4.2.0 | 9.9.3 | `-PwithSpringBoot` 결과 | 성공 |
| Spring Boot 4.2.0 | 9.9.3 | 기본 결과 + Spring Boot 구성 | 성공 |

대조 실험으로 기본 결과만 쓰면 `Plugin [id: 'org.springframework.boot'] was not found`로, JAR 하나를 지우면 `Could not find spring-batch-core-5.1.3.jar`로 실패하는 것도 확인했습니다. (다른 곳에서 파일을 가져와 성공한 것이 아님)

직접 확인하려면: 받은 폴더를 `pluginManagement { repositories { maven { url = uri("<폴더>") } } }`와 `repositories { maven { url = uri("<폴더>") } }`에만 지정한 소비 프로젝트를, 새 `GRADLE_USER_HOME`으로 네트워크가 없는 환경에서 빌드하세요.

## 명령어 자세히

### `exportDepsWithPackaging`: 목록 추출

```bash
./gradlew :<모듈>:exportDepsWithPackaging [-PwithSpringBoot]
```

1. 모듈의 모든 의존성(런타임, 컴파일, 어노테이션 프로세서, 테스트)의 좌표(group, artifact, version)를 모읍니다.
2. 각 아티팩트의 POM을 읽어 `packaging` 값을 확인합니다.
3. 부모 POM과 `import`된 BOM을 끝까지 따라가며 목록에 추가합니다.
4. `-PwithSpringBoot`가 있으면 Gradle 플러그인과 Spring Boot BOM에 대해서도 같은 작업을 합니다.
5. 결과를 `<모듈>/build/deps-full.csv`에 씁니다. (두 모드 모두 같은 파일에 덮어씁니다)

```csv
group,artifact,version,packaging,usage
org.springframework.boot,spring-boot,3.3.13,jar,library
org.springframework.boot,spring-boot-gradle-plugin,3.3.13,jar,spring-boot
```

마지막 `usage` 열은 그 항목이 왜 목록에 들어갔는지를 나타냅니다.

| `usage` | 의미 |
| --- | --- |
| `library` | 적어 둔 라이브러리, 또는 그 라이브러리에 필요한 것 |
| `spring-boot` | Spring Boot 빌드 자체에만 필요한 것 (`-PwithSpringBoot`일 때만 나옴) |

실행이 끝나면 건수가 출력됩니다. POM을 읽지 못한 항목이나 버전을 해석하지 못한 BOM이 있으면 경고로 목록을 보여 줍니다.

```
추출 완료: 133건 (라이브러리만) -> .../boot3/build/deps-full.csv
Spring Boot 기본 구성(플러그인, BOM)은 제외했습니다. 함께 받으려면 -PwithSpringBoot 를 붙여 다시 실행하세요.
```

### `download_all.ps1` / `download_all.sh`: 일괄 다운로드

두 스크립트는 같은 일을 하고, 오류 처리와 종료 코드도 같습니다. Windows에서는 `.ps1`, macOS/Linux에서는 `.sh`를 씁니다.

```powershell
.\download_all.ps1 <모듈> [저장_폴더]        # 예: .\download_all.ps1 boot3
.\download_all.ps1 <CSV_경로> [저장_폴더]    # 직접 만든 CSV를 쓸 때
```

```bash
./download_all.sh <모듈> [저장_폴더]
./download_all.sh <CSV_경로> [저장_폴더]
```

| 첫 번째 인자 | 읽는 CSV | 기본 저장 폴더 |
| --- | --- | --- |
| 모듈명 (`boot3`) | `boot3/build/deps-full.csv` | `./stash/boot3` |
| CSV 경로 | 해당 파일 | `./stash` |

저장 폴더(기본값 포함)는 **명령을 실행한 현재 폴더** 기준입니다. 절대 경로도 쓸 수 있고, 공백이나 한글이 들어간 경로도 됩니다.

#### CSV 검증

다운로드를 시작하기 **전에** CSV 전체를 검사합니다. 잘못된 행이 하나라도 있으면 아무것도 받지 않고 종료 코드 1로 끝나며, 행 번호와 이유를 보여 줍니다.

- 첫 줄은 `group,artifact,version,packaging,usage` 또는 예전 형식 `group,artifact,version,packaging`이어야 합니다.
- `group`, `artifact`, `version`은 비어 있으면 안 되고, 영문·숫자와 `. _ - +`만 쓸 수 있습니다.
- `packaging`은 비워 둘 수 있습니다. 비어 있으면 POM의 `packaging`을 따릅니다.
- 같은 좌표가 여러 번 나오면 한 번만 받고 "중복 제거" 건수로 따로 셉니다. 같은 좌표인데 `packaging`이 서로 다르면 오류입니다.
- UTF-8 BOM, LF, CRLF, 빈 줄을 모두 허용합니다. 헤더만 있으면 "다운로드 대상이 0건"이라고 알리고 정상 종료합니다.

#### 무엇을 받나요

| 파일 | 받는 경우 | 없을 때 |
| --- | --- | --- |
| `.pom` | 항상 | 실패 |
| `.module` | POM에 Gradle 메타데이터 표시(`published-with-gradle-metadata`)가 있을 때 | 실패 |
| `.jar` (필수) | `.module`에 그 JAR이 적혀 있을 때. `.module`이 없으면 `packaging`이 `jar`, `bundle`, `maven-plugin`일 때 | 실패 |
| `.jar` (선택) | `.module`이 있는데 JAR이 적혀 있지 않을 때, 또는 그 밖의 `packaging`일 때 | 경고 후 계속 |
| 받지 않음 | `packaging`이 `pom`일 때 (CSV 또는 POM 기준) | - |

- 파일은 Maven Central에서 먼저 찾고, **HTTP 404일 때만** Gradle 플러그인 포털에서 찾습니다.
- HTTP 429, 5xx, 연결 끊김·타임아웃 같은 일시적인 오류는 최대 3번까지 시도합니다(대기 2초, 4초. `Retry-After`가 있으면 그 값, 최대 30초).
- 인증 오류(401, 403), 네트워크 오류, TLS·인증서 오류, 로컬 파일 쓰기 오류는 "파일 없음"으로 취급하지 않고 실패로 처리합니다.
- 네트워크·TLS·로컬 파일 오류가 나면 나머지 항목도 같은 이유로 실패할 가능성이 높으므로 그 자리에서 멈춥니다. 파일 없음(404)이나 HTTP 오류는 나머지 항목을 계속 받은 뒤 마지막에 실패로 끝납니다.

#### 받은 파일 검사 (아티팩트 무결성)

모든 파일은 먼저 임시 파일로 받고, 아래 검사를 **모두** 통과해야 최종 위치로 옮깁니다. 하나라도 실패하면 그 파일은 저장하지 않고 `INVALID_ARTIFACT`(종료 코드 7)로 처리합니다. 검사는 `tools/ArtifactVerifier.java`(JDK 표준 라이브러리만 사용)가 하며 두 스크립트가 같은 검사기를 씁니다. 실행할 때마다 임시 폴더에 한 번 컴파일하고, 끝나면 지웁니다.

| 파일 | 검사 내용 | 걸러내는 예 |
| --- | --- | --- |
| `.jar` | ZIP 시그니처, 중앙 디렉터리(끝 레코드), **모든 항목을 실제로 풀어 CRC-32와 크기 비교** | 프록시가 준 HTML, 중간에서 잘린 파일, CRC가 깨진 파일 |
| `.pom` | 정상 XML 문서인지(끝까지 파싱), 루트가 `<project>`인지, 네임스페이스가 없거나 `http://maven.apache.org/POM/...`인지 | 잘린 XML, HTML, 다른 XML 문서 |
| `.module` | 정상 JSON(UTF-8) 객체인지(끝까지 파싱), `formatVersion` 문자열이 있는지 | 잘린 JSON, HTML |

- POM은 DTD(`<!DOCTYPE`)를 허용하지 않습니다. 외부 엔티티와 외부 DTD에 접근하지 않습니다. (Maven Central의 POM에는 DTD가 없습니다)
- 빈 파일은 모두 실패입니다.
- 이 검사는 "파일 형식이 온전한지"를 확인합니다. 내용이 진짜인지(서명)는 확인하지 않습니다. 저장소와의 연결은 TLS 인증서 검증으로 보호하며, 인증서 검증을 끄는 옵션은 없습니다.

#### 체크섬 (SHA-1)

Maven Central과 Gradle 플러그인 포털은 모든 파일에 `.sha1`과 `.md5`를 제공합니다. `.sha256`/`.sha512`는 일부 최근 아티팩트에만 있습니다(2026-12 확인: `spring-boot-3.3.13.jar`, 플러그인 포털의 마커 POM에는 없음). 그래서 이 도구는 **모든 파일에서 쓸 수 있는 `.sha1`** 로 확인합니다.

| 상황 | 처리 | 종료 코드 |
| --- | --- | --- |
| `.sha1`이 있고 일치 | 저장 | 0 |
| `.sha1`이 있고 불일치 | 저장하지 않음, `체크섬(SHA-1) 불일치` | 7 `INVALID_ARTIFACT` |
| `.sha1`이 없음 (HTTP 404) | 형식 검사만 하고 저장, `!! 체크섬 없음` 경고와 요약에 건수 표시 | 0 |
| `.sha1` 요청이 HTTP 오류 (401, 403, 재시도 후 5xx 등) | 저장하지 않음, `체크섬 요청 실패` | 3 `HTTP_ERROR` |
| `.sha1` 요청이 네트워크·TLS 오류 | 저장하지 않음, 그 자리에서 멈춤 | 4 / 5 |
| `.sha1` 내용이 SHA-1 값이 아님 (HTML 등) | 저장하지 않음, `체크섬 응답이 올바르지 않습니다` | 7 `INVALID_ARTIFACT` |

- 체크섬은 **파일을 받은 저장소에서만** 받습니다. Maven Central에서 받은 파일의 `.sha1`을 플러그인 포털에서 찾지 않습니다.
- `.sha1` 파일은 저장 폴더에 남기지 않습니다. (Nexus는 업로드할 때 체크섬을 다시 계산합니다)
- 파일마다 작은 요청(`.sha1`, 수십 바이트)이 하나씩 더 생깁니다. `boot3 -PwithSpringBoot`(파일 약 300개) 기준으로 요청 수가 약 두 배가 됩니다.
- `.sha1` 값은 `<해시>` 또는 `<해시>  <파일 경로>` 형식을 모두 받으며 대소문자를 구분하지 않습니다.

#### 임시 파일과 동시 실행 (저장 폴더 잠금)

- 실행할 때마다 임의의 실행 ID(영문·숫자 12자)를 만들고, 파일은 저장 폴더 바로 아래의 **이 실행 전용 임시 파일** `.jar-adder-<실행ID>.part`(체크섬은 `.jar-adder-<실행ID>.sha1.part`)에 받습니다. 임시 파일을 최종 파일 옆이 아니라 저장 폴더 바로 아래에 두는 것은 Windows의 260자 경로 제한(`LongPathsEnabled=0`) 때문입니다.
- 다운로드를 시작하기 전에 저장 폴더에 잠금 파일 `.jar-adder.lock`을 만듭니다. 파일이 **없을 때만 만드는** 방식(Bash: `noclobber`/`O_EXCL`, PowerShell: `FileMode.CreateNew`)이라 동시에 시작해도 한 실행만 잠금을 얻습니다. PowerShell과 Bash가 같은 잠금 파일을 쓰므로 둘을 섞어 실행해도 같습니다.
- 잠금을 얻지 못하면 아무것도 받지 않고 `이 저장 폴더는 다른 다운로드가 사용 중입니다 [LOCAL_IO_ERROR]`와 잠금 정보를 출력한 뒤 **종료 코드 6**으로 끝납니다. 기다렸다가 다시 시도하지 않습니다.
- **저장 폴더가 다르면 동시에 실행할 수 있습니다.** (예: `stash/boot2`와 `stash/boot3`)
- 정상 종료, 오류 종료, Ctrl+C(Bash는 INT/TERM/HUP 포함)로 끝나면 **이 실행의** 임시 파일과 잠금만 지웁니다. 잠금 파일 안의 `run_id`가 자기 것일 때만 지웁니다.
- 잠금을 얻은 뒤에는 이전 실행이 남긴 임시 파일(`.jar-adder-<영문·숫자>.part`, `.jar-adder-<영문·숫자>.sha1.part`, 저장 폴더 바로 아래만)을 지우고 `이전 실행이 남긴 임시 파일을 지웠습니다`로 알립니다. 잠금이 있으면 같은 폴더를 쓰는 다른 실행이 없으므로 안전합니다. 이름 형식이 다른 파일은 건드리지 않습니다.
- 예전 버전이 쓰던 `.download.part`는 그 버전이 실행 중일 수 있으므로 지우지 않고 `!! 예전 버전이 남긴 임시 파일이 있습니다`로 알립니다. 예전 버전이 실행 중이 아니면 직접 지우세요.
- 다운로드가 실패하면 이미 있던 같은 이름의 정상 파일은 그대로 둡니다. 형식 오류나 체크섬 불일치 파일로 덮어쓰지 않습니다.
- 같은 명령을 다시 실행하면 CSV의 모든 파일을 다시 받아 검사하고 덮어씁니다. 중간에 멈췄거나 일부 파일이 지워졌거나 손상됐어도, 다시 실행해 `== 다운로드 완료 ... ==`가 나오면 복구된 것입니다.

잠금 파일 예:

```
tool=spring-gradle-jar-adder
run_id=3f9c1a7b2e40
impl=ps1
pid=12345
host=MY-PC
started=2026-12-09T10:00:00Z
```

#### 비정상 종료 후 복구

프로세스 강제 종료(작업 관리자, `taskkill /F`, `kill -9`), 전원 차단, 터미널 강제 종료처럼 스크립트가 정리할 기회가 없으면 잠금 파일과 임시 파일이 남습니다. 이때 다시 실행하면 종료 코드 6으로 멈춥니다.

**잠금은 자동으로 풀지 않습니다.** PID가 지금 없더라도 다른 컴퓨터(공유 폴더)의 실행이거나 PID가 재사용됐을 수 있어, 잠금 파일의 정보만으로는 이전 실행이 끝났다고 판단할 수 없기 때문입니다. 아래 순서로 직접 복구하세요.

1. 오류 메시지에 출력된 잠금 정보의 `host`(컴퓨터 이름)에서, 이 저장 폴더로 실행 중인 `download_all`이 없는지 확인합니다.
   - Windows: 작업 관리자 또는 `Get-CimInstance Win32_Process | Where-Object CommandLine -match 'download_all'`
   - macOS / Linux: `ps -ef | grep download_all`
2. 실행 중인 것이 없으면 잠금 파일만 지웁니다.
   - Windows: `Remove-Item .\stash\boot3\.jar-adder.lock`
   - macOS / Linux: `rm ./stash/boot3/.jar-adder.lock`
3. 같은 명령을 다시 실행합니다. 남은 임시 파일(`.jar-adder-*.part`)은 이 실행이 정리합니다. 이전 실행이 받다 만 파일은 최종 파일명으로 남지 않으므로 지울 필요가 없습니다.

강제 종료된 실행은 시스템 임시 폴더(Windows `%TEMP%`, macOS/Linux `$TMPDIR` 또는 `/tmp`)에 검사기 컴파일 폴더(`jar-adder-<실행ID>` 또는 `jar-adder.XXXXXX`, 수십 KB)도 남깁니다. 저장 폴더 밖이므로 Nexus 반입물에는 섞이지 않으며, 지워도 됩니다.

#### 끝나면 나오는 요약

```
== 요약 ==
  CSV 행: 133건 (빈 줄 제외) / 유효 좌표: 133건 / 중복 제거: 0건
  받은 파일: POM 133건, JAR 49건 (pom 전용 생략 84건), module 34건
  선택 아티팩트 없음: 0건 / 실패: 0건
  체크섬(SHA-1): 일치 182건 / 저장소에 없음 0건
  저장 경로: C:\work\spring-gradle-jar-adder\stash\boot3
  상태: SUCCESS
== 다운로드 완료: 133건 -> C:\work\spring-gradle-jar-adder\stash\boot3 ==
```

저장 경로는 절대 경로로 출력됩니다(macOS/Linux는 `/Users/...` 같은 형식). 실패하면 `상태: FAILURE (...)`와 `== 다운로드 실패 ... ==`, 실패한 파일 목록이 출력되고 `== 다운로드 완료 ==`는 출력되지 않습니다.

#### 종료 코드

| 코드 | 이름 | 의미 |
| ---: | --- | --- |
| 0 | `SUCCESS` | 필요한 파일을 모두 받음 (선택 아티팩트 없음, 체크섬 없음 경고는 있을 수 있음) |
| 1 | `INPUT_ERROR` | 인자, CSV 경로, 헤더, 좌표, 설정 값이 잘못됨, 또는 JDK 17+를 찾지 못함. 아무것도 받지 않음 |
| 2 | `NOT_FOUND` | 필수 파일이 Maven Central과 플러그인 포털 어디에도 없음 (HTTP 404) |
| 3 | `HTTP_ERROR` | 401, 403, 재시도 후에도 계속된 429, 5xx 등 (`.sha1` 요청 포함) |
| 4 | `NETWORK_ERROR` | DNS 오류, 연결 실패, 연결 끊김, 타임아웃, 전송 중단 (`.sha1` 요청 포함) |
| 5 | `TLS_ERROR` | TLS 연결이나 인증서 검증 실패 |
| 6 | `LOCAL_IO_ERROR` | 폴더 생성, 파일 쓰기, 파일 이동 실패 (권한, 디스크 공간 등), **저장 폴더 잠금 충돌** (다른 실행이 사용 중이거나 이전 실행의 잠금이 남음) |
| 7 | `INVALID_ARTIFACT` | 받은 파일의 형식이 온전하지 않음 (HTML, 잘린 파일, CRC 오류, 잘린 XML/JSON), **체크섬 불일치**, 잘못된 체크섬 응답 |

실패가 여러 건이면 처음 발생한 실패의 코드로 끝납니다.

## 왜 Spring Boot 버전별로 나눴나요?

같은 라이브러리를 적어도 Spring Boot 버전에 따라 실제로 내려받는 버전이 달라지기 때문입니다.

- Spring Boot의 BOM이 전이 의존성의 버전을 결정합니다.
- 버전에 따라 써야 하는 아티팩트 자체가 다른 경우가 있습니다. 예를 들어 springdoc은 Spring Boot 버전에 따라 다음 아티팩트를 씁니다. (예시입니다. `boot2`에는 기본으로 적혀 있지 않습니다)

| 모듈 | springdoc 아티팩트 |
| --- | --- |
| `boot2` | `springdoc-openapi-ui:1.8.0` |
| `boot3` | `springdoc-openapi-starter-webmvc-ui:2.6.0` |
| `boot4` | `springdoc-openapi-starter-webmvc-ui:3.2.1` |

## 프로젝트 구조

```
├── boot2/build.gradle.kts          # Spring Boot 2.x 의존성 선언
├── boot3/build.gradle.kts          # Spring Boot 3.x 의존성 선언
├── boot4/build.gradle.kts          # Spring Boot 4.x 의존성 선언
├── gradle/export-deps.gradle.kts   # exportDepsWithPackaging 태스크 (모든 모듈 공용)
├── download_all.ps1                # 다운로드 스크립트 (Windows)
├── download_all.sh                 # 다운로드 스크립트 (macOS / Linux)
├── tools/ArtifactVerifier.java     # 받은 파일의 형식·체크섬 검사기 (두 스크립트가 함께 사용)
├── tests/download/run_tests.py     # 다운로드 스크립트 오류 처리 테스트
└── stash/                          # 다운로드 결과
```

## 테스트

다운로드 스크립트의 오류 처리는 로컬 테스트 서버로 확인합니다. 외부 저장소에 접속하지 않고, 운영체제의 네트워크 설정도 바꾸지 않습니다.

```bash
python3 tests/download/run_tests.py              # macOS / Linux: download_all.sh
python tests\download\run_tests.py               # Windows: download_all.ps1 과 download_all.sh(Git Bash) 모두
```

Python 3.8 이상, JDK 17 이상(`JAVA_HOME` 또는 `--java-home`), curl이 필요하고, TLS 케이스에는 `openssl`이 필요합니다(없으면 SKIP). Windows에서는 PowerShell과 Git Bash를 섞어 같은 저장 폴더 잠금이 서로 막히는지도 확인합니다(다른 구현이 없는 macOS/Linux에서는 그 케이스만 SKIP). PowerShell 7은 `--impl pwsh`로 실행합니다.

케이스는 65개입니다. 오류 처리(HTTP, 네트워크, TLS, 로컬 파일), CSV 검증, 필수/선택 아티팩트, 동시 실행과 잠금(같은 폴더, 다른 폴더, PowerShell↔Bash, 동시 시작 경쟁, 잔존 잠금, 강제 종료 후 복구, 잔존 임시 파일), 형식 검사(잘린 JAR, CRC 오류, 잘린 XML/JSON, HTML), 체크섬(일치, 불일치, 없음, 요청 오류, 잘못된 응답), 긴 경로를 확인합니다. 모든 케이스에서 끝난 뒤 임시 파일, 잠금 파일, 검사기 임시 폴더가 남지 않았는지도 확인합니다.

테스트는 아래 환경 변수로 저장소 주소와 대기 시간을 바꿉니다. **테스트 전용**이며 일반 사용에서는 지정하지 않습니다.

| 환경 변수 | 의미 |
| --- | --- |
| `JAR_ADDER_REPOS` | 공백으로 구분한 저장소 주소 목록 (기본: Maven Central, 플러그인 포털) |
| `JAR_ADDER_TIMEOUT_SEC` | 연결/응답 대기 시간 (기본 30초) |
| `JAR_ADDER_RETRY_DELAY_SEC` | 재시도 대기 기본값 (기본 2초) |
| `JAR_ADDER_RUN_ID` | 실행 ID 고정 (영문·숫자 1~32자, 기본: 실행마다 임의 값) |

## 문제 해결

| 증상 | 원인과 해결 |
| --- | --- |
| `No matching variant of ... spring-boot-gradle-plugin` | `JAVA_HOME`이 17 미만입니다. 17 이상으로 바꾸세요. |
| `PKIX path building failed`, `Connection timed out` | 프록시나 사내 인증서 때문에 외부 저장소 접속이 막혔습니다. |
| `이 시스템에서 스크립트를 실행할 수 없으므로 ...` | PowerShell 실행 정책입니다. `powershell -ExecutionPolicy Bypass -File .\download_all.ps1 boot3`으로 실행하세요. |
| `CSV 파일이 없습니다` | 목록 추출(`exportDepsWithPackaging`)을 먼저 실행하세요. |
| `CSV 에 잘못된 행이 있어 다운로드를 시작하지 않았습니다` | 출력된 행 번호의 값을 고치세요. |
| `POM 을 읽지 못해 jar 로 기록한 항목` 경고 | POM 조회에 실패했습니다. 네트워크 연결을 확인하고 다시 추출하세요. |
| `!! 실패 [NOT_FOUND] ...` | 해당 파일이 Maven Central과 플러그인 포털 어디에도 없습니다. 사설 저장소의 라이브러리라면 직접 반입해야 합니다. |
| `!! 실패 [HTTP_ERROR] ... (HTTP 401/403)` | 프록시 인증이나 접근 제한입니다. 네트워크 담당자에게 확인하세요. |
| `!! 실패 [NETWORK_ERROR]`, `[TLS_ERROR]` | 네트워크 연결, 프록시, 사내 인증서를 확인하고 다시 실행하세요. |
| `!! 실패 [LOCAL_IO_ERROR]` | 저장 폴더의 권한, 디스크 공간, 같은 이름의 폴더가 있는지 확인하세요. |
| `!! 실패 [INVALID_ARTIFACT] ... 형식이 아닙니다` | 받은 파일이 온전한 POM/JAR/`.module`이 아닙니다. 프록시가 로그인 페이지 등을 돌려주는지, 전송 중 손상되지 않았는지 확인하고 다시 실행하세요. |
| `!! 실패 [INVALID_ARTIFACT] 체크섬(SHA-1) 불일치` | 받은 파일이 저장소의 `.sha1`과 다릅니다. 파일은 저장하지 않았습니다. 프록시·캐시 서버를 확인하고 다시 실행하세요. 계속되면 네트워크 담당자에게 확인하세요. |
| `!! 체크섬 없음` | 저장소에 `.sha1`이 없어 형식 검사만 했습니다. 종료 코드는 0입니다. |
| `이 저장 폴더는 다른 다운로드가 사용 중입니다 [LOCAL_IO_ERROR]` | 같은 저장 폴더로 다른 다운로드가 실행 중입니다. 끝난 뒤 다시 실행하거나 다른 저장 폴더를 지정하세요. 실행 중인 것이 없다면 [비정상 종료 후 복구](#비정상-종료-후-복구)를 따르세요. |
| `javac/java 를 찾지 못했습니다`, `검증기를 컴파일하지 못했습니다` | `JAVA_HOME`을 JDK 17 이상(JRE 아님)으로 지정하세요. |
| `!! 선택 아티팩트 없음` | 저장소에 JAR이 없는 아티팩트입니다. 빌드에 필요 없는 경우가 대부분이며 종료 코드는 0입니다. |
| 폐쇄망에서 플러그인이나 BOM을 `Could not find ...` | Nexus에 Spring Boot 기본 구성이 없습니다. `-PwithSpringBoot`로 다시 추출해 반입하세요. |
| 폐쇄망에서 라이브러리를 `Could not find ...` | `stash/` 일부만 올렸거나, 추출 후 `dependencies`가 바뀌었거나, 다운로드가 실패한 폴더를 올렸습니다. 다시 추출·다운로드해 전체를 올리세요. |
| 폐쇄망 Spring Boot 2.7 프로젝트에서 `bootJar`가 `NoSuchMethodError` | 프로젝트의 Gradle이 Spring Boot 2.7 지원 범위 밖입니다. [폐쇄망 프로젝트의 Gradle 버전](#폐쇄망-프로젝트의-gradle-버전)을 참고하세요. |

---

Created by **koboolean** · [GitHub](https://github.com/used-comp-koboolean/spring-gradle-jar-adder)
