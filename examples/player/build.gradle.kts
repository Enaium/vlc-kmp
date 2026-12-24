@file:OptIn(org.jetbrains.kotlin.gradle.ExperimentalWasmDsl::class)

import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.kotlin.multiplatform)
    alias(libs.plugins.android.kmp.library)
}


kotlin {
    jvm {
        compilerOptions {
            jvmTarget.set(JvmTarget.JVM_21)
        }
        mainRun {
            mainClass = "cn.enaium.vlc.example.player.MainKt"
        }
    }

    android {
        namespace = "cn.enaium.vlc.example.player"
        compileSdk = 37
        minSdk = 24

        compilations.configureEach {
            compileTaskProvider.configure {
                compilerOptions {
                    jvmTarget.set(JvmTarget.JVM_21)
                }
            }
        }
    }

    macosArm64 { binaries.executable() }
    macosX64 { binaries.executable() }
    linuxX64 { binaries.executable() }
    linuxArm64 { binaries.executable() }
    mingwX64 { binaries.executable() }

    wasmJs {
        binaries.executable()
        browser()
    }


    sourceSets {
        commonMain {
            dependencies {
                implementation(project(":vlc-kmp"))
                implementation(libs.sdl.kmp)
                implementation(libs.imgui.kmp)
                implementation(libs.kotlinx.coroutines.core)
                implementation(libs.atomicfu)
            }
        }

        val playerMain by creating {
            dependsOn(getByName("commonMain"))
        }

        jvmMain {
            dependsOn(playerMain)
        }

        getByName("androidMain") {
            dependsOn(playerMain)
            dependencies {
                implementation(libs.sdl.kmp.android.jvm)
            }
        }

        val nativeMain by creating {
            dependsOn(playerMain)
        }
        listOf("macosArm64", "macosX64", "linuxX64", "linuxArm64", "mingwX64").forEach { target ->
            getByName("${target}Main").dependsOn(nativeMain)
        }

        wasmJsMain {
            dependsOn(playerMain)
            dependencies {
                implementation(libs.kotlinx.browser)
                implementation(npm("@enaium/sdl-kmp", libs.versions.sdl.kmp.npm.get()))
                implementation(npm("@enaium/imgui-kmp", libs.versions.imgui.kmp.npm.get()))
            }
        }
    }
}

tasks.withType<JavaExec>().configureEach {
    if (org.gradle.internal.os.OperatingSystem.current().isMacOsX && name == "jvmRun") {
        jvmArgs("--enable-native-access=ALL-UNNAMED", "-XstartOnFirstThread")
    }
}

// ---------------------------------------------------------------------------
// Browser bundle
// ---------------------------------------------------------------------------

val wasmOutput = layout.buildDirectory
    .dir("compileSync/wasmJs/main/developmentExecutable/kotlin")
val browserApp = layout.buildDirectory.dir("browserApp")
val wasmNpmModules = rootProject.layout.buildDirectory.dir("wasm/node_modules")
val wasmGeneratedResources = layout.buildDirectory.dir("generated/wasmResources")

val copyWasmAssets by tasks.registering(Copy::class) {
    dependsOn(":kotlinWasmNpmInstall")
    from(wasmNpmModules.map { it.dir("@enaium/sdl-kmp") }) {
        include("sdl_kmp_glue.js", "sdl_wasm.js", "sdl_wasm.wasm")
    }
    from(wasmNpmModules.map { it.dir("@enaium/imgui-kmp") }) {
        include("imgui_kmp_glue.js", "imgui_kmp_exports.js", "imgui_wasm.js", "imgui_wasm.wasm")
    }
    into(wasmGeneratedResources)
}

tasks.named<ProcessResources>("wasmJsProcessResources") {
    dependsOn(copyWasmAssets)
    from(copyWasmAssets)
}

val copyWebAssets by tasks.registering(Copy::class) {
    dependsOn("compileDevelopmentExecutableKotlinWasmJs", copyWasmAssets)
    from("src/commonMain/resources")
    from("src/wasmJsMain/resources")
    from(copyWasmAssets)
    from(wasmOutput) {
        include("**")
    }
    into(browserApp)
}
