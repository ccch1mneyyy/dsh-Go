package io.github.ccch1mneyyy.dsh_app.phone

import org.junit.Assert.assertEquals
import org.junit.Assert.fail
import org.junit.Test

class PhoneFixNoticeTest {
    @Test fun anInactiveOwnerOrUnavailablePromptDoesNotSpendTheNoticeForTheTask() {
        val task = PhoneTasks()
        val inactive = task.beforeTaskOwner()!!
        var notices = 0
        fun request(owner: PhoneTasks.Owner, available: Boolean) {
            task.presentFixNotice(owner, "a11y", mayPresent = false,
                attemptPresentation = { fail("No presentation was requested") },
                canNotify = { available },
                postNotice = { notices++ },
            )
        }
        request(inactive, true)
        assertEquals(0, notices)
        val active = (task.begin() as PhoneTasks.Begin.Go).owner
        request(active, false)
        assertEquals(0, notices)
        request(active, true)
        request(active, true)
        assertEquals(1, notices)
    }

    // No system UI or platform configuration is used in these tests. The
    // callbacks are ordinary in-memory presentation attempts and notices.
    private class Fixture {
        val task = PhoneTasks()
        var owner = (task.begin() as PhoneTasks.Begin.Go).owner
        var available = false
        var attempts = 0
        var notices = 0
        var duringAttempt: () -> Unit = {}
        var duringNotice: () -> Unit = {}

        fun request(mayPresent: Boolean, owner: PhoneTasks.Owner = this.owner, kind: String = "a11y") {
            task.presentFixNotice(owner, kind, mayPresent,
                attemptPresentation = { attempts++; duringAttempt() },
                canNotify = { available },
                postNotice = { notices++; duringNotice() },
            )
        }

        fun replaceTask() {
            task.endTask()
            owner = (task.begin() as PhoneTasks.Begin.Go).owner
        }
    }

    @Test fun availabilityBecomesTrueDuringTheExistingPresentationAttempt() {
        val f = Fixture()
        f.duringAttempt = { f.available = true }
        f.request(mayPresent = true)
        f.request(mayPresent = true)
        assertEquals(1, f.attempts)
        assertEquals(1, f.notices)
    }

    @Test fun aLaterAvailableNoticeRetriesWithoutRepeatingThePresentationAttempt() {
        val f = Fixture()
        f.request(mayPresent = true)
        assertEquals(1, f.attempts)
        assertEquals(0, f.notices)
        f.available = true
        f.request(mayPresent = true)
        f.request(mayPresent = true)
        assertEquals(1, f.attempts)
        assertEquals(1, f.notices)
    }

    @Test fun aNoticeThatBecomesUnavailableDuringTheAttemptIsNotReserved() {
        val f = Fixture()
        f.available = true
        f.duringAttempt = { f.available = false }
        f.request(mayPresent = true)
        assertEquals(0, f.notices)
        f.available = true
        f.request(mayPresent = true)
        assertEquals(1, f.attempts)
        assertEquals(1, f.notices)
    }

    @Test fun notificationOnlyRequestsNeverPresentAndCanRetryLater() {
        val f = Fixture()
        repeat(2) { f.request(mayPresent = false) }
        assertEquals(0, f.attempts)
        assertEquals(0, f.notices)
        f.available = true
        repeat(2) { f.request(mayPresent = false) }
        assertEquals(0, f.attempts)
        assertEquals(1, f.notices)
    }

    @Test fun aNoticeAlreadyReservedNeverAddsAnAutomaticPresentationAttempt() {
        val f = Fixture()
        f.available = true
        f.request(mayPresent = false)
        f.request(mayPresent = true)
        assertEquals(0, f.attempts)
        assertEquals(1, f.notices)
    }

    @Test fun aReplacedTaskDoesNotInheritTheOldAttemptOrNotificationReceipt() {
        val f = Fixture()
        f.duringAttempt = {
            f.replaceTask()
            f.available = true
        }
        f.request(mayPresent = true)
        assertEquals(1, f.attempts)
        assertEquals(0, f.notices)
        f.duringAttempt = {}
        f.request(mayPresent = false)
        assertEquals(1, f.attempts)
        assertEquals(1, f.notices)
    }

    @Test fun aRetiredOwnerCannotReserveTheNextTasksNotice() {
        val f = Fixture()
        val oldOwner = f.owner
        f.replaceTask()
        f.available = true
        f.request(mayPresent = true, owner = oldOwner)
        assertEquals(0, f.attempts)
        assertEquals(0, f.notices)
        f.request(mayPresent = false)
        assertEquals(1, f.notices)
    }

    @Test fun aNestedRequestDuringAnAttemptDoesNotDuplicateEitherPresentation() {
        val f = Fixture()
        f.duringAttempt = {
            f.available = true
            f.request(mayPresent = true)
        }
        f.request(mayPresent = true)
        assertEquals(1, f.attempts)
        assertEquals(1, f.notices)
    }

    @Test fun anExplicitNoticeFailureCanBeRetriedWithoutRepeatingTheAttempt() {
        val f = Fixture()
        f.available = true
        f.duringNotice = { throw IllegalStateException("fixture post failed") }
        try {
            f.request(mayPresent = true)
            fail("The existing post exception must remain observable")
        } catch (_: IllegalStateException) {
        }
        f.duringNotice = {}
        f.request(mayPresent = true)
        f.request(mayPresent = true)
        assertEquals(1, f.attempts)
        assertEquals(2, f.notices)
    }

    @Test fun aDelayedFailureCannotClearTheReplacementTasksNotice() {
        val f = Fixture()
        f.available = true
        f.duringNotice = {
            f.replaceTask()
            f.duringNotice = {}
            f.request(mayPresent = false)
            throw IllegalStateException("fixture old post failed")
        }
        try {
            f.request(mayPresent = false)
            fail("The existing post exception must remain observable")
        } catch (_: IllegalStateException) {
        }
        f.request(mayPresent = false)
        assertEquals(2, f.notices)
        assertEquals(0, f.attempts)
    }

    @Test fun distinctKindsRetainIndependentNotices() {
        val f = Fixture()
        f.available = true
        f.request(mayPresent = false, kind = "first")
        f.request(mayPresent = false, kind = "second")
        f.request(mayPresent = false, kind = "first")
        assertEquals(2, f.notices)
        assertEquals(0, f.attempts)
    }
}
