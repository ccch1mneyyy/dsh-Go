package io.github.ccch1mneyyy.dsh_app.files.saf

import org.junit.Assert.*
import org.junit.Test

class SafDocumentsUiPolicyTest {
    private fun candidate(name: String, exported: Boolean = true, system: Boolean = true) =
        SafDocumentsUiPolicy.Candidate("example.$name", "example.$name.Documents", exported, system)

    @Test fun onlyExportedSystemCandidatesReceiveRootRequests() {
        val hidden = candidate("hidden", exported = false)
        val thirdParty = candidate("thirdparty", system = false)
        val neither = candidate("neither", exported = false, system = false)
        val system = candidate("system")
        val attempts = mutableListOf<SafDocumentsUiPolicy.Candidate>()
        var treeCalls = 0
        val result = SafDocumentsUiPolicy.open(
            query = { listOf(hidden, thirdParty, neither, system) },
            openRoot = { attempts += it },
            openTree = { treeCalls++ },
        )
        assertTrue(result)
        assertEquals(listOf(system), attempts)
        assertEquals(0, treeCalls)
    }

    @Test fun rootFailuresContinueInQueryOrderAndSuccessStopsFurtherAttempts() {
        val missing = candidate("missing")
        val denied = candidate("denied")
        val available = candidate("available")
        val later = candidate("later")
        val attempts = mutableListOf<SafDocumentsUiPolicy.Candidate>()
        var treeCalls = 0
        val result = SafDocumentsUiPolicy.open(
            query = { listOf(missing, denied, available, later) },
            openRoot = {
                attempts += it
                when (it) {
                    missing -> throw IllegalStateException("No activity accepts this request")
                    denied -> throw SecurityException("Activity launch denied")
                }
            },
            openTree = { treeCalls++ },
        )
        assertTrue(result)
        assertEquals(listOf(missing, denied, available), attempts)
        assertEquals(0, treeCalls)
    }

    @Test fun failedRootRequestsFallBackToTreeExactlyOnce() {
        val first = candidate("first")
        val second = candidate("second")
        val attempts = mutableListOf<SafDocumentsUiPolicy.Candidate>()
        var treeCalls = 0
        val result = SafDocumentsUiPolicy.open(
            query = { listOf(first, second) },
            openRoot = { attempts += it; throw SecurityException("Unavailable") },
            openTree = { treeCalls++ },
        )
        assertTrue(result)
        assertEquals(listOf(first, second), attempts)
        assertEquals(1, treeCalls)
    }

    @Test fun emptyQueryGoesDirectlyToTree() {
        val attempts = mutableListOf<SafDocumentsUiPolicy.Candidate>()
        var treeCalls = 0
        val result = SafDocumentsUiPolicy.open(
            query = { emptyList() },
            openRoot = { attempts += it },
            openTree = { treeCalls++ },
        )
        assertTrue(result)
        assertTrue(attempts.isEmpty())
        assertEquals(1, treeCalls)
    }

    @Test fun ineligibleCandidatesStillPermitTheTreeFallback() {
        val attempts = mutableListOf<SafDocumentsUiPolicy.Candidate>()
        var treeCalls = 0
        val result = SafDocumentsUiPolicy.open(
            query = { listOf(candidate("private", exported = false), candidate("ordinary", system = false)) },
            openRoot = { attempts += it },
            openTree = { treeCalls++ },
        )
        assertTrue(result)
        assertTrue(attempts.isEmpty())
        assertEquals(1, treeCalls)
    }

    @Test fun queryFailureDoesNotPreventLaunchingTheTreePicker() {
        val attempts = mutableListOf<SafDocumentsUiPolicy.Candidate>()
        var queries = 0
        var treeCalls = 0
        val result = SafDocumentsUiPolicy.open(
            query = { queries++; throw SecurityException("Package query denied") },
            openRoot = { attempts += it },
            openTree = { treeCalls++ },
        )
        assertTrue(result)
        assertEquals(1, queries)
        assertTrue(attempts.isEmpty())
        assertEquals(1, treeCalls)
    }

    @Test fun failureOfEveryRootAndTreeRequestReturnsFalse() {
        val first = candidate("first")
        val second = candidate("second")
        val attempts = mutableListOf<SafDocumentsUiPolicy.Candidate>()
        var treeCalls = 0
        val result = SafDocumentsUiPolicy.open(
            query = { listOf(first, second) },
            openRoot = { attempts += it; throw IllegalStateException("Activity missing") },
            openTree = { treeCalls++; throw SecurityException("Tree picker denied") },
        )
        assertFalse(result)
        assertEquals(listOf(first, second), attempts)
        assertEquals(1, treeCalls)
    }

    @Test fun queryAndFallbackFailuresReturnFalseWithoutRetrying() {
        val attempts = mutableListOf<SafDocumentsUiPolicy.Candidate>()
        var queries = 0
        var treeCalls = 0
        val result = SafDocumentsUiPolicy.open(
            query = { queries++; throw IllegalStateException("Package query failed") },
            openRoot = { attempts += it },
            openTree = { treeCalls++; throw IllegalStateException("No tree picker") },
        )
        assertFalse(result)
        assertEquals(1, queries)
        assertTrue(attempts.isEmpty())
        assertEquals(1, treeCalls)
    }
}
