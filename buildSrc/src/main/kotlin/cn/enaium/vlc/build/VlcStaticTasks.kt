package cn.enaium.vlc.build

import java.io.File
import javax.inject.Inject
import org.gradle.api.DefaultTask
import org.gradle.api.GradleException
import org.gradle.api.file.DirectoryProperty
import org.gradle.api.file.RegularFileProperty
import org.gradle.api.provider.Property
import org.gradle.api.tasks.Input
import org.gradle.api.tasks.InputFile
import org.gradle.api.tasks.OutputFile
import org.gradle.api.tasks.TaskAction
import org.gradle.process.ExecOperations

abstract class BuildVlcStaticTask @Inject constructor(
    private val execOperations: ExecOperations,
) : DefaultTask() {
    @get:Input
    abstract val slug: Property<String>

    @get:InputFile
    abstract val scriptFile: RegularFileProperty

    @get:InputFile
    abstract val configureInput: RegularFileProperty

    @get:Input
    abstract val outputDir: Property<File>

    @get:OutputFile
    abstract val archiveFile: RegularFileProperty

    @get:OutputFile
    abstract val linkerOptionsFile: RegularFileProperty

    @TaskAction
    fun run() {
        val output = outputDir.get()
        val script = scriptFile.get().asFile
        val slugValue = slug.get()
        val windowsBash = if (System.getProperty("os.name").lowercase().contains("win")) {
            listOfNotNull(
                System.getenv("MSYS2_ROOT")?.let { File(it, "usr/bin/bash.exe") },
                File("C:/msys64/usr/bin/bash.exe"),
            ).firstOrNull { it.isFile }
        } else {
            null
        }
        val bash = windowsBash?.absolutePath ?: "bash"
        val scriptPath = script.absolutePath.replace('\\', '/')
        val outputPath = output.absolutePath.replace('\\', '/')
        execOperations.exec {
            if (windowsBash != null) {
                commandLine(
                    bash,
                    "-c",
                    "export PATH=/mingw64/bin:/usr/bin:/bin; export MSYSTEM=MINGW64; " +
                        "exec bash \"\$0\" \"\$1\" \"\$2\"",
                    scriptPath,
                    slugValue,
                    outputPath,
                )
            } else {
                commandLine(bash, scriptPath, slugValue, outputPath)
            }
            environment("JOBS", Runtime.getRuntime().availableProcessors().toString())
        }
        val archive = archiveFile.get().asFile
        if (!archive.isFile) {
            throw GradleException("Static VLC build did not produce ${archive.absolutePath}")
        }
        val flags = linkerOptionsFile.get().asFile
        if (!flags.isFile) {
            throw GradleException("Static VLC build did not produce ${flags.absolutePath}")
        }
    }
}

abstract class GenerateVlcDefTask : DefaultTask() {
    @get:Input
    abstract val staticDir: Property<File>

    @get:InputFile
    abstract val linkerOptionsFile: RegularFileProperty

    @get:OutputFile
    abstract val outputFile: RegularFileProperty

    @TaskAction
    fun run() {
        val dir = staticDir.get()
        val linkerOpts = linkerOptionsFile.get().asFile.readText().trim()
        val def = buildString {
            appendLine("headers = vlc_shim.h")
            appendLine("headerFilter = vlc/** vlc_shim.h")
            appendLine("package = cn.enaium.vlc.cinterop")
            appendLine("compilerOpts = -DVLC_KMP_CINTEROP=1")
            appendLine("staticLibraries = ${VlcStatic.ARCHIVE_NAME}")
            appendLine("libraryPaths = ${dir.absolutePath}")
            if (linkerOpts.isNotEmpty()) {
                appendLine("linkerOpts = $linkerOpts")
            }
        }
        val out = outputFile.get().asFile
        out.parentFile?.mkdirs()
        out.writeText(def)
    }
}
