package com.clikgate.messages.internal.gate

/**
 * The fixed tables for values filled in on the phone: which letters a value may hold and of which script, the
 * marks a letter may carry, how a letter is read when a value is searched for words it may not hold, those words,
 * the currencies an amount may name, and each value's limits. The same tables decide on every platform, so a
 * value gets the same answer everywhere, whatever a phone's own Unicode tables say. Last, the link schemes that
 * no button may open.
 *
 * Written by `android/scripts/make_value_tables.py` from `shared/signing/data.json` (Unicode
 * 18.0.0, table version 3). Never changed by hand: run the script again.
 */
internal object ValueTables {
    const val UNICODE = "18.0.0"
    const val VERSION = 3

    /**
     * The numbers written in [packed] by the script: each as its difference from the number [step] places before
     * it (twice the difference, or twice its amount less one when it is negative), in digits of 63 with the first
     * digit first, every digit but a number's last with 63 added, a digit being the character one above it.
     */
    private fun numbers(packed: String, step: Int): IntArray {
        var count = 0
        for (c in packed) if (c.code <= 63) count++
        val out = IntArray(count)
        var at = 0
        var z = 0
        for (c in packed) {
            val digit = c.code - 1
            if (digit >= 63) {
                z = z * 63 + digit - 63
                continue
            }
            z = z * 63 + digit
            out[at] = (if (z and 1 == 0) z shr 1 else -(z shr 1) - 1) + (if (at >= step) out[at - step] else 0)
            at++
            z = 0
        }
        return out
    }

    /**
     * The text written in [packed] by the script: [bits] bits for each character (its place in [letters], counted
     * from 1), the bits cut into groups of 7, each group the character one above it.
     */
    private fun words(packed: String, letters: String, bits: Int): String {
        val out = StringBuilder(packed.length * 7 / bits)
        var acc = 0
        var held = 0
        for (c in packed) {
            acc = (acc shl 7) or (c.code - 1)
            held += 7
            while (held >= bits) {
                held -= bits
                val place = (acc shr held) and ((1 shl bits) - 1)
                if (place != 0) out.append(letters[place - 1])
            }
            acc = acc and ((1 shl held) - 1)
        }
        return out.toString()
    }

    /** The letters a value may hold: `from, to, script` for each range, in order. All of a value's letters are of one script. */
    @JvmField
    val LETTERS: IntArray = numbers("B\u0005B7\u0001A\u0002A\u0002\u0001C\u0002B;\u00011A\u0002\u0001A\u0002J=\u0001K\u0002\u000b\u0001\u0007\u0007\u0001\u0007\u0005\u0001\u0005\u0005\u0001\u0011\u0011\u0001A\u0012A\u0012\u0001G>G>\u0003\u0005\u0009\u0001\u0009\u0005\u0001\u0005+\u0001+A\u001c\u0001B=E,\u0003D\u0019D\u0001\u0001E\u0014B1\u0003A\"A\"\u0001C\"C\u000c\u0003B%B#\u0003A\u0002!\u0001A\"D\u0017\u0001C\u000c\u0005\u0001G2H3\u0003AJ\u0016AJ*\u0003A\"1\u0005C\u0006C\u000a\u0001B\u0011B\u001d\u0001B3L=\u0002Ab\"A_)\u0010A|\u001cAv\u0006\u0015X;Y8\u0003C\u0004C\u000c\u0001B9\u0005\u0001X!Cl0\u0003CV\u0014Jf\u001d\u0001KN\u0004q\u000c\u0003x9FY\u0002\u0008hx\u0011cR0\u000b", 3)

    /** The scripts, by their number in [LETTERS]. */
    const val SCRIPTS = "latin greek cyrillic armenian hebrew arabic nko georgian ethiopic hangul tifinagh kana han vai adlam"

    /** The combining marks any letter may carry: `from, to` for each range. */
    @JvmField
    val MARKS: IntArray = intArrayOf(0x300, 0x34e, 0x350, 0x36f)

    /** The marks one script's letters may carry besides: `from, to, script`. */
    @JvmField
    val SCRIPT_MARKS: IntArray = intArrayOf(0x653, 0x655, 5, 0x3099, 0x309a, 11)

