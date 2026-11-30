plugins {
    alias(libs.plugins.android.application)
}

val zigNativeLib = File(rootProject.projectDir, "../zig-out/lib/libskena.so")
val jniLibsRoot = layout.buildDirectory.dir("skenaJniLibs").get().asFile

android {
    namespace = "com.skena"
    compileSdk {
        version = release(37)
    }

    defaultConfig {
        applicationId = "com.skena"
        minSdk = 28
        targetSdk = 37
        versionCode = 1
        versionName = "1.0"

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    buildTypes {
        release {
            optimization {
                enable = true
                packageScope = setOf("androidx.**", "kotlin.**", "kotlinx.**")
            }
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    sourceSets {
        getByName("main") {
            // assets/main.js di-root repo dipakai langsung sebagai APK asset.
            assets.srcDirs("../../assets")
            // libskena.so hasil Zig disalin ke sini sebelum preBuild.
            jniLibs.srcDir(jniLibsRoot)
        }
    }
}

val copySkenaNativeLib = tasks.register<com.skena.CopySkenaNativeLib>("copySkenaNativeLib") {
    source.set(zigNativeLib)
    destination.set(File(jniLibsRoot, "arm64-v8a/libskena.so"))
}

tasks.named("preBuild") {
    dependsOn(copySkenaNativeLib)
}

dependencies {
    implementation(libs.androidx.appcompat)
    implementation(libs.androidx.constraintlayout)
    implementation(libs.androidx.core.ktx)
    implementation(libs.material)
    testImplementation(libs.junit)
    androidTestImplementation(libs.androidx.espresso.core)
    androidTestImplementation(libs.androidx.junit)
}
