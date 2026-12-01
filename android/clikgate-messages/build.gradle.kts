import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import org.jetbrains.kotlin.gradle.dsl.KotlinVersion

plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.kotlin.android)
    // For the Compose layer only (com.clikgate.messages.compose), compiled against Compose with compileOnly
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.vanniktech.publish)
}

// The in-app message module. It publishes the full SDK, com.clikgate:clikgate-android: this module's classes plus
// a dependency on the core SDK (com.clikgate:clikgate-android-core, project :clikgate). The core never depends on
// this module, and nothing here changes what the core artifact contains (scripts/check_core_unchanged.sh).
val sdkVersion = providers.gradleProperty("VERSION_NAME").get()

android {
    namespace = "com.clikgate.messages"
    compileSdk = 36

    defaultConfig {
        minSdk = 21
        consumerProguardFiles("consumer-rules.pro")
    }

    buildTypes {
        release {
            // Libraries are shrunk by the consuming app (consumer-rules.pro ships with the AAR).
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
                // Robolectric with real graphics (image decoding, text measuring) needs more than the default heap.
                it.maxHeapSize = "1g"
                it.systemProperty("robolectric.graphicsMode", "NATIVE")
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
    // Same as the core: the published POM asks for a kotlin-stdlib that apps on Kotlin 1.9 can read.
    coreLibrariesVersion = "1.9.24"
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_11)
        apiVersion.set(KotlinVersion.KOTLIN_1_9)
        languageVersion.set(KotlinVersion.KOTLIN_1_9)
        freeCompilerArgs.addAll(
            "-Xjvm-default=all",
            // Size: no generated null checks on parameters and calls (every entry point is guarded anyway).
            "-Xno-param-assertions",
            "-Xno-call-assertions",
            "-Xno-receiver-assertions",
            // Size: lambdas and functional-interface objects without a class file each
            "-Xlambdas=indy",
            "-Xsam-conversions=indy",
            // The core's API for Clikgate's own packages (the request context)
            "-opt-in=com.clikgate.ClikgateInternalApi",
        )
    }
}

dependencies {
    // The core SDK: apps that depend on the full SDK get every core API with it.
    api(project(":clikgate"))
    implementation(libs.androidx.core)
    // The Compose layer: used only by apps that already have Compose, never added to an app (checkNoForcedExtras)
    compileOnly(libs.compose.runtime)
    compileOnly(libs.compose.ui)
    compileOnly(libs.compose.material3)

    testImplementation(libs.junit)
    testImplementation(libs.compose.ui)
    testImplementation(libs.compose.material3)
    testImplementation(libs.activity.compose)
    testImplementation(libs.robolectric)
    testImplementation(libs.mockwebserver)
    testImplementation(libs.androidx.test.core)
}

mavenPublishing {
    publishToMavenCentral(automaticRelease = false)
    if (providers.gradleProperty("signingInMemoryKey").isPresent) {
        signAllPublications()
    }
    coordinates("com.clikgate", "clikgate-android", sdkVersion)
}

// ------------------------------------------------------------------------------------------------ build checks

// The message module never forces extras on an app: no Jetpack Compose, no image-loading library, no new
// permission, component or provider. Part of `check`.
val checkNoForcedExtras by tasks.registering {
    group = "verification"
    description = "Fails if the message module pulls in Compose or an image library, or adds permissions or components."
    val runtime = configurations.named("releaseRuntimeClasspath")
    val modules = runtime.map { c ->
        c.incoming.resolutionResult.allComponents.mapNotNull { it.moduleVersion?.let { m -> "${m.group}:${m.name}" } }
    }
    val manifest = layout.projectDirectory.file("src/main/AndroidManifest.xml")
    inputs.property("modules", modules)
    inputs.file(manifest)
    doLast {
        val banned = listOf(
            "androidx.compose", "com.github.bumptech.glide", "io.coil-kt", "com.squareup.picasso",
            "com.facebook.fresco", "com.airbnb.android",
        )
        val found = modules.get().filter { m -> banned.any { m.startsWith(it) } }
        check(found.isEmpty()) { "The message module must not depend on: $found" }
        val text = manifest.asFile.readText()
        val tags = listOf("<uses-permission", "<provider", "<service", "<receiver", "<activity", "<uses-feature")
        val added = tags.filter { text.contains(it) }
        check(added.isEmpty()) { "The message module's manifest must stay empty, found: $added" }
        logger.lifecycle("checkNoForcedExtras: OK (${modules.get().size} runtime modules)")
    }
}

