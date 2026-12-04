pluginManagement {
    val androidProperties = java.util.Properties()
    file("../gradle.properties").inputStream().use { androidProperties.load(it) }
    plugins {
        id("org.jetbrains.kotlin.jvm") version androidProperties.getProperty("kotlinPluginVersion")
    }
}

rootProject.name = "lyaudio-protocol-tests"

dependencyResolutionManagement {
    repositories { mavenCentral() }
    versionCatalogs {
        create("libs") { from(files("../gradle/libs.versions.toml")) }
    }
}
