plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing material is supplied as Gradle project properties by
// tool/build-release.sh. Nothing is read from disk or the process environment
// in this file, so ordinary debug configuration never depends on release
// credentials, and a release task without them fails closed below.
val releaseStorePassword: String? = project.findProperty("omnipassStorePassword") as String?
val releaseKeyPassword: String? = project.findProperty("omnipassKeyPassword") as String?
val releaseKeyAlias: String? = project.findProperty("omnipassKeyAlias") as String?

android {
    namespace = "com.omnipass.omnipass"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    signingConfigs {
        create("release") {
            // v2 + v3：Android 7+ 用 v2，Android 9+ 优先 v3（上商店也是这套）。
            enableV1Signing = false
            enableV2Signing = true
            enableV3Signing = true
            storeFile = file("upload-keystore.jks")
            if (!releaseStorePassword.isNullOrBlank()) {
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.omnipass.omnipass"
        // You can update the following values to match your application needs.
        // See: https://flutter.dev/to/review-gradle-config.
        // minSdk 26：flutter_local_notifications 依赖 java.time，API 26+ 原生支持，免 desugaring
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // A controlled external build configuration must supply and assign
            // the release signing config. Never fall back to the debug identity.
            signingConfig = signingConfigs.findByName("release")
        }
    }
}

// Validate only when a release task is selected; debug remains independent of
// release secrets. Do not load credentials or create signing keys in this file.
gradle.taskGraph.whenReady {
    val requestsRelease = allTasks.any {
        it.project == project && it.name.contains("release", ignoreCase = true)
    }
    if (requestsRelease) {
        val releaseSigning = android.buildTypes.getByName("release").signingConfig
        if (releaseSigning == null || releaseSigning.name == "debug" ||
            releaseSigning.storeFile == null || releaseSigning.keyAlias.isNullOrBlank() ||
            releaseSigning.storePassword.isNullOrBlank() || releaseSigning.keyPassword.isNullOrBlank()
        ) {
            throw GradleException(
                "Release signing is not configured. Supply a controlled release signing config; debug signing is forbidden."
            )
        }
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
