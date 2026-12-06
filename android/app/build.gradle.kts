plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.cockpit.cockpit_mobile"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.cockpit.cockpit_mobile"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    lint {
        // image_picker_android 的 lintVital 解析插件源码时崩溃（lint 工具链 bug），关掉 release lint 闸门
        checkReleaseBuilds = false
        abortOnError = false
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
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

configurations.all {
    // mobile_scanner 5.2.1 传递依赖 camera 1.3.3，其 libimage_processing_util_jni.so 是 4KB 对齐，
    // Android 15+ 16KB page size 检查报不兼容。camera 1.4.0+ 起 16KB 对齐，强制升级（API 向后兼容 1.3.x）。
    resolutionStrategy {
        force(
            "androidx.camera:camera-core:1.4.2",
            "androidx.camera:camera-camera2:1.4.2",
            "androidx.camera:camera-lifecycle:1.4.2",
            "com.google.mlkit:barcode-scanning:17.3.0",
            "com.google.mlkit:barcode-scanning-common:17.0.0",
            "com.google.mlkit:vision-common:17.3.0",
            "com.google.mlkit:common:18.11.0",
        )
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    // gomobile bind 出的 tsnet 薄封装（见 android/tsnet-go，生成命令见该目录 README）。
    // 产物未生成时此依赖缺失会导致 Kotlin 编译失败；构建链由运维侧并行搭。
    implementation(files("libs/tsnetgo.aar"))
}
