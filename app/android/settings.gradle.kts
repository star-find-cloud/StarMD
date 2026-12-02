pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.3.1" apply false
    id("org.jetbrains.kotlin.android") version "2.4.20" apply false
}

include(":app")

// The Android implementation bundled with flutter_inappwebview 6.1.5 uses
// an R8 preset removed by AGP 9. Keep the shared Pub cache pristine.
findProject(":flutter_inappwebview_android")?.let { plugin ->
    val original = plugin.projectDir
    val script = original.resolve("build.gradle").readText()
    val oldPreset = "getDefaultProguardFile('proguard-android.txt')"
    if (oldPreset in script) {
        val local = file("../build/plugin-compat/${original.parentFile.name}/android")
        local.mkdirs()
        // Pub packages are immutable. The versioned directory holds only
        // this plugin's Android sources and Gradle inputs.
        val compatible = script.replace(oldPreset, "getDefaultProguardFile('proguard-android-optimize.txt')")
        val target = local.resolve("build.gradle")
        if (!target.exists() || target.readText() != compatible) {
            original.resolve("src").copyRecursively(local.resolve("src"), overwrite = true)
            for (name in listOf("proguard-rules.pro", "gradle.properties")) {
                original.resolve(name).copyTo(local.resolve(name), overwrite = true)
            }
            target.writeText(compatible)
        }
        plugin.projectDir = local
    }
}
