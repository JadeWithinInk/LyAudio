plugins {
    id("org.jetbrains.kotlin.jvm")
}

kotlin {
    jvmToolchain(17)
    sourceSets.main {
        kotlin.srcDir("../app/src/main/kotlin")
        kotlin.include("io/github/liangyur/lyaudio/Wire.kt", "io/github/liangyur/lyaudio/DiscoveryWire.kt",
            "io/github/liangyur/lyaudio/LinkFailure.kt")
    }
}

dependencies {
    implementation(libs.protobuf.javalite)
    testImplementation(libs.junit)
}
