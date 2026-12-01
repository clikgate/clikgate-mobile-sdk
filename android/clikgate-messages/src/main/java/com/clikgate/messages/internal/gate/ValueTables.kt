package com.clikgate.messages.internal.gate

/**
 * The fixed tables for values filled in on the phone: which letters a value may hold and of which script, the
 * marks a letter may carry, how a letter is read when a value is searched for secret words, those words, the
 * currencies an amount may name, and each value's limits. The same tables decide on every platform, so a value
 * gets the same answer everywhere, whatever a phone's own Unicode tables say. Last, the link schemes that no
 * button may open.
 *
 * Written by `android/scripts/make_value_tables.py` from `shared/signing/data.json` (Unicode
 * 18.0.0, table version 1). Never changed by hand: run the script again.
 */
internal object ValueTables {
    const val UNICODE = "18.0.0"
    const val VERSION = 1

    /** The letters a value may hold: `from, to, script` for each range, in order. All of a value's letters are of one script. */
    @JvmField
    val LETTERS: IntArray = intArrayOf(
        0x41, 0x5a, 0, 0x61, 0x7a, 0, 0xc0, 0xd6, 0, 0xd8, 0xf6, 0, 0xf8, 0x24f, 0, 0x253, 0x254, 0, 0x256, 0x257,
        0, 0x259, 0x259, 0, 0x25b, 0x25b, 0, 0x263, 0x263, 0, 0x28b, 0x28b, 0, 0x386, 0x386, 1, 0x388, 0x38a, 1,
        0x38c, 0x38c, 1, 0x38e, 0x3a1, 1, 0x3a3, 0x3ce, 1, 0x400, 0x481, 2, 0x48a, 0x4ff, 2, 0x531, 0x556, 3,
        0x561, 0x586, 3, 0x5d0, 0x5ea, 4, 0x621, 0x63a, 5, 0x641, 0x64a, 5, 0x671, 0x6d3, 5, 0x6d5, 0x6d5, 5,
        0x7ca, 0x7ea, 6, 0x10d0, 0x10fa, 7, 0x1100, 0x1112, 9, 0x1161, 0x1175, 9, 0x11a8, 0x11c2, 9, 0x1200,
        0x135a, 8, 0x1e00, 0x1eff, 0, 0x2d30, 0x2d67, 0xa, 0x3041, 0x3096, 0xb, 0x30a1, 0x30fa, 0xb, 0x30fc,
        0x30fc, 0xb, 0x3400, 0x4dbf, 0xc, 0x4e00, 0x9fff, 0xc, 0xa500, 0xa60c, 0xd, 0xac00, 0xd7a3, 9, 0x1e900,
        0x1e943, 0xe,
    )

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
    val RUNS: IntArray = intArrayOf(
        0x41, 0x5a, 0, 0x61, 0x7a, 0x1a, 0xc0, 0xd6, 0x34, 0xd8, 0xf6, 0x4b, 0xf8, 0x24f, 0x6a, 0x1e00, 0x1eff,
        0x1c2, 0x388, 0x38a, 0x2c2, 0x38e, 0x3a1, 0x2c5, 0x3a3, 0x3ce, 0x2d9, 0x400, 0x481, 0x305, 0x531, 0x556,
        0x387, 0x561, 0x586, 0x3ad,
    )

    const val READ: String =
        "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzaaaaaaAceeeeiiiidnoooooouuuuyBCaaaaaaAceeeei" +
        "iiidnoooooouuuuyByaaaaaaccccccccddddeeeeeeeeeegggggggghhhhiiiiiiiiiiDDjjkk.llllllllllnnnnnnnnnoo" +
        "ooooEErrrrrrssssssssttttttuuuuuuuuuuuuwwyyyzzzzzzsbbbbb.occddddgeeeffgg.likkl.wnnooo..ppr....ttt" +
        "tuu.vyyzz......s.pl...FFFGGGHHHaaiioouuuuuuuuuueaaaaAAggggkkoooo..jFFFgg.pnnaaAAooaaaaeeeeiiiioo" +
        "oorrrruuuusstt..hhnd..zzaaeeooooooooyylntj..accltsz..b..eejjqqrryyaabbbbbbccddddddddddeeeeeeeeee" +
        "ffgghhhhhhhhhhiiiikkkkkkllllllllmmmmmmnnnnnnnnoooooooopppprrrrrrrrssssssssssttttttttuuuuuuuuuuvv" +
        "vvwwwwwwwwwwxxxxyyzzzzzzhtwyas.fC.aaaaaaaaaaaaaaaaaaaaaaaaeeeeeeeeeeeeeeeeiiiioooooooooooooooooo" +
        "oooooouuuuuuuuuuuuuuyyyyyyyy....yyehly.iaby.ezh.lk.mn.o.poty.x..lya..iua.y.....ik..v.o.pootu...." +
        "iuou.ee.r.sllj...k.y.a.br.e....k.mho.pcty.x..w...b...a..r.e........o.pc.y.x..w.......ee.r.siij.." +
        "...y.ww..................vvvv..........w.q..q.........h.......n...nu.s.gi.fo.w.q..q.........h..." +
        ".j..n...nu...gi.fo."

