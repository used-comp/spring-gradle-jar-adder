plugins {
    java
    id("org.springframework.boot") version "2.7.18"
    id("io.spring.dependency-management") version "1.1.7"
}

// 공통 설정(저장소, Java 버전)과 exportDepsWithPackaging 태스크
apply(from = rootProject.file("gradle/export-deps.gradle.kts"))

// 반입할 라이브러리를 여기에 적습니다.
dependencies {
    implementation("org.yaml:snakeyaml:2.2")
}
