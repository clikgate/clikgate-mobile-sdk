import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import org.jetbrains.kotlin.gradle.dsl.KotlinVersion

plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.vanniktech.publish)
}

// The rich push add-on: draws the rich push designs a team makes in Clikgate (a big image with buttons, a countdown,
// a progress bar, a carousel) from a push's data, and checks each design's signature with the organisation's own keys
// first. It needs only the Clikgate SDK, so apps of every kind can add it (also those whose in-app messages are drawn
// by another framework). Published as com.clikgate:clikgate-rich-push-core, with versions of its own. An app that doesn't
// add it carries none of it, and Clikgate sends such an app its pushes as plain ones. Native Android apps use the
// add-on to Clikgate Engage (com.clikgate:clikgate-engage-rich-push) instead, which shares Engage's code and is smaller;
// this one is for apps that have the Clikgate SDK without native Clikgate Engage (Flutter).
val richPushVersion: String = Properties().also { p ->
    file("gradle.properties").inputStream().use { p.load(it) }
}.getProperty("RICH_PUSH_VERSION_NAME")

android {
    namespace = "com.clikgate.richpush"
    compileSdk = 36

    defaultConfig {
        minSdk = 21
        consumerProguardFiles("consumer-rules.pro")
        buildConfigField("String", "VERSION", "\"$richPushVersion\"")
    }

    buildFeatures {
        buildConfig = true
    }

    buildTypes {
        release {
            // Libraries are shrunk by the consuming app.
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    testOptions {
        unitTests {
            isIncludeAndroidResources = true
            isReturnDefaultValues = true
            all {
                it.maxHeapSize = "1g"
            }
        }
    }

    lint {
        abortOnError = true
        warningsAsErrors = false
    }
}

kotlin {
    explicitApi()
    coreLibrariesVersion = "1.9.24"
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_11)
        apiVersion.set(KotlinVersion.KOTLIN_1_9)
        languageVersion.set(KotlinVersion.KOTLIN_1_9)
        freeCompilerArgs.addAll(
            "-Xjvm-default=all",
            "-Xno-param-assertions",
            "-Xno-call-assertions",
            "-Xno-receiver-assertions",
            "-Xlambdas=indy",
            "-Xsam-conversions=indy",
            "-opt-in=com.clikgate.ClikgateInternalApi",
        )
    }
}


dependencies {
    api(project(":clikgate"))

    testImplementation(libs.junit)
    testImplementation(libs.robolectric)
    testImplementation(libs.mockwebserver)
    testImplementation(libs.androidx.test.core)
}

mavenPublishing {
    publishToMavenCentral(automaticRelease = false)
    if (providers.gradleProperty("signingInMemoryKey").isPresent) {
        signAllPublications()
    }
    coordinates("com.clikgate", "clikgate-rich-push-core", richPushVersion)
}

// Nothing here runs code from a push, logs, opens a web view or reads what is on screen. Part of `check`.
val checkRichPushSafetyRules by tasks.registering {
    group = "verification"
    description = "Fails if the rich push add-on uses a forbidden call."
    val sources = fileTree("src/main") { include("**/*.kt") }
    inputs.files(sources)
    doLast {
        val rules: List<Triple<String, Regex, Set<String>>> = listOf(
            Triple("a web view", Regex("""\bWebView\b|\bloadUrl\("""), emptySet()),
            Triple("code loading", Regex("""ClassLoader|ScriptEngine|getRuntime\(\)|ProcessBuilder|System\.load|Class\.forName"""), emptySet()),
            // One file reaches the Clikgate SDK's deep link dispatcher by name, as Clikgate Engage does
            Triple("reflection", Regex("""getDeclared|setAccessible|isAccessible"""), setOf("CoreBridge.kt")),
            Triple("logging", Regex("""android\.util\.Log|\bLog\.[vdiwe]\(|printStackTrace|System\.(out|err)|println\("""), emptySet()),
            // Its two threads (work and time limits) are made in one file
            Triple("its own threads", Regex("""Thread\(|Executors\.|\bAsyncTask\b|\bTimer\(|Thread\.sleep"""), setOf("Kit.kt")),
            // One file talks to the network, one decodes pictures
            Triple("the network", Regex("""HttpURLConnection|openConnection\(|\bSocket\(|okhttp"""), setOf("Net.kt")),
            Triple("image decoding", Regex("""BitmapFactory|ImageDecoder"""), setOf("Pictures.kt")),
            Triple("shared preferences", Regex("""getSharedPreferences"""), emptySet()),
            Triple("a window of its own", Regex("""\bAlertDialog\b|\bDialog\(|\bPopupWindow\b|\bToast\b"""), emptySet()),
        )
        val problems = ArrayList<String>()
        for (file in sources.files) {
            file.readLines().forEachIndexed { i, line ->
                val trimmed = line.trim()
                if (trimmed.startsWith("*") || trimmed.startsWith("//") || trimmed.startsWith("/*")) return@forEachIndexed
                val code = line.substringBefore(" // ")
                for ((what, pattern, allowed) in rules) {
                    if (file.name !in allowed && pattern.containsMatchIn(code)) problems += "${file.name}:${i + 1}: $what"
                }
            }
        }
        check(problems.isEmpty()) { "Forbidden in the rich push add-on:\n" + problems.joinToString("\n") }
        logger.lifecycle("checkRichPushSafetyRules: OK (${sources.files.size} sources, ${rules.size} rules)")
    }
}

tasks.named("check") { dependsOn(checkRichPushSafetyRules) }

tasks.withType<org.gradle.jvm.tasks.Jar>().matching { it.name.endsWith("SourcesJar") }.configureEach {
    duplicatesStrategy = DuplicatesStrategy.EXCLUDE
    eachFile { duplicatesStrategy = DuplicatesStrategy.EXCLUDE }
}
