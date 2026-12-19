package io.github.ccch1mneyyy.dsh_app.root

import android.content.Context
import android.os.Build
import android.os.FileObserver
import android.system.Os
import io.github.ccch1mneyyy.dsh_app.files.GuestFiles
import io.github.ccch1mneyyy.dsh_app.runtime.PhoneStorage
import io.github.ccch1mneyyy.dsh_app.runtime.RuntimeController
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.nio.file.Files
import java.nio.file.attribute.BasicFileAttributes
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.Executors

/**
 * Single disk-backed source of truth for whether host-root capabilities are unlocked.
 *
 * Scans `/root/.dsh/profiles/web/package.json` and enabled third-party package manifests for
 * the neutral capability `"host-root"` (no hardcoded package names or keys). Safe mode and
 * runtime maintenance force-lock immediately; a stopped non-safe runtime still evaluates disk
 * state so interactive root PTY and root self-update remain usable.
 */
class RootAccessGate internal constructor(
    private val rootfsProvider: () -> File,
    private val phoneRootProvider: () -> String = { PhoneStorage.GUEST_PATH },
    private val runtimeBlockerProvider: () -> String? = { null },
    private val statProvider: (File) -> FileFingerprint? = ::defaultStat,
    private val enableFileObserver: Boolean = false,
) {
    data class FileFingerprint(
        val dev: Long,
        val ino: Long,
        val mtimeSec: Long,
        val mtimeNsec: Long,
        val size: Long,
    )

    data class GateState(
        val unlocked: Boolean,
        val providers: Set<String>,
        val reasonCode: String?,
        val revision: Long,
        val safeModeBlocked: Boolean = false,
    ) {
        fun toMap(): Map<String, Any?> = mapOf(
            "unlocked" to unlocked,
            "providers" to providers.toList(),
            "reasonCode" to reasonCode,
            "revision" to revision,
            "safeModeBlocked" to safeModeBlocked,
        )
    }

    fun interface RevocationListener {
        fun onRevoked(reason: String, state: GateState)
    }

    fun interface StateListener {
        fun onGateChanged(state: GateState)
    }

    private val lock = Any()
    private val revocations = CopyOnWriteArraySet<RevocationListener>()
    private val listeners = CopyOnWriteArraySet<StateListener>()
    private val reaper = Executors.newSingleThreadExecutor { task ->
        Thread(task, "dsh-root-gate-reaper").apply { isDaemon = true }
    }

    private var cachedState: GateState? = null
    private var cachedBlocker: String? = null
    private var cachedFiles: Map<File, FileFingerprint?> = emptyMap()
    private var revision = 0L
    @Volatile var revocationEpoch = 0L
        private set

    private var observerDir: File? = null
    private var observer: FileObserver? = null

    fun addRevocationListener(listener: RevocationListener) {
        revocations.add(listener)
    }

    fun removeRevocationListener(listener: RevocationListener) {
        revocations.remove(listener)
    }

    fun addStateListener(listener: StateListener) {
        listeners.add(listener)
    }

    fun removeStateListener(listener: StateListener) {
        listeners.remove(listener)
    }

    fun isUnlocked(): Boolean = current().unlocked

    /** Low-overhead status check using cached stat fingerprints; rescans if anything changed. */
    fun current(): GateState {
        val blocker = runCatching { runtimeBlockerProvider() }.getOrNull()
        synchronized(lock) {
            val state = cachedState
            if (state != null && blocker == cachedBlocker && fingerprintsMatchLocked()) {
                return state
            }
        }
        return refresh()
    }

    /** Forces a full disk scan and dispatches cascade revocation if transitioning unlocked -> locked. */
    fun refresh(): GateState {
        val blocker = runCatching { runtimeBlockerProvider() }.getOrNull()
        val rootfs = rootfsProvider()
        val phoneRoot = phoneRootProvider()
        val scan = if (blocker != null) {
            ScanResult(
                unlocked = false,
                providers = emptySet(),
                reasonCode = blocker,
                safeModeBlocked = blocker == REASON_SAFE_MODE,
                fingerprints = emptyMap(),
            )
        } else {
            scanDisk(rootfs, phoneRoot)
        }

        var revokedReason: String? = null
        var changed = false
        val nextState: GateState
        synchronized(lock) {
            val prev = cachedState
            val same = prev != null &&
                prev.unlocked == scan.unlocked &&
                prev.providers == scan.providers &&
                prev.reasonCode == scan.reasonCode &&
                prev.safeModeBlocked == scan.safeModeBlocked
            if (same) {
                cachedBlocker = blocker
                cachedFiles = scan.fingerprints
                nextState = prev!!
            } else {
                revision++
                nextState = GateState(
                    unlocked = scan.unlocked,
                    providers = scan.providers,
                    reasonCode = scan.reasonCode,
                    revision = revision,
                    safeModeBlocked = scan.safeModeBlocked,
                )
                cachedState = nextState
                cachedBlocker = blocker
                cachedFiles = scan.fingerprints
                changed = true
                if (prev?.unlocked == true && !nextState.unlocked) {
                    revocationEpoch++
                    revokedReason = nextState.reasonCode ?: REASON_PLUGIN_REQUIRED
                }
            }
            if (enableFileObserver) ensureObserverLocked(File(rootfs, "root/.dsh/profiles/web"))
        }

        if (revokedReason != null) {
            val reason = revokedReason!!
            reaper.execute {
                for (listener in revocations) {
                    runCatching { listener.onRevoked(reason, nextState) }
                }
            }
        }
        if (changed) {
            for (listener in listeners) {
                runCatching { listener.onGateChanged(nextState) }
            }
        }
        return nextState
    }

    fun close() {
        synchronized(lock) {
            runCatching { observer?.stopWatching() }
            observer = null
            observerDir = null
        }
        reaper.shutdownNow()
    }

    private fun fingerprintsMatchLocked(): Boolean {
        if (cachedFiles.isEmpty()) return cachedBlocker != null
        for ((file, expected) in cachedFiles) {
            if (statProvider(file) != expected) return false
        }
        return true
    }

    private data class ScanResult(
        val unlocked: Boolean,
        val providers: Set<String>,
        val reasonCode: String?,
        val safeModeBlocked: Boolean,
        val fingerprints: Map<File, FileFingerprint?>,
    )

    private fun scanDisk(rootfs: File, phoneRoot: String): ScanResult {
        val tracked = LinkedHashMap<File, FileFingerprint?>()
        val rawProfile = File(rootfs, "root/.dsh/profiles/web/package.json")
        val resolvedProfile = resolveFile(rootfs, PROFILE_GUEST_PATH, phoneRoot)
        if (resolvedProfile == null) {
            tracked[rawProfile] = statProvider(rawProfile)
            return ScanResult(false, emptySet(), REASON_PLUGIN_REQUIRED, false, tracked)
        }
        tracked[resolvedProfile] = statProvider(resolvedProfile)
        if (rawProfile != resolvedProfile) tracked[rawProfile] = statProvider(rawProfile)

        val profileBytes = readBounded(resolvedProfile, MAX_PROFILE_BYTES)
            ?: return ScanResult(false, emptySet(), REASON_PLUGIN_REQUIRED, false, tracked)
        val profileJson = runCatching { JSONObject(String(profileBytes, Charsets.UTF_8)) }.getOrNull()
            ?: return ScanResult(false, emptySet(), REASON_PLUGIN_REQUIRED, false, tracked)

        val bundles = profileJson.optJSONObject("dsh")?.optJSONObject("profile")?.optJSONArray("bundles").toStringList()
        val depsJson = profileJson.optJSONObject("dependencies")
        val deps = LinkedHashSet<String>()
        depsJson?.keys()?.forEach { deps += it }

        val candidates = bundles.filter { pkg ->
            pkg in deps && pkg !in CORE_BUNDLES && isValidPackageName(pkg)
        }.distinct()

        val providers = LinkedHashSet<String>()
        for (pkg in candidates) {
            val guestPath = "/root/.dsh/profiles/web/node_modules/$pkg/package.json"
            val rawPkgFile = File(rootfs, guestPath.removePrefix("/"))
            val resolvedPkg = resolveFile(rootfs, guestPath, phoneRoot)
            if (resolvedPkg == null) {
                tracked[rawPkgFile] = statProvider(rawPkgFile)
                continue
            }
            tracked[resolvedPkg] = statProvider(resolvedPkg)
            if (rawPkgFile != resolvedPkg) tracked[rawPkgFile] = statProvider(rawPkgFile)

            val pkgBytes = readBounded(resolvedPkg, MAX_PACKAGE_BYTES) ?: continue
            val pkgJson = runCatching { JSONObject(String(pkgBytes, Charsets.UTF_8)) }.getOrNull() ?: continue
            if (matchesHostRootManifest(pkg, pkgJson)) {
                providers += pkg
            }
        }

        val unlocked = providers.isNotEmpty()
        return ScanResult(
            unlocked = unlocked,
            providers = providers,
            reasonCode = if (unlocked) null else REASON_PLUGIN_REQUIRED,
            safeModeBlocked = false,
            fingerprints = tracked,
        )
    }

    private fun resolveFile(rootfs: File, guestPath: String, phoneRoot: String): File? =
        runCatching { GuestFiles.resolve(rootfs, guestPath, phoneRoot) }.getOrNull()

    private fun readBounded(file: File, maxBytes: Int): ByteArray? = runCatching {
        val len = file.length()
        if (len <= 0L || len > maxBytes.toLong()) return null
        val bytes = file.readBytes()
        if (bytes.size > maxBytes) null else bytes
    }.getOrNull()

    private fun ensureObserverLocked(dir: File) {
        if (!dir.isDirectory) {
            if (observer != null) {
                runCatching { observer?.stopWatching() }
                observer = null
                observerDir = null
            }
            return
        }
        if (observer != null && observerDir == dir) return
        runCatching { observer?.stopWatching() }
        observerDir = dir
        val mask = FileObserver.MOVED_TO or FileObserver.CLOSE_WRITE or FileObserver.DELETE or FileObserver.DELETE_SELF
        val created = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                object : FileObserver(dir, mask) {
                    override fun onEvent(event: Int, path: String?) {
                        reaper.execute { runCatching { refresh() } }
                    }
                }
            } else {
                @Suppress("DEPRECATION")
                object : FileObserver(dir.path, mask) {
                    override fun onEvent(event: Int, path: String?) {
                        reaper.execute { runCatching { refresh() } }
                    }
                }
            }
        }.getOrNull()
        if (created != null) {
            runCatching { created.startWatching() }
            observer = created
        }
    }

    companion object {
        const val CAPABILITY_HOST_ROOT = "host-root"
        const val PROFILE_GUEST_PATH = "/root/.dsh/profiles/web/package.json"
        const val REASON_PLUGIN_REQUIRED = "rootPluginRequired"
        const val REASON_SAFE_MODE = "safeMode"
        const val REASON_RUNTIME_MAINTENANCE = "runtimeMaintenance"
        const val MAX_PROFILE_BYTES = 1024 * 1024
        const val MAX_PACKAGE_BYTES = 64 * 1024
        const val MAX_DSHGO_BYTES = 16 * 1024

        private val CORE_BUNDLES = setOf(
            "@deepseek-ai/dsh-base",
            "@deepseek-ai/dsh-web-app",
            "@deepseek-ai/dsh-client-ui-exec-host",
        )
        private val NPM_PKG_REGEX = Regex("^(@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*$")

        @Volatile private var instance: RootAccessGate? = null

        fun get(context: Context): RootAccessGate {
            val app = context.applicationContext
            return instance ?: synchronized(this) {
                instance ?: RootAccessGate(
                    rootfsProvider = { GuestFiles.rootfs(app) },
                    phoneRootProvider = { PhoneStorage.GUEST_PATH },
                    runtimeBlockerProvider = { RuntimeController.peek()?.rootGateBlocker() },
                    enableFileObserver = true,
                ).also { instance = it }
            }
        }

        fun peek(): RootAccessGate? = instance

        internal fun isValidPackageName(name: String): Boolean {
            if (name.isEmpty() || name.length > 214) return false
            if (".." in name || '\u0000' in name || name.any { it.isISOControl() }) return false
            return NPM_PKG_REGEX.matches(name)
        }

        internal fun matchesHostRootManifest(expectedPkg: String, json: JSONObject): Boolean {
            if (json.optString("name") != expectedPkg) return false
            val dshGo = json.optJSONObject("dshGo") ?: return false
            if (dshGo.toString().toByteArray(Charsets.UTF_8).size > MAX_DSHGO_BYTES) return false
            if (dshGo.optInt("v", 0) != 1) return false
            val contributes = dshGo.optJSONObject("contributes") ?: return false
            if (contributes.length() == 0) return false
            val caps = dshGo.optJSONArray("capabilities") ?: return false
            for (i in 0 until caps.length()) {
                if (caps.optString(i) == CAPABILITY_HOST_ROOT) return true
            }
            return false
        }

        internal fun defaultStat(file: File): FileFingerprint? {
            if (!file.exists()) return null
            return try {
                val st = Os.stat(file.path)
                val sec = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) st.st_mtim.tv_sec else st.st_mtime
                val nsec = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) st.st_mtim.tv_nsec else 0L
                FileFingerprint(st.st_dev, st.st_ino, sec, nsec, st.st_size)
            } catch (_: Throwable) {
                // Local JVM unit tests run against Android stubs where Os.stat is unimplemented.
                try {
                    val attrs = Files.readAttributes(file.toPath(), BasicFileAttributes::class.java)
                    val mtime = attrs.lastModifiedTime().toInstant()
                    FileFingerprint(0L, attrs.fileKey()?.hashCode()?.toLong() ?: 0L, mtime.epochSecond, mtime.nano.toLong(), attrs.size())
                } catch (_: Exception) {
                    null
                }
            }
        }

        private fun JSONArray?.toStringList(): List<String> {
            if (this == null) return emptyList()
            val out = ArrayList<String>(length())
            for (i in 0 until length()) {
                val v = optString(i)
                if (v.isNotEmpty()) out += v
            }
            return out
        }
    }
}
