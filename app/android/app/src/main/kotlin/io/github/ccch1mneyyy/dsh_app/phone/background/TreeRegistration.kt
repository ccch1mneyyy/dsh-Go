package io.github.ccch1mneyyy.dsh_app.phone.background

/** Exact platform registration retained across an uncertain RPC; caller serializes access. */
internal class TreeRegistration<C : Any>(private val unregisterClient: (C) -> Unit) {
    private var client: C? = null
    private var unregisterAttempts = 0L

    fun register(value: C, registerClient: (C) -> Unit) {
        check(client == null)
        client = value // The remote side may register before its reply fails.
        registerClient(value)
    }

    /**
     * Drops the pending client without an RPC after the manager definitively rejected the
     * registration (e.g. IllegalStateException because another UiAutomation is registered).
     * Nothing remote belongs to this client, so close() must succeed instead of retrying
     * unregister forever. Only valid before any unregister attempt.
     */
    fun abandon() {
        if (unregisterAttempts == 0L) client = null
    }

    fun unregister() {
        val original = client ?: return
        unregisterAttempts++
        unregisterClient(original)
        client = null // Only an actual successful call discharges this identity.
    }

    fun close(disconnect: () -> Unit): Boolean {
        val before = unregisterAttempts
        runCatching { disconnect() }
        // UiAutomation sets DISCONNECTED before the remote call. On retry it may return
        // without invoking our proxy at all. Retry the SAME client, at most once per close.
        if (client != null && unregisterAttempts == before) runCatching { unregister() }
        return client == null
    }
}
