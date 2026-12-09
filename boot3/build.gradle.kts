plugins {
    java
    id("org.springframework.boot") version "3.3.13"
    id("io.spring.dependency-management") version "1.1.7"
}

// 공통 설정(저장소, Java 버전)과 exportDepsWithPackaging 태스크
apply(from = rootProject.file("gradle/export-deps.gradle.kts"))

// 반입할 라이브러리를 여기에 적습니다.
dependencies {
    implementation("org.springdoc:springdoc-openapi-starter-webmvc-ui:2.6.0")
    implementation("org.springframework.boot:spring-boot-starter-batch")
}
