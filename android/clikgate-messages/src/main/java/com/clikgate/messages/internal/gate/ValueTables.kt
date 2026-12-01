package com.clikgate.messages.internal.gate

/**
 * The fixed tables for values filled in on the phone: which letters a value may hold and of which script, the
 * marks a letter may carry, how a letter is read when a value is searched for words it may not hold, those words,
 * the currencies an amount may name, and each value's limits. The same tables decide on every platform, so a
 * value gets the same answer everywhere, whatever a phone's own Unicode tables say. Last, the link schemes that
 * no button may open.
 *
 * Written by `android/scripts/make_value_tables.py` from `shared/signing/data.json` (Unicode
 * 18.0.0, table version 2). Never changed by hand: run the script again.
 */
internal object ValueTables {
    const val UNICODE = "18.0.0"
    const val VERSION = 2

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
        0x1c2, 0x388, 0x38a, 0x2c2, 0x38e, 0x3a1, 0x2c5, 0x3a3, 0x3ce, 0x2d9, 0x400, 0x481, 0x305, 0x48a, 0x4ff,
        0x387, 0x531, 0x556, 0x3fd, 0x561, 0x586, 0x423,
    )

    const val READ: String =
        "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzaaaaaaAceeeeiiiidnoooooouuuuypBaaaaaaAceeeei" +
        "iiidnoooooouuuuypyaaaaaaccccccccddddeeeeeeeeeegggggggghhhhiiiiiiiiiiCCjjkk.llllllllllnnnnnnnnnoo" +
        "ooooDDrrrrrrssssssssttttttuuuuuuuuuuuuwwyyyzzzzzzsbbbbb.occddddgeeeffgg.likkl.wnnooo..ppr....ttt" +
        "tuu.vyyzz......s.pl...EEEFFFGGGaaiioouuuuuuuuuueaaaaAAggggkkoooo..jEEEgg.pnnaaAAooaaaaeeeeiiiioo" +
        "oorrrruuuusstt..hhnd..zzaaeeooooooooyylntj..accltsz..b..eejjqqrryyaabbbbbbccddddddddddeeeeeeeeee" +
        "ffgghhhhhhhhhhiiiikkkkkkllllllllmmmmmmnnnnnnnnoooooooopppprrrrrrrrssssssssssttttttttuuuuuuuuuuvv" +
        "vvwwwwwwwwwwxxxxyyzzzzzzhtwyas.fB.aaaaaaaaaaaaaaaaaaaaaaaaeeeeeeeeeeeeeeeeiiiioooooooooooooooooo" +
        "oooooouuuuuuuuuuuuuuyyyyyyyy....yyehly.iaby.ezholk.mn.o.poty.x..lya..iua.y....oik..v.o.pootu...." +
        "iuou.ee.r.sllj...kny.a.br.e..nnk.mho.pcty.x..w...b..ra..r.e..nn....o.pc.y.x..w......ree.r.siij.." +
        "..ny.ww................oovvvv..............................................yy..........hhee..l.." +
        "............laaaa..ee..........nnnnoooooo..yyyyyy............w.q..q.........h.......n...nu.s.gi." +
        "fo.w.q..q.........h....j..n...nu...gi.fo."

    /** Readings of more than one letter, by their capital in [READ] and [ODD_READ]. */
    const val MANY = "ae ss ij oe dz lj nj"

    /** The letters outside [RUNS] that have a reading, in order, and their readings: one character of [ODD_READ] each. */
    @JvmField
    val ODD: IntArray = intArrayOf(
        0x253, 0x254, 0x256, 0x257, 0x259, 0x25b, 0x263, 0x28b, 0x386, 0x38c, 0x5d5, 0x5d8, 0x5df, 0x5e1, 0x622,
        0x623, 0x625, 0x627, 0x647, 0x675, 0x6be, 0x6c0, 0x6c1, 0x6c2, 0x6d5, 0x7ca, 0x7cb, 0x7cc, 0x7d3, 0x7d5,
        0x7e0, 0x10e7, 0x1200, 0x12d0, 0x2d38, 0x2d39, 0x2d4a, 0x2d4f, 0x2d54, 0x2d55, 0x2d5d, 0x4e05, 0x4e2b,
        0xa50b, 0xa557, 0xa56f, 0xa576, 0xa5cb,
    )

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

    /** The built-in secret words as a phone compares them, `|` between entries; an entry of several words has spaces. */
    const val SECRETS: String =
        "pin|otp|cvv|cvc|cvv2|bvn|nin|mpin|tpin|passvvord|passcode|passphrase|one time passvvord|one time" +
        " pin|one time code|verification code|confirmation code|activation code|authentication code|secur" +
        "ity code|secret code|iogin code|access code|sms code|digit code|card number|card detaiis|expiry " +
        "date|security ansvver|maiden name|code vve sent|code sent|token code|token number|token pin|hard" +
        " token|hardvvare token|soft token|softvvare token|secret number|oro asina|oro igbanivvoie|nomba " +
        "asiri|koodu asiri|nomba kaadi|kaimar sirri|kaimar sirrinka|kaimar sirrinki|kaimar sirrinku|kaima" +
        "r vvucevva|iambar sirri|iambar sirrinka|iambar sirrinki|iambar sirrinku|iambar tabbatarvva|iamba" +
        "r kati|iambar katinka|iambar katinki|iambar katinku|okvvuntughe|pasvvoodu|nomba nzuzo|koodu nzuz" +
        "o|code pin|mot de passe|code secret|code confidentiei|code de verification|code de confirmation|" +
        "code de securite|code a usage unique|numero de carte|cryptogramme|code recu|code envoye"

    /**
     * What a name of several words may not hold, as a phone compares them, `|` between entries: the words that ask
     * the reader to do something, then the words for reaching somebody.
     */
    const val PHRASE_WORDS: String =
        "enter|share|send|type|confirm|give|provide|submit|teii|input|insert|forvvard|disciose|reveai|sup" +
        "piy|verify|quote|drop|repiy|respond|requests|need|needs|require|requires|put|jeriisi|ranse|saka|" +
        "rubuta|aika|aiko|bada|raba|fada|tinye|pia|zipu|ziga|zigara|kekorita|nye|nyefee|gvva|dee|entrez|e" +
        "ntrer|saisissez|saisir|saisis|tapez|taper|tape|partagez|partager|envoyez|envoyer|envoie|confirme" +
        "z|confirmer|confirme|donnez|donner|donne|communiquez|communiquer|communique|fournissez|fournir|i" +
        "ndiquez|indiquer|indique|renseignez|renseigner|composez|composer|transmettez|transmettre|vaiidez" +
        "|vaiider|verifiez|verifier|demandera|demanderont|demandons|demanderons|caii|diai|text|sms|emaii|" +
        "maii|message|dm|inbox|chat|vvhatsapp|teiegram|instagram|facebook|messenger|tvvitter|tiktok|snapc" +
        "hat|signai|viber|imo|vvechat|skype|gmaii|yahoo|hotmaii|outiook|ussd"

    /** The signs and the words an amount may name its currency by, and the letters that may stand straight before its digits. */
    const val CURRENCY_SIGNS = "\u20a6\$\u00a3\u20ac\u00a5\u20b5\u20b9\u20b1\u00a2"
    const val CURRENCY_WORDS: String =
        " ngn naira kobo usd eur gbp ghs ghc kes ksh zar ugx ush tzs tsh rwf xof xaf cfa fcfa egp mad etb" +
        " zmw bwp mwk aoa cdf mzn sll gmd lrd nad dzd tnd sdg inr aed cad aud cny jpy dollar dollars euro" +
        " euros pound pounds cedi cedis shilling shillings rand franc francs "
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
