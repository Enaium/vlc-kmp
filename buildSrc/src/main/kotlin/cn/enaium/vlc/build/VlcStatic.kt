package cn.enaium.vlc.build

import java.io.File
import org.gradle.api.DefaultTask
import org.gradle.api.Project
import org.gradle.api.file.DirectoryProperty
import org.gradle.api.file.RegularFileProperty
import org.gradle.api.tasks.Input
import org.gradle.api.tasks.InputDirectory
import org.gradle.api.tasks.InputFile
import org.gradle.api.tasks.OutputFile
import org.gradle.api.tasks.TaskAction
import org.gradle.api.tasks.TaskProvider

/** Resolves and builds the statically linked libVLC archive for one target. */
object VlcStatic {
    const val ARCHIVE_NAME = "libvlc-full-static.a"

    private val kotlinTargets = mapOf(
        "macosArm64" to "macos-arm64",
        "macosX64" to "macos-x86_64",
        "linuxX64" to "linux-x86_64",
        "linuxArm64" to "linux-aarch64",
        "mingwX64" to "windows-x86_64",
        "androidNativeArm64" to "android-arm64",
        "androidNativeArm32" to "android-armv7",
        "androidNativeX64" to "android-x86_64",
        "androidNativeX86" to "android-x86",
    )

    private val classifiers = mapOf(
        "darwin-aarch64" to "macos-arm64",
        "darwin-x86_64" to "macos-x86_64",
        "linux-x86_64" to "linux-x86_64",
        "linux-aarch64" to "linux-aarch64",
        "windows-x86_64" to "windows-x86_64",
    )

    fun slugForKotlinTarget(targetName: String): String? = kotlinTargets[targetName]

    fun slugForClassifier(classifier: String): String? = classifiers[classifier]

    fun resolveDir(project: Project, slug: String): File {
        val envSuffix = slug.replace('-', '_').uppercase()
        val configured = project.providers.gradleProperty("vlc.static.dir.$slug").orNull
            ?: System.getenv("VLC_STATIC_DIR_$envSuffix")
            ?: project.providers.gradleProperty("vlc.static.dir").orNull
            ?: System.getenv("VLC_STATIC_DIR")
        return if (!configured.isNullOrBlank()) {
            File(configured)
        } else {
            project.rootProject.layout.projectDirectory.dir("build/vlc-static/$slug").asFile
        }
    }

    fun archive(staticDir: File): File = File(staticDir, ARCHIVE_NAME)

    fun linkerOptions(staticDir: File): String =
        File(staticDir, "linker-options.txt").readText().trim()

    fun registerBuildTask(project: Project, slug: String): TaskProvider<BuildVlcStaticTask> {
        val root = project.rootProject
        val taskName = "buildVlcStatic${slug.toCamelCase()}"
        if (root.tasks.names.contains(taskName)) {
            return root.tasks.named(taskName, BuildVlcStaticTask::class.java)
        }
        val staticDir = resolveDir(root, slug)
        return root.tasks.register(taskName, BuildVlcStaticTask::class.java) {
            group = "build"
            description = "Builds statically linked libVLC for $slug."
            this.slug.set(slug)
            outputDir.set(staticDir)
            archiveFile.set(File(staticDir, ARCHIVE_NAME))
            linkerOptionsFile.set(File(staticDir, "linker-options.txt"))
            scriptFile.set(root.file("scripts/build-vlc-static.sh"))
            configureInput.set(root.file("vlc/configure.ac"))
        }
    }

    fun registerDefTask(
        project: Project,
        targetName: String,
        staticDir: File,
        defFile: File,
    ): TaskProvider<GenerateVlcDefTask> =
        project.tasks.register("generateVlcDef${targetName.capitalizeAscii()}", GenerateVlcDefTask::class.java) {
            group = "build"
            description = "Generates the libVLC cinterop definition for $targetName."
            this.staticDir.set(staticDir)
            linkerOptionsFile.set(File(staticDir, "linker-options.txt"))
            outputFile.set(defFile)
        }
}

private fun String.toCamelCase(): String =
    split('-', '_').joinToString("") { part -> part.replaceFirstChar { it.uppercase() } }

private fun String.capitalizeAscii(): String =
    replaceFirstChar { it.uppercaseChar() }
