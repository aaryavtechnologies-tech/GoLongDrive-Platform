import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "com.golongdrive.userapp"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties.getProperty("keyAlias")
            keyPassword = keystoreProperties.getProperty("keyPassword")
            val storeFilePath = keystoreProperties.getProperty("storeFile")
            if (storeFilePath != null) {
                storeFile = file(storeFilePath)
            }
            storePassword = keystoreProperties.getProperty("storePassword")
        }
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
        applicationId = "com.golongdrive.userapp"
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
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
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
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
