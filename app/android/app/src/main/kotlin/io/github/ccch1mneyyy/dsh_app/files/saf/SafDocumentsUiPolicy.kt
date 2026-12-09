package io.github.ccch1mneyyy.dsh_app.files.saf

/** Ordered root-view attempts, followed by one tree-picker fallback. */
internal object SafDocumentsUiPolicy {
    data class Candidate(
        val packageName: String,
        val className: String,
        val exported: Boolean,
        val system: Boolean,
    )

    /** True means a launch call returned successfully; it is not a window-display receipt. */
    fun open(
        query: () -> List<Candidate>,
        openRoot: (Candidate) -> Unit,
        openTree: () -> Unit,
    ): Boolean {
        val candidates = runCatching(query).getOrDefault(emptyList())
        for (candidate in candidates) {
            if (!candidate.exported || !candidate.system) continue
            if (runCatching { openRoot(candidate) }.isSuccess) return true
        }
        return runCatching(openTree).isSuccess
    }
}
