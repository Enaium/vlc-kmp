/*
 * Per-OS/arch JNI artifact: ships one self-contained libvlc_jni shared library
 * (libvlc, libvlccore, plugins and static dependencies linked into it) as a
 * classpath resource under /cn/enaium/vlc/native/<classifier>/.
 *
 * The module name encodes the classifier (jni-jvm-darwin-aarch64), so this
 * file is identical across the five per-host modules.
 */
import cn.enaium.vlc.build.VlcStatic
import org.gradle.internal.os.OperatingSystem

plugins {
    `java-library`
    alias(libs.plugins.maven.publish)
}

group = rootProject.group
version = rootProject.version

val classifier = project.name.removePrefix("jni-jvm-")
val jniOs = classifier.substringBefore('-')
val jniArch = classifier.substringAfter('-')
val staticSlug = VlcStatic.slugForClassifier(classifier)
    ?: error("Unsupported JNI classifier: $classifier")
val staticDir = VlcStatic.resolveDir(project, staticSlug)
val vlcStaticBuild = VlcStatic.registerBuildTask(project, staticSlug)

java {
    sourceCompatibility = JavaVersion.VERSION_21
    targetCompatibility = JavaVersion.VERSION_21
}

fun resolveCmakeExecutable(): String {
    val exeName = if (OperatingSystem.current().isWindows) "cmake.exe" else "cmake"
    System.getenv("PATH")?.split(File.pathSeparator).orEmpty().forEach { dir ->
        val candidate = File(dir, exeName)
        if (candidate.isFile && candidate.canExecute()) return candidate.absolutePath
    }
    listOf("/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/opt/local/bin").forEach { dir ->
        val candidate = File(dir, exeName)
        if (candidate.isFile && candidate.canExecute()) return candidate.absolutePath
    }
    return exeName
}

val cmakeExecutable: String by lazy { resolveCmakeExecutable() }

val hostOs = OperatingSystem.current()
val hostArch = System.getProperty("os.arch").lowercase()

// Each artifact is built on its matching runner. macOS builds arm64 on Apple
// Silicon and x86_64 on Intel; the JNI bridge has no libVLC link dependency.
val hostArm64 = hostArch.contains("aarch64") || hostArch.contains("arm64")
val canBuildHere = when (jniOs) {
    "darwin" -> hostOs.isMacOsX && when (jniArch) {
        "aarch64" -> hostArm64
        "x86_64" -> !hostArm64
        else -> false
    }

    "linux" -> hostOs.isLinux && when (jniArch) {
        "x86_64" -> !hostArch.contains("aarch64") && !hostArch.contains("arm64")
        "aarch64" -> hostArch.contains("aarch64") || hostArch.contains("arm64")
        else -> false
    }

    "windows" -> hostOs.isWindows && jniArch == "x86_64"
    else -> false
}

val libFile = when (jniOs) {
    "windows" -> "vlc_jni.dll"
    "darwin" -> "libvlc_jni.dylib"
    else -> "libvlc_jni.so"
}

val resourceDir = "cn/enaium/vlc/native/$classifier"
val nativeOutputDir = layout.buildDirectory.dir("jni-native/$classifier")
val cmakeBuildDir = layout.buildDirectory.dir("cmake-jni/$classifier")

