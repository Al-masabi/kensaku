import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("rust")
}

val tauriProperties = Properties().apply {
    val propFile = file("tauri.properties")
    if (propFile.exists()) {
        propFile.inputStream().use { load(it) }
    }
}

android {
    // 36, not the template's 37: `platforms;android-37` is not in the stable
    // SDK repository yet (verified in CI), and a sideloaded APK gains nothing
    // from targetSdk 37. ANDROID_PLAN.md §4.
    compileSdk = 36
    namespace = "com.gochi.kensaku"
    defaultConfig {
        manifestPlaceholders["usesCleartextTraffic"] = "false"
        applicationId = "com.gochi.kensaku"
        minSdk = 24
        targetSdk = 36
        versionCode = tauriProperties.getProperty("tauri.android.versionCode", "1").toInt()
        versionName = tauriProperties.getProperty("tauri.android.versionName", "1.0")
    }
    buildTypes {
        getByName("debug") {
            manifestPlaceholders["usesCleartextTraffic"] = "true"
            isDebuggable = true
            isJniDebuggable = true
            isMinifyEnabled = false
            packaging {
                jniLibs.keepDebugSymbols.add("*/arm64-v8a/*.so")
                jniLibs.keepDebugSymbols.add("*/armeabi-v7a/*.so")
                jniLibs.keepDebugSymbols.add("*/x86/*.so")
                jniLibs.keepDebugSymbols.add("*/x86_64/*.so")
            }
        }
        getByName("release") {
            optimization {
               enable = true
            }
            // Same fixed sideload identity as debug builds (see signingConfigs
            // below): the release APK must install over the installed one.
            signingConfig = signingConfigs.getByName("debug")
            proguardFiles(
                *fileTree(".") {
                  include("**/*.pro")
                  exclude("build/**")
                }.files.toTypedArray()
            )
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_1_8
        targetCompatibility = JavaVersion.VERSION_1_8
    }
    buildFeatures {
        buildConfig = true
    }
    packaging {
        jniLibs {
            // tools/android-prepare.mjs stages the NDK's libc++_shared.so (ONNX
            // Runtime links the shared C++ runtime); picking the first copy
            // keeps the build working if an AAR starts shipping its own.
            pickFirsts += "**/libc++_shared.so"
        }
    }
    signingConfigs {
        getByName("debug") {
            // One fixed signing identity for every CI build, so each APK
            // installs over the previous one without losing app data (the
            // index). See ANDROID_PLAN.md §4.
            //
            // The keystore comes from GitHub Secrets in CI: the workflow passes
            // ANDROID_KEYSTORE_BASE64, and tools/android-prepare.mjs decodes it
            // to gen/android/keystore/upload.keystore. Passwords and alias come
            // from ANDROID_KEYSTORE_PASSWORD / ANDROID_KEY_ALIAS /
            // ANDROID_KEY_PASSWORD (ANDROID_KEYSTORE_TYPE, default pkcs12).
            //
            // Without the secret the committed gen/android/keystore/debug.keystore
            // is used, which carries the same certificate; local builds keep
            // working and CI stays green before the secret is added. The build
            // then falls back to the default ~/.android/debug.keystore only when
            // neither file exists.
            val env = { name: String -> System.getenv(name)?.takeIf { it.isNotEmpty() } }
            val uploadedKeystore = rootProject.file("keystore/upload.keystore")
            val committedKeystore = rootProject.file("keystore/debug.keystore")
            if (uploadedKeystore.exists()) {
                storeFile = uploadedKeystore
                storePassword = env("ANDROID_KEYSTORE_PASSWORD")
                keyAlias = env("ANDROID_KEY_ALIAS")
                keyPassword = env("ANDROID_KEY_PASSWORD") ?: env("ANDROID_KEYSTORE_PASSWORD")
                storeType = env("ANDROID_KEYSTORE_TYPE") ?: "pkcs12"
            } else if (committedKeystore.exists()) {
                storeFile = committedKeystore
                storePassword = "android"
                keyAlias = "androiddebugkey"
                keyPassword = "android"
                storeType = "pkcs12"
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = JvmTarget.JVM_1_8
    }
}

rust {
    rootDirRel = "../../../"
}

dependencies {
    // ONNX Runtime for on-device OCR (ANDROID_PLAN.md §5 phase 4). The AAR
    // ships libonnxruntime.so per ABI, so the APK carries a runtime that
    // matches the `ort` crate the Rust core links against (1.31, the same
    // version the desktop bundles ship). src-tauri/src/ocr.rs finds it through
    // /proc/self/maps and falls back to dlopen by soname.
    implementation("com.microsoft.onnxruntime:onnxruntime-android:1.31.0")
    // Arabic OCR on the device (ANDROID_PLAN.md §5 phase 4): the pre-Phase-4
    // bake-off measured Tesseract (ara+eng) at mean CER 0.16 against PP-OCRv5's
    // 0.40, and there is no `tesseract` binary to run on Android, so the
    // library ships inside the APK: Tesseract 5.5.1 + Leptonica 1.85 for
    // arm64-v8a, x86_64, armeabi-v7a and x86. Standard build, not `-openmp`:
    // the indexer already extracts several files in parallel and TessBaseAPI
    // is not thread-safe. JitPack is added to the generated root build by
    // tools/android-prepare.mjs; the language data is downloaded on first use
    // by com.gochi.kensaku.mob.TessOcr.
    implementation("cz.adaptech.tesseract4android:tesseract4android:4.9.0")
    implementation("androidx.webkit:webkit:1.14.0")
    implementation("androidx.appcompat:appcompat:1.7.1")
    implementation("androidx.activity:activity-ktx:1.10.1")
    implementation("com.google.android.material:material:1.12.0")
    implementation("androidx.lifecycle:lifecycle-process:2.10.0")
    implementation("androidx.work:work-runtime-ktx:2.10.1")
    testImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test.ext:junit:1.1.4")
    androidTestImplementation("androidx.test.espresso:espresso-core:3.5.0")
}

apply(from = file("tauri.build.gradle.kts"))
