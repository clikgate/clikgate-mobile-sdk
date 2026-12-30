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

// :clikgate is the Clikgate SDK (com.clikgate:clikgate-android). :clikgate-messages is Clikgate Engage, the add-on
// for in-app messages (com.clikgate:clikgate-engage, code in com.clikgate.messages): it needs the Clikgate SDK,
// and the Clikgate SDK neither needs nor knows it.
include(":clikgate")
// The add-on and the sample app are skipped when this build is included in another build (e.g. the Flutter
// example's composite build), which only needs the Clikgate SDK. -Pclikgate.coreOnly=true skips them too:
// scripts/check_core_unchanged.sh uses it to prove the Clikgate SDK's artifact is the same without the add-on.
val coreOnly = providers.gradleProperty("clikgate.coreOnly").orNull == "true"
if (gradle.parent == null && !coreOnly) {
    include(":clikgate-messages")
    // The Question and Reveal blocks (com.clikgate:clikgate-engage-blocks): an add-on to Clikgate Engage, which
    // neither needs nor brings it.
    include(":clikgate-engage-blocks")
    // Rich push designs (com.clikgate:clikgate-engage-rich-push) and in-app guidance (tooltips, spotlights and coach
    // marks, com.clikgate:clikgate-engage-guidance): two more add-ons to Clikgate Engage, which neither needs nor
    // brings them.
    include(":clikgate-rich-push")
    // Rich push for apps without native Clikgate Engage (Flutter): com.clikgate:clikgate-rich-push-core
    include(":clikgate-rich-push-core")
    include(":clikgate-guidance")
    include(":sample")
}
