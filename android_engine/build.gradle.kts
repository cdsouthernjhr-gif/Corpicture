plugins {
    kotlin("jvm") version "2.4.20"
}

repositories { mavenCentral() }

val runtime = providers.gradleProperty("onnxruntime").get()

dependencies {
    implementation("com.microsoft.onnxruntime:onnxruntime:$runtime")
    testImplementation(kotlin("test"))
}

tasks.test {
    useJUnitPlatform()
    maxHeapSize = "256m" // like a phone
    testLogging {
        events("passed", "skipped", "failed")
        showStandardStreams = true
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}
