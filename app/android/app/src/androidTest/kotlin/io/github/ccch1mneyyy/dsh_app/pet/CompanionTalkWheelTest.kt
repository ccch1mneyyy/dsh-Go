package io.github.ccch1mneyyy.dsh_app.pet

import android.content.Context
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import android.view.ViewConfiguration
import android.widget.ScrollView
import junit.framework.TestCase.assertEquals
import junit.framework.TestCase.assertFalse
import junit.framework.TestCase.assertTrue

@Suppress("DEPRECATION")
class CompanionTalkWheelTest : android.test.InstrumentationTestCase() {
    fun testFractionalTickKeepsFollowingReplies() = runTestOnUiThread {
        TalkWheelFixture(instrumentation.targetContext).fractionalTick()
    }

    fun testOnePixelTickRespectsPlatformEndTolerance() = runTestOnUiThread {
        TalkWheelFixture(instrumentation.targetContext).onePixelTick()
    }

    fun testReadingHistoryAndReturningToEnd() = runTestOnUiThread {
        TalkWheelFixture(instrumentation.targetContext).leaveAndReturn()
    }
}

/** Exercise the actual ScrollView through mouse input and incoming replies, without overlay permission. */
internal class TalkWheelFixture(context: Context) {
    private val talk = TalkView(context, object : AskListener {
        override fun onSend(text: String) = Unit
        override fun onSwitch() = Unit
        override fun onMic(down: Boolean, cancelled: Boolean) = Unit
        override fun onDraft(text: String) = Unit
        override fun onClose() = Unit
        override fun onIme(overlap: Int, visible: Boolean) = Unit
        override fun onKeyboard(top: Int?) = Unit
        override fun onOpenRoom() = Unit
    }, Side.RIGHT, motion = false)
    private val scroll = (0 until talk.childCount).map(talk::getChildAt).filterIsInstance<ScrollView>().single()
    private val factor = ViewConfiguration.get(context).scaledVerticalScrollFactor
    private val width = context.dp(320f)
    private var next = 0

    init {
        repeat(30) { addReply() }
        layout()
        assertTrue(scroll.canScrollVertically(-1))
        assertFalse(scroll.canScrollVertically(1))
    }

    private fun addReply() = talk.herLine("id-${next++}", "A reply")
    private fun layout() = talk.layout(0, 0, width, talk.measureFor(width))

    private fun wheel(axis: Float): Boolean {
        val props = MotionEvent.PointerProperties().apply { id = 0; toolType = MotionEvent.TOOL_TYPE_MOUSE }
        val coords = MotionEvent.PointerCoords().apply {
            x = scroll.width / 2f
            y = scroll.height / 2f
            setAxisValue(MotionEvent.AXIS_VSCROLL, axis)
        }
        val now = SystemClock.uptimeMillis()
        val event = MotionEvent.obtain(now, now, MotionEvent.ACTION_SCROLL, 1, arrayOf(props), arrayOf(coords),
            0, 0, 1f, 1f, 0, 0, InputDevice.SOURCE_MOUSE, 0)
        return try { scroll.dispatchGenericMotionEvent(event) } finally { event.recycle() }
    }

    private fun expectNextReplyAtEnd() {
        val before = scroll.scrollY
        addReply()
        layout()
        assertTrue("the new reply must move the viewport", scroll.scrollY > before)
        assertFalse(scroll.canScrollVertically(1))
    }

    fun fractionalTick() {
        val before = scroll.scrollY
        wheel(0.25f / factor)
        assertEquals("no pixel moved", before, scroll.scrollY)
        expectNextReplyAtEnd()
    }

    fun onePixelTick() {
        val before = scroll.scrollY
        wheel(1f / factor)
        assertEquals(before - 1, scroll.scrollY)
        if (!scroll.canScrollVertically(1)) expectNextReplyAtEnd() else {
            addReply()
            layout()
            assertEquals(before - 1, scroll.scrollY)
        }
    }

    fun leaveAndReturn() {
        val before = scroll.scrollY
        assertTrue(wheel(1f))
        val reading = scroll.scrollY
        assertTrue(reading < before && scroll.canScrollVertically(1))
        addReply()
        layout()
        assertEquals("incoming text must not pull the reader back down", reading, scroll.scrollY)
        assertTrue(wheel(-1000f))
        assertFalse(scroll.canScrollVertically(1))
        expectNextReplyAtEnd()
    }
}
