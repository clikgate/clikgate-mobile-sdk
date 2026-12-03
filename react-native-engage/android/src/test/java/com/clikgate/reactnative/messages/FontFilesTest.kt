package com.clikgate.reactnative.messages

import org.junit.Assert.assertEquals
import org.junit.Test

/** The font files of a React Native app's assets, found by the names JavaScript gives ([ThemeBridge]). */
class FontFilesTest {
  private val files = arrayOf(
    "inter-bold.TTF", "Inter-Regular.ttf", "Inter-Bold.ttf", "Inter-BoldItalic.ttf", "README.txt", "icons.ttf", ".ttf",
    "Inter_700Bold.otf", "Open_Sans-SemiBold.otf", "InterTight-Bold.ttf", "noending", "Inter.ttf.bak",
  )
  private val there = ThemeBridge.index(files)

  /** The names JavaScript gives for the family Inter (as its own tests have them). */
  private val inter = mapOf(
    100 to listOf("interthin", "inter100thin", "interhairline", "inter100hairline", "inter100"),
    400 to listOf("interregular", "inter400regular", "inter", "inter400", "internormal", "inter400normal", "interbook", "inter400book"),
    700 to listOf("interbold", "inter700bold", "inter700"),
  )

  @Test
  fun `only font files count, each by its name as names are compared`() {
    assertEquals(
      listOf("icons", "inter700bold", "interbold", "interbolditalic", "interregular", "intertightbold", "opensanssemibold"),
      there.keys.sorted(),
    )
  }

  @Test
  fun `of two files with the same compared name the first in the alphabet counts`() {
    assertEquals("Inter-Bold.ttf", there["interbold"])
    assertEquals("Inter-Bold.ttf", ThemeBridge.index(files.reversedArray())["interbold"])
  }

  @Test
  fun `each weight takes the first of its names that is a file`() {
    assertEquals(
      mapOf(400 to "fonts/Inter-Regular.ttf", 700 to "fonts/Inter-Bold.ttf"),
      ThemeBridge.pick(there) { inter[it] ?: emptyList() },
    )
    assertEquals(
      mapOf(400 to "fonts/Inter-Regular.ttf", 700 to "fonts/Inter_700Bold.otf"),
      ThemeBridge.pick(there - "interbold") { inter[it] ?: emptyList() },
    )
  }

  @Test
  fun `the names the app gave are looked for as they are`() {
    val named = ThemeBridge.pick(there) {
      when (it) {
        600 -> listOf("opensanssemibold")
        700 -> listOf("nosuchfile")
        else -> emptyList()
      }
    }
    assertEquals(mapOf(600 to "fonts/Open_Sans-SemiBold.otf"), named)
  }

  @Test
  fun `another family's file and an italic one are not taken`() {
    val others = ThemeBridge.index(arrayOf("InterTight-Bold.ttf", "Inter-BoldItalic.ttf"))
    assertEquals(emptyMap<Int, String>(), ThemeBridge.pick(others) { inter[it] ?: emptyList() })
  }

  @Test
  fun `nothing asked for, or no files, is nothing`() {
    assertEquals(emptyMap<Int, String>(), ThemeBridge.pick(there) { emptyList() })
    assertEquals(emptyMap<Int, String>(), ThemeBridge.pick(ThemeBridge.index(emptyArray())) { inter[it] ?: emptyList() })
  }

  @Test
  fun `the weights come out from light to heavy`() {
    assertEquals(
      listOf(100, 200, 300, 400, 500, 600, 700, 800, 900),
      ThemeBridge.pick(there) { listOf("interbold") }.keys.toList(),
    )
  }
}