    /** The most marks one letter may carry. */
    const val MAX_MARKS = 3

    /**
     * How letters are read when a value is searched for secret words. `from, to, offset`: the letters of a range,
     * one character of [READ] each from that offset on. A small letter is the reading itself, a capital stands for
     * one of [MANY] (`A` the first), `.` is a letter with no Latin reading.
     */
    @JvmField
    val RUNS: IntArray = numbers("B\u0005B7\u0001A\u0002A\u00025C\u0002B;51A\u0002/A\u0002J=?Cn<Cl\u000aJ;CZ\u0007Cb\u0009H\u0009\u000d/\u0007+A\u001c)B=E,A\u001aD\u0019D\u0001D\u0009E\u0014B1C0A\"A\"A\u000e", 3)

    @JvmField
    val READ: String = words("\u0013)ZD(\u0010!F\u00136\u000bW/bL'o\u001e=\u007f\u0005\u0019EK\u00171jdi\u0012%N#VLY3j\\H0 B\u0007\u0012\u0013%J\u0013%\u00124'N\u001bF\u000b\u0015'\u0017/^;vl^;vm\u0017\u0002J\u0013%J\u0013\"\u000c\u001b5jU)R#23vlX/^lX/b2\u0005J\u0013%J\u0013-Z3fL\u0017-bD\u0007\u000e\u001b5jT'N\u001b5zthP\u001f={\u0005\u0009\u0011#F\u000b\u0015)R#F\u0009B\u000a\u0013'M\u000bF\u000b\u0015)R#F\u000b\u0017-Z3fL\u0017-^;vlX\u000b\u0016T'N\u001b5n\\7n\\7ndH\u000f\u001d9vlX/^;vlX/`@\u0007\u000d\u0019R#F\u000b\u00143F\u000b\u0015)\u000bsfM\u00191bt'N\u001d9zq+\u0012'N!\u0018l\u0017/^9\u0011-\u00195\u0005\u0009\u0011/\u001d9rlQ0\"D\u000b\u0011\u0011!B\u0003\u0006Y\u0017\u000b\u0002\u0003\u00051bDH\u000f!B\u0003%R#^<X/^;vlX/N\u0013%J\u0011B\u0010\u001f={5lX/]\u0009\u0015D\u0007\u000d=y\u0017\u000c\u0017\u0013%\u0011&lJ\u0013%JT'N#F\u000b\u0016lX/jT'O^;v\\8\u000f\u0002\u0003B\u0003d\u0001BF\u0009J\u0014'X/^;vlXD\u0006#h\u000a\u0002\u0003%Z6\u000f\u001cE\u0005\u000a!!N\u001bJ\u0014\u0017.\u001bD\u0005J\u0013F\u000b\u0015)R3g\u000d\u00191bD\u0007\u000d\u00195jT'N\u001b5jTH\u0010\u001fB\u0003\u0005\u0009\u0011!B\u0003\u0005)R#N\u001b5jT)R#F\u000b\u0015)V+V+V-Z3fL\u0017-^;vlX/^D\u0007\u000d\u001b5jT'N\u001b7n\\7n\\7n\\H\u000f\u001d9rdH/^;vlX/^=zthp`?~|xp`B\u0003\u0005\u00091cF\u000b\u0015)I\u001d@\u0005L1(\u0004\u0003%J\u0013%J\u0013%J\u0013%J\u0013%J\u0013%J\u0013%J\u0014'N\u001b5jT'N\u001b5jT'R#F\u000bvlX/^;vlX/^;vlX/^;vl^;vlX/^;vlX/bD\u0007\u000d\u00191b\u0003\u0005\u0009\u00191N!S\u0009\u0015%KC\u0005m%\u000cU'\u0006+a,B1^e\u00111\u0002\u0003S\u000a\u0011!R;%\u000d\u0011!B\u0003^\u000b1!_\u0003]\u000c\u0006l];\u0005\u0009\u0011)^/u\u000aT![\u0003n#EAB\u0003N5\u0011%B\u0015i\u000aQ!W-M\u000bU\u000cB1.e\u00111\u0002\u0003}\u0009\u0011&\u0002\u0003iI\u0011.\u0002\u001b\u0005\u000bfAB\u0003\u00069\u0017\u0006BC\u0007\u0001\u00110B\u0003\u0005\u0009\u0011.\u000e\u001b\u0006Q\u0017iR%\u0005\u0009\u0011,\"\u0003~y\u0011!B\u0003\u0005\u0009\u0011!B\u0003\u0005\u0009\u0011,X=zta!B\u0003\u0005\u0009\u0011!B\u0003\u0005\u0009\u0011!B\u0003\u0005\u0009\u0011!B\u0003\u0005\u0009\u0011!B\u0003\u0005\u0009\u0011!B\u0003\u0005\u0009\u0011!B\u0004\u0007\u0009\u0011!B\u0003\u0005\u0009\u0011!Q!5i\u0011+\u0002\u0003\u0005\u0009\u0011!B\u0003\u0005\u0009\u0011!U\u0013%J\u0011!N\u001b\u0005\u0009\u0011!B\u0003\u0005\u0009\u0016L\u0017-^;vlX\u0003\u0007\u000d\u00191bC\u0005\u0009\u0011!B\u0003\u0005\u0009\u0011!`\u0003e\u0009\u0017!B\u0003\u0005\u0009\u0011!B!\u0005\u0009\u0011!B\u0003Y\u0009\u0011,\u001e\u0003m\u000au!O/\u0006y\u0017!B3\u0005\u0009\u0011!B\u0003\u0005\u000b\u0001!B\u0003I\u0009\u0016AB\u0003Zi\u0011!P#\u0005sq!", ".ABCDEFGabcdefghijklmnopqrstuvwxyz", 6)