// Message content is data, never code, and every way into the app goes through the safety layer. Nothing here may
// run downloaded code, show web content, log outside the module's own logger, start its own threads, open the
// network or the disk except through the one class that does it safely, or build a view that isn't guarded.
// Part of `check`.
val checkMessageSafetyRules by tasks.registering {
    group = "verification"
    description = "Fails if message sources use web views, code loading, raw logging, raw views or other forbidden calls."
    val sources = fileTree("src/main") { include("**/*.kt", "**/*.java") }
    inputs.files(sources)
    doLast {
        // What may not be used, and the only files that may (by name)
        val rules: List<Triple<String, Regex, Set<String>>> = listOf(
            // No code execution, no web content
            Triple("a web view", Regex("""\bWebView\b|\bloadUrl\("""), emptySet()),
            Triple("code loading", Regex("""DexClassLoader|PathClassLoader|ScriptEngine|getRuntime\(\)\.(exec|load)|ProcessBuilder|System\.load(Library)?\(|Class\.forName"""), emptySet()),
            Triple("reflection into other code", Regex("""getDeclaredField|getDeclaredMethod|isAccessible|setAccessible"""), setOf("CoreBridge.kt")),
            // Logs carry ids, sites and reason codes only
            Triple("logging outside MsgLog", Regex("""android\.util\.Log|\bLog\.[vdiwe]\(|printStackTrace|System\.(out|err)"""), setOf("MsgLog.kt")),
            // Only drawing runs on the main thread; nothing blocks a thread on purpose
            Triple("its own threads", Regex("""\bThread\(|Executors\.|\bAsyncTask\b|\bTimer\("""), setOf("MessageThreads.kt")),
            Triple("its own main-thread handler", Regex("""\bHandler\("""), setOf("MessageThreads.kt")),
            Triple("sleeping", Regex("""Thread\.sleep|SystemClock\.sleep"""), emptySet()),
            // One way to the network, one decoder, one way to start a screen, no shared preferences
            Triple("the network outside MessageHttp", Regex("""HttpURLConnection|openConnection\(|\bSocket\(|okhttp"""), setOf("MessageHttp.kt")),
            Triple("image decoding outside ImageDecoder", Regex("""BitmapFactory|android\.graphics\.ImageDecoder|ImageDecoder\.createSource|decodeBitmap\(|decodeDrawable\("""), setOf("ImageDecoder.kt")),
            Triple("starting a screen outside ActionLauncher", Regex("""startActivity|startService|sendBroadcast|PendingIntent"""), setOf("ActionLauncher.kt")),
            Triple("shared preferences", Regex("""getSharedPreferences|PreferenceManager"""), emptySet()),
            // Message text is sized in pixels by the layout engine: never by the system's own text scaling
            Triple("text sized in sp", Regex("""COMPLEX_UNIT_SP|scaledDensity|\.fontScale\b"""), setOf("GuardedViews.kt", "BlockComponent.kt")),
            // Views a message is built from are the guarded ones
            Triple(
                "a platform view that isn't guarded",
                Regex("""(?<![A-Za-z0-9_.])(TextView|ImageView|Button|ScrollView|HorizontalScrollView|LinearLayout|FrameLayout|RelativeLayout|RecyclerView|ViewPager|ViewPager2|ComposeView)\("""),
                setOf("GuardedViews.kt"),
            ),
            // Messages never take typing and never open a window of their own. The one exception is the developer's
            // pairing screen, which exists in debuggable builds only
            Triple("a text field", Regex("""(?<![A-Za-z0-9_.])EditText\("""), setOf("GuardedViews.kt", "PairingEntry.kt")),
            Triple(
                "a window or dialog of its own",
                Regex("""\bAlertDialog\b|\bDialog\(|\bPopupWindow\b|\bDialogFragment\b|TYPE_APPLICATION_OVERLAY|\bToast\b"""),
                setOf("PairingEntry.kt"),
            ),
        )
        val problems = ArrayList<String>()
        for (file in sources.files) {
            var inComment = false
            file.readLines().forEachIndexed { i, line ->
                val trimmed = line.trim()
                if (trimmed.startsWith("/*")) inComment = true
                val code = if (inComment || trimmed.startsWith("*") || trimmed.startsWith("//")) "" else line.substringBefore(" // ")
                if (trimmed.endsWith("*/")) inComment = false
                if (code.isEmpty()) return@forEachIndexed
                for ((what, pattern, allowed) in rules) {
                    if (file.name !in allowed && pattern.containsMatchIn(code)) problems += "${file.name}:${i + 1}: $what"
                }
            }
        }
        // The system calls a view's and a listener's methods directly. Each of those runs message code inside the
        // guard from its first statement: an error anywhere else in it would be the app's crash.
        val guarded = Regex("""\bGuard\.(main|mainDo|run|runDo)\(|\bMessageThreads\.(onMain|postMain|onState|onWork|onNetwork)\b""")
        // What may stand before the guard: the platform's own method, the canvas's save, "this message has ended"
        val before = Regex("""^(return )?super\.\w+\(.*\)$|^val \w+ = canvas\.save\(\)$|^if \(session\?\.alive == false\) return( \w+)?$""")
        val viewClass = Regex("""\)\s*:\s*([\w.]*(View|ViewGroup|GuardedGroup))\(.*\{\s*$|\bActivityLifecycleCallbacks\b.*\{\s*$""")
        val entry = Regex("""^\s*(?:final )?override fun ((?:on|dispatch|perform|requestChild)[A-Z]\w*|draw|computeScroll)\(""")
        val listener = Regex("""\b\w*(?:Listener|Callback)\s*(?:\([^()]*\))?\s*\{""")
        val platformObject = Regex("""object\s*:\s*(?:android\.[\w.]+|AnimatorListenerAdapter|Animator\.\w+|ConnectivityManager\.\w+|ViewTreeObserver\.\w+|View\.\w+)\b""")
        fun indentOf(line: String) = line.length - line.trimStart().length
        fun statement(line: String) = line.trim().isNotEmpty() && !line.trim().startsWith("//") && !line.trim().startsWith("@")
        // The statements of the function at [at], up to the first one that is guarded: each must be allowed there
        fun unguarded(lines: List<String>, at: Int): Boolean {
            val head = lines[at]
            val depth = indentOf(head)
            if (!head.trimEnd().endsWith("{")) {
                // One line, or an expression on the next line: guarded, the platform's own, or nothing at all
                val text = head.substringAfter(")", "") + " " + (lines.getOrNull(at + 1)?.takeIf { indentOf(it) > depth } ?: "")
                return !(guarded.containsMatchIn(text) || text.contains("super.") || Regex("""\{\s*\}\s*$""").containsMatchIn(head))
            }
            var i = at + 1
            while (i < lines.size && !(lines[i].trim() == "}" && indentOf(lines[i]) == depth)) {
                val line = lines[i]
                if (statement(line) && indentOf(line) == depth + 4) {
                    if (guarded.containsMatchIn(line)) return false
                    if (!before.matches(line.trim())) return true
                }
                i++
            }
            return false
        }
        val callbacks = ArrayList<String>()
        var checked = 0
        for (file in sources.files.filter { it.name.endsWith(".kt") }) {
            val lines = file.readLines()
            lines.forEachIndexed { i, line ->
                val trimmed = line.trim()
                if (trimmed.startsWith("//") || trimmed.startsWith("*") || trimmed.startsWith("/*")) return@forEachIndexed
                // A view class (or the module's follower of the app's screens): its own entry points
                if (viewClass.containsMatchIn(line)) {
                    val depth = indentOf(line)
                    val group = line.contains("GuardedGroup(")
                    val drawn = Regex("""Message\w+View\(""").containsMatchIn(line)
                    var j = i + 1
                    while (j < lines.size && !(lines[j].trim() == "}" && indentOf(lines[j]) == depth)) {
                        val name = entry.find(lines[j])?.groupValues?.get(1)
                        if (name != null && indentOf(lines[j]) == depth + 4) {
                            // Reached only through a method the base class guards (the touch dispatch, the draw), or the module's own hook
                            val inside = name == "onGuardFailure" || (group && (name == "onInterceptTouchEvent" || name == "onTouchEvent")) ||
                                (drawn && name == "onDraw")
                            if (!inside) checked++
                            if (!inside && unguarded(lines, j)) callbacks += "${file.name}:${j + 1}: $name runs code outside the guard"
                        }
                        j++
                    }
                }
                // A listener handed to the system: guarded from its first statement. (A click listener is called by
                // the view's own performClick, which is guarded.)
                val declares = Regex("""\b(interface|class|object)\b""").containsMatchIn(line)
                if (listener.containsMatchIn(line) && !declares && !trimmed.startsWith(")") && !line.contains("setOnClickListener")) {
                    checked++
                    val rest = line.substring(listener.find(line)!!.range.last + 1)
                    val first = if (rest.contains("}") || guarded.containsMatchIn(rest)) rest else lines.drop(i + 1).firstOrNull { statement(it) } ?: ""
                    if (!guarded.containsMatchIn(first)) callbacks += "${file.name}:${i + 1}: a listener runs code outside the guard"
                }
                if (platformObject.containsMatchIn(line)) {
                    val depth = indentOf(line)
                    var j = i + 1
                    while (j < lines.size && indentOf(lines[j]) > depth) {
                        if (Regex("""^\s*override fun \w+\(""").containsMatchIn(lines[j])) {
                            checked++
                            if (unguarded(lines, j)) callbacks += "${file.name}:${j + 1}: a listener runs code outside the guard"
                        }
                        j++
                    }
                }
            }
        }
        check(problems.isEmpty() && callbacks.isEmpty()) {
            "Forbidden in the message module:\n" + (problems + callbacks).joinToString("\n")
        }
        logger.lifecycle("checkMessageSafetyRules: OK (${sources.files.size} sources, ${rules.size + 1} rules, $checked system callbacks guarded)")
    }
}

