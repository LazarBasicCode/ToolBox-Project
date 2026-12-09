import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

android {
    namespace = "id.toolpack.toolbox"
    // backdrop 2.0.0 mewajibkan compileSdk 37. Ini hanya membuka API untuk dikompilasi;
    // perilaku runtime tetap mengikuti targetSdk 35. AGP 8.13 merekomendasikan maksimum 36,
    // peringatannya dimatikan lewat android.suppressUnsupportedCompileSdk di gradle.properties.
    compileSdk = 37

    defaultConfig {
        applicationId = "id.toolpack.toolbox"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "0.1.0"
    }

    buildTypes {
        release {
            // Build rilis sungguhan: R8 aktif dan tidak debuggable, jadi performanya sama dengan
            // aplikasi yang dirilis (tanpa lag mode debug).
            isDebuggable = false
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            // Ditandatangani kunci debug supaya app-release.apk dari GitHub Actions langsung
            // bisa dipasang di HP untuk uji performa. Ganti dengan kunci sendiri sebelum dipublikasikan.
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
    }

    packaging {
        resources.excludes += "/META-INF/{AL2.0,LGPL2.1}"
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

dependencies {
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.foundation)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.icons.extended)
    implementation(libs.kyant.backdrop)
}
