// The Kotlin half of the session probe: location, audio, speech, notifications and CallKit called from Kotlin/Native.
// Linked as a static framework "SessionKit" into the SwiftUI shell in ../app (no Compose, so the link stays short).
plugins {
    kotlin("multiplatform") version "2.4.21"
}

kotlin {
    listOf(iosArm64(), iosSimulatorArm64()).forEach { target ->
        target.binaries.framework {
            baseName = "SessionKit"
            isStatic = true
        }
    }
    sourceSets {
        iosMain {
            // -Psvc18=1 (or PROBE_SVC18=1) builds the variant that references an iOS 18 class (CLServiceSession) from Kotlin,
            // to see how Kotlin/Native links it (strong or weak) and what an iOS 17 runtime does with it.
            val svc18 = (findProperty("svc18") ?: System.getenv("PROBE_SVC18"))?.toString() == "1"
            kotlin.srcDir(if (svc18) "src/svc18On/kotlin" else "src/svc18Off/kotlin")
            dependencies {
                implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.11.0")
            }
        }
    }
}
