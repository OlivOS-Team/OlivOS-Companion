import com.chaquo.python.ChaquopyExtension
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val isRemote = project.hasProperty("olivosRemote")
if (!isRemote) {
    apply(plugin = "com.chaquo.python")
}
val requestedAbi = project.findProperty("olivosAbi")?.toString()?.trim().orEmpty()
val targetAbis = when (requestedAbi) {
    "", "all" -> listOf("armeabi-v7a", "arm64-v8a", "x86_64")
    else -> listOf(requestedAbi)
}

// Release signing material is provided locally via android/key.properties.
// CI writes this file from GitHub Secrets; neither the file nor the keystore is committed.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

android {
    namespace = "com.olivosteam.olivos_companion"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    sourceSets {
        getByName("main") {
            if (isRemote) {
                res.srcDir("src/remote/res")
                kotlin.srcDir("src/remote/kotlin")
            } else {
                kotlin.srcDir("src/olivos/kotlin")
            }
        }
    }

    defaultConfig {
        // The Remote build uses a distinct application ID so it can be
        // installed alongside the full build.
        applicationId =
            if (isRemote) {
                "com.olivosteam.olivos_companion.remote"
            } else {
                "com.olivosteam.olivos_companion"
            }
        ndk {
            // Chaquopy requires ndk.abiFilters; per-ABI packaging is driven by
            // -PolivosAbi and Flutter's --target-platform instead of ABI splits.
            abiFilters.clear()
            abiFilters.addAll(targetAbis)
        }
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = flutter.targetSdkVersion
        manifestPlaceholders["appLabel"] =
            if (isRemote) {
                "@string/app_name_remote"
            } else {
                "@string/app_name"
            }
        manifestPlaceholders["appIcon"] =
            if (isRemote) {
                "@mipmap/ic_launcher_remote"
            } else {
                "@mipmap/ic_launcher"
            }
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            if (keystorePropertiesFile.exists()) {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            // Use a stable release key when configured. The debug fallback keeps
            // local `flutter run --release` working, but CI requires the release
            // key for tag builds so published APKs can upgrade each other.
            signingConfig =
                if (keystorePropertiesFile.exists()) {
                    signingConfigs.getByName("release")
                } else {
                    signingConfigs.getByName("debug")
                }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.13.1")
}

if (!isRemote) {
    extensions.configure<ChaquopyExtension>("chaquopy") {
        defaultConfig {
            version = "3.10"
            pip {
                // Mirrors OlivOS's Python 3.10 runtime dependencies filtered
                // to packages with Chaquopy Android wheels (see docs/plan).
                install("Flask")
                install("Werkzeug==2.2.2")
                // Upstream pins gevent 25.5.1 for Python 3.10, but Chaquopy's
                // pypi-13.1 index only ships an Android wheel for 23.9.1.
                install("gevent==23.9.1")
                install("Pillow==11.0.0")
                install("psutil")
                install("requests")
                install("requests-toolbelt")
                install("rsa")
                install("cryptography==42.0.8")
                install("websocket-client")
                install("websockets")
                install("aiohttp==3.8.5")
                install("qrcode")
                install("brotli")
                install("json5")
                install("filetype")
                install("protobuf")
                install("APScheduler==3.10.4")
                install("pytz")
                install("tzlocal")
                install("tzdata")
                install("setuptools<82")
                install("grpcio==1.59.3")
                install("lxml==5.3.0")
                install("regex==2023.10.3")
                install("openpyxl")
                install("PyYAML")
                install("httpx")
                install("prompt-toolkit")
                install("rich")
                install("packaging")
            }
        }
        sourceSets.getByName("main").srcDir("src/olivos/python")
    }
}

flutter {
    source = "../.."
}
