import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import org.jetbrains.kotlin.gradle.dsl.KotlinVersion

plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.vanniktech.publish)
}

// The blocks add-on for Clikgate Engage: the Question and Reveal blocks of in-app messages. It is published by
// itself as com.clikgate:clikgate-engage-blocks, always with the same version as Clikgate Engage, and it works with
// exactly that Clikgate Engage. An app that doesn't add it carries none of it, and is never sent a message with one
// of the two blocks.
val engageVersion: String = Properties().also { p ->
    file("../clikgate-messages/gradle.properties").inputStream().use { p.load(it) }
}.getProperty("ENGAGE_VERSION_NAME")

android {
    namespace = "com.clikgate.messages.blocks"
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
        )
    }
}

// The add-on is part of Clikgate Engage in all but packaging: it is compiled as a friend of it, so it uses the
// renderer's own layout engine, views and safety layer without any of them becoming part of the public API.
tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinCompile>().configureEach {
    friendPaths.from(libraries.filter { it.path.contains("/clikgate-messages/") })
}

dependencies {
    api(project(":clikgate-messages"))
}

mavenPublishing {
    publishToMavenCentral(automaticRelease = false)
    if (providers.gradleProperty("signingInMemoryKey").isPresent) {
        signAllPublications()
    }
    coordinates("com.clikgate", "clikgate-engage-blocks", engageVersion)
}

// The same rules as Clikgate Engage's own sources: nothing here runs code from a message, logs outside the module's
// logger, starts a thread or builds a view that isn't guarded. Part of `check`.
val checkBlockSafetyRules by tasks.registering {
    group = "verification"
    description = "Fails if the blocks add-on uses a forbidden call or an unguarded view."
    val sources = fileTree("src/main") { include("**/*.kt") }
    inputs.files(sources)
    doLast {
        val rules: List<Triple<String, Regex, Set<String>>> = listOf(
            Triple("a web view", Regex("""\bWebView\b|\bloadUrl\("""), emptySet()),
            Triple("code loading", Regex("""ClassLoader|ScriptEngine|getRuntime\(\)|ProcessBuilder|System\.load|Class\.forName|getDeclared|setAccessible"""), emptySet()),
            Triple("logging", Regex("""android\.util\.Log|\bLog\.[vdiwe]\(|MsgLog|printStackTrace|System\.(out|err)|println\("""), emptySet()),
            Triple("its own threads", Regex("""\bThread\(|Executors\.|\bAsyncTask\b|\bTimer\(|\bHandler\(|Thread\.sleep"""), emptySet()),
            Triple("the network or the disk", Regex("""HttpURLConnection|openConnection\(|\bSocket\(|okhttp|\bFile\(|getSharedPreferences|openFileOutput"""), emptySet()),
            Triple("image decoding", Regex("""BitmapFactory|ImageDecoder"""), emptySet()),
            Triple("starting a screen", Regex("""startActivity|startService|sendBroadcast|PendingIntent"""), emptySet()),
            Triple("text sized by the system", Regex("""COMPLEX_UNIT_SP|scaledDensity|\.fontScale\b"""), emptySet()),
            // The one text field a message has is the short answer's, guarded in AnswerField.kt
            Triple(
                "a platform view that isn't guarded",
                Regex("""(?<![A-Za-z0-9_.])(TextView|ImageView|Button|ScrollView|LinearLayout|FrameLayout|RelativeLayout|View|ViewGroup)\("""),
                emptySet(),
            ),
            Triple("a text field", Regex("""(?<![A-Za-z0-9_.])EditText\("""), setOf("AnswerField.kt")),
            Triple("a hint of what is typed", Regex("""setAutofillHints|AUTOFILL_HINT|TYPE_TEXT_VARIATION_(EMAIL|PERSON|POSTAL|PASSWORD|PHONETIC)|TYPE_CLASS_PHONE"""), emptySet()),
            Triple("a window of its own", Regex("""\bAlertDialog\b|\bDialog\(|\bPopupWindow\b|\bToast\b"""), emptySet()),
        )
        val problems = ArrayList<String>()
        // A view's own entry points and a listener handed to the system run inside the guard from their first statement
        val guarded = Regex("""\bGuard\.(main|mainDo|run|runDo)\(|\bMessageThreads\.(onMain|postMain|onState)\b""")
        val entry = Regex("""^\s*override fun ((?:on|dispatch|perform)[A-Z]\w*|draw)\(""")
        val before = Regex("""^(return )?super\.\w+\(.*\)$""")
        for (file in sources.files) {
            val lines = file.readLines()
            lines.forEachIndexed { i, line ->
                val trimmed = line.trim()
                if (trimmed.startsWith("*") || trimmed.startsWith("//") || trimmed.startsWith("/*")) return@forEachIndexed
                val code = line.substringBefore(" // ")
                for ((what, pattern, allowed) in rules) {
                    if (file.name !in allowed && pattern.containsMatchIn(code)) problems += "${file.name}:${i + 1}: $what"
                }
                if (entry.containsMatchIn(line)) {
                    // One line, or a body: the first statement that isn't the platform's own must be guarded
                    val body = if (line.trimEnd().endsWith("{")) lines.drop(i + 1).map { it.trim() }.firstOrNull { it.isNotEmpty() && !before.matches(it) } ?: "" else line + (lines.getOrNull(i + 1) ?: "")
                    if (!guarded.containsMatchIn(body)) problems += "${file.name}:${i + 1}: runs code outside the guard"
                }
            }
        }
        check(problems.isEmpty()) { "Forbidden in the blocks add-on:\n" + problems.joinToString("\n") }
        logger.lifecycle("checkBlockSafetyRules: OK (${sources.files.size} sources, ${rules.size + 1} rules)")
    }
}

tasks.named("check") { dependsOn(checkBlockSafetyRules) }

tasks.withType<org.gradle.jvm.tasks.Jar>().matching { it.name.endsWith("SourcesJar") }.configureEach {
    duplicatesStrategy = DuplicatesStrategy.EXCLUDE
    eachFile { duplicatesStrategy = DuplicatesStrategy.EXCLUDE }
}
