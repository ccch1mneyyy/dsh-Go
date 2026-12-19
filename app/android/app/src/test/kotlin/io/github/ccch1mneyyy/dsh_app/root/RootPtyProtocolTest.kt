package io.github.ccch1mneyyy.dsh_app.root

import android.content.ContextWrapper
import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.nio.file.Files
import java.util.ArrayDeque
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

class RootPtyProtocolTest {
    @Test fun syncSkipsBannerAndFramesRoundTrip() {
        val wire = ByteArrayOutputStream().apply {
            write("MagiskSU: granting root...\n".toByteArray())
            write(RootPtyProtocol.MAGIC)
            // READY(uid=0, childPid=4321)
            RootPtyProtocol.writeFrame(
                this,
                RootPtyProtocol.TYPE_READY,
                byteArrayOf(0, 0, 0, 0, 0, 0, 0x10, 0xe1.toByte()),
            )
            // DATA
            RootPtyProtocol.writeFrame(this, RootPtyProtocol.TYPE_DATA, "hello \u4e2d\u6587".toByteArray(Charsets.UTF_8))
            // EXIT(exitCode=0, termSignal=0)
            RootPtyProtocol.writeFrame(this, RootPtyProtocol.TYPE_EXIT, ByteArray(8))
        }.toByteArray()

        val input = ByteArrayInputStream(wire)
        RootPtyProtocol.syncMagic(input)
        val readyFrame = RootPtyProtocol.readFrame(input)!!
        assertEquals(RootPtyProtocol.TYPE_READY, readyFrame.type)
        assertEquals(RootPtyProtocol.Ready(0, 4321), RootPtyProtocol.decodeReady(readyFrame.payload))

        val dataFrame = RootPtyProtocol.readFrame(input)!!
        assertEquals(RootPtyProtocol.TYPE_DATA, dataFrame.type)
        assertEquals("hello \u4e2d\u6587", String(dataFrame.payload, Charsets.UTF_8))

        val exitFrame = RootPtyProtocol.readFrame(input)!!
        assertEquals(RootPtyProtocol.TYPE_EXIT, exitFrame.type)
        assertEquals(RootPtyProtocol.Exit(0, 0), RootPtyProtocol.decodeExit(exitFrame.payload))
        assertNull(RootPtyProtocol.readFrame(input))
    }

    @Test fun resizeClampsAndSignalEnforcesAllowlistAndCommandQuotesSafely() {
        val resized = RootPtyProtocol.encodeResize(1, 999, 100, 200)
        assertEquals(8, resized.size)
        // cols clamped to 2, rows clamped to 200
        assertEquals(0, resized[0].toInt() and 0xff)
        assertEquals(2, resized[1].toInt() and 0xff)
        assertEquals(0, resized[2].toInt() and 0xff)
        assertEquals(200, resized[3].toInt() and 0xff)

        assertArrayEquals(byteArrayOf(2), RootPtyProtocol.encodeSignal(2))
        try {
            RootPtyProtocol.encodeSignal(11) // SIGSEGV disallowed
            fail("Expected IllegalArgumentException")
        } catch (_: IllegalArgumentException) {
        }

        val cmd = RootPtyProtocol.buildSuCommand("/data/app/lib/arm64/libdsh-pty.so", "/system/bin/sh", "/data/local/tmp", 80, 24)
        assertEquals(3, cmd.size)
        assertEquals(listOf("su", "-c"), cmd.take(2))
        assertTrue(cmd[2].startsWith("exec '/data/app/lib/arm64/libdsh-pty.so'"))
    }

    @Test fun ringBufferRetainsExactLastCapacityBytesAcrossWraparound() {
        val ring = ByteRingBuffer(capacity = 8)
        ring.append("12345".toByteArray())
        assertEquals("12345", String(ring.snapshot()))
        ring.append("67890".toByteArray())
        assertEquals("34567890", String(ring.snapshot()))
        ring.append("abcdefghijkl".toByteArray())
        assertEquals("efghijkl", String(ring.snapshot()))
    }

    /** Thread-agnostic in-memory pipe (Java PipedInputStream breaks when reader threads switch). */
    private class BytePipe {
        private val lock = Object()
        private val queue = ArrayDeque<Byte>()
        private var closed = false

        val output: OutputStream = object : OutputStream() {
            override fun write(b: Int) {
                synchronized(lock) {
                    if (closed) throw java.io.IOException("Pipe closed")
                    queue.addLast(b.toByte())
                    lock.notifyAll()
                }
            }
            override fun write(b: ByteArray, off: Int, len: Int) {
                synchronized(lock) {
                    if (closed) throw java.io.IOException("Pipe closed")
                    for (i in off until off + len) queue.addLast(b[i])
                    lock.notifyAll()
                }
            }
            override fun close() {
                synchronized(lock) {
                    closed = true
                    lock.notifyAll()
                }
            }
        }

        val input: InputStream = object : InputStream() {
            override fun read(): Int {
                synchronized(lock) {
                    while (queue.isEmpty() && !closed) lock.wait()
                    if (queue.isEmpty()) return -1
                    return queue.removeFirst().toInt() and 0xff
                }
            }
            override fun read(b: ByteArray, off: Int, len: Int): Int {
                if (len == 0) return 0
                synchronized(lock) {
                    while (queue.isEmpty() && !closed) lock.wait()
                    if (queue.isEmpty()) return -1
                    var n = 0
                    while (n < len && queue.isNotEmpty()) {
                        b[off + n] = queue.removeFirst()
                        n++
                    }
                    return n
                }
            }
            override fun close() {
                synchronized(lock) {
                    closed = true
                    lock.notifyAll()
                }
            }
        }
    }

