package io.github.ccch1mneyyy.dsh_app.companion

import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.TimeZone

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class NoticeStatisticsTest {
    private lateinit var isolated: Context
    private lateinit var prefs: SharedPreferences
    private lateinit var originalZone: TimeZone
    private val east = TimeZone.getTimeZone("GMT+12:00")
    private val west = TimeZone.getTimeZone("GMT-12:00")

    @Before fun setUp() {
        originalZone = TimeZone.getDefault()
        isolated = object : ContextWrapper(RuntimeEnvironment.getApplication()) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                baseContext.getSharedPreferences("notice_date_test_$name", mode)
        }
        prefs = isolated.getSharedPreferences("companion_notice_counts", Context.MODE_PRIVATE)
    }

    @After fun tearDown() {
        TimeZone.setDefault(originalZone)
        assertTrue(prefs.edit().clear().commit())
    }

    private fun startDay(): LocalDate {
        assertTrue(prefs.edit().clear().commit())
        TimeZone.setDefault(east)
        return LocalDate.now()
    }

    @Test fun testARecentPackageReturnsWhenTheLocalDateIsCorrected() {
        val older = "example.earlier"
        val latest = "example.today"
        fun read(stats: NoticeStatistics) = stats.recent() to stats.status()
        // If the actual date changes during this short run, start from the new day.
        repeat(2) {
            val day = startDay()
            val zone = ZoneId.systemDefault()
            val posted = day.atStartOfDay(zone).toInstant().toEpochMilli()
            val stats = NoticeStatistics(isolated)
            stats.observed(older, day.minusDays(1).atStartOfDay(zone).toInstant().toEpochMilli(), replay = false)
            stats.observed(latest, posted, replay = false)
            stats.record(received = 1, judged = 1, said = 1)
            val before = read(stats)

            TimeZone.setDefault(west)
            val earlierDay = LocalDate.now()
            val earlier = read(stats)
            TimeZone.setDefault(east)
            val restored = read(stats)
            val cold = NoticeStatistics(isolated)
            val reopened = read(cold)
            cold.observed(latest, posted, replay = true)
            val afterReplay = read(cold)
            if (LocalDate.now() != day) return@repeat

            val counts = mapOf("received" to 1, "judged" to 1, "said" to 1)
            val today = mapOf(older to 1, latest to 1) to counts
            assertEquals(day.minusDays(1), earlierDay)
            assertEquals(today, before)
            assertEquals(mapOf(older to 1) to mapOf("received" to 0, "judged" to 0, "said" to 0), earlier)
            assertEquals("corrected date, fresh reader, then replay", listOf(today, today, today),
                listOf(restored, reopened, afterReplay))
            return
        }
        fail("The local date changed in both observations")
    }

    @Test fun testReplayingAnActivePostInAnotherZoneDoesNotCountItTwice() {
        val pkg = "example.calendar"
        repeat(2) {
            val day = startDay()
            val active = System.currentTimeMillis()
            val dismissed = active - 1
            if (Instant.ofEpochMilli(dismissed).atZone(ZoneId.systemDefault()).toLocalDate() != day) return@repeat
            val stats = NoticeStatistics(isolated)
            stats.observed(pkg, dismissed, replay = false)
            stats.observed(pkg, active, replay = false)
            val before = stats.recent()

            TimeZone.setDefault(west)
            val replayDay = LocalDate.now()
            val reconnected = NoticeStatistics(isolated)
            // Only the second original notification is still on the shade.
            reconnected.observed(pkg, active, replay = true)
            TimeZone.setDefault(east)
            val restored = reconnected.recent()
            val reopened = NoticeStatistics(isolated).recent()
            if (LocalDate.now() != day) return@repeat

            val twice = mapOf(pkg to 2)
            assertEquals(day.minusDays(1), replayDay)
            assertEquals(twice, before)
            assertEquals("both original posts, including the one still active", listOf(twice, twice),
                listOf(restored, reopened))
            return
        }
        fail("The local date changed in both observations")
    }

    @Test fun anOlderFirstRecoveryAndAnotherPackageAreStillCounted() {
        repeat(2) {
            val day = startDay()
            val posted = System.currentTimeMillis()
            if (Instant.ofEpochMilli(posted - 1).atZone(ZoneId.systemDefault()).toLocalDate() != day) return@repeat
            val stats = NoticeStatistics(isolated)
            stats.observed("example.chat", posted, replay = false)

            TimeZone.setDefault(west)
            val cold = NoticeStatistics(isolated)
            cold.observed("example.chat", posted, replay = true)
            cold.observed("example.chat", posted - 1, replay = true)
            cold.observed("example.mail", posted, replay = true)
            TimeZone.setDefault(east)
            val restored = NoticeStatistics(isolated).recent()
            if (LocalDate.now() != day) return@repeat

            assertEquals(mapOf("example.chat" to 2, "example.mail" to 1), restored)
            return
        }
        fail("The local date changed in both observations")
    }
}
