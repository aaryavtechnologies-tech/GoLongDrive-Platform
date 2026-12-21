import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    FileInputStream(keystorePropertiesFile).use(keystoreProperties::load)
}

val releaseKeystorePath = keystoreProperties.getProperty("storeFile")
val releaseKeystoreFile = releaseKeystorePath?.let { project.file(it) }
val validateReleaseSigning = tasks.register("validateReleaseSigning") {
    doLast {
        if (!keystorePropertiesFile.isFile) {
            throw GradleException("Missing driver-app/android/key.properties; release signing is required.")
        }

        val requiredProperties = listOf("keyAlias", "keyPassword", "storeFile", "storePassword")
        val missingProperties = requiredProperties.filter {
            keystoreProperties.getProperty(it).isNullOrBlank()
        }
        if (missingProperties.isNotEmpty()) {
            throw GradleException("Missing release signing properties: ${missingProperties.joinToString()}")
        }

        if (releaseKeystoreFile?.isFile != true) {
            throw GradleException("Release keystore file not found: $releaseKeystorePath")
        }
    }
}

tasks.configureEach {
    if (name == "bundleRelease" || name == "assembleRelease") {
        dependsOn(validateReleaseSigning)
    }
}

android {
    namespace = "com.golongdrive.driver"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties.getProperty("keyAlias")
            keyPassword = keystoreProperties.getProperty("keyPassword")
            storeFile = releaseKeystoreFile
            storePassword = keystoreProperties.getProperty("storePassword")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    // FirebaseInitProvider needs native resources before Dart starts on a cold push.
    buildFeatures { resValues = true }
    defaultConfig {
        val clientEnv = Properties()
        val envFile = rootProject.file("../.env")
        if (envFile.isFile) envFile.inputStream().use(clientEnv::load)
        val firebase = mapOf(
            "google_app_id" to "FIREBASE_ANDROID_APP_ID",
            "google_api_key" to "FIREBASE_ANDROID_API_KEY",
            "project_id" to "FIREBASE_PROJECT_ID",
            "gcm_defaultSenderId" to "FIREBASE_MESSAGING_SENDER_ID"
        ).mapValues { clientEnv.getProperty(it.value, "").trim().trim('"', '\'') }
        if (firebase.values.all { it.isNotBlank() }) {
            firebase.forEach { (key, value) -> resValue("string", key, value) }
        }
        applicationId = "com.golongdrive.driver"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 24
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    packaging {
        jniLibs {
            useLegacyPackaging = false
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
        }
    }
}

configurations.all {
    resolutionStrategy {
        force("androidx.datastore:datastore-core:1.1.3")
        force("androidx.datastore:datastore-preferences:1.1.3")
        force("androidx.datastore:datastore-preferences-core:1.1.3")
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

flutter {
    source = "../.."
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.0.3")
}
