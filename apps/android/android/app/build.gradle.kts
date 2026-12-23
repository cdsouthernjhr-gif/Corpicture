import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// The engine is tested on a PC in android_engine/. Both use the same version of ONNX Runtime.
val engine = rootProject.file("../../../android_engine")
val runtime = Properties().apply { engine.resolve("gradle.properties").inputStream().use(::load) }.getProperty("onnxruntime")!!

android {
    sourceSets["main"].kotlin.directories.add(engine.resolve("src/main/kotlin").path)
    namespace = "app.restoreai.studio"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "app.restoreai.studio"
        minSdk = 29 // MediaStore folders and the temperature state
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // For trying the app on your own device. A store release needs a private key that never enters this repository.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    implementation("com.microsoft.onnxruntime:onnxruntime-android:$runtime")
    implementation("com.journeyapps:zxing-android-embedded:4.3.0") // reads the QR code of the PC, without Google services
}

flutter {
    source = "../.."
}
