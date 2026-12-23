package io.github.ccch1mneyyy.dsh_app.runtime

import java.io.File
import org.junit.Assert.*
import org.junit.Test

class ChrootLaunchTest {
    private val runtime = "/data/user/0/io.github.ccch1mneyyy.dsh_app/files/runtime"
    private val root = "$runtime/rootfs"
    private val command = "echo " + '$' + '$' + " > /tmp/dsh-web.pid; exec /usr/local/bin/dsh web --host 127.0.0.1 --port 3080 --no-open"

    private val fixedBinds = listOf(
        "/dev", "/dev/urandom:/dev/random", "/proc", "/proc/self/fd:/dev/fd",
        "/proc/self/fd/0:/dev/stdin", "/proc/self/fd/1:/dev/stdout", "/proc/self/fd/2:/dev/stderr",
        "/sys", "$root/var/lib/dsh-app/empty:/sys/fs/selinux",
        "$root/var/lib/dsh-app/shm:/dev/shm", "/system", "/apex",
    )
    private val guest = listOf("/usr/bin/env", "-i", "HOME=/root", "DSH_GO_RUNTIME_ROOT=$root", "/bin/sh", "-c", command)

    private fun proot(binds: List<String> = fixedBinds, tail: List<String> = guest) = listOf(
        "/data/app/x/lib/arm64/libproot.so", "--kill-on-exit", "--link2symlink", "--sysvipc", "-L", "-0",
        "--rootfs=$root", "--cwd=/root",
    ) + binds.flatMap { listOf("-b", it) } + tail

    private val hostEnv = linkedMapOf(
        "PATH" to "/system/bin:/system/xbin", "HOME" to "/files", "PROOT_TMP_DIR" to "/tmp",
        "PROOT_LOADER" to "/x/libproot.so", "LD_LIBRARY_PATH" to "/x",
        "TMPDIR" to "/cache/proot-tmp", "ANDROID_ROOT" to "/system",
    )

    private fun plan(argv: List<String> = proot(), groups: List<Int> = listOf(1077, 3001), env: Map<String, String> = hostEnv) =
        ChrootLaunch.prepare(File(root), argv, env, 10403, groups, "/system/bin/su")

    @Test fun theRuntimeTemplateMapsOntoAChrootLauncher() {
        val plan = plan()
        assertEquals(listOf("/system/bin/su", "-c", "exec /system/bin/sh '$runtime/chroot-launch.sh'"), plan.command)
        assertEquals(
            mapOf("PATH" to "/system/bin:/system/xbin", "HOME" to "/files", "TMPDIR" to "/cache/proot-tmp",
                "ANDROID_ROOT" to "/system"),
            plan.environment,
        )
        val script = plan.script
        assertTrue(script.startsWith("#!/system/bin/sh\n"))
        assertTrue(script.contains("R='$root'\n"))
        assertTrue(script.contains("exec /system/bin/unshare -m /system/bin/sh \"\$0\"\n"))
        assertTrue(script.contains("/system/bin/mknod \"\$R/dev/null\" c 1 3"))
        assertTrue(script.contains("/system/bin/mknod \"\$R/dev/ptmx\" c 5 2"))
        assertTrue(script.contains("ln -sfn /proc/self/fd \"\$R/dev/fd\""))
        assertTrue(script.contains("--bind \"\$R/var/lib/dsh-app/shm\" \"\$R/dev/shm\""))
        assertTrue(script.contains("--bind /system \"\$R/system\""))
        assertTrue(script.contains("--bind /apex \"\$R/apex\""))
        assertTrue(script.contains("exec /system/bin/chroot \"\$R\" /usr/bin/setpriv --reuid=10403 --regid=10403 --groups=1077,3001 -- /usr/bin/env -i"))
        assertTrue(script.endsWith("  '/bin/sh' '-c' 'echo " + '$' + '$' + " > /tmp/dsh-web.pid; exec /usr/local/bin/dsh web --host 127.0.0.1 --port 3080 --no-open'\n"))
    }

    @Test fun phoneStorageAndTheRootfsAliasPassThrough() {
        val binds = fixedBinds + listOf("/storage/emulated/0:/sdcard", "/storage", "$root:$root")
        val script = plan(proot(binds)).script
        assertTrue(script.contains("mkdir -p \"\$R/sdcard\" && \$M --bind '/storage/emulated/0' \"\$R/sdcard\""))
        assertTrue(script.contains("mkdir -p \"\$R/storage\" && \$M --bind '/storage' \"\$R/storage\""))
        assertFalse(script.contains("--bind '$root:$root'"))
    }

    @Test fun noSupplementaryGroupsClearsThem() {
        val script = plan(groups = emptyList()).script
        assertFalse(script.contains("--groups="))
        assertTrue(script.contains("--regid=10403 --clear-groups -- "))
    }

    @Test fun anythingElseIsUnsupportedAndTheCallerStaysOnProot() {
        val cases = listOf(
            proot(fixedBinds + "/data/other:/mnt"),
            proot(fixedBinds.drop(1)),
            proot(fixedBinds + "/dev"),
            proot(tail = listOf("/bin/sh", "-c", command)),
            listOf("/data/app/x/lib/arm64/libproot.so", "--rootfs=$root") + guest,
            proot(fixedBinds + listOf("/storage/emulated/0:/sdcard", "/storage/emulated/0:/sdcard")),
            proot(fixedBinds + "/storage/emulated/0:/elsewhere"),
        )
        for (argv in cases) {
            try {
                plan(argv)
                fail("expected Unsupported for $argv")
            } catch (_: ChrootLaunch.Unsupported) {
            }
        }
        try {
            ChrootLaunch.prepare(File("/rootfs"), proot(), hostEnv, 1, emptyList(), "/system/bin/su")
            fail("expected Unsupported for shallow rootfs")
        } catch (_: ChrootLaunch.Unsupported) {
        }
        try {
            // A PRoot argv prepared for another rootfs never maps onto this one.
            ChrootLaunch.prepare(File("/other/rootfs"), proot(), hostEnv, 1, emptyList(), "/system/bin/su")
            fail("expected Unsupported for another rootfs")
        } catch (_: ChrootLaunch.Unsupported) {
        }
    }

    @Test fun identityReadsTheAppUidAndGroups() {
        val status = "Name:\tapp\nUid:\t10403\t10403\t10403\t10403\nGroups:\t1077 3001 3002 \n"
        assertEquals(10403 to listOf(1077, 3001, 3002), ChrootLaunch.identity(status))
        assertEquals(10403 to emptyList<Int>(), ChrootLaunch.identity("Uid:\t10403\t10403\t10403\t10403\n"))
        assertNull(ChrootLaunch.identity("Name:\tapp\n"))
    }

    @Test fun quoteEscapesSingleQuotes() {
        assertEquals("'a'\\''b c'", ChrootLaunch.quote("a'b c"))
        try {
            ChrootLaunch.quote("a\u0000b")
            fail("expected NUL rejection")
        } catch (_: IllegalArgumentException) {
        }
    }
}
