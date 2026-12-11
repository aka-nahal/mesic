import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing: android/key.properties (local, not committed) or the environment (CI):
//   storeFile / ANDROID_KEYSTORE_PATH, storePassword / ANDROID_KEYSTORE_PASSWORD,
//   keyAlias / ANDROID_KEY_ALIAS, keyPassword / ANDROID_KEY_PASSWORD.
// It must be the keystore the Tauri app was signed with, so updates install over it.
// Without one, release builds fall back to the debug key (fine for `flutter run --release`).
val keyProperties = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}

fun signingValue(prop: String, env: String): String? =
    keyProperties.getProperty(prop)?.takeIf { it.isNotBlank() } ?: System.getenv(env)?.takeIf { it.isNotBlank() }

val releaseStoreFile = signingValue("storeFile", "ANDROID_KEYSTORE_PATH")

// versionCode: the Tauri app used major*1_000_000 + minor*1_000 + patch (0.1.6 -> 1006).
// Keep that scheme so every Flutter release sorts above every Tauri one (0.2.0 -> 2000) and
// Android accepts it as an upgrade; a larger pubspec build number (+N) still wins.
fun tauriVersionCode(name: String): Int {
    val m = Regex("""^(\d+)\.(\d+)\.(\d+)""").find(name) ?: return 0
    val (major, minor, patch) = m.destructured
    return major.toInt() * 1_000_000 + minor.toInt() * 1_000 + patch.toInt()
}

android {
    namespace = "app.mesic.player"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // Same id as the Tauri app: installs upgrade it in place.
        applicationId = "app.mesic.player"
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = maxOf(flutter.versionCode, tauriVersionCode(flutter.versionName))
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releaseStoreFile != null) {
            create("release") {
                storeFile = rootProject.file(releaseStoreFile)
                storePassword = signingValue("storePassword", "ANDROID_KEYSTORE_PASSWORD")
                keyAlias = signingValue("keyAlias", "ANDROID_KEY_ALIAS")
                keyPassword = signingValue("keyPassword", "ANDROID_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            signingConfig =
                if (releaseStoreFile != null) signingConfigs.getByName("release") else signingConfigs.getByName("debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // FileProvider for handing update APKs to the installer (MainActivity).
    implementation("androidx.core:core-ktx:1.13.1")
    // Widget Like button: talks to audio_service's media session (same version it uses).
    implementation("androidx.media:media:1.7.0")
}

flutter {
    source = "../.."
}
