#!/usr/bin/env python3
"""
Writes the fixed tables the iOS in-app message module uses for values filled in on the phone.

A message's placeholders ({campaign_name}, the referrer's first name, a reward amount) are filled in with values
that come at delivery and are not signed, so the app lets a value through only in a narrow shape. The shapes are
decided by tables that every implementation shares: shared/signing/data.json. This script turns the parts a phone
needs into Swift constants, so that nothing is read or parsed in the app:

    python3 ios/scripts/make_value_tables.py            # write Safety/ValueTables.swift
    python3 ios/scripts/make_value_tables.py --check    # fail if it is out of date

Run it after scripts/sync_signing_vectors.py changed shared/signing/data.json. The module's tests compare the
constants with data.json entry by entry, and run the shared cases of values that are and aren't let through.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
DATA = ROOT / "shared" / "signing" / "data.json"
OUT = ROOT / "ios" / "Sources" / "ClikgateMessages" / "Safety" / "ValueTables.swift"
WIDTH = 116
NO_READINGS = 0x7FF
WORD_END = r"(?:s|es)?\|"


def text(value: str) -> str:
    """A Swift string literal: ASCII as it is, everything else as a code point."""
    out = []
    for ch in value:
        if ch in '"\\':
            out.append("\\" + ch)
        elif 0x20 <= ord(ch) < 0x7F:
            out.append(ch)
        else:
            out.append("\\u{%X}" % ord(ch))
    return '"' + "".join(out) + '"'


def numbers(values: list[int], indent: str = "        ", hexadecimal: bool = True) -> str:
    lines, line = [], indent
    for value in values:
        item = ("0x%X" % value if hexadecimal and value > 9 else str(value)) + ", "
        if len(line) + len(item) > WIDTH:
            lines.append(line.rstrip())
            line = indent
        line += item
    lines.append(line.rstrip())
    return "\n".join(lines)


def runs(values: list[int]) -> list[int]:
    """The values as runs: how many times (255 at most), then the value."""
    out: list[int] = []
    for value in values:
        if out and out[-1] == value and out[-2] < 255:
            out[-2] += 1
        else:
            out += [1, value]
    return out


def together(phrases: list[list[str]]) -> str:
    """Phrases (each its words) as one pattern, `~` between the words of one: what several start with is written
    once, so "one time password" and "one time pin" are `one~time~(?:password|pin)`."""
    starts: dict[str, list[list[str]]] = {}
    for words in phrases:
        starts.setdefault(words[0], []).append(words[1:])
    out = []
    for first, rests in starts.items():
        longer = [rest for rest in rests if rest]
        if not longer:
            out.append(first)
        elif len(longer) < len(rests):
            # The word alone ends a phrase too
            out.append(first + "(?:~" + together(longer) + ")?")
        else:
            out.append(first + "~" + together(longer))
    return out[0] if len(out) == 1 else "(?:" + "|".join(out) + ")"


def build() -> str:
    data = json.loads(DATA.read_text(encoding="utf-8"))
    scripts = data["value_letters"]
    if len(scripts) > 16:
        sys.exit("error: more scripts than this script writes")

    many: list[str] = []

    def code(reading: str) -> int:
        """One byte for a reading: the letter itself, `.` for none, a capital for a reading of several letters."""
        if len(reading) == 1:
            if not (reading == "." or "a" <= reading <= "z"):
                sys.exit(f"error: a reading that is not a letter: {reading!r}")
            return ord(reading)
        if not all("a" <= ch <= "z" for ch in reading):
            sys.exit(f"error: a reading that is not letters: {reading!r}")
        if reading not in many:
            many.append(reading)
        return ord("A") + many.index(reading)

    ranges: list[tuple[int, int, int, list[int] | None]] = []
    marks: list[int] = []
    for low, high in data["value_marks"]:
        marks += [low, high, 0xFF]
    for number, script in enumerate(scripts):
        for low, high in script["marks"]:
            marks += [low, high, number]
        for item in script["ranges"]:
            low, high = item["from"], item["to"]
            readings = item.get("bases")
            if readings is not None and len(readings) != high - low + 1:
                sys.exit(f"error: {script['script']} {low:x}-{high:x}: {len(readings)} readings")
            ranges.append((low, high, number, None if readings is None else [code(reading) for reading in readings]))
    if len(many) > 26:
        sys.exit("error: more than 26 readings of several letters")
    ranges.sort(key=lambda item: item[0])
    for (_, high, _, _), (low, _, _, _) in zip(ranges, ranges[1:]):
        if low <= high:
            sys.exit("error: two ranges of value letters overlap")

    letters: list[int] = []
    read: list[int] = []
    odd: list[int] = []
    for low, high, number, coded in ranges:
        offset = NO_READINGS
        if coded is not None:
            named = sum(1 for ch in coded if ch != ord("."))
            # One byte for each letter of the range, or only the letters that have a reading: whichever is smaller
            if len(coded) <= 8 * named:
                offset = len(read)
                read += coded
            else:
                for i, ch in enumerate(coded):
                    if ch != ord("."):
                        odd += [low + i, ch]
        if (offset != NO_READINGS and offset >= NO_READINGS) or high - low > 0x7FFF:
            sys.exit("error: more readings, or a longer range, than this script writes")
        letters += [low, (high - low) | number << 15 | offset << 19]

    shapes = data["value_shapes"]
    names = list(shapes)
    limits: list[int] = []
    for name in names:
        shape = shapes[name]
        if any(not isinstance(shape[key], bool) for key in ("year", "phrase")):
            sys.exit(f"error: {name}: a switch that is not true or false")
        limits += [shape["max_characters"], shape["max_words"], shape["max_digits"], int(shape["year"]), int(shape["phrase"])]
    years = data["value_years"]
    if len(years) != 2 or not 1000 <= years[0] <= years[1] <= 9999:
        sys.exit("error: the years a name may hold are not two numbers of four digits")
    signs: list[int] = []
    for name in names:
        signs += [ord(ch) for sign in shapes[name]["punctuation"] for ch in sign] + [0]
    if any(len(reading) != 2 for reading in many):
        sys.exit("error: a reading of several letters that isn't two")
    if any(not scheme or any(not ("a" <= ch <= "z" or ch.isdigit() or ch in "+.-") for ch in scheme) for scheme in data["unsafe_schemes"]):
        sys.exit("error: a scheme in a form this script does not write")
    for word in data["value_secret_words"] + data["currency_words"] + data["currency_prefixes"]:
        if not word or any(not ("a" <= ch <= "z" or ch.isdigit() or ch == " ") for ch in word):
            sys.exit(f"error: a word list entry in a form this script does not write: {word!r}")
    # The words a name of several words may not hold (a request, a way to reach somebody) and the short forms a
    # full stop may end: one word each, letters only
    barred = data["value_request_words"] + data["value_contact_words"]
    for word in barred + data["value_abbreviations"]:
        if not word or any(not "a" <= ch <= "z" for ch in word):
            sys.exit(f"error: a word list entry in a form this script does not write: {word!r}")
    skeleton = data["skeleton"]
    if any(len(k) != 1 or ord(k) > 0x7E or len(v) > 2 or any(not "a" <= ch <= "z" for ch in v) for k, v in skeleton.items()):
        sys.exit("error: a look-alike that is not one character read as at most two letters")
    inner = data["inner_signs"]
    if any(len(sign) != 1 or not 0x20 < ord(sign) < 0x7F for sign in inner):
        sys.exit("error: an inner sign that is not one visible ASCII character")
    currency = "".join(data["currency_signs"])
    if any(ch != "$" and ord(ch) < 0x80 for ch in currency):
        sys.exit("error: a currency sign that means something inside a pattern")

    # The secret words as one pattern, for a value's words as they read with `|` around each. `~` stands where a
    # word ends (the app writes WORD_END there: a word may end in `s` or `es`). A secret of one word is found
    # wherever it stands; a secret of several words only among the words themselves, which come before the `#`
    # (what is searched after it: MsgActionSafety.hasSecret)
    singles = [word for word in data["value_secret_words"] if " " not in word]
    phrases = [word.split(" ") for word in data["value_secret_words"] if " " in word]
    secret = r"\|(?:" + "|".join(singles) + r")~|\|" + together(phrases) + "~(?=[^#]*#)"
    phrase = r"\|(?:" + "|".join(barred) + ")~"

    # An amount as one pattern. `~` stands in the two places a currency may be (the app writes `money` there, so
    # the currencies are held once). What each part allows: MsgActionSafety.isAmount
    gap = " \u00A0\u202F"
    money = "(?:[" + currency + "]|" + "|".join(data["currency_words"]) + ")"
    amount = (r"\A(?=[0-9A-Za-z.," + gap + currency + r"]{1,24}\z)"
              + r"(?!(?:[0-9]{7}|[0-9]{1,3}([." + gap + r"])[0-9]{3}\1[0-9]{3})[0-9.," + gap + r"]*\z)(?i)(?:~"
              + "[" + gap + "]?|(?:" + "|".join(data["currency_prefixes"]) + r")(?=[0-9]))?"
              + r"(?:0|[1-9][0-9]{0,8}|[1-9][0-9]{0,2}([,." + gap + r"])[0-9]{3}(?:\2[0-9]{3})?)"
              + r"(?:(?!\2)[.,][0-9]{1,2})?(?:[" + gap + r"]?~)?\z")

    return f'''// Written by ios/scripts/make_value_tables.py from shared/signing/data.json (Unicode {data["unicode_version"]}, table
// version {data["table_version"]}). Never changed by hand: run the script again.

/// The fixed tables for values filled in on the phone: which letters a value may hold and of which script, the
/// marks a letter may carry, how a letter is read when a value is searched for secret words, those words, the
/// currencies an amount may name, and each value's limits. The same tables decide on every platform, so a value
/// gets the same answer everywhere, whatever a phone's own Unicode tables say. With them: the schemes no link of
/// a message is opened on.
enum MsgValueTables {{
    static let unicode = {text(data["unicode_version"])}
    static let version = {data["table_version"]}

    /// The letters a value may hold, in order. For each range: its first code point, then (from the lowest bit)
    /// how many more follow it in 15 bits, its script in 4, and where its letters' readings start in ``read`` in
    /// 11 (0x7FF: not there). All of a value's letters are of one script.
    static let letters: [UInt32] = [
{numbers(letters)}
    ]

    /// The scripts, by their number in ``letters``.
    static let scripts = {text(" ".join(script["script"] for script in scripts))}

    /// The marks a letter may carry: first and last code point, then the script whose letters may carry them
    /// (0xFF: every script's).
    static let marks: [UInt32] = [{", ".join("0x%X" % n for n in marks)}]

    /// The most marks one letter may carry.
    static let maxMarks = {data["value_max_marks"]}

    /// How letters are read when a value is searched for secret words, for the letters of the ranges of
    /// ``letters`` that have their readings here, one after the other, written as runs: how many letters, then
    /// what each of them reads as. A small letter is the reading itself, a capital stands for one of ``many``
    /// (`A` the first), `.` is a letter with no Latin reading.
    static let read: [UInt8] = [
{numbers(runs(read), hexadecimal=False)}
    ]

    /// Readings of two letters, by their capital in ``read`` and ``odd``: the two letters of `A`, then of `B`…
    static let many: [UInt8] = [{", ".join(str(ord(ch)) for reading in many for ch in reading)}]

    /// The letters outside ``read`` that have a reading, in order: a code point, then its reading.
    static let odd: [UInt32] = [
{numbers(odd)}
    ]

    /// What reads as a letter or two: each look-alike, then the two letters it is read as (0 where there is none:
    /// `0` reads as `o`, `w` as `vv`, and a closing bracket as nothing).
    static let looks: [UInt8] = [{", ".join(str(n) for k, v in skeleton.items() for n in [ord(k)] + [ord(ch) for ch in v] + [0] * (2 - len(v)))}]

    /// The signs that are read as the letter they are drawn as when they stand between two letters or digits.
    static let inner: [UInt8] = [{", ".join(str(ord(sign)) for sign in inner)}]

    /// The pattern that finds a built-in secret word among a value's words as they read, with `|` around each
    /// word: a secret of one word wherever it stands, a secret of several words only before the `#`. `~` stands
    /// where a word ends, for ``wordEnd``.
    static let secret =
        {text(secret)}

    /// The pattern that finds a word a name of several words may not hold: one that asks the reader to do
    /// something, or one for a way to reach somebody. Read as ``secret`` is.
    static let phrase =
        {text(phrase)}

    /// The short forms a full stop may end (`Ltd.`), a space around each.
    static let abbreviations = {text(" " + " ".join(data["value_abbreviations"]) + " ")}

    /// How a word of ``secret`` or ``phrase`` ends: as it is written, or with `s` or `es` after it.
    static let wordEnd = {text(WORD_END)}

    /// The pattern of an amount, with `~` in the two places a currency may stand, for ``money``.
    static let amount =
        {text(amount)}

    /// A currency: one of the signs, or one of the words.
    static let money =
        {text(money)}

    /// The schemes no link of a message is opened on, whoever registered them: they lead out of an app (to a
    /// browser, a dialler, another app), a space between them.
    static let unsafeSchemes =
        {text(" ".join(data["unsafe_schemes"]))}

    /// The values that are names, a space between them; for each, the most characters, words and digits it may
    /// have, whether it may hold one year instead of its digits, and whether it is long enough to say something
    /// (``phrase``); the first and the last year; and the punctuation a name may hold (the code points of each
    /// name's, a zero after them).
    static let names = {text(" ".join(names))}
    static let limits: [UInt8] = [{", ".join(str(n) for n in limits)}]
    static let years = [{years[0]}, {years[1]}]
    static let punctuation: [UInt32] = [{", ".join("0x%X" % n if n > 9 else str(n) for n in signs)}]
}}
'''


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--check", action="store_true", help="fail if the Swift file is out of date; write nothing")
    args = ap.parse_args()
    if not DATA.is_file():
        sys.exit(f"error: {DATA} is missing (run scripts/sync_signing_vectors.py)")
    made = build()
    if args.check:
        if not OUT.is_file() or OUT.read_text(encoding="utf-8") != made:
            print(f"{OUT.relative_to(ROOT)} is out of date: run ios/scripts/make_value_tables.py")
            return 1
        print(f"{OUT.relative_to(ROOT)} matches shared/signing/data.json")
        return 0
    OUT.write_text(made, encoding="utf-8")
    print(f"wrote {OUT.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