    /** Readings of more than one letter, by their capital in [READ] and [ODD_READ]. */
    const val MANY = "ae ss ij oe dz lj nj"

    /** The letters outside [RUNS] that have a reading, in order, and their readings: one character of [ODD_READ] each. */
    @JvmField
    val ODD: IntArray = numbers("R9\u0003\u0005\u0003\u0005\u0005\u0011A\u0012G>\u000dR%\u0007\u000f\u0005B\u0005\u0003\u0005\u0005A\u0002A\u001eB\u0015\u0005\u0003\u0003'G2\u0003\u0003\u000f\u0005\u0017AJ\u0018H;F'CY'\u0003#\u000b\u000b\u0003\u0011DM\u001aA\u000eKM\u0003B\u001b1\u000fB-", 1)

    const val ODD_READ = "boddeegvaolvlolllloloooooloyfbtyuovelloqxtytblse"

    /**
     * What reads as a letter: each character of [LOOKS] is read as the letters at the same place in [LOOKS_AS]
     * (one, two, or none at all).
     */
    const val LOOKS = "0134578@\$l|!()w"

    @JvmField
    val LOOKS_AS: Array<String> = arrayOf("o", "i", "e", "a", "s", "t", "b", "a", "s", "i", "i", "i", "o", "", "vv")

    /** The signs that are read as the letter they are drawn as when they stand between two letters or digits. */
    const val INNER_SIGNS = "@\$!|()"

    /** The short forms a full stop may stand after: a space before and after each. */
    const val ABBREVIATIONS = " st dr mr mrs ms inc ltd co no "

    /** A name's one number may be a year from [YEAR_FROM] to [YEAR_TO], where its kind allows a year. */
    const val YEAR_FROM = 1900
    const val YEAR_TO = 2100

    /** The characters of the word lists, for [words]. */
    private const val WORD_LETTERS = " 2abcdefghijklmnopqrstuvwxyz|"