    private class FakePtyProcess(private val uid: Int = 0, private val childPid: Int = 9001) : Process() {
        private val appToHelper = BytePipe()
        private val helperToApp = BytePipe()
        private val errStream = ByteArrayInputStream("su notice\n".toByteArray())
        val destroyed = AtomicBoolean(false)
        val stdinClosed = CountDownLatch(1)
        val receivedFrames = CopyOnWriteArrayList<RootPtyProtocol.Frame>()

        init {
            Thread({
                try {
                    helperToApp.output.write(RootPtyProtocol.MAGIC)
                    val ready = byteArrayOf(
                        (uid ushr 24).toByte(), (uid ushr 16).toByte(), (uid ushr 8).toByte(), uid.toByte(),
                        (childPid ushr 24).toByte(), (childPid ushr 16).toByte(), (childPid ushr 8).toByte(), childPid.toByte(),
                    )
                    RootPtyProtocol.writeFrame(helperToApp.output, RootPtyProtocol.TYPE_READY, ready)
                    while (true) {
                        val f = RootPtyProtocol.readFrame(appToHelper.input) ?: break
                        receivedFrames += f
                        if (f.type == RootPtyProtocol.TYPE_DATA) {
                            RootPtyProtocol.writeFrame(helperToApp.output, RootPtyProtocol.TYPE_DATA, f.payload)
                        } else if (f.type == RootPtyProtocol.TYPE_CLOSE) {
                            RootPtyProtocol.writeFrame(helperToApp.output, RootPtyProtocol.TYPE_EXIT, ByteArray(8))
                            break
                        }
                    }
                } catch (_: Exception) {
                } finally {
                    stdinClosed.countDown()
                    runCatching { helperToApp.output.close() }
                }
            }, "fake-pty-helper").apply { isDaemon = true; start() }
        }

        override fun getOutputStream(): OutputStream = appToHelper.output
        override fun getInputStream(): InputStream = helperToApp.input
        override fun getErrorStream(): InputStream = errStream
        override fun waitFor(): Int = 0
        override fun waitFor(timeout: Long, unit: TimeUnit): Boolean = stdinClosed.await(timeout, unit)
        override fun exitValue(): Int = 0
        override fun destroy() {
            destroyed.set(true)
            runCatching { appToHelper.output.close() }
            runCatching { helperToApp.output.close() }
        }
        override fun destroyForcibly(): Process {
            destroy()
            return this
        }
        override fun isAlive(): Boolean = !destroyed.get() && stdinClosed.count > 0
    }

    @Test fun managerEnforcesGateUidZeroMaxPtysAndKillAllRevocation() {
        val tempHelper = Files.createTempFile("libdsh-pty-", ".so").toFile().apply { setExecutable(true) }
        val ctx = object : ContextWrapper(null) {}
        val unlocked = AtomicBoolean(false)
        val events = CopyOnWriteArrayList<Map<String, Any?>>()
        val outputLatch = CountDownLatch(1)
        val processes = CopyOnWriteArrayList<FakePtyProcess>()
        val nextUid = AtomicInteger(0)

        val manager = RootPtyManager(
            context = ctx,
            isGateUnlocked = { unlocked.get() },
            onEvent = { ev ->
                events += ev
                if (ev["type"] == "output") outputLatch.countDown()
            },
            helperFileProvider = { tempHelper },
            spawn = { FakePtyProcess(uid = nextUid.get()).also { processes += it } },
            commandBuilder = { _, shell, cwd, cols, rows ->
                RootPtyProtocol.buildSuCommand("/data/app/lib/arm64/libdsh-pty.so", shell, cwd, cols, rows)
            },
        )

        try {
            // Locked gate refuses create without spawning su.
            try {
                manager.create("t1")
                fail("Expected rootPluginRequired")
            } catch (e: RootPtyException) {
                assertEquals(RootAccessGate.REASON_PLUGIN_REQUIRED, e.code)
            }
            assertTrue(processes.isEmpty())

            // Non-zero UID in READY is rejected as denied.
            unlocked.set(true)
            nextUid.set(2000)
            try {
                manager.create("bad-uid")
                fail("Expected denied")
            } catch (e: RootPtyException) {
                assertEquals("denied", e.code)
            }

            // UID 0 succeeds, streams raw echoed bytes, enforces MAX_PTYS = 4.
            nextUid.set(0)
            val info = manager.create("t1", cols = 100, rows = 30)
            assertEquals("running", info["state"])
            val attach = manager.attach("t1")
            assertEquals(true, attach["writable"])
            assertTrue(manager.write("t1", "echo ok\n".toByteArray(Charsets.UTF_8)))
            assertTrue(manager.resize("t1", 120, 40))
            assertTrue("Should receive batched PTY output", outputLatch.await(3, TimeUnit.SECONDS))
            val outEvent = events.first { it["type"] == "output" }
            assertEquals("echo ok\n", String(outEvent["bytes"] as ByteArray, Charsets.UTF_8))

            // Fill remaining slots up to MAX_PTYS = 4, then 5th fails.
            manager.create("t2")
            manager.create("t3")
            manager.create("t4")
            assertEquals(4, manager.activeCount())
            try {
                manager.create("t5")
                fail("Expected maxPtysReached")
            } catch (e: RootPtyException) {
                assertEquals("maxPtysReached", e.code)
            }

            // killAll("revoked") tears down all helpers and notifies listeners.
            manager.killAll("revoked")
            assertEquals(0, manager.activeCount())
            assertTrue(events.any { it["type"] == "state" && it["reason"] == "revoked" && it["writable"] == false })
            for (p in processes.drop(1)) {
                assertTrue("Helper stdin must close on revocation", p.stdinClosed.await(3, TimeUnit.SECONDS))
            }
        } finally {
            tempHelper.delete()
        }
    }
}
