pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "clikgate-android"

// :clikgate is the core SDK (com.clikgate:clikgate-android-core). :clikgate-messages is the in-app message
// module; it publishes the full SDK (com.clikgate:clikgate-android), which is the core plus that module.
include(":clikgate")
// The message module and the sample app are skipped when this build is included in another build (e.g. the
// Flutter example's composite build), which only needs the core library. -Pclikgate.coreOnly=true skips them
// too: scripts/check_core_unchanged.sh uses it to prove the core artifact doesn't depend on the message module.
val coreOnly = providers.gradleProperty("clikgate.coreOnly").orNull == "true"
if (gradle.parent == null && !coreOnly) {
    include(":clikgate-messages")
    include(":sample")
    // The preview service's Android harness (not published)
    include(":preview-harness")
}
