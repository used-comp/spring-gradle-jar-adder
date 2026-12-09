# spring-gradle-jar-adder

폐쇄망 Nexus에 올릴 **JAR/POM을 한 번에 모아 주는 도구**입니다.
필요한 라이브러리를 적어 두면, 폐쇄망에서 Gradle 빌드에 필요한 파일(하위 의존성, 부모 POM, BOM, `.module` 포함)을 모두 내려받습니다.

## 준비물

- **JDK 17 이상** (목록 추출용 Gradle 실행에 필요)
- 외부망 접속: `repo1.maven.org`, `plugins.gradle.org`
- Windows PowerShell 5.1+ 또는 bash 3.2+ / curl
- Gradle은 포함된 Wrapper(9.9.3)를 사용하므로 설치할 필요가 없습니다.

## 사용법

### 1. 모듈 고르기

| 모듈 | Spring Boot |
| --- | --- |
| `boot2` | 2.7.18 |
| `boot3` | 3.3.13 |
| `boot4` | 4.2.0 |

### 2. 의존성 적기

`<모듈>/build.gradle.kts`의 `dependencies { }`에 폐쇄망 프로젝트의 의존성을 그대로 옮겨 적습니다. Spring Boot가 관리하는 라이브러리는 버전을 생략해도 됩니다.

```kotlin
dependencies {
    implementation("org.springframework.boot:spring-boot-starter-batch")
    implementation("org.springdoc:springdoc-openapi-starter-webmvc-ui:2.6.0")
    compileOnly("org.projectlombok:lombok")
    annotationProcessor("org.projectlombok:lombok")
}
```

### 3. 목록 추출 → 다운로드

```powershell
# Windows
.\gradlew.bat :boot3:exportDepsWithPackaging   # → boot3\build\deps-full.csv
.\download_all.ps1 boot3                       # → stash\boot3\
```

```bash
# macOS / Linux
./gradlew :boot3:exportDepsWithPackaging
./download_all.sh boot3
```

- Nexus에 Spring Boot 플러그인/BOM이 아직 없다면 추출할 때 `-PwithSpringBoot`를 붙이세요.
- 저장 폴더를 바꾸려면 두 번째 인자로 지정합니다: `.\download_all.ps1 boot3 .\stash\other`
- 실행 정책 오류가 나면: `powershell -ExecutionPolicy Bypass -File .\download_all.ps1 boot3`

### 4. Nexus에 올리기

`== 다운로드 완료 ... ==`로 끝났는지 확인한 뒤 `stash/boot3/` 폴더를 **통째로** 반입해 업로드합니다. 일부만 올리면 `Could not find ...` 오류가 납니다.

폐쇄망 프로젝트에서는 `pluginManagement`와 `repositories`를 모두 내부 Nexus로 바꿉니다.

## 참고

- 받은 파일은 간단한 형식 검사(JAR 시그니처, POM/`.module` 내용)를 통과해야 저장됩니다.
- 같은 저장 폴더로는 동시에 실행할 수 없습니다. 강제 종료 후 `다른 다운로드가 사용 중입니다` 오류가 나면, 실행 중인 다운로드가 없는지 확인하고 `<저장 폴더>/.jar-adder.lock`을 지운 뒤 다시 실행하세요.
- 폐쇄망 프로젝트의 Gradle 버전은 이 도구와 무관하며, 해당 Spring Boot 버전이 지원하는 Gradle을 써야 합니다. (예: Spring Boot 2.7 + Gradle 9는 `bootJar` 실패)

### 종료 코드

| 코드 | 의미 |
| ---: | --- |
| 0 | 성공 |
| 1 | 입력 오류 (인자, CSV) |
| 2 | 파일 없음 (404) |
| 3 | HTTP 오류 (401, 403, 5xx 등) |
| 4 | 네트워크 오류 |
| 5 | TLS 오류 |
| 6 | 로컬 파일 오류 / 저장 폴더 잠금 충돌 |
| 7 | 받은 파일 형식이 올바르지 않음 |

---

Created by **koboolean** · [GitHub](https://github.com/used-comp-koboolean/spring-gradle-jar-adder)
