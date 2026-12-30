import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import org.jetbrains.kotlin.gradle.dsl.KotlinVersion

plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.vanniktech.publish)
}

// The guidance add-on for Clikgate Engage: tooltips, spotlights and coach marks that point at the elements an app
// marks with a name (its anchors), drawn by Clikgate Engage's own renderer and checked with the organisation's own
// keys like every in-app message. Published by itself as com.clikgate:clikgate-engage-guidance, always with the same
// version as Clikgate Engage, and it works with exactly that Clikgate Engage. An app that doesn't add it carries none
// of it, and is never sent a guidance message. Widgets need no add-on: they are Clikgate Engage's places.
val engageVersion: String = Properties().also { p ->
    file("../clikgate-messages/gradle.properties").inputStream().use { p.load(it) }
}.getProperty("ENGAGE_VERSION_NAME")

android {
    namespace = "com.clikgate.messages.guidance"
    compileSdk = 36

    defaultConfig {
        minSdk = 21
        consumerProguardFiles("consumer-rules.pro")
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

// Compiled as a friend of Clikgate Engage, so it uses Engage's signature check, renderer, limits and events without
// any of them becoming part of the public API.
tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinCompile>().configureEach {
    friendPaths.from(libraries.filter { it.path.contains("/clikgate-messages/") })
}

dependencies {
    api(project(":clikgate-messages"))
    // The Compose anchor (com.clikgate.messages.guidance.compose): used only by apps that already have Compose
    compileOnly(libs.compose.ui)

    testImplementation(libs.junit)
    testImplementation(libs.robolectric)
    testImplementation(libs.mockwebserver)
    testImplementation(libs.androidx.test.core)
    testImplementation(libs.compose.ui)
}

mavenPublishing {
    publishToMavenCentral(automaticRelease = false)
    if (providers.gradleProperty("signingInMemoryKey").isPresent) {
        signAllPublications()
    }
    coordinates("com.clikgate", "clikgate-engage-guidance", engageVersion)
}

// Nothing here runs code from a message, logs, opens a web view or reads what is on screen (no text, no pixels, no
// view tree beyond the views the app marked or its finders named). Part of `check`.
val checkGuidanceSafetyRules by tasks.registering {
    group = "verification"
    description = "Fails if the guidance add-on uses a forbidden call."
    val sources = fileTree("src/main") { include("**/*.kt") }
    inputs.files(sources)
    doLast {
        val rules: List<Triple<String, Regex, Set<String>>> = listOf(
            Triple("a web view", Regex("""\bWebView\b|\bloadUrl\("""), emptySet()),
            Triple("code loading", Regex("""ClassLoader|ScriptEngine|getRuntime\(\)|ProcessBuilder|System\.load|Class\.forName|getDeclared|setAccessible"""), emptySet()),
            Triple("logging", Regex("""android\.util\.Log|\bLog\.[vdiwe]\(|printStackTrace|System\.(out|err)|println\("""), emptySet()),
            Triple("its own threads", Regex("""\bThread\(|Executors\.|\bAsyncTask\b|\bTimer\(|Thread\.sleep"""), emptySet()),
            // One thread of its own for work that waits on the network, so Clikgate Engage's work threads stay free
            Triple("a thread of its own", Regex("""\bHandlerThread\b"""), setOf("Lane.kt")),
            // One file talks to the network
            Triple("the network", Regex("""HttpURLConnection|openConnection\(|\bSocket\(|okhttp"""), setOf("Net.kt")),
            Triple("image decoding", Regex("""BitmapFactory|ImageDecoder"""), emptySet()),
            Triple("reading the screen", Regex("""drawToBitmap|PixelCopy|getDrawingCache|\.getText\(\)|\.text\b.*TextView|contentDescription\s*\)|\.getContentDescription"""), emptySet()),
            Triple("walking the view tree", Regex("""getChildAt\(|childCount"""), emptySet()),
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
        check(problems.isEmpty()) { "Forbidden in the guidance add-on:\n" + problems.joinToString("\n") }
        logger.lifecycle("checkGuidanceSafetyRules: OK (${sources.files.size} sources, ${rules.size} rules)")
    }
}

tasks.named("check") { dependsOn(checkGuidanceSafetyRules) }

tasks.withType<org.gradle.jvm.tasks.Jar>().matching { it.name.endsWith("SourcesJar") }.configureEach {
    duplicatesStrategy = DuplicatesStrategy.EXCLUDE
    eachFile { duplicatesStrategy = DuplicatesStrategy.EXCLUDE }
}
