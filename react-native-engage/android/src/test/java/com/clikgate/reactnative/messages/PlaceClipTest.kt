package com.clikgate.reactnative.messages

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** What React Native lets be seen of a place's view: the arithmetic of [PlaceClip]. */
class PlaceClipTest {
  private fun clip(build: PlaceClip.() -> Unit): PlaceClip = PlaceClip().apply {
    start()
    build()
    end()
  }

  private fun rect(clip: PlaceClip): List<Int> = listOf(clip.left, clip.top, clip.right, clip.bottom)

  @Test
  fun `a view with room for its place and no parent that cuts has no clip`() {
    assertFalse(clip { room(300, 120, 300, 120) }.cut)
    assertFalse(clip { room(300, 200, 300, 120) }.cut)
    assertFalse(clip { }.cut)
  }

  @Test
  fun `room that ends one pixel short of the message is no cut - the message keeps its last row and its shadow`() {
    // React Native puts a view's edges on whole pixels by where it is: 119.6 can become 119 or 120
    assertFalse(clip { room(300, 119, 300, 120) }.cut)
    assertFalse(clip { room(299, 120, 300, 120) }.cut)
    assertFalse(clip { room(299, 119, 300, 120) }.cut)
  }

  @Test
  fun `a place larger than its room by more than a pixel is cut at the room`() {
    val height = clip { room(300, 118, 300, 120) }
    assertTrue(height.cut)
    assertEquals(listOf(0, 0, 300, 118), rect(height))
    assertEquals(listOf(0, 0, 298, 120), rect(clip { room(298, 120, 300, 120) }))
    // A message that is growing: half of its room is there
    assertEquals(listOf(0, 0, 300, 60), rect(clip { room(300, 60, 300, 120) }))
  }

  @Test
  fun `before JavaScript has made room nothing of the message can be seen`() {
    val closed = clip { room(300, 0, 300, 120) }
    assertTrue(closed.cut)
    assertEquals(listOf(0, 0, 0, 0), rect(closed))
  }

  @Test
  fun `a parent that cuts is taken into the view's own measure`() {
    // A scroll view of 300 by 500 whose top is 300 pixels above the view's: all of the view is inside it
    val inside = clip { ancestor(0, -300, 300, 500, 1f, 1f, 1f, 1f) }
    assertTrue(inside.cut)
    assertEquals(listOf(0, -300, 300, 200), rect(inside))
    // The same scroll view with the view scrolled half out at its top: its first 50 pixels are cut
    assertEquals(listOf(0, 50, 300, 550), rect(clip { ancestor(0, 50, 300, 500, 1f, 1f, 1f, 1f) }))
  }

  @Test
  fun `every parent that cuts counts - what is left is what all of them leave`() {
    val both = clip {
      ancestor(0, -300, 300, 500, 1f, 1f, 1f, 1f)
      ancestor(10, 20, 100, 50, 1f, 1f, 1f, 1f)
    }
    assertEquals(listOf(10, 20, 110, 70), rect(both))
    // With the room as well
    val all = clip {
      room(300, 40, 300, 120)
      ancestor(10, 20, 100, 50, 1f, 1f, 1f, 1f)
    }
    assertEquals(listOf(10, 20, 110, 40), rect(all))
  }

  @Test
  fun `a screen drawn smaller - the window's distances are brought back to the view's measure`() {
    // The whole screen at half size (a transition): the window has the scroll view's top 150 pixels above the
    // view's, which is 300 of the view's own pixels; the scroll view is as wide and high as it measures
    val half = clip { ancestor(0, -150, 300, 500, 0.5f, 0.5f, 1f, 1f) }
    assertEquals(listOf(0, -300, 300, 200), rect(half))
    // And at double size
    assertEquals(listOf(0, -300, 300, 200), rect(clip { ancestor(0, -600, 300, 500, 2f, 2f, 1f, 1f) }))
  }

  @Test
  fun `a scale between the view and the parent - the parent is as large as the view's measure makes it`() {
    // The view's own container is drawn at double size inside the scroll view: the scroll view's 300 by 500 are
    // 150 by 250 of the view's pixels
    val between = clip { ancestor(-20, -40, 300, 500, 2f, 2f, 2f, 2f) }
    assertEquals(listOf(-10, -20, 140, 230), rect(between))
  }

  @Test
  fun `edges are rounded outwards - a part of a pixel that can be seen is not cut off`() {
    val rounded = clip { ancestor(10, -10, 100, 50, 1.5f, 1.5f, 1.5f, 1.5f) }
    // 6.67, -6.67, 73.33, 26.67
    assertEquals(listOf(6, -7, 74, 27), rect(rounded))
  }

  @Test
  fun `a parent turned over by a scale below zero is still the right rectangle`() {
    val mirrored = clip { ancestor(100, 0, 100, 50, -1f, 1f, -1f, 1f) }
    assertEquals(listOf(-200, 0, -100, 50), rect(mirrored))
  }

  @Test
  fun `a scale that is zero or no number says nothing - the parent is left out`() {
    assertFalse(clip { ancestor(0, 0, 100, 50, 0f, 1f, 1f, 1f) }.cut)
    assertFalse(clip { ancestor(0, 0, 100, 50, 1f, Float.NaN, 1f, 1f) }.cut)
    assertFalse(clip { ancestor(0, 0, 100, 50, 1f, 1f, Float.POSITIVE_INFINITY, 1f) }.cut)
    assertFalse(clip { ancestor(0, 0, 100, 50, 1f, 1f, 1f, 0f) }.cut)
  }

  @Test
  fun `parents that leave nothing in common leave nothing to see`() {
    val nothing = clip {
      room(300, 100, 300, 400)
      ancestor(0, 200, 300, 100, 1f, 1f, 1f, 1f)
    }
    assertTrue(nothing.cut)
    assertEquals(listOf(0, 0, 0, 0), rect(nothing))
  }

  @Test
  fun `it starts again from nothing each time`() {
    val clip = PlaceClip()
    clip.start()
    clip.room(300, 0, 300, 120)
    clip.end()
    assertTrue(clip.cut)
    clip.start()
    clip.end()
    assertFalse(clip.cut)
  }
}
