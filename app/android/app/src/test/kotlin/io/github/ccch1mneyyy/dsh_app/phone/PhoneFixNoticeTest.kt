package io.github.ccch1mneyyy.dsh_app.phone

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PhoneFixNoticeTest {
    @Test fun anUnavailablePromptDoesNotSpendTheNoticeForTheTask() {
        val task = PhoneTasks()
        task.begin()
        assertFalse(task.firstNotice("a11y", canPresent = false))
        assertTrue(task.firstNotice("a11y", canPresent = true))
        assertFalse(task.firstNotice("a11y", canPresent = true))
    }
}
