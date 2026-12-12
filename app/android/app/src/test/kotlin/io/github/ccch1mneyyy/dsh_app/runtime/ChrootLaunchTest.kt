package io.github.ccch1mneyyy.dsh_app.runtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ChrootLaunchTest {
    private val root = "/data/user/0/io.github.ccch1mneyyy.dsh_app/files/runtime/rootfs"
    private val native = "/data/app/x/lib/arm64"
    private val su = "/system/bin/su"
    private val command = "echo \$\$ > /tmp/dsh-web.pid; exec /usr/local/bin/dsh web --host 127.0.0.1 --port 3080 --no-open"

    private val binds = listOf(
        "/dev", "/dev/urandom:/dev/random", "/proc", "/proc/self/fd:/dev/fd",
        "/proc/self/fd/0:/dev/stdin", "/proc/self/fd/1:/dev/stdout", "/proc/self/fd/2:/dev/stderr",
        "/sys", "$root/var/lib/dsh-app/empty:/sys/fs/selinux",
        "$root/var/lib/dsh-app/shm:/dev/shm", "/system", "/apex",
    )
    private val guest = listOf("/usr/bin/env", "-i", "HOME=/root", "TZ=Asia/Shanghai", "/bin/sh", "-c", command)

    /** The shell word [ChrootLaunch] builds: single quotes, embedded ones escaped. */
    private fun quoteOf(value: String) = "'" + value.replace("'", "'\\''") + "'"

    private fun proot(bindList: List<String> = binds, tail: List<String> = guest) = listOf(
        "$native/libproot.so", "--kill-on-exit", "--link2symlink", "--sysvipc", "-L", "-0",
        "--rootfs=$root", "--cwd=/root",
    ) + bindList.flatMap { listOf("-b", it) } + tail

    private fun prepare(bindList: List<String> = binds) =
        ChrootLaunch.prepare(root, su, proot(bindList), 10353, 10353)

    @Test fun thePreparedCommandBecomesOneSuCall() {
        val plan = prepare()
        assertEquals(3, plan.argv.size)
        assertEquals(su, plan.argv[0])
        assertEquals("-c", plan.argv[1])
        // The launcher is the script's last line, one command: new root, then the guest
        // argv word for word. `steps + "a" + "b"` would have split it across lines.
        assertEquals(
            "exec chroot " + quoteOf(root) + " " + quoteOf("/usr/bin/setpriv") +
                " --reuid=10353 --regid=10353 --clear-groups " +
                plan.guest.joinToString(" ") { quoteOf(it) },
            plan.argv[2].trimEnd().lines().last(),
        )
    }

    @Test fun bindsBecomeRealMounts() {
        val plan = prepare()
        val script = plan.argv[2]
        // /system and /apex were binds under PRoot; a chroot mounts them.
        assertTrue(script.contains("mount --bind -- '/system' \"\$target\""))
        assertTrue(script.contains("realpath -m -- $root/system"))
        // Pseudo filesystems are recreated, not bound.
        assertTrue(script.contains("mount -t proc proc $root/proc"))
        assertTrue(script.contains("mount -t sysfs sysfs $root/sys"))
        // The rootfs-as-itself alias is not a mount point.
        assertFalse(script.contains("mount --bind '$root' $root"))
    }

    @Test fun deviceNodesLiveOnATmpfs() {
        val script = prepare().argv[2]
        // /data is mounted nodev, so a node that lives there cannot be opened: `>/dev/null`
        // would fail for the whole guest, and Node's spawn with stdio ignore with it.
        assertTrue(script.contains("mount -t tmpfs -o mode=755 tmpfs $root/dev"))
        assertTrue(script.contains("mknod $root/dev/null c 1 3"))
        assertTrue(script.contains("mknod $root/dev/urandom c 1 9"))
        assertFalse(script.contains("cp -a /dev/"))
    }

    @Test fun rootGuestSkipsSetpriv() {
        // 「以 root 运行」 (RootSupport): the guest is already root after chroot.
        val plan = ChrootLaunch.prepare(root, su, proot(), 0, 0)
        val launcher = plan.argv[2].trimEnd().lines().last()
        assertTrue(launcher.startsWith("exec chroot " + quoteOf(root) + " "))
        assertFalse(launcher.contains("/usr/bin/setpriv"))
        assertTrue(launcher.endsWith(plan.guest.joinToString(" ") { quoteOf(it) }))
    }

    @Test fun phoneStorageIsMountedWhenPresent() {
        val plan = prepare(binds + "/storage/emulated/0:/sdcard")
        assertTrue(plan.argv[2].contains("mount --bind -- '/storage/emulated/0'"))
    }

    @Test fun cwdBecomesACdInTheGuestShell() {
        val plan = prepare()
        // chroot(1) chdirs to the new root; --cwd=/root is restored in the guest shell,
        // which is why the guest's last element carries the prefix.
        assertEquals("cd '/root' || exit 1; $command", plan.guest.last())
        // Nothing inside the guest argv is re-quoted into the shell word a second time.
        assertFalse(plan.argv[2].contains("cd '/root' || exit 1; $command"))
    }

    @Test fun unknownProotFlagsStayOnProot() {
        try {
            ChrootLaunch.prepare(root, su, listOf("$native/libproot.so", "--unknown", "--rootfs=$root", "/usr/bin/env", "-i", "/bin/sh"), 10353, 10353)
            throw AssertionError("expected Unsupported")
        } catch (_: ChrootLaunch.Unsupported) {
        }
    }

    @Test fun aCommandWithoutEnvStaysOnProot() {
        try {
            ChrootLaunch.prepare(root, su, listOf("$native/libproot.so", "--rootfs=$root", "/bin/sh", "-c", "true"), 10353, 10353)
            throw AssertionError("expected Unsupported")
        } catch (_: ChrootLaunch.Unsupported) {
        }
    }

    @Test fun missingSetprivIsAnUnavailableRuntime() {
        // JVM tests use a fixture tree, so assert the probe on a real temporary directory.
        val dir = java.nio.file.Files.createTempDirectory("chroot-launch").toFile()
        try {
            assertEquals(ChrootLaunch.MISSING_RUNTIME,
                ChrootLaunch.unavailable(dir, 34, "arm64-v8a", su))
        } finally {
            dir.delete()
        }
    }

    @Test fun runtimeProbeUsesPresenceNotAppExecPermission() {
        val dir = java.nio.file.Files.createTempDirectory("chroot-launch").toFile()
        try {
            java.io.File(dir, "usr/sbin").mkdirs()
            java.io.File(dir, "usr/bin").mkdirs()
            java.io.File(dir, "bin").mkdirs()
            // Deliberately 0644: the probe must check presence, not execution. A broken
            // executable is the launch's job to report, not a reason to hide the switch.
            java.io.File(dir, "usr/sbin/chroot").writeText("fixture")
            java.io.File(dir, "usr/bin/setpriv").writeText("fixture")
            java.io.File(dir, "bin/sh").writeText("fixture")
            assertEquals(null, ChrootLaunch.unavailable(dir, 34, "arm64-v8a", su))
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test fun noSuMeansNoChroot() {
        assertEquals(ChrootLaunch.NO_ROOT, ChrootLaunch.unavailable(java.io.File(root), 34, "arm64-v8a", null))
        assertEquals(null, ChrootLaunch.suPath { false })
        assertEquals("/system/bin/su", ChrootLaunch.suPath { it == "/system/bin/su" })
    }

    @Test fun guestRunsAsTheAppIdentity() {
        val plan = prepare()
        assertTrue(plan.argv[2].contains("--reuid=10353 --regid=10353 --clear-groups"))
    }

    @Test fun liveDevLinksAreNotRebound() {
        val script = prepare().argv[2]
        assertTrue(script.contains("realpath -m -- $root/system"))
        // The script's host bind list must not carry a literal bind to /dev/fd etc.
        assertFalse(script.contains("mount --bind -- '/proc/self/fd'"))
        assertFalse(script.contains("mount --bind -- '/dev/urandom'"))
    }

    @Test fun rootfsAliasIsNotMounted() {
        assertFalse(prepare(binds + "$root:$root").argv[2].contains("mount --bind -- '$root'"))
    }
}