tasks.named("check") { dependsOn(checkNoForcedExtras, checkMessageSafetyRules) }

// A release without the manifest signing keys would never accept a manifest from Clikgate's API: in-app messages
// would silently never show. Publishing to Maven Central fails until the keys are in ManifestKeys.PINNED.
val checkManifestKeysPinned by tasks.registering {
    group = "verification"
    description = "Fails if no manifest signing key is pinned (run before a release)."
    val source = layout.projectDirectory.file("src/main/java/com/clikgate/messages/internal/gate/ManifestSeal.kt")
    inputs.file(source)
    doLast {
        val text = source.asFile.readText()
        val list = checkNotNull(Regex("""val PINNED: Map<String, String> = mapOf\(([^)]*)\)""").find(text)) {
            "ManifestKeys.PINNED not found in ${source.asFile.name}"
        }
        val keys = Regex(""""([^"]{1,40})"\s+to\s+"([A-Za-z0-9_-]{43})"""").findAll(list.groupValues[1]).toList()
        check(keys.isNotEmpty()) {
            "No manifest signing key is pinned. Add Clikgate's production key id and public key to ManifestKeys.PINNED before releasing."
        }
        logger.lifecycle("checkManifestKeysPinned: OK (${keys.size} pinned)")
    }
}
tasks.matching { it.name.contains("MavenCentral") }.configureEach { dependsOn(checkManifestKeysPinned) }

// The jars this module is compiled against and brings into an app, for the size measurement
// (android/scripts/check_size.sh).
val sizeClasspath by configurations.creating {
    isCanBeConsumed = false
    isCanBeResolved = true
    extendsFrom(configurations.getByName("api"), configurations.getByName("implementation"))
    attributes {
        attribute(Attribute.of("artifactType", String::class.java), "android-classes-jar")
        attribute(
            com.android.build.api.attributes.BuildTypeAttr.ATTRIBUTE,
            objects.named(com.android.build.api.attributes.BuildTypeAttr::class.java, "release"),
        )
        attribute(Usage.USAGE_ATTRIBUTE, objects.named(Usage::class.java, Usage.JAVA_RUNTIME))
    }
}
// The same for the core SDK alone (its classes and every library it brings into an app), so that the measurement can
// take one app from the other: what the full SDK adds is counted together with the library code it pulls in.
val coreSizeClasspath by configurations.creating {
    isCanBeConsumed = false
    isCanBeResolved = true
    attributes {
        attribute(Attribute.of("artifactType", String::class.java), "android-classes-jar")
        attribute(
            com.android.build.api.attributes.BuildTypeAttr.ATTRIBUTE,
            objects.named(com.android.build.api.attributes.BuildTypeAttr::class.java, "release"),
        )
        attribute(Usage.USAGE_ATTRIBUTE, objects.named(Usage::class.java, Usage.JAVA_RUNTIME))
    }
}
dependencies { coreSizeClasspath(project(":clikgate")) }
val copySizeClasspath by tasks.registering(Sync::class) {
    group = "verification"
    description = "Copies the release runtime jars next to the AAR, for the size measurement."
    from(sizeClasspath)
    into(layout.buildDirectory.dir("size-classpath"))
    duplicatesStrategy = DuplicatesStrategy.EXCLUDE
}
val copyCoreSizeClasspath by tasks.registering(Sync::class) {
    group = "verification"
    description = "Copies the core SDK's release runtime jars, for the size measurement."
    from(coreSizeClasspath)
    into(layout.buildDirectory.dir("size-classpath-core"))
    duplicatesStrategy = DuplicatesStrategy.EXCLUDE
}

// AGP puts src/main/java in both the Java and the Kotlin source sets, so the sources jar would list every file twice.
tasks.withType<org.gradle.jvm.tasks.Jar>().matching { it.name.endsWith("SourcesJar") }.configureEach {
    duplicatesStrategy = DuplicatesStrategy.EXCLUDE
    eachFile { duplicatesStrategy = DuplicatesStrategy.EXCLUDE }
}