val configureJniLibrary by tasks.registering(Exec::class) {
    group = "build"
    description = "cmake-configures libvlc_jni for $classifier."
    onlyIf { canBuildHere }
    if (canBuildHere) dependsOn(vlcStaticBuild)
    val outDir = nativeOutputDir.get().asFile
    val buildDir = cmakeBuildDir.get().asFile
    doFirst {
        outDir.mkdirs()
        buildDir.mkdirs()
    }
    workingDir = buildDir
    val javaHome = System.getProperty("java.home") ?: System.getenv("JAVA_HOME") ?: ""
    val jniPlatform = when (jniOs) {
        "darwin" -> "darwin"
        "windows" -> "win32"
        else -> "linux"
    }
    val archFlags = when {
        jniOs == "darwin" && jniArch == "aarch64" ->
            listOf("-DCMAKE_OSX_ARCHITECTURES=arm64", "-DCMAKE_SYSTEM_PROCESSOR=arm64")

        jniOs == "darwin" ->
            listOf("-DCMAKE_OSX_ARCHITECTURES=x86_64", "-DCMAKE_SYSTEM_PROCESSOR=x86_64")

        else -> emptyList()
    }
    commandLine(
        listOf(
            cmakeExecutable,
            rootProject.file("jni").absolutePath,
            "-DCMAKE_BUILD_TYPE=Release",
            "-DVLC_SOURCE_DIR=${File(staticDir, "vlc-prefix").absolutePath}",
            "-DVLC_STATIC_CONFIG=${File(staticDir, "cmake/vlc-static.cmake").absolutePath}",
            "-DJNI_INCLUDE_DIR=$javaHome/include",
            "-DJNI_INCLUDE_DIR_PLATFORM=$javaHome/include/$jniPlatform",
            "-DCMAKE_LIBRARY_OUTPUT_DIRECTORY=${outDir.absolutePath}",
            "-DCMAKE_LIBRARY_OUTPUT_DIRECTORY_RELEASE=${outDir.absolutePath}",
            "-DCMAKE_RUNTIME_OUTPUT_DIRECTORY=${outDir.absolutePath}",
            "-DCMAKE_RUNTIME_OUTPUT_DIRECTORY_RELEASE=${outDir.absolutePath}",
        ) + archFlags +
            if (jniOs == "darwin") listOf("-DCMAKE_OSX_DEPLOYMENT_TARGET=12.0") else emptyList(),
    )
}

val buildJniLibrary by tasks.registering(Exec::class) {
    group = "build"
    description = "Builds $libFile for $classifier."
    onlyIf { canBuildHere }
    dependsOn(configureJniLibrary)
    workingDir = cmakeBuildDir.get().asFile
    commandLine(cmakeExecutable, "--build", ".", "--config", "Release")
    inputs.file(rootProject.file("jni/CMakeLists.txt"))
    inputs.file(rootProject.file("jni/vlc_jni.cpp"))
    if (canBuildHere) {
        inputs.file(VlcStatic.archive(staticDir))
        inputs.file(File(staticDir, "cmake/vlc-static.cmake"))
        inputs.dir(File(staticDir, "vlc-prefix/include"))
    }
    outputs.file(nativeOutputDir.map { it.file(libFile) })
}

tasks.named<Copy>("processResources") {
    dependsOn(buildJniLibrary)
    from(buildJniLibrary.map { it.outputs.files }) {
        include("**/$libFile")
        into(resourceDir)
    }
}

mavenPublishing {
    publishToMavenCentral(automaticRelease = true)
    signAllPublications()
    coordinates(
        groupId = rootProject.group.toString(),
        artifactId = "vlc-kmp-jni-jvm-$classifier",
        version = rootProject.version.toString(),
    )
    pom {
        name.set("vlc-kmp-jni-jvm-$classifier")
        description.set(
            "Self-contained JNI bridge (libvlc_jni) with statically linked libvlc, libvlccore, " +
                "plugins and third-party dependencies for vlc-kmp on $jniOs/$jniArch. " +
                "One dynamic library; no separate VLC runtime is required.",
        )
        url.set("https://github.com/Enaium/vlc-kmp")
        inceptionYear.set("2026")
        licenses {
            license {
                name.set("LGPL-2.1-or-later")
                url.set("https://www.gnu.org/licenses/lgpl-2.1.html")
                distribution.set("repo")
            }
        }
        developers {
            developer {
                id.set("Enaium")
            }
        }
        scm {
            url.set("https://github.com/Enaium/vlc-kmp")
            connection.set("scm:git:git@github.com:Enaium/vlc-kmp.git")
            developerConnection.set("scm:git:git@github.com:Enaium/vlc-kmp.git")
        }
        issueManagement {
            system.set("GitHub")
            url.set("https://github.com/Enaium/vlc-kmp/issues")
        }
    }
}