    /** The built-in secret words as a phone compares them, `|` between entries; an entry of several words has spaces. */
    @JvmField
    val SECRETS: String = words("J9<\u000eSu]2j9\u0018SrA^\u0014\u0009<\u0003qvz\u0018\u00087J9<\u0011vX\u000d\$\"^I;k-' Z\u0008.3+Bk@2Aqm\\h\u0007\"l/\u0019GD<\u000d\u0008\u0007f_93/\u000fd\u0002bZ8O\u000a2\u0019\u007fq>\u000c\"3H3rA\u0013c2~\u0017\u0019\u0011^\u0010\u000ffd\u0001&Ed{\u001a70\u0002m]1\u0005YM@\$_f\u0010\u0006L\u0015<\u0018\u000d\u0002\u0017\u0014\u0010n(\u0017{\u00187b\u0017\u0014\u0010n(\u0017Dm\u000a2\u0019\u007fX\u000b,A\u0013c2~\u000dSP.\"\u0017\u0014\u0010n0U\u0013c2~\u001a5X1&Ed{)u\u0019\u0019/z\u0008TSH\"B\u0019|\u0007[vu~%^\u001c\u0005bm@6\u001d\\i^\\\u00059,G\u0008TXGZHA\u0019\u0007z~\u0017\u0014\u000f\u000f\u0019\u001d\u001bP\u0006^\u0017\u0014\u000f\u000e(Con\u000c(A\u0013c2~[\u0017P\u00011^s\u0010(7FTa\u000dLDV\u0008\"B[\u0017P\u0008+\u000fD2Au\u001d\u001c#jqwYR17FTbn2#m1\u001e\u0008\u0007i[=\u001eUsi>BCxI>\u001eGIC\u001e,A?d%\".\u0013\u0008\u0003yc\u0016Pm\u0012=BC\u001e,R?\\\u000d']\u0012k^\u000cw\u0009_!b52M`.\u000e8H!6/K\u0018l\$.ri\u000e,SFai~56_\u001e\u0002V;)]\u000e0WG\\dQ\u001bX&\u000cB\\{il=;\u0004G\u0018\u0015}1 ,\u000es\u0008!6/K\u0018kd=Bi\u000e,SFai~-8I\u001e\u0002V;)]\u000e0VGz\u0004Q\u001bX&\u000cB\\{Yp\u0011;\u00041e\u0011<\u0008'\u0019\u0010VGz\u0004Q\u0017H3~-8I\u001e\u00025<\u0018\u0004\$v2_!u\u0006Rm]\u000e0VGz\u0004Q\u0017H3q7\u007fco\u0019_\u000c/KHw\"lG\u0012El|\u00050\u00111bf}HWd\u000aX\u0007\u000f0e>\u0017\u0014\u000f\u000dLDXd1'\u001d\u001a\u0008.(uYM96\u001d[\u00108&EdC-1\"4\u0010\u0006L\u001e?L\u000aH\u0005dDBu.\u0006K\u001eLG\u000fL\u000aH\u0005dC-1\";\u001f\u001eLG\u000fL\u000aH\u0005dD*f_Fm@&EdC\u00198U5O\u000eq/<Pm\u0018={#\u000aH\u0005Rj2~\u0017Nf5*Q8_@&EdD\"f`Sc2b\u001f\u000d\$Za", WORD_LETTERS, 5)

