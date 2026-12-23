plugins {
    kotlin("jvm") version "2.4.20"
}

repositories { mavenCentral() }

val runtime = providers.gradleProperty("onnxruntime").get()

dependencies {
    implementation("com.microsoft.onnxruntime:onnxruntime:$runtime")
    implementation("org.json:json:20261213") // on Android it is part of the system
    testImplementation(kotlin("test"))
}

tasks.test {
    useJUnitPlatform()
    maxHeapSize = "256m" // like a phone
    environment("RESTOREAI_BRIDGE", providers.environmentVariable("RESTOREAI_BRIDGE").getOrElse("")) // see tests/bridge_pc.py
    environment("RESTOREAI_CLOUD", providers.environmentVariable("RESTOREAI_CLOUD").getOrElse(""))
    testLogging {
        events("passed", "skipped", "failed")
        showStandardStreams = true
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}