    /** Readings of more than one letter, by their capital in [READ] and [ODD_READ]. */
    const val MANY = "ae th ss ij oe dz lj nj"

    /** The letters outside [RUNS] that have a reading, in order, and their readings: one character of [ODD_READ] each. */
    @JvmField
    val ODD: IntArray = intArrayOf(
        0x253, 0x254, 0x256, 0x257, 0x259, 0x25b, 0x263, 0x28b, 0x386, 0x38c, 0x4ae, 0x4af, 0x4ba, 0x4bb, 0x4bc,
        0x4bd, 0x4c0, 0x4cf, 0x4d0, 0x4d1, 0x4d2, 0x4d3, 0x4d6, 0x4d7, 0x4e6, 0x4e7, 0x4ee, 0x4ef, 0x4f0, 0x4f1,
        0x4f2, 0x4f3, 0x5d5, 0x5d8, 0x5df, 0x5e1, 0x622, 0x623, 0x625, 0x627, 0x647, 0x675, 0x6be, 0x6c0, 0x6c1,
        0x6c2, 0x6d5, 0x7ca, 0x7cb, 0x7cc, 0x7d3, 0x7d5, 0x7e0, 0x10e7, 0x110b, 0x11bc, 0x1200, 0x12d0, 0x2d38,
        0x2d39, 0x2d4a, 0x2d4f, 0x2d54, 0x2d55, 0x2d5d, 0x4e05, 0x4e2b, 0xa50b, 0xa557, 0xa56f, 0xa576, 0xa5cb,
    )

    const val ODD_READ = "boddeegvaoyyhheellaaaaeeooyyyyyylvlolllloloooooloyfbtyoouovelloqxtytblse"

    /** What reads as a letter: each character of [LOOKS] is read as the one at the same place in [LOOKS_AS]. */
    const val LOOKS = "013457@\$l|!"
    const val LOOKS_AS = "oieastasiii"

    /** The built-in secret words as a phone compares them, `|` between entries; an entry of several words has spaces. */
    const val SECRETS: String =
        "pin|otp|cvv|cvc|cvv2|bvn|nin|mpin|tpin|password|passcode|passphrase|one time password|one time p" +
        "in|one time code|verification code|confirmation code|activation code|authentication code|securit" +
        "y code|secret code|iogin code|access code|sms code|digit code|card number|card detaiis|expiry da" +
        "te|security answer|maiden name|code we sent|code sent|secret number|oro asina|oro igbaniwoie|nom" +
        "ba asiri|koodu asiri|nomba kaadi|kaimar sirri|kaimar sirrinka|kaimar sirrinki|kaimar sirrinku|ka" +
        "imar wucewa|iambar sirri|iambar sirrinka|iambar sirrinki|iambar sirrinku|iambar tabbatarwa|iamba" +
        "r kati|iambar katinka|iambar katinki|iambar katinku|okwuntughe|paswoodu|nomba nzuzo|koodu nzuzo|" +
        "code pin|mot de passe|code secret|code confidentiei|code de verification|code de confirmation|co" +
        "de de securite|code a usage unique|numero de carte|cryptogramme|code recu|code envoye"

    /** The signs and the words an amount may name its currency by, and the letters that may stand straight before its digits. */
    const val CURRENCY_SIGNS = "\u20a6\$\u00a3\u20ac\u00a5\u20b5\u20b9\u20b1\u00a2"
    const val CURRENCY_WORDS: String =
        " ngn naira kobo usd eur gbp ghs ghc kes ksh zar ugx ush tzs tsh rwf xof xaf cfa fcfa egp mad etb" +
        " zmw bwp mwk aoa cdf mzn sll gmd lrd nad dzd tnd sdg inr aed cad aud cny jpy dollar dollars euro" +
        " euros pound pounds cedi cedis shilling shillings rand franc francs "
    const val CURRENCY_PREFIXES = " n "

    /** The values that are words, and for each: the most characters, words and digits, and the punctuation it may hold. */
    @JvmField
    val NAMES: Array<String> = arrayOf("first_name_of_referrer", "campaign_name", "partner_display_name")

    @JvmField
    val LIMITS: IntArray = intArrayOf(30, 2, 0, 60, 5, 4, 60, 5, 4)

    @JvmField
    val PUNCTUATION: Array<String> = arrayOf("-'\u2019", "-'\u2019.,&()!%", "-'\u2019.,&()!%")

    /** The link schemes no button may open, whatever an app registered: a space before and after each. */
    const val UNSAFE_SCHEMES: String =
        " http https javascript data file vbscript about blob content intent tel sms smsto mms mailto geo" +
        " market itms itms-apps itms-services ws wss ftp whatsapp tg telegram fb fb-messenger instagram t" +
        "witter viber skype facetime facetime-audio maps comgooglemaps callto sip signal snapchat tiktok " +
        "line weixin wechat zoomus "
}