    /**
     * What a name of several words may not hold, as a phone compares them, `|` between entries: the words that ask
     * the reader to do something, then the words for reaching somebody.
     */
    @JvmField
    val PHRASE_WORDS: String = words("\u001f\u000c\u0010(6);\u0010n(Aon]HuYaCu@UXB~KIqZHw\\I{wwdW`,C,nkqU{.k\u0012T\u000d\u0008\"^\u001a;K]6 [\u0010Bd0[p\u0015Lp]\u0010#ipZp\u000eHuk\$\u00185\u001f&xn\u0008W)a85\u001f<P.Vw\u0004O81\u001dt,n\u0008Ovi@5\u001f<X\"vw,nl\u0008R6k`5\u000f\u000bPn\$5?j:\u0018Y?G\\\$u6\\\u0010%\u000db|!e\u0010U\u00071~Z97@3-?y]XxFS =.\u0012i .\u001eYi^Dw\u000ePm\u001c\u001e\u0004Pk9a?M:~\u001f\u000c)@\u001e\u001f\u000c)>\u001eU6k^6 Ok\u001bv/Ok\u001bv/_m\u001dHt\\\u0008\u0012uwbe@3\u000fL\u0007J}w\"j1j\u001fOP\u0007\u0012m\u007f;=\u0019H4jjqc\u0016Pj2B\u0006iz}uYaCu={;-1\";\u001f@'G\u0009\u0010h'G\u0009\u0010('G\u0009\u0010j2>|a]x OL\u000cp_\u0006h:uuY_~q/<Pk\u0012_I\u0018.(tU\$>\u0011/OX\u0002LOtzkq\u001a:o>\u001e/\u0004\u0018\u001ehwDb*l'\u0004zn\u0008CTWM\u0008TSc}RU\u007f;-0K\u001bP(7Q9+zwY\u007f<6\u0004CXP6U ]\u0007[g Oq\u001bl\u0019{<Bu.\u0006Ph9\u001fFQZuud_\u001d\u0007\u001fB{2p\u000f\u0004\u0010%1\\T\u000fyq\u001b\u0019,jH=9\u000d>\u0012C_K\u001blufG`7 ,<,vuxG[~=6XlhWRS@'@Va%;uV\u000889b\"n)sL\\\u000fZjQ8{]\u0016Y5i\u001c~!3O%28XP.(B\u0014jnYb<->\u001eZ7n\u000c>W\u0002e+D\\[WM\u00040]\u0017\"uv8do\u0019\u001dV\u0008868:\u0010k0\u000e6|YkG\u001fV\u000eP\u000e6|\u000ew/\u0019\\nvUa", WORD_LETTERS, 5)

    /** The signs and the words an amount may name its currency by, and the letters that may stand straight before its digits. */
    const val CURRENCY_SIGNS = "\u20a6\$\u00a3\u20ac\u00a5\u20b5\u20b9\u20b1\u00a2"
    @JvmField
    val CURRENCY_WORDS: String = words("\u0007\u0005a\u000d\u0004/BCm%E\u001ck1(_AS%B&+CKF\u0006Tk\u000c6)\u001f\u0008!8(!p+B\\KD6+\u0007MQ\u000fR!\u001e\u0007A&!1Q+\u0004\u0005ue\u000cd\u0019\u0014m!=@\u0011JMB@\u0017C\u001d\$\u0005T\u0011\u000c}A\u001b]q*=a^\"BA4\u00038\u0007\u0007i\u000d\u000e'%\u0016b!\$\u001daK\u001aB\u000ft\u0003-\u001c\u0006J7\u000aR:bi\u000aR:bj)(_IC>uGQf\u000eq\u0019\u001a\$=\u0007U\u0013O3b\u0015t\u0018)6*8\u001d]\u000a\u0007V\u0017tLB\u001bD!q\u0019\u0015)\u001d\u0006\u0006\u000b\u0008\u00026\u0005", WORD_LETTERS, 5)
    const val CURRENCY_PREFIXES = " n "

    /**
     * The values that are words, and for each, five numbers of [LIMITS]: the most characters, words and digits,
     * whether its one number may be a year instead (1 or 0) and whether it is a phrase, which may hold none of
     * [PHRASE_WORDS] (1 or 0). Then the punctuation it may hold.
     */
    @JvmField
    val NAMES: Array<String> = arrayOf("first_name_of_referrer", "campaign_name", "partner_display_name")

    /** How many numbers of [LIMITS] each value has. */
    const val LIMIT_STEP = 5

    @JvmField
    val LIMITS: IntArray = intArrayOf(30, 2, 0, 0, 0, 60, 5, 2, 1, 1, 60, 5, 2, 1, 1)

    @JvmField
    val PUNCTUATION: Array<String> = arrayOf("-'\u2019", "-'\u2019.,&()!%", "-'\u2019.,&()!%")

    /** The link schemes no button may open, whatever an app registered: a space before and after each. */
    const val UNSAFE_SCHEMES: String =
        " http https javascript data file vbscript about blob content intent tel sms smsto mms mailto geo" +
        " market itms itms-apps itms-services ws wss ftp whatsapp tg telegram fb fb-messenger instagram t" +
        "witter viber skype facetime facetime-audio maps comgooglemaps callto sip signal snapchat tiktok " +
        "line weixin wechat zoomus "
}
