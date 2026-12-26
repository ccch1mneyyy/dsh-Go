package io.github.ccch1mneyyy.dsh_app.phone

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CompanionPhoneFixTest {
    @Test fun externalBridgeWindowsDoNotLaunchSettings() {
        for (window in listOf("floating", "notification")) {
            for (registered in listOf(false, true)) {
                assertFalse(CompanionPhoneFix.mayOpenSettings("a11y", true, "companion:$window:t:r", registered))
            }
        }
    }

    @Test fun ordinaryRoomKeepsItsExistingPermissionHelp() {
        assertTrue(CompanionPhoneFix.mayOpenSettings("a11y", true, "companion:room:t:r", false))
    }

    @Test fun unrecognizedOrMalformedBridgeWindowsDoNotLaunchSettings() {
        for (id in listOf(null, "", "companion", "companion:room", "companion:room:t", "companion:room::r",
            "companion:room:t:", "companion:room: :r", "companion:room:t:r:extra", "companion:future:t:r")) {
            assertFalse(CompanionPhoneFix.mayOpenSettings("a11y", true, id, false))
        }
    }

    @Test fun aRawSessionNameCannotClaimCompanionPresentation() {
        assertFalse(CompanionPhoneFix.mayOpenSettings("a11y", false, "companion:room:t:r", false))
        assertFalse(CompanionPhoneFix.mayOpenSettings("a11y", false, "engine-session", false))
        assertFalse(CompanionPhoneFix.mayOpenSettings("a11y", false, null, false))
    }

    @Test fun theActuallyRegisteredFullSessionKeepsItsExistingPresentation() {
        assertTrue(CompanionPhoneFix.mayOpenSettings("a11y", false, "engine-session", true))
    }

    @Test fun otherNoticeKindsCannotLaunchAccessibilitySettings() {
        assertFalse(CompanionPhoneFix.mayOpenSettings("storage", true, "companion:room:t:r", false))
        assertFalse(CompanionPhoneFix.mayOpenSettings("storage", false, "engine-session", true))
    }
}
