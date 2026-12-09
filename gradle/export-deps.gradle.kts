import org.gradle.api.artifacts.component.ModuleComponentIdentifier
import org.w3c.dom.Element
import java.net.URL
import javax.xml.parsers.DocumentBuilderFactory

// 모든 모듈(boot2, boot3, boot4)이 apply(from = ...)로 불러오는 공통 스크립트입니다.
// 공통 설정과 exportDepsWithPackaging 태스크를 정의합니다.

repositories {
    mavenCentral()
}

configure<JavaPluginExtension> {
    toolchain { languageVersion.set(JavaLanguageVersion.of(17)) }
}

// POM 을 찾는 저장소. 앞에서부터 순서대로 시도합니다. (download_all.sh 의 BASES 와 같아야 합니다)
val pomRepos = listOf(
    "https://repo1.maven.org/maven2",
    "https://plugins.gradle.org/m2",
)

// CSV 의 usage 열 값
val USAGE_LIBRARY = "library"          // dependencies { } 에 적은 라이브러리와 그 하위 의존성
val USAGE_SPRING_BOOT = "spring-boot"  // Spring Boot 빌드 자체에 필요한 것 (플러그인, BOM)

class Entry(val packaging: String, val usage: String)

data class Gav(val group: String, val artifact: String, val version: String)

// POM 에서 이 태스크가 쓰는 부분만 담습니다. imports 는 ${...} 치환 전의 원본 값입니다.
class Pom(
    val packaging: String,
    val parent: Gav?,
    val properties: Map<String, String>,
    val imports: List<Gav>,
)

fun Element.children(name: String): List<Element> =
    (0 until childNodes.length)
        .map { childNodes.item(it) }
        .filterIsInstance<Element>()
        .filter { (it.localName ?: it.nodeName) == name }

fun Element.child(name: String): Element? = children(name).firstOrNull()

fun Element.text(name: String): String? = child(name)?.textContent?.trim()?.ifEmpty { null }

fun fetchPom(gav: Gav): ByteArray? {
    val path = "${gav.group.replace('.', '/')}/${gav.artifact}/${gav.version}/${gav.artifact}-${gav.version}.pom"
    for (repo in pomRepos) {
        try {
            return URL("$repo/$path").openConnection().apply {
                connectTimeout = 10000
                readTimeout = 10000
            }.getInputStream().use { it.readBytes() }
        } catch (_: Exception) {
            // 다음 저장소 시도
        }
    }
    return null
}

fun parsePom(bytes: ByteArray): Pom? = try {
    val factory = DocumentBuilderFactory.newInstance().apply { isNamespaceAware = true }
    val project = factory.newDocumentBuilder().parse(bytes.inputStream()).documentElement

    val parent = project.child("parent")?.let {
        Gav(
            it.text("groupId") ?: return@let null,
            it.text("artifactId") ?: return@let null,
            it.text("version") ?: return@let null,
        )
    }

    val properties = project.child("properties")
        ?.let { props ->
            (0 until props.childNodes.length)
                .map { props.childNodes.item(it) }
                .filterIsInstance<Element>()
                .associate { (it.localName ?: it.nodeName) to it.textContent.trim() }
        }
        ?: emptyMap()

    // <dependencyManagement> 안에서 <scope>import</scope> 로 가져오는 BOM
    val imports = project.child("dependencyManagement")?.child("dependencies")
        ?.children("dependency").orEmpty()
        .filter { it.text("scope") == "import" }
        .mapNotNull {
            Gav(
                it.text("groupId") ?: return@mapNotNull null,
                it.text("artifactId") ?: return@mapNotNull null,
                it.text("version") ?: return@mapNotNull null,
            )
        }

    Pom(project.text("packaging") ?: "jar", parent, properties, imports)
} catch (_: Exception) {
    null
}

