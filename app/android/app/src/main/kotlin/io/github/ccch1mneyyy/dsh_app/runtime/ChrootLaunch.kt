package io.github.ccch1mneyyy.dsh_app.runtime

import java.io.File

/**
 * Root-only launch: enter the unpacked rootfs with a real chroot inside a private mount
 * namespace. The prepared PRoot argv and guest environment stay the same; only the host
 * launcher changes (su → unshare -m → bind mounts → chroot → setpriv back to the app UID).
 *
 * Needs working root (su) plus Android's toybox unshare/mount/chroot. A bind the runtime
 * template does not use is [Unsupported] and the caller stays on PRoot.
 */
object ChrootLaunch {
    /** Fallback reasons. */
    const val FAILED = "chrootFailed"
    const val UNSUPPORTED = "chrootUnsupported"
    const val UNAVAILABLE = "chrootUnavailable"

    /** Exit code of the generated script when the namespace or a mount failed before DSH. */
    const val SETUP_FAILED = 97

    const val SCRIPT = "chroot-launch.sh"

    /** Host tools the launcher runs before it enters the rootfs. */
    private val HOST_TOOLS = listOf(
        "/system/bin/sh", "/system/bin/unshare", "/system/bin/mount", "/system/bin/chroot", "/system/bin/mknod",
    )

    /** `su` is provided by Magisk/KernelSU/APatch at one of these fixed places. */
    private val SU_PATHS = listOf("/system/bin/su", "/system/xbin/su", "/sbin/su")

    /** Device nodes recreated inside the tmpfs /dev: name to major/minor. */
    private val DEVICES = listOf(
        "null" to "1 3", "zero" to "1 5", "full" to "1 7", "random" to "1 8",
        "urandom" to "1 9", "tty" to "5 0", "ptmx" to "5 2",
    )

    class Unsupported(reason: String) : IllegalArgumentException("chroot: unsupported launch ($reason)")

    data class Plan(
        /** Host argv: `<su> -c "exec /system/bin/sh '<script path>'"`. */
        val command: List<String>,
        /** Host environment for the su child only; the guest environment travels inside [script]. */
        val environment: Map<String, String>,
        /** The generated launcher, written to [scriptFile] before the start. */
        val script: String,
    )

    fun findSu(): String? = SU_PATHS.firstOrNull { File(it).exists() }

    fun available(): String? = when {
        HOST_TOOLS.any { !File(it).canExecute() } || findSu() == null -> UNAVAILABLE
        else -> null
    }

    /** Beside the rootfs, inside the app-private runtime directory. */
    fun scriptFile(runtimeDir: File): File = File(runtimeDir, SCRIPT)

    /** The app's own UID and supplementary groups, parsed from `/proc/self/status`. */
    fun identity(status: String): Pair<Int, List<Int>>? {
        val lines = status.lineSequence()
        val uid = lines.firstOrNull { it.startsWith("Uid:") }
            ?.removePrefix("Uid:")?.trim()?.split(Regex("\\s+"))?.firstOrNull()?.toIntOrNull() ?: return null
        val groupLine = lines.firstOrNull { it.startsWith("Groups:") }
        val groups = groupLine?.removePrefix("Groups:")?.trim()?.split(Regex("\\s+"))
            ?.filter { it.isNotEmpty() }?.mapNotNull { it.toIntOrNull() }.orEmpty()
        return uid to groups
    }

    /** Host argv: the found `su` runs the generated script. */
    fun command(runtimeDir: File, su: String): List<String> =
        listOf(su, "-c", "exec /system/bin/sh ${quote(scriptFile(runtimeDir).absolutePath)}")

    /** Single-quotes one shell word; guest values are arbitrary text. */
    fun quote(value: String): String {
        require('\u0000' !in value) { "chroot: invalid shell argument" }
        return "'" + value.replace("'", "'\\''") + "'"
    }

