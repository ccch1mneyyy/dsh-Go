package io.github.ccch1mneyyy.dsh_app.phone

/** An automatic permission-help launch is a presentation choice, never a grant.
 * Only the local bridge carries a trusted window in its session id. A normal
 * engine session cannot claim that window by choosing a similar string.
 */
internal object CompanionPhoneFix {
    fun mayOpenSettings(kind: String, bridged: Boolean, sessionId: String?, registered: Boolean): Boolean {
        if (kind != "a11y") return false
        if (!bridged) return registered // Full-mode engine sessions have no window in their id.
        val parts = sessionId?.split(':') ?: return false
        // Only the room keeps its existing launch. Floating, notification and
        // unrecognized origins receive the error and the existing tappable notice.
        return parts.size == 4 && parts[0] == "companion" && parts[1] == "room" &&
            parts[2].isNotBlank() && parts[3].isNotBlank()
    }
}
