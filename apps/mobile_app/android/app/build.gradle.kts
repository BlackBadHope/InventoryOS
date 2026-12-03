plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.inventoryos.inventory_mobile_app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.inventoryos.inventory_mobile_app"
        minSdk = maxOf(flutter.minSdkVersion, 21)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // Release signing defaults to debug keystore for local/sideload APK builds.
            // Supply a local (gitignored) key.properties signingConfig for Play Store distribution.
            signingConfig = signingConfigs.getByName("debug")
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }
}

flutter {
    source = "../.."
}

// On Windows Puro environments where `puro.exe` is not on PATH, Gradle's
// BaseFlutterTask would otherwise invoke a broken `flutter.bat` Puro shim.
// Fall back automatically to `android/flutter_wrapper.bat` (which delegates to
// `apps/mobile_app/tool/flutter.ps1`), or honor INVENTORYOS_FLUTTER_WRAPPER.
tasks.withType<com.flutter.gradle.tasks.BaseFlutterTask>().configureEach {
    doFirst {
        val overridePath = System.getenv("INVENTORYOS_FLUTTER_WRAPPER")
        if (!overridePath.isNullOrBlank()) {
            val overrideFile = file(overridePath)
            if (overrideFile.exists()) {
                flutterExecutable = overrideFile
                return@doFirst
            }
        }
        val isWindows = System.getProperty("os.name").lowercase().contains("win")
        val currentExe = flutterExecutable
        val fallbackWrapper = rootProject.file("flutter_wrapper.bat")
        if (isWindows && fallbackWrapper.exists() && currentExe != null && currentExe.exists() && currentExe.name.equals("flutter.bat", ignoreCase = true)) {
            val text = runCatching { currentExe.readText() }.getOrDefault("")
            if (text.contains("PURO_BIN", ignoreCase = true)) {
                flutterExecutable = fallbackWrapper
            }
        }
    }
}
