allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

// image_picker_android 等 library 的 lintVitalAnalyzeRelease 在解析插件源码时崩溃（lint 工具链 bug），
// 给所有 android 子模块关闭 release lint 闸门（不影响 16KB 对齐，对齐由 NDK 链接器决定）
subprojects {
    plugins.withId("com.android.library") {
        extensions.configure<com.android.build.gradle.LibraryExtension>("android") {
            lint {
                checkReleaseBuilds = false
                abortOnError = false
            }
        }
    }
    tasks.matching { it.name.contains("lintVital") }.configureEach { enabled = false }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
