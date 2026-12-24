/*
 * Copyright (c) 2026 Enaium
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation; either version 2 of the License, or
 * (at your option) any later version.
 */

package cn.enaium.vlc

import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.assertDoesNotThrow
import java.io.File
import java.util.concurrent.atomic.AtomicInteger
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class VlcJvmTest {

    private fun samplePath(): String =
        File(
            checkNotNull(javaClass.getResource("/sample.mp4")) {
                "sample.mp4 missing from test resources"
            }.toURI(),
        ).path

    private fun engineOptions(vararg extra: String): List<String> = buildList {
        add("--avcodec-hw=none")
        // VideoToolbox is a separate decoder module on macOS and must be
        // disabled explicitly; its repeated init/teardown can crash VLC's
        // module_unneed() path in the test JVM.
        if (System.getProperty("os.name").orEmpty().lowercase().contains("mac")) {
            add("--no-videotoolbox")
        }
        if (System.getProperty("os.name").orEmpty().lowercase().contains("win")) {
            add("--file-logging")
            add("--logfile=${File("build/vlc-jvm-test.log").absolutePath}")
            add("--logmode=text")
            add("--verbose=2")
        }
        addAll(extra)
    }

    @Test
    fun `jni bridge loads statically linked libVLC`() {
        assertTrue(Vlc.version.startsWith("3.0.24"), "expected bundled libVLC 3.0.24, got ${Vlc.version}")
        val osName = System.getProperty("os.name").orEmpty().lowercase()
        val os = when {
            osName.contains("mac") || osName.contains("darwin") -> "darwin"
            osName.contains("linux") -> "linux"
            else -> "windows"
        }
        val arch = System.getProperty("os.arch").orEmpty().lowercase().let {
            if (it.contains("aarch64") || it.contains("arm64")) "aarch64" else "x86_64"
        }
        val classifier = "$os-$arch"
        val runtimeArchive = javaClass.getResource("/cn/enaium/vlc/native/$classifier/vlc-runtime.zip")
        assertEquals(null, runtimeArchive, "JNI artifact must not contain a dynamic VLC runtime archive")
    }

    @Test
    fun `version and capabilities are reported`() {
        assertTrue(Vlc.version.isNotBlank())
        val engine = Vlc.create(engineOptions("--vout=dummy", "--aout=dummy"))
        try {
            assertEquals(Vlc.platform, engine.capabilities.platform)
            assertTrue(engine.capabilities.nativeLibVlc)
            assertContains(engine.capabilities.protocols, "https")
        } finally {
            engine.close()
        }
    }

    @Test
    fun `media metadata and tracks are readable`() = runBlocking {
        val engine = Vlc.create(engineOptions("--vout=dummy", "--aout=dummy"))
        try {
            val media = engine.createMedia(samplePath())
            try {
                assertContains(media.mrl.orEmpty(), "sample.mp4")
                val parsed = async(start = CoroutineStart.UNDISPATCHED) {
                    withTimeout(10_000) {
                        media.events.first { event ->
                            event is VlcEvent.MediaParsedChanged &&
                                event.status == VlcParsedStatus.Done
                        }
                    }
                }
                assertTrue(media.parse(10_000))
                assertTrue(parsed.await() is VlcEvent.MediaParsedChanged)
                assertTrue(media.tracks().isNotEmpty(), "expected at least one track")
            } finally {
                media.close()
            }
        } finally {
            engine.close()
        }
    }

    @Test
    fun `closed player and media reject access`() {
        val engine = Vlc.create(engineOptions("--vout=dummy", "--aout=dummy"))
        val media = engine.createMedia(samplePath())
        val player = engine.createMediaPlayer()
        player.close()
        media.close()
        engine.close()
        assertFailsWith<VlcException> { player.state }
        assertFailsWith<VlcException> { media.mrl }
    }

    @Test
    fun `list player rejects null and cross-engine objects`() {
        val first = Vlc.create(engineOptions("--vout=dummy", "--aout=dummy"))
        val second = Vlc.create(engineOptions("--vout=dummy", "--aout=dummy"))
        val list = first.createMediaList()
        val listPlayer = first.createMediaListPlayer()
        try {
            assertFailsWith<VlcException> { listPlayer.play() }
            listPlayer.mediaList = list
            assertFailsWith<VlcException> { listPlayer.mediaList = null }

            val foreign = second.createMedia(samplePath())
            try {
                assertFailsWith<VlcException> { list.add(foreign) }
            } finally {
                foreign.close()
            }
        } finally {
            listPlayer.close()
            list.close()
            first.close()
            second.close()
        }
    }

    @Test
    fun `player emits a playing event`() = runBlocking {
        val engine = Vlc.create(engineOptions("--vout=dummy", "--aout=dummy"))
        val media = engine.createMedia(samplePath())
        val player = engine.createMediaPlayer()
        try {
            player.media = media
            val playing = async(start = CoroutineStart.UNDISPATCHED) {
                withTimeout(20_000) {
                    player.events.first { it is VlcEvent.PlayerPlaying }
                }
            }
            player.play()
            playing.await()
        } finally {
            player.close()
            media.close()
            engine.close()
        }
    }

    @Test
    fun `playback restarts after end`() = runBlocking {
        val engine = Vlc.create(engineOptions("--vout=dummy", "--aout=dummy"))
        val media = engine.createMedia(samplePath())
        val player = engine.createMediaPlayer()
        try {
            player.media = media
            player.play()
            withTimeout(20_000) {
                while (player.duration <= 0 && player.state != VlcState.Error) delay(50)
            }
            assertTrue(player.duration > 0, "duration should be known")
            player.time = (player.duration - 300).coerceAtLeast(1)
            withTimeout(20_000) {
                while (player.state != VlcState.Ended && player.state != VlcState.Error) delay(50)
            }
            assertTrue(player.state == VlcState.Ended, "expected the media to reach its end")

            // Mirror PlayerApp.togglePlayback: libVLC needs stop() before play().
            player.stop()
            player.play()
            withTimeout(20_000) {
                while (player.state != VlcState.Playing &&
                    player.state != VlcState.Paused &&
                    player.state != VlcState.Error
                ) {
                    delay(50)
                }
            }
            assertTrue(player.state != VlcState.Error, "restart reported an error")
            withTimeout(10_000) {
                while (player.time <= 0 && player.state != VlcState.Ended) delay(50)
            }
            assertTrue(player.time > 0 || player.state == VlcState.Ended, "playback did not restart")
        } finally {
            player.close()
            media.close()
            engine.close()
        }
    }

    @Test
    fun `auto video sink negotiates decoded frames`() = runBlocking {
        val engine = Vlc.create(engineOptions("--aout=dummy"))
        val media = engine.createMedia(samplePath())
        val player = engine.createMediaPlayer()
        val frameWidth = AtomicInteger(0)
        try {
            player.setVideoSink { frame -> frameWidth.set(frame.width) }
            player.media = media
            player.play()
            withTimeout(20_000) {
                while (frameWidth.get() <= 0 && player.state != VlcState.Error) delay(20)
            }
            assertTrue(player.state != VlcState.Error, "libVLC reported an error state")
            assertTrue(frameWidth.get() > 0, "format callback did not produce a frame")
        } finally {
            player.close()
            media.close()
            engine.close()
        }
    }

    @Test
    fun `player plays the sample and advances time`() = runBlocking {
        val engine = Vlc.create(
            engineOptions("--vout=dummy", "--aout=dummy", "--no-video-title-show"),
        )
        val media = engine.createMedia(samplePath())
        val player = engine.createMediaPlayer()
        try {
            player.media = media
            player.play()
            withTimeout(20_000) {
                while (player.state != VlcState.Playing &&
                    player.state != VlcState.Paused &&
                    player.state != VlcState.Ended &&
                    player.state != VlcState.Error
                ) {
                    delay(50)
                }
            }
            assertTrue(player.state != VlcState.Error, "libVLC reported an error state")
            withTimeout(10_000) {
                while (player.time <= 0 && player.state != VlcState.Ended) delay(50)
            }
            assertTrue(player.duration > 0, "duration should be known")
            assertTrue(player.time > 0 || player.state == VlcState.Ended, "playback did not advance")
            player.volume = 50
            assertTrue(player.volume in 0..100)
        } finally {
            assertDoesNotThrow { player.close() }
            assertDoesNotThrow { media.close() }
            assertDoesNotThrow { engine.close() }
        }
    }
}