// 출력: <module>/build/deps-full.csv
tasks.register("exportDepsWithPackaging") {
    group = "helper"
    description = "의존성 목록(전이 의존성, 부모 POM, import 된 BOM, 플러그인)을 packaging 과 함께 CSV 로 추출합니다"

    // 실행 시점에 project 를 쓰면 Gradle 10 에서 오류가 되므로 설정 시점에 읽어 둡니다.
    val withSpringBoot = project.hasProperty("withSpringBoot")
    // 주의: 이 스크립트 안의 buildscript 는 스크립트 자신의 것이므로 project.buildscript 를 씁니다.
    val pluginClasspath = project.buildscript.configurations.getByName("classpath")

    doLast {
        val out = layout.buildDirectory.file("deps-full.csv").get().asFile
        out.parentFile.mkdirs()

        val pomCache = mutableMapOf<Gav, Pom?>()
        fun pomOf(gav: Gav): Pom? = pomCache.getOrPut(gav) { fetchPom(gav)?.let(::parsePom) }

        // 부모 POM 의 properties 를 상속한 뒤 자기 것으로 덮어씁니다.
        fun propertiesOf(gav: Gav, depth: Int = 0): Map<String, String> {
            val pom = pomOf(gav) ?: return emptyMap()
            val inherited = pom.parent?.takeIf { depth < 20 }?.let { propertiesOf(it, depth + 1) }.orEmpty()
            return inherited + pom.properties
        }

        // ${...} 를 치환합니다. 끝까지 풀리지 않으면 null.
        fun interpolate(value: String, gav: Gav, props: Map<String, String>): String? {
            val builtIn = mapOf(
                "project.groupId" to gav.group, "pom.groupId" to gav.group, "groupId" to gav.group,
                "project.version" to gav.version, "pom.version" to gav.version, "version" to gav.version,
            )
            var result = value
            repeat(10) {
                if ("\${" !in result) return result
                result = Regex("""\$\{([^}]+)}""").replace(result) { m ->
                    val key = m.groupValues[1]
                    props[key] ?: builtIn[key] ?: m.value
                }
            }
            return result.takeIf { "\${" !in it }
        }

        fun componentsOf(conf: Configuration): List<Gav> =
            conf.incoming.resolutionResult.allComponents.mapNotNull { c ->
                (c.id as? ModuleComponentIdentifier)?.let { Gav(it.group, it.module, it.version) }
            }

        // 시작점에서 부모 POM 과 import 된 BOM 을 따라가며(BFS) 목록에 추가합니다.
        // 이미 목록에 있는 항목은 먼저 붙은 usage 를 유지합니다.
        val entries = sortedMapOf<Gav, Entry>(compareBy({ it.group }, { it.artifact }, { it.version }))
        val unresolved = mutableListOf<String>()

        fun expand(seeds: List<Gav>, usage: String) {
            val queue = ArrayDeque(seeds)
            while (queue.isNotEmpty()) {
                val gav = queue.removeFirst()
                if (gav in entries) continue

                val pom = pomOf(gav)
                entries[gav] = Entry(pom?.packaging ?: "jar", usage)
                if (pom == null) continue

                pom.parent?.let { queue += it }

                val props = propertiesOf(gav)
                pom.imports.forEach { raw ->
                    val g = interpolate(raw.group, gav, props)
                    val a = interpolate(raw.artifact, gav, props)
                    val v = interpolate(raw.version, gav, props)
                    if (g != null && a != null && v != null) {
                        queue += Gav(g, a, v)
                    } else {
                        unresolved += "${raw.group}:${raw.artifact}:${raw.version} (in ${gav.group}:${gav.artifact}:${gav.version})"
                    }
                }
            }
        }

        // ---- 1) library: dependencies { } 에 적은 라이브러리와 그 하위 의존성 ----
        // runtime 뿐 아니라 compileOnly, annotationProcessor, test 까지 모두

        expand(configurations.filter { it.isCanBeResolved }.flatMap { componentsOf(it) }, USAGE_LIBRARY)

        // ---- 2) spring-boot: Spring Boot 빌드 자체에 필요한 것 (-PwithSpringBoot) ----
        // Gradle 플러그인과 그 의존성(플러그인 마커 포함), 플러그인이 자동 적용하는 BOM.
        // Nexus 에 이미 올라가 있는 경우가 많아 기본은 제외합니다.
        // 1) 에서 이미 들어간 항목은 library 로 남습니다.

        if (withSpringBoot) {
            val plugins = componentsOf(pluginClasspath)
            val bootBoms = plugins
                .filter { it.group == "org.springframework.boot" && it.artifact == "spring-boot-gradle-plugin" }
                .map { Gav(it.group, "spring-boot-dependencies", it.version) }
            expand(plugins + bootBoms, USAGE_SPRING_BOOT)
        }

        // ---- 3) CSV 출력 ------------------------------------------------------

        out.printWriter().use { w ->
            w.println("group,artifact,version,packaging,usage")
            entries.forEach { (gav, e) ->
                w.println("${gav.group},${gav.artifact},${gav.version},${e.packaging},${e.usage}")
            }
        }

        val pomFailed = entries.keys.filter { pomCache[it] == null }
        if (pomFailed.isNotEmpty()) {
            logger.warn("POM 을 읽지 못해 jar 로 기록한 항목 ${pomFailed.size}건:")
            pomFailed.forEach { logger.warn("  ${it.group}:${it.artifact}:${it.version}") }
        }
        if (unresolved.isNotEmpty()) {
            logger.warn("버전을 해석하지 못해 건너뛴 BOM ${unresolved.size}건:")
            unresolved.forEach { logger.warn("  $it") }
        }
        val libraryCount = entries.values.count { it.usage == USAGE_LIBRARY }
        if (withSpringBoot) {
            println("추출 완료: ${entries.size}건 (라이브러리 ${libraryCount}건 + Spring Boot 기본 구성 ${entries.size - libraryCount}건) -> ${out.absolutePath}")
        } else {
            println("추출 완료: ${entries.size}건 (라이브러리만) -> ${out.absolutePath}")
            println("Spring Boot 기본 구성(플러그인, BOM)은 제외했습니다. 함께 받으려면 -PwithSpringBoot 를 붙여 다시 실행하세요.")
        }
    }
}
