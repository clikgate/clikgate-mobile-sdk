import java.io.ByteArrayOutputStream

plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

// The Android harness of Clikgate's preview service: draws render jobs with the SDK's own message renderer (the
// "views" and "compose" variants) on the JVM with Robolectric's real graphics, no emulator.
//   ./gradlew :preview-harness:harnessJar
//   java -jar preview-harness/build/libs/clikgate-preview-harness-all.jar describe
//   java -jar preview-harness/build/libs/clikgate-preview-harness-all.jar render --jobs <batch folder>
// Nothing here is published. The harness code is in src/test so that it runs with Robolectric's Android.

android {
    namespace = "com.clikgate.previewharness"
    compileSdk = 36
    defaultConfig { minSdk = 21 }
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
                it.systemProperty("robolectric.graphicsMode", "NATIVE")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_11)
        freeCompilerArgs.add("-opt-in=com.clikgate.ClikgateInternalApi")
    }
}

dependencies {
    testImplementation(project(":clikgate-messages"))
    testImplementation(libs.junit)
    testImplementation(libs.robolectric)
    testImplementation(libs.androidx.test.core)
    testImplementation(libs.compose.ui)
    testImplementation(libs.compose.material3)
    testImplementation(libs.activity.compose)
}

// The renderer version: the SDK version plus the commit, `.dirty` when what draws has changed since that commit
val rendererVersion = providers.provider {
    val sdk = providers.gradleProperty("VERSION_NAME").get()
    fun git(vararg args: String): String = try {
        val out = ByteArrayOutputStream()
        val p = ProcessBuilder("git", *args).directory(rootDir).redirectErrorStream(true).start()
        p.inputStream.copyTo(out)
        p.waitFor()
        out.toString().trim()
    } catch (_: Throwable) { "" }
    val commit = git("rev-parse", "--short=7", "HEAD").ifEmpty { "local" }
    val dirty = git("status", "--porcelain", "--", "clikgate-messages/src/main", "clikgate/src/main", "preview-harness/src").isNotEmpty()
    "$sdk+$commit" + if (dirty) ".dirty" else ""
}

val harnessProperties by tasks.registering {
    val out = layout.buildDirectory.dir("generated/harness")
    val version = rendererVersion
    val sdk = providers.gradleProperty("VERSION_NAME")
    outputs.dir(out)
    outputs.upToDateWhen { false }
    val module = layout.projectDirectory.asFile
    doLast {
        val f = out.get().file("clikgate-preview-harness.properties").asFile
        f.parentFile.mkdirs()
        f.writeText("renderer_version=${version.get()}\nsdk_version=${sdk.get()}\n")
        // Robolectric finds this build's resources here (absolute, so the jar runs from any folder of this host)
        val config = out.get().file("com/android/tools/test_config.properties").asFile
        config.parentFile.mkdirs()
        val b = File(module, "build/intermediates")
        config.writeText(
            "android_merged_assets=${b}/assets/debugUnitTest/mergeDebugUnitTestAssets\n" +
                "android_resource_apk=${b}/apk_for_local_test/debugUnitTest/packageDebugUnitTestForUnitTest/apk-for-local-test.ap_\n" +
                "android_custom_package=com.clikgate.previewharness\n" +
                "android_merged_manifest=${b}/packaged_manifests/debugUnitTest/processDebugUnitTestManifest/AndroidManifest.xml\n",
        )
    }
}

// One jar with everything the harness needs (the test classpath Robolectric runs with, the SDK included)
val harnessJar by tasks.registering(Jar::class) {
    group = "build"
    description = "Builds build/libs/clikgate-preview-harness-all.jar (java -jar … describe | render --jobs <batch>)."
    val test = tasks.named<Test>("testDebugUnitTest")
    dependsOn("compileDebugUnitTestKotlin", "processDebugUnitTestJavaRes", harnessProperties)
    dependsOn(test.map { it.taskDependencies })
    archiveFileName.set("clikgate-preview-harness-all.jar")
    destinationDirectory.set(layout.buildDirectory.dir("libs"))
    isZip64 = true
    duplicatesStrategy = DuplicatesStrategy.EXCLUDE
    manifest {
        attributes(
            "Main-Class" to "com.clikgate.previewharness.HarnessMain",
            // What Robolectric's real graphics reach into (as Gradle's test runs allow it)
            "Add-Opens" to "java.base/java.io java.base/java.lang java.base/java.lang.reflect java.base/java.util java.base/java.nio " +
                "java.base/sun.nio.ch java.base/java.net java.base/java.security java.base/java.text java.desktop/java.awt.font",
        )
    }
    from(harnessProperties)
    from(provider { test.get().classpath.files.filter { it.exists() }.map { if (it.isDirectory) it else zipTree(it) } })
    exclude("META-INF/*.SF", "META-INF/*.DSA", "META-INF/*.RSA", "META-INF/*.EC", "module-info.class", "META-INF/versions/*/module-info.class")
}
