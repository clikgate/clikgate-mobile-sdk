#!/usr/bin/env python3
"""
Writes the fixed tables the Android in-app message module uses for values filled in on the phone.

A message's placeholders ({campaign_name}, the referrer's first name, a reward amount) are filled in with values
that come at delivery and are not signed, so the app lets a value through only in a narrow shape. The shapes are
decided by tables that every implementation shares: shared/signing/data.json. This script turns the parts a phone
needs into Kotlin constants, so that nothing is read or parsed in the app. The link schemes that no button may
open come from the same file:

    python3 android/scripts/make_value_tables.py            # write ValueTables.kt
    python3 android/scripts/make_value_tables.py --check    # fail if ValueTables.kt is out of date

Run it after scripts/sync_signing_vectors.py changed shared/signing/data.json. The module's tests compare the
constants with data.json entry by entry, and run the shared cases of values that are and aren't let through.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
DATA = ROOT / "shared" / "signing" / "data.json"
OUT = ROOT / "android" / "clikgate-messages" / "src" / "main" / "java" / "com" / "clikgate" / "messages" / "internal" / "gate" / "ValueTables.kt"
WIDTH = 116


def text(value: str) -> str:
    """A Kotlin string literal: ASCII as it is, everything else escaped."""
    out = []
    for ch in value:
        if ch in '"\\$':
            out.append("\\" + ch)
        elif 0x20 <= ord(ch) < 0x7F:
            out.append(ch)
        else:
            units = ch.encode("utf-16-be")
            out.extend("\\u%02x%02x" % (units[i], units[i + 1]) for i in range(0, len(units), 2))
    return '"' + "".join(out) + '"'


def numbers(values: list[int], indent: str = "        ") -> str:
    """Hexadecimal for code points, wrapped."""
    lines, line = [], indent
    for value in values:
        item = ("0x%x" % value if value > 9 else str(value)) + ", "
        if len(line) + len(item) > WIDTH:
            lines.append(line.rstrip())
            line = indent
        line += item
    lines.append(line.rstrip())
    return "\n".join(lines)


def packed_numbers(values: list[int], step: int) -> str:
    """
    Numbers as one text, a character or a few for each. A number is written as its difference from the number
    `step` places before it (0 for the first ones): 2d for a difference d that isn't negative, -2d - 1 for one
    that is. That is cut into digits of 63, the first digit first; every digit but the last has 63 added; a digit
    is the character one above it. Every character is a single byte in the app. ValueTables.numbers reads it back.
    """
    out = []
    for i, value in enumerate(values):
        d = value - (values[i - step] if i >= step else 0)
        z = 2 * d if d >= 0 else -2 * d - 1
        digits = []
        while True:
            digits.append(z % 63)
            z //= 63
            if z == 0:
                break
        digits.reverse()
        out += [chr((digit if k == len(digits) - 1 else digit + 63) + 1) for k, digit in enumerate(digits)]
    return "".join(out)


def packed_text(value: str, letters: str) -> tuple[str, int]:
    """
    A text of few different characters in fewer bytes: each character is its place in `letters`, counted from 1,
    in as many bits as the largest place needs. The bits are cut into groups of 7, the last group filled with
    zeros, and each group is the character one above it. Returns the packed text and the bits for a character.
    ValueTables.words reads it back.
    """
    bits = len(letters).bit_length()
    acc, held, out = 0, 0, []
    for ch in value:
        acc = (acc << bits) | (letters.index(ch) + 1)
        held += bits
        while held >= 7:
            held -= 7
            out.append(chr(((acc >> held) & 127) + 1))
        acc &= (1 << held) - 1
    if held:
        out.append(chr(((acc << (7 - held)) & 127) + 1))
    return "".join(out), bits


def long_text(value: str, indent: str = "        ") -> str:
    """One string, written as pieces joined with +, each piece on its own line."""
    step = 96
    pieces = [value[i : i + step] for i in range(0, len(value), step)] or [""]
    return (" +\n" + indent).join(text(piece) for piece in pieces)


def build() -> str:
    data = json.loads(DATA.read_text(encoding="utf-8"))
    scripts = data["value_letters"]

    letters: list[tuple[int, int, int]] = []
    script_marks: list[int] = []
    many: list[str] = []
    dense: list[tuple[int, int, str]] = []
    odd: list[tuple[int, str]] = []

    def code(reading: str) -> str:
        if len(reading) == 1:
            if not (reading == "." or "a" <= reading <= "z"):
                sys.exit(f"error: a reading that is not a letter: {reading!r}")
            return reading
        if not all("a" <= ch <= "z" for ch in reading):
            sys.exit(f"error: a reading that is not letters: {reading!r}")
        if reading not in many:
            many.append(reading)
        return chr(ord("A") + many.index(reading))

    for number, script in enumerate(scripts):
        for low, high in script["marks"]:
            script_marks += [low, high, number]
        for item in script["ranges"]:
            low, high = item["from"], item["to"]
            letters.append((low, high, number))
            readings = item.get("bases")
            if readings is None:
                continue
            if len(readings) != high - low + 1:
                sys.exit(f"error: {script['script']} {low:x}-{high:x}: {len(readings)} readings")
            coded = "".join(code(reading) for reading in readings)
            named = sum(1 for ch in coded if ch != ".")
            # One character for each letter of the range, or only the letters that have a reading: whichever is smaller
            if len(coded) + 12 <= 5 * named:
                dense.append((low, high, coded))
            else:
                odd += [(low + i, ch) for i, ch in enumerate(coded) if ch != "."]
    if len(many) > 26:
        sys.exit("error: more than 26 readings of several letters")
    letters.sort()
    for (_, high, _), (low, _, _) in zip(letters, letters[1:]):
        if low <= high:
            sys.exit("error: two ranges of value letters overlap")
    odd.sort()

    read = ""
    runs: list[int] = []
    for low, high, coded in dense:
        runs += [low, high, len(read)]
        read += coded

    shapes = data["value_shapes"]
    names = list(shapes)
    limits: list[int] = []
    for name in names:
        shape = shapes[name]
        if not (isinstance(shape["year"], bool) and isinstance(shape["phrase"], bool)):
            sys.exit(f"error: {name}: year and phrase are true or false")
        limits += [shape["max_characters"], shape["max_words"], shape["max_digits"], int(shape["year"]), int(shape["phrase"])]
    signs = ["".join(shapes[name]["punctuation"]) for name in names]
    # One word each: a name is searched for them word by word
    single = data["value_request_words"] + data["value_contact_words"] + data["value_abbreviations"]
    for word in data["value_secret_words"] + data["currency_words"] + data["currency_prefixes"] + single:
        if not word or any(not ("a" <= ch <= "z" or ch.isdigit() or ch == " ") for ch in word):
            sys.exit(f"error: a word list entry in a form this script does not write: {word!r}")
    for word in single:
        if " " in word:
            sys.exit(f"error: an entry of several words where one word is expected: {word!r}")
    skeleton = data["skeleton"]
    if any(len(k) != 1 or any(not "a" <= ch <= "z" for ch in v) for k, v in skeleton.items()):
        sys.exit("error: a look-alike that is not one character, or is not read as letters")
    inner = data["inner_signs"]
    if any(len(sign) != 1 or ord(sign) > 0x7E for sign in inner):
        sys.exit("error: an inner sign that is not one ASCII character")
    years = data["value_years"]
    if len(years) != 2 or not all(isinstance(year, int) and 0 <= year <= 9999 for year in years) or years[0] > years[1]:
        sys.exit("error: value_years is not a first and a last year")
    for scheme in data["unsafe_schemes"]:
        if not re.fullmatch(r"[a-z][a-z0-9+.-]{0,31}", scheme):
            sys.exit(f"error: a scheme in a form this script does not write: {scheme!r}")

    # The word lists and the readings are packed: they are most of this file's bytes in an app
    secrets = "|".join(data["value_secret_words"])
    phrases = "|".join(data["value_request_words"] + data["value_contact_words"])
    currencies = " " + " ".join(data["currency_words"]) + " "
    word_letters = "".join(sorted(set(secrets + phrases + currencies)))
    packed_secrets, word_bits = packed_text(secrets, word_letters)
    packed_phrases, _ = packed_text(phrases, word_letters)
    packed_currencies, _ = packed_text(currencies, word_letters)
    read_letters = "".join(sorted(set(read)))
    packed_read, read_bits = packed_text(read, read_letters)
    flat_letters = [n for item in letters for n in item]
    flat_odd = [cp for cp, _ in odd]

    return f'''package com.clikgate.messages.internal.gate

/**
 * The fixed tables for values filled in on the phone: which letters a value may hold and of which script, the
 * marks a letter may carry, how a letter is read when a value is searched for words it may not hold, those words,
 * the currencies an amount may name, and each value's limits. The same tables decide on every platform, so a
 * value gets the same answer everywhere, whatever a phone's own Unicode tables say. Last, the link schemes that
 * no button may open.
 *
 * Written by `android/scripts/make_value_tables.py` from `shared/signing/data.json` (Unicode
 * {data["unicode_version"]}, table version {data["table_version"]}). Never changed by hand: run the script again.
 */
internal object ValueTables {{
    const val UNICODE = {text(data["unicode_version"])}
    const val VERSION = {data["table_version"]}

    /**
     * The numbers written in [packed] by the script: each as its difference from the number [step] places before
     * it (twice the difference, or twice its amount less one when it is negative), in digits of 63 with the first
     * digit first, every digit but a number's last with 63 added, a digit being the character one above it.
     */
    private fun numbers(packed: String, step: Int): IntArray {{
        var count = 0
        for (c in packed) if (c.code <= 63) count++
        val out = IntArray(count)
        var at = 0
        var z = 0
        for (c in packed) {{
            val digit = c.code - 1
            if (digit >= 63) {{
                z = z * 63 + digit - 63
                continue
            }}
            z = z * 63 + digit
            out[at] = (if (z and 1 == 0) z shr 1 else -(z shr 1) - 1) + (if (at >= step) out[at - step] else 0)
            at++
            z = 0
        }}
        return out
    }}

    /**
     * The text written in [packed] by the script: [bits] bits for each character (its place in [letters], counted
     * from 1), the bits cut into groups of 7, each group the character one above it.
     */
    private fun words(packed: String, letters: String, bits: Int): String {{
        val out = StringBuilder(packed.length * 7 / bits)
        var acc = 0
        var held = 0
        for (c in packed) {{
            acc = (acc shl 7) or (c.code - 1)
            held += 7
            while (held >= bits) {{
                held -= bits
                val place = (acc shr held) and ((1 shl bits) - 1)
                if (place != 0) out.append(letters[place - 1])
            }}
            acc = acc and ((1 shl held) - 1)
        }}
        return out.toString()
    }}

    /** The letters a value may hold: `from, to, script` for each range, in order. All of a value's letters are of one script. */
    @JvmField
    val LETTERS: IntArray = numbers({text(packed_numbers(flat_letters, 3))}, 3)

    /** The scripts, by their number in [LETTERS]. */
    const val SCRIPTS = {text(" ".join(script["script"] for script in scripts))}

    /** The combining marks any letter may carry: `from, to` for each range. */
    @JvmField
    val MARKS: IntArray = intArrayOf({", ".join("0x%x" % n for pair in data["value_marks"] for n in pair)})

    /** The marks one script's letters may carry besides: `from, to, script`. */
    @JvmField
    val SCRIPT_MARKS: IntArray = intArrayOf({", ".join("0x%x" % n if i % 3 != 2 else str(n) for i, n in enumerate(script_marks))})

    /** The most marks one letter may carry. */
    const val MAX_MARKS = {data["value_max_marks"]}

    /**
     * How letters are read when a value is searched for secret words. `from, to, offset`: the letters of a range,
     * one character of [READ] each from that offset on. A small letter is the reading itself, a capital stands for
     * one of [MANY] (`A` the first), `.` is a letter with no Latin reading.
     */
    @JvmField
    val RUNS: IntArray = numbers({text(packed_numbers(runs, 3))}, 3)

    @JvmField
    val READ: String = words({text(packed_read)}, {text(read_letters)}, {read_bits})

    /** Readings of more than one letter, by their capital in [READ] and [ODD_READ]. */
    const val MANY = {text(" ".join(many))}

    /** The letters outside [RUNS] that have a reading, in order, and their readings: one character of [ODD_READ] each. */
    @JvmField
    val ODD: IntArray = numbers({text(packed_numbers(flat_odd, 1))}, 1)

    const val ODD_READ = {text("".join(ch for _, ch in odd))}

    /**
     * What reads as a letter: each character of [LOOKS] is read as the letters at the same place in [LOOKS_AS]
     * (one, two, or none at all).
     */
    const val LOOKS = {text("".join(skeleton))}

    @JvmField
    val LOOKS_AS: Array<String> = arrayOf({", ".join(text(v) for v in skeleton.values())})

    /** The signs that are read as the letter they are drawn as when they stand between two letters or digits. */
    const val INNER_SIGNS = {text("".join(inner))}

    /** The short forms a full stop may stand after: a space before and after each. */
    const val ABBREVIATIONS = {text(" " + " ".join(data["value_abbreviations"]) + " ")}

    /** A name's one number may be a year from [YEAR_FROM] to [YEAR_TO], where its kind allows a year. */
    const val YEAR_FROM = {years[0]}
    const val YEAR_TO = {years[1]}

    /** The characters of the word lists, for [words]. */
    private const val WORD_LETTERS = {text(word_letters)}

    /** The built-in secret words as a phone compares them, `|` between entries; an entry of several words has spaces. */
    @JvmField
    val SECRETS: String = words({text(packed_secrets)}, WORD_LETTERS, {word_bits})

    /**
     * What a name of several words may not hold, as a phone compares them, `|` between entries: the words that ask
     * the reader to do something, then the words for reaching somebody.
     */
    @JvmField
    val PHRASE_WORDS: String = words({text(packed_phrases)}, WORD_LETTERS, {word_bits})

    /** The signs and the words an amount may name its currency by, and the letters that may stand straight before its digits. */
    const val CURRENCY_SIGNS = {text("".join(data["currency_signs"]))}
    @JvmField
    val CURRENCY_WORDS: String = words({text(packed_currencies)}, WORD_LETTERS, {word_bits})
    const val CURRENCY_PREFIXES = {text(" " + " ".join(data["currency_prefixes"]) + " ")}

    /**
     * The values that are words, and for each, five numbers of [LIMITS]: the most characters, words and digits,
     * whether its one number may be a year instead (1 or 0) and whether it is a phrase, which may hold none of
     * [PHRASE_WORDS] (1 or 0). Then the punctuation it may hold.
     */
    @JvmField
    val NAMES: Array<String> = arrayOf({", ".join(text(name) for name in names)})

    /** How many numbers of [LIMITS] each value has. */
    const val LIMIT_STEP = 5

    @JvmField
    val LIMITS: IntArray = intArrayOf({", ".join(str(n) for n in limits)})

    @JvmField
    val PUNCTUATION: Array<String> = arrayOf({", ".join(text(sign) for sign in signs)})

    /** The link schemes no button may open, whatever an app registered: a space before and after each. */
    const val UNSAFE_SCHEMES: String =
        {long_text(" " + " ".join(data["unsafe_schemes"]) + " ")}
}}
'''


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--check", action="store_true", help="fail if the Kotlin file is out of date; write nothing")
    args = ap.parse_args()
    if not DATA.is_file():
        sys.exit(f"error: {DATA} is missing (run scripts/sync_signing_vectors.py)")
    made = build()
    if args.check:
        if not OUT.is_file() or OUT.read_text(encoding="utf-8") != made:
            print(f"{OUT.relative_to(ROOT)} is out of date: run android/scripts/make_value_tables.py")
            return 1
        print(f"{OUT.relative_to(ROOT)} matches shared/signing/data.json")
        return 0
    OUT.write_text(made, encoding="utf-8")
    print(f"wrote {OUT.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
