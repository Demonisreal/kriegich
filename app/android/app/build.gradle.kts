import groovy.json.JsonSlurper
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// liegt außerhalb des Repos; ohne die Datei wird mit dem Debug-Schlüssel signiert
val signing = Properties().apply {
    val file = File(System.getProperty("user.home"), ".config/schritt/key.properties")
    if (file.exists()) file.inputStream().use { load(it) }
}

val updateUrl = File(System.getProperty("user.home"), ".config/schritt/build.json")
    .takeIf { it.exists() }
    ?.let { (JsonSlurper().parse(it) as Map<*, *>)["UPDATE_URL"] as String? }
    .orEmpty()

abstract class ShortcutsTask : DefaultTask() {
    @get:Input
    abstract val url: Property<String>

    @get:OutputDirectory
    abstract val res: DirectoryProperty

    @TaskAction
    fun write() {
        val browser = """
    <shortcut
        android:shortcutId="update_browser"
        android:icon="@mipmap/ic_launcher"
        android:shortcutShortLabel="@string/update_browser">
        <intent
            android:action="android.intent.action.VIEW"
            android:data="${url.get()}schritt.apk" />
    </shortcut>"""
        res.file("xml/shortcuts.xml").get().asFile.apply { parentFile.mkdirs() }.writeText(
            """<?xml version="1.0" encoding="utf-8"?>
<shortcuts xmlns:android="http://schemas.android.com/apk/res/android">${if (url.get().isEmpty()) "" else browser}
</shortcuts>
"""
        )
    }
}

androidComponents {
    onVariants { variant ->
        val shortcuts = tasks.register<ShortcutsTask>("${variant.name}Shortcuts") { url = updateUrl }
        variant.sources.res?.addGeneratedSourceDirectory(shortcuts, ShortcutsTask::res)
    }
}

android {
    namespace = "de.schritt.schritt"
    // flutter_local_notifications 23 braucht 37, Flutter setzt noch 36
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    // android.util.Log ist in den Kotlin-Tests nur eine leere Hülle
    testOptions { unitTests.isReturnDefaultValues = true }

    defaultConfig {
        applicationId = "de.schritt.schritt"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // local_auth stürzt ohne AppCompat-Theme bis Android 8 ab
        minSdk = 28
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (!signing.isEmpty) {
            create("release") {
                storeFile = file(signing.getProperty("storeFile"))
                storePassword = signing.getProperty("storePassword")
                keyAlias = signing.getProperty("keyAlias")
                keyPassword = signing.getProperty("keyPassword")
            }
        }
    }

    buildFeatures { resValues = true }

    buildTypes {
        debug {
            // im Emulator: ORG_GRADLE_PROJECT_healthOrigin=com.android.shell
            providers.gradleProperty("healthOrigin").orNull?.let { resValue("string", "health_origin", it) }
        }
        release {
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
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
    implementation("androidx.credentials:credentials:1.6.0")
    implementation("androidx.health.connect:connect-client:1.1.0")
    implementation("com.google.android.gms:play-services-mlkit-subject-segmentation:16.0.0-beta1")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20261213")
}