    /**
     * Maps the prepared PRoot argv and its host environment onto a chroot script for the app's
     * own [uid] and supplementary [groups], so rootfs files stay writable by PRoot later.
     */
    fun prepare(
        rootfs: File,
        argv: List<String>,
        hostEnv: Map<String, String>,
        uid: Int,
        groups: List<Int>,
        su: String,
    ): Plan {
        val rootPath = rootfs.canonicalPath
        if (rootPath.count { it == '/' } < 2) throw Unsupported("path")
        val prefix = listOf("--kill-on-exit", "--link2symlink", "--sysvipc", "-L", "-0", "--rootfs=$rootPath", "--cwd=/root")
        if (argv.firstOrNull()?.substringAfterLast('/') != "libproot.so" || argv.drop(1).take(prefix.size) != prefix) {
            throw Unsupported("prefix")
        }
        val envAt = argv.indexOf("/usr/bin/env")
        if (envAt < 0 || argv.getOrNull(envAt + 1) != "-i") throw Unsupported("command")
        val fixed = linkedSetOf(
            "/dev", "/dev/urandom:/dev/random", "/proc", "/proc/self/fd:/dev/fd",
            "/proc/self/fd/0:/dev/stdin", "/proc/self/fd/1:/dev/stdout", "/proc/self/fd/2:/dev/stderr",
            "/sys", "$rootPath/var/lib/dsh-app/empty:/sys/fs/selinux",
            "$rootPath/var/lib/dsh-app/shm:/dev/shm", "/system", "/apex",
        )
        val storage = linkedMapOf<String, String>()
        var at = 1 + prefix.size
        while (at < envAt) {
            if (argv[at] != "-b" || at + 1 >= envAt) throw Unsupported("bind")
            val value = argv[at + 1]
            when {
                value in fixed -> fixed.remove(value)
                // Direct's physical alias is meaningless inside a real chroot.
                value == "$rootPath:$rootPath" -> Unit
                value == "/storage" && "/storage" !in storage -> storage["/storage"] = "/storage"
                value.count { it == ':' } == 1 && value.startsWith('/') && value.endsWith(":/sdcard") &&
                    "/sdcard" !in storage -> storage["/sdcard"] = value.substringBefore(':')
                else -> throw Unsupported("bind")
            }
            at += 2
        }
        if (fixed.isNotEmpty()) throw Unsupported("bind")
        val guest = ArrayList<String>()
        var cmd = envAt + 2
        while (cmd < argv.size) {
            val arg = argv[cmd]
            if ('=' !in arg || !Regex("[A-Za-z_][A-Za-z0-9_]*").matches(arg.substringBefore('='))) break
            guest += arg
            cmd++
        }
        val guestCommand = argv.drop(cmd)
        if (guestCommand.isEmpty()) throw Unsupported("command")
        val host = linkedMapOf<String, String>()
        hostEnv.forEach { (key, value) -> if (!key.startsWith("PROOT_") && key != "LD_LIBRARY_PATH") host[key] = value }
        val runtimeDir = File(rootPath).parentFile ?: throw Unsupported("path")
        return Plan(command(runtimeDir, su), host, script(rootPath, uid, groups, storage, guest, guestCommand))
    }

    private fun script(
        rootPath: String,
        uid: Int,
        groups: List<Int>,
        storage: Map<String, String>,
        guestEnv: List<String>,
        guestCommand: List<String>,
    ): String = buildString {
        appendLine("#!/system/bin/sh")
        appendLine("# dsh-app chroot launch, rewritten on every start. Exit $SETUP_FAILED = setup failed before DSH.")
        appendLine("R=${quote(rootPath)}")
        // su may reset PATH; the system toybox mount resolves its helpers from it.
        appendLine("PATH=/system/bin:/system/xbin; export PATH")
        appendLine("if [ -z \"\${DSH_APP_CHROOT_NS:-}\" ]; then")
        appendLine("  DSH_APP_CHROOT_NS=1; export DSH_APP_CHROOT_NS")
        appendLine("  exec /system/bin/unshare -m /system/bin/sh \"\$0\"")
        appendLine("fi")
        appendLine("unset DSH_APP_CHROOT_NS")
        appendLine("M=/system/bin/mount")
        appendLine("fail() { echo \"[dsh-app] chroot: \$1 failed\" >&2; exit $SETUP_FAILED; }")
        appendLine("cd \"\$R/root\" || fail cwd")
        appendLine("mkdir -p \"\$R/system\" \"\$R/apex\" || fail mkdir")
        appendLine("\$M -t tmpfs tmpfs \"\$R/dev\" || fail dev")
        appendLine("mkdir -p \"\$R/dev/pts\" \"\$R/dev/shm\" || fail mkdir")
        appendLine("\$M --rbind /dev/pts \"\$R/dev/pts\" || fail devpts")
        for ((name, numbers) in DEVICES) {
            appendLine("/system/bin/mknod \"\$R/dev/$name\" c $numbers || fail devnode")
        }
        for ((link, target) in listOf("fd" to "/proc/self/fd", "stdin" to "/proc/self/fd/0",
            "stdout" to "/proc/self/fd/1", "stderr" to "/proc/self/fd/2")) {
            appendLine("ln -sfn $target \"\$R/dev/$link\" || fail link")
        }
        appendLine("\$M --bind \"\$R/var/lib/dsh-app/shm\" \"\$R/dev/shm\" || fail shm")
        appendLine("\$M --rbind /proc \"\$R/proc\" || fail proc")
        appendLine("\$M --rbind /sys \"\$R/sys\" || fail sys")
        appendLine("\$M --bind \"\$R/var/lib/dsh-app/empty\" \"\$R/sys/fs/selinux\" || fail selinux")
        appendLine("\$M --bind /system \"\$R/system\" || fail system")
        appendLine("\$M --bind /apex \"\$R/apex\" || fail apex")
        for ((guest, source) in storage) {
            appendLine("mkdir -p \"\$R$guest\" && \$M --bind ${quote(source)} \"\$R$guest\" || fail storage")
        }
        append("exec /system/bin/chroot \"\$R\" /usr/bin/setpriv --reuid=$uid --regid=$uid ")
        if (groups.isEmpty()) append("--clear-groups ") else append("--groups=${groups.joinToString(",")} ")
        append("-- /usr/bin/env -i")
        for (entry in guestEnv) append(" ${quote(entry)}")
        appendLine(" \\")
        append("  " + guestCommand.joinToString(" ") { quote(it) })
        append("\n")
    }
}
