package io.github.ccch1mneyyy.dsh_app.phone

import android.content.Context
import android.content.SharedPreferences
import java.time.LocalDate
import java.time.ZoneId
import java.util.TimeZone
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class CompanionScreenCostsTest {
    private val local = Class.forName("io.github.ccch1mneyyy.dsh_app.phone.ScreenSettings")
    private val open = local.getDeclaredConstructor(Context::class.java).apply { isAccessible = true }
    private val read = local.getDeclaredMethod("snapshot").apply { isAccessible = true }
    private val cost = local.getDeclaredMethod("cost", String::class.java, Long::class.javaPrimitiveType,
        Double::class.javaObjectType).apply { isAccessible = true }
    private lateinit var context: Context
    private lateinit var prefs: SharedPreferences
    private lateinit var originalZone: TimeZone
    private lateinit var settings: Any

    @Before fun setUp() {
        originalZone = TimeZone.getDefault()
        context = RuntimeEnvironment.getApplication()
        prefs = context.getSharedPreferences("companion_screen", Context.MODE_PRIVATE)
        assertTrue(prefs.edit().clear().commit())
        zone("GMT+12:00")
        reopen()
    }

    @After fun tearDown() {
        TimeZone.setDefault(originalZone)
        assertTrue(prefs.edit().clear().commit())
    }

    private fun zone(id: String) = TimeZone.setDefault(TimeZone.getTimeZone(id))
    private fun reopen() { settings = open.newInstance(context) }
    private fun record(id: String, at: Long, amount: Double?) { cost.invoke(settings, id, at, amount) }
    private fun checkCost(estimated: Double, partial: Boolean) {
        val state = read.invoke(settings) as Map<*, *>
        assertEquals(estimated, state["today_estimated_cny"] as Double, 0.00001)
        assertEquals(partial, state["today_cost_partial"])
    }

    @Test fun aTemporaryDateChangePreservesTheDisplayedFloor() = roundTrip(false)
    @Test fun reopeningAwayFromTheOriginalDatePreservesTheDisplayedFloor() = roundTrip(true)

    private fun roundTrip(cold: Boolean) {
        val day = LocalDate.now()
        val at = System.currentTimeMillis()
        record("priced", at, 2.0)
        record("priced", at, 2.5)
        record("not-priced-yet", at, null)
        checkCost(2.5, true)
        zone("GMT-12:00")
        assertEquals(day.minusDays(1), LocalDate.now())
        checkCost(0.0, false)
        if (cold) reopen()
        record("other-day", at, 1.0)
        checkCost(1.0, false)
        zone("GMT+12:00")
        checkCost(2.5, true)
        record("not-priced-yet", at, 0.75)
        record("not-priced-yet", at, 0.75)
        checkCost(3.25, false)
        reopen()
        checkCost(3.25, false)
    }

    @Test fun aRevisionOnAnotherDateUpdatesTheOriginalRequestOnly() {
        val at = System.currentTimeMillis()
        record("being-priced", at, null)
        zone("GMT-12:00")
        checkCost(0.0, false)
        record("new-day", at, 4.0)
        record("being-priced", at, 1.25)
        checkCost(4.0, false)
        reopen()
        zone("GMT+12:00")
        checkCost(1.25, false)
        zone("GMT-12:00")
        checkCost(4.0, false)
    }

    @Test fun oldStoredCostsSurviveOpeningOnTheFollowingDate() {
        zone("GMT-12:00")
        val day = LocalDate.now()
        assertTrue(prefs.edit().putString("cost_day", day.toString())
            .putString("costs", """{"settled":3.5,"unknown":null}""").commit())
        zone("GMT+12:00")
        assertEquals(day.plusDays(1), LocalDate.now())
        reopen()
        checkCost(0.0, false)
        zone("GMT-12:00")
        reopen()
        checkCost(3.5, true)
        record("unknown", System.currentTimeMillis(), 0.5)
        checkCost(4.0, false)
    }

    @Test fun aFirstLatePriceCanStillBeReadOnItsDispatchDate() {
        val yesterday = LocalDate.now().minusDays(1)
        val at = yesterday.atTime(12, 0).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli()
        record("late-first-report", at, 1.75)
        checkCost(0.0, false)
        zone("GMT-12:00")
        assertEquals(yesterday, LocalDate.now())
        reopen()
        checkCost(1.75, false)
    }

    @Test fun aKnownRequestTakesItsPriceWhenTheNewTimestampFallsOutsideTheWindow() {
        val at = System.currentTimeMillis()
        val old = LocalDate.now().minusDays(7).atTime(12, 0).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli()
        record("already-seen", at, null)
        record("never-seen", old, 50.0)
        record("already-seen", old, 0.875)
        reopen()
        checkCost(0.875, false)
    }

    @Test fun aRetainedLegacyRequestKeepsThePriceThatAnotherZoneDatesOneDayTooEarly() {
        zone("GMT-12:00")
        val today = LocalDate.now()
        val retained = today.minusDays(6)
        val at = retained.atTime(12, 0).atZone(ZoneId.of("GMT+12:00")).toInstant()
        assertEquals(today.minusDays(7), at.atZone(ZoneId.systemDefault()).toLocalDate())
        assertTrue(prefs.edit().putString("cost_day", retained.toString())
            .putString("costs", """{"known-floor":1.5,"near-edge":null}""").commit())
        reopen()
        record("outside-window", at.toEpochMilli(), 40.0)
        record("near-edge", at.toEpochMilli(), 0.875)
        checkCost(0.0, false)
        // Its day is hidden from the settings sheet. Check the durable receipt
        // before it can be shown again, without depending on the date bucket key.
        val stored = prefs.all.toString()
        assertTrue(stored.contains("0.875"))
        assertFalse(stored.contains("outside-window"))
    }

    @Test fun currentLegacyAmountsAndEmptyNewDaysStillReadNormally() {
        assertTrue(prefs.edit().putString("cost_day", LocalDate.now().toString())
            .putString("costs", """{"unchanged":1.25}""").commit())
        reopen()
        checkCost(1.25, false)
        val old = LocalDate.now().minusDays(20).atStartOfDay(ZoneId.systemDefault()).toInstant().toEpochMilli()
        record("ancient", old, 50.0)
        checkCost(1.25, false)
        zone("GMT-12:00")
        checkCost(0.0, false)
    }
}
