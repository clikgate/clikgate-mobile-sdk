// Written by ios/scripts/make_value_tables.py from shared/signing/data.json (Unicode 18.0.0, table
// version 3). Never changed by hand: run the script again.

/// The fixed tables for values filled in on the phone: which letters a value may hold and of which script, the
/// marks a letter may carry, how a letter is read when a value is searched for secret words, those words, the
/// currencies an amount may name, and each value's limits. The same tables decide on every platform, so a value
/// gets the same answer everywhere, whatever a phone's own Unicode tables say. With them: the schemes no link of
/// a message is opened on.
enum MsgValueTables {
    static let unicode = "18.0.0"
    static let version = 3

    /// The letters a value may hold, in order. For each range: its first code point, then (from the lowest bit)
    /// how many more follow it in 15 bits, its script in 4, and where its letters' readings start in ``read`` in
    /// 11 (0x7FF: not there). All of a value's letters are of one script.
    static let letters: [UInt32] = [
        0x41, 0x19, 0x61, 0xD00019, 0xC0, 0x1A00016, 0xD8, 0x258001E, 0xF8, 0x3500157, 0x253, 0xE100001, 0x256,
        0xE200001, 0x259, 0xE300000, 0x25B, 0xE380000, 0x263, 0xE400000, 0x28B, 0xE480000, 0x386, 0xE508000, 0x388,
        0xE588002, 0x38C, 0xE708000, 0x38E, 0xE788013, 0x3A3, 0xF18802B, 0x400, 0x10790081, 0x48A, 0x14890075,
        0x531, 0x18398025, 0x561, 0x19698025, 0x5D0, 0x1A9A001A, 0x621, 0x1B728019, 0x641, 0x3FFA8009, 0x671,
        0x3FFA8062, 0x6D5, 0x1C428000, 0x7CA, 0x1C4B0020, 0x10D0, 0x3FFB802A, 0x1100, 0x3FFC8012, 0x1161,
        0x3FFC8014, 0x11A8, 0x3FFC801A, 0x1200, 0x3FFC015A, 0x1E00, 0x1D5000FF, 0x2D30, 0x25550037, 0x3041,
        0x3FFD8055, 0x30A1, 0x3FFD8059, 0x30FC, 0x3FFD8000, 0x3400, 0x3FFE19BF, 0x4E00, 0x3FFE51FF, 0xA500,
        0x3FFE810C, 0xAC00, 0x3FFCABA3, 0x1E900, 0x3FFF0043,
    ]

    /// The scripts, by their number in ``letters``.
    static let scripts = "latin greek cyrillic armenian hebrew arabic nko georgian ethiopic hangul tifinagh kana han vai adlam"

    /// The marks a letter may carry: first and last code point, then the script whose letters may carry them
    /// (0xFF: every script's).
    static let marks: [UInt32] = [0x300, 0x34E, 0xFF, 0x350, 0x36F, 0xFF, 0x653, 0x655, 0x5, 0x3099, 0x309A, 0xB]

    /// The most marks one letter may carry.
    static let maxMarks = 3

    /// How letters are read when a value is searched for secret words, for the letters of the ranges of
    /// ``letters`` that have their readings here, one after the other, written as runs: how many letters, then
    /// what each of them reads as. A small letter is the reading itself, a capital stands for one of ``many``
    /// (`A` the first), `.` is a letter with no Latin reading.
    static let read: [UInt8] = [
        1, 97, 1, 98, 1, 99, 1, 100, 1, 101, 1, 102, 1, 103, 1, 104, 1, 105, 1, 106, 1, 107, 1, 108, 1, 109, 1,
        110, 1, 111, 1, 112, 1, 113, 1, 114, 1, 115, 1, 116, 1, 117, 1, 118, 1, 119, 1, 120, 1, 121, 1, 122, 1, 97,
        1, 98, 1, 99, 1, 100, 1, 101, 1, 102, 1, 103, 1, 104, 1, 105, 1, 106, 1, 107, 1, 108, 1, 109, 1, 110, 1,
        111, 1, 112, 1, 113, 1, 114, 1, 115, 1, 116, 1, 117, 1, 118, 1, 119, 1, 120, 1, 121, 1, 122, 6, 97, 1, 65,
        1, 99, 4, 101, 4, 105, 1, 100, 1, 110, 6, 111, 4, 117, 1, 121, 1, 112, 1, 66, 6, 97, 1, 65, 1, 99, 4, 101,
        4, 105, 1, 100, 1, 110, 6, 111, 4, 117, 1, 121, 1, 112, 1, 121, 6, 97, 8, 99, 4, 100, 10, 101, 8, 103, 4,
        104, 10, 105, 2, 67, 2, 106, 2, 107, 1, 46, 10, 108, 9, 110, 6, 111, 2, 68, 6, 114, 8, 115, 6, 116, 12,
        117, 2, 119, 3, 121, 6, 122, 1, 115, 5, 98, 1, 46, 1, 111, 2, 99, 4, 100, 1, 103, 3, 101, 2, 102, 2, 103,
        1, 46, 1, 108, 1, 105, 2, 107, 1, 108, 1, 46, 1, 119, 2, 110, 3, 111, 2, 46, 2, 112, 1, 114, 4, 46, 4, 116,
        2, 117, 1, 46, 1, 118, 2, 121, 2, 122, 6, 46, 1, 115, 1, 46, 1, 112, 1, 108, 3, 46, 3, 69, 3, 70, 3, 71, 2,
        97, 2, 105, 2, 111, 10, 117, 1, 101, 4, 97, 2, 65, 4, 103, 2, 107, 4, 111, 2, 46, 1, 106, 3, 69, 2, 103, 1,
        46, 1, 112, 2, 110, 2, 97, 2, 65, 2, 111, 4, 97, 4, 101, 4, 105, 4, 111, 4, 114, 4, 117, 2, 115, 2, 116, 2,
        46, 2, 104, 1, 110, 1, 100, 2, 46, 2, 122, 2, 97, 2, 101, 8, 111, 2, 121, 1, 108, 1, 110, 1, 116, 1, 106,
        2, 46, 1, 97, 2, 99, 1, 108, 1, 116, 1, 115, 1, 122, 2, 46, 1, 98, 2, 46, 2, 101, 2, 106, 2, 113, 2, 114,
        2, 121, 1, 98, 1, 111, 2, 100, 2, 101, 1, 103, 1, 118, 1, 97, 1, 101, 1, 104, 1, 108, 1, 111, 1, 121, 1,
        46, 1, 105, 1, 97, 1, 98, 1, 121, 1, 46, 1, 101, 1, 122, 1, 104, 1, 111, 1, 108, 1, 107, 1, 46, 1, 109, 1,
        110, 1, 46, 1, 111, 1, 46, 1, 112, 1, 111, 1, 116, 1, 121, 1, 46, 1, 120, 2, 46, 1, 108, 1, 121, 1, 97, 2,
        46, 1, 105, 1, 117, 1, 97, 1, 46, 1, 121, 4, 46, 1, 111, 1, 105, 1, 107, 2, 46, 1, 118, 1, 46, 1, 111, 1,
        46, 1, 112, 2, 111, 1, 116, 1, 117, 4, 46, 1, 105, 1, 117, 1, 111, 1, 117, 1, 46, 2, 101, 1, 46, 1, 114, 1,
        46, 1, 115, 2, 108, 1, 106, 3, 46, 1, 107, 1, 110, 1, 121, 1, 46, 1, 97, 1, 46, 1, 98, 1, 114, 1, 46, 1,
        101, 2, 46, 2, 110, 1, 107, 1, 46, 1, 109, 1, 104, 1, 111, 1, 46, 1, 112, 1, 99, 1, 116, 1, 121, 1, 46, 1,
        120, 2, 46, 1, 119, 3, 46, 1, 98, 2, 46, 1, 114, 1, 97, 2, 46, 1, 114, 1, 46, 1, 101, 2, 46, 2, 110, 4, 46,
        1, 111, 1, 46, 1, 112, 1, 99, 1, 46, 1, 121, 1, 46, 1, 120, 2, 46, 1, 119, 6, 46, 1, 114, 2, 101, 1, 46, 1,
        114, 1, 46, 1, 115, 2, 105, 1, 106, 4, 46, 1, 110, 1, 121, 1, 46, 2, 119, 16, 46, 2, 111, 4, 118, 46, 46,
        2, 121, 10, 46, 2, 104, 2, 101, 2, 46, 1, 108, 14, 46, 1, 108, 4, 97, 2, 46, 2, 101, 10, 46, 4, 110, 6,
        111, 2, 46, 6, 121, 12, 46, 1, 119, 1, 46, 1, 113, 2, 46, 1, 113, 9, 46, 1, 104, 7, 46, 1, 110, 3, 46, 1,
        110, 1, 117, 1, 46, 1, 115, 1, 46, 1, 103, 1, 105, 1, 46, 1, 102, 1, 111, 1, 46, 1, 119, 1, 46, 1, 113, 2,
        46, 1, 113, 9, 46, 1, 104, 4, 46, 1, 106, 2, 46, 1, 110, 3, 46, 1, 110, 1, 117, 3, 46, 1, 103, 1, 105, 1,
        46, 1, 102, 1, 111, 6, 46, 1, 108, 2, 46, 1, 118, 6, 46, 1, 108, 1, 46, 1, 111, 10, 46, 2, 108, 1, 46, 1,
        108, 1, 46, 1, 108, 19, 46, 1, 111, 1, 108, 1, 111, 1, 121, 6, 46, 1, 102, 1, 46, 1, 98, 10, 46, 1, 116,
        10, 46, 2, 97, 6, 98, 2, 99, 10, 100, 10, 101, 2, 102, 2, 103, 10, 104, 4, 105, 6, 107, 8, 108, 6, 109, 8,
        110, 8, 111, 4, 112, 8, 114, 10, 115, 8, 116, 10, 117, 4, 118, 10, 119, 4, 120, 2, 121, 6, 122, 1, 104, 1,
        116, 1, 119, 1, 121, 1, 97, 1, 115, 1, 46, 1, 102, 1, 66, 1, 46, 24, 97, 16, 101, 4, 105, 24, 111, 14, 117,
        8, 121, 4, 46, 2, 121, 8, 46, 1, 118, 1, 101, 16, 46, 1, 108, 4, 46, 1, 108, 4, 46, 1, 111, 1, 113, 7, 46,
        1, 120, 10, 46,
    ]

    /// Readings of two letters, by their capital in ``read`` and ``odd``: the two letters of `A`, then of `B`…
    static let many: [UInt8] = [97, 101, 115, 115, 105, 106, 111, 101, 100, 122, 108, 106, 110, 106]

    /// The letters outside ``read`` that have a reading, in order: a code point, then its reading.
    static let odd: [UInt32] = [
        0x647, 0x6F, 0x675, 0x6C, 0x6BE, 0x6F, 0x6C0, 0x6F, 0x6C1, 0x6F, 0x6C2, 0x6F, 0x10E7, 0x79, 0x1200, 0x75,
        0x12D0, 0x6F, 0x4E05, 0x74, 0x4E2B, 0x79, 0xA50B, 0x74, 0xA557, 0x62, 0xA56F, 0x6C, 0xA576, 0x73, 0xA5CB,
        0x65,
    ]

    /// What reads as a letter or two: each look-alike, then the two letters it is read as (0 where there is none:
    /// `0` reads as `o`, `w` as `vv`, and a closing bracket as nothing).
    static let looks: [UInt8] = [48, 111, 0, 49, 105, 0, 51, 101, 0, 52, 97, 0, 53, 115, 0, 55, 116, 0, 56, 98, 0, 64, 97, 0, 36, 115, 0, 108, 105, 0, 124, 105, 0, 33, 105, 0, 40, 111, 0, 41, 0, 0, 119, 118, 118]

    /// The signs that are read as the letter they are drawn as when they stand between two letters or digits.
    static let inner: [UInt8] = [64, 36, 33, 124, 40, 41]

    /// The pattern that finds a built-in secret word among a value's words as they read, with `|` around each
    /// word: a secret of one word wherever it stands, a secret of several words only before the `#`. `~` stands
    /// where a word ends, for ``wordEnd``.
    static let secret =
        "\\|(?:pin|otp|cvv|cvc|cvv2|bvn|nin|mpin|tpin|passvvord|passcode|passphrase|okvvuntughe|pasvvoodu|cryptogramme)~|\\|(?:one~time~(?:passvvord|pin|code)|verification~code|confirmation~code|activation~code|authentication~code|security~(?:code|ansvver)|secret~(?:code|number)|iogin~code|access~code|sms~code|digit~code|card~(?:number|detaiis)|expiry~date|maiden~name|code~(?:vve~sent|sent|pin|secret|confidentiei|de~(?:verification|confirmation|securite)|a~usage~unique|recu|envoye)|token~(?:code|number|pin)|hard~token|hardvvare~token|soft~token|softvvare~token|oro~(?:asina|igbanivvoie)|nomba~(?:asiri|kaadi|nzuzo)|koodu~(?:asiri|nzuzo)|kaimar~(?:sirri|sirrinka|sirrinki|sirrinku|vvucevva)|iambar~(?:sirri|sirrinka|sirrinki|sirrinku|tabbatarvva|kati|katinka|katinki|katinku)|mot~de~passe|numero~de~carte)~(?=[^#]*#)"

    /// The pattern that finds a word a name of several words may not hold: one that asks the reader to do
    /// something, or one for a way to reach somebody. Read as ``secret`` is.
    static let phrase =
        "\\|(?:enter|share|send|type|confirm|give|provide|submit|teii|input|insert|forvvard|disciose|reveai|suppiy|verify|quote|drop|repiy|respond|requests|need|needs|require|requires|put|jeriisi|ranse|saka|rubuta|aika|aiko|bada|raba|fada|tinye|pia|zipu|ziga|zigara|kekorita|nye|nyefee|gvva|dee|entrez|entrer|saisissez|saisir|saisis|tapez|taper|tape|partagez|partager|envoyez|envoyer|envoie|confirmez|confirmer|confirme|donnez|donner|donne|communiquez|communiquer|communique|fournissez|fournir|indiquez|indiquer|indique|renseignez|renseigner|composez|composer|transmettez|transmettre|vaiidez|vaiider|verifiez|verifier|demandera|demanderont|demandons|demanderons|caii|diai|text|sms|emaii|maii|message|dm|inbox|chat|vvhatsapp|teiegram|instagram|facebook|messenger|tvvitter|tiktok|snapchat|signai|viber|imo|vvechat|skype|gmaii|yahoo|hotmaii|outiook|ussd)~"

    /// The short forms a full stop may end (`Ltd.`), a space around each.
    static let abbreviations = " st dr mr mrs ms inc ltd co no "

    /// How a word of ``secret`` or ``phrase`` ends: as it is written, or with `s` or `es` after it.
    static let wordEnd = "(?:s|es)?\\|"

    /// The pattern of an amount, with `~` in the two places a currency may stand, for ``money``.
    static let amount =
        "\\A(?=[0-9A-Za-z., \u{A0}\u{202F}\u{20A6}$\u{A3}\u{20AC}\u{A5}\u{20B5}\u{20B9}\u{20B1}\u{A2}]{1,24}\\z)(?!(?:[0-9]{7}|[0-9]{1,3}([. \u{A0}\u{202F}])[0-9]{3}\\1[0-9]{3})[0-9., \u{A0}\u{202F}]*\\z)(?i)(?:~[ \u{A0}\u{202F}]?|(?:n)(?=[0-9]))?(?:0|[1-9][0-9]{0,8}|[1-9][0-9]{0,2}([,. \u{A0}\u{202F}])[0-9]{3}(?:\\2[0-9]{3})?)(?:(?!\\2)[.,][0-9]{1,2})?(?:[ \u{A0}\u{202F}]?~)?\\z"

    /// A currency: one of the signs, or one of the words.
    static let money =
        "(?:[\u{20A6}$\u{A3}\u{20AC}\u{A5}\u{20B5}\u{20B9}\u{20B1}\u{A2}]|ngn|naira|kobo|usd|eur|gbp|ghs|ghc|kes|ksh|zar|ugx|ush|tzs|tsh|rwf|xof|xaf|cfa|fcfa|egp|mad|etb|zmw|bwp|mwk|aoa|cdf|mzn|sll|gmd|lrd|nad|dzd|tnd|sdg|inr|aed|cad|aud|cny|jpy|dollar|dollars|euro|euros|pound|pounds|cedi|cedis|shilling|shillings|rand|franc|francs)"

    /// The schemes no link of a message is opened on, whoever registered them: they lead out of an app (to a
    /// browser, a dialler, another app), a space between them.
    static let unsafeSchemes =
        "http https javascript data file vbscript about blob content intent tel sms smsto mms mailto geo market itms itms-apps itms-services ws wss ftp whatsapp tg telegram fb fb-messenger instagram twitter viber skype facetime facetime-audio maps comgooglemaps callto sip signal snapchat tiktok line weixin wechat zoomus"

    /// The values that are names, a space between them; for each, the most characters, words and digits it may
    /// have, whether it may hold one year instead of its digits, and whether it is long enough to say something
    /// (``phrase``); the first and the last year; and the punctuation a name may hold (the code points of each
    /// name's, a zero after them).
    static let names = "first_name_of_referrer campaign_name partner_display_name"
    static let limits: [UInt8] = [30, 2, 0, 0, 0, 60, 5, 2, 1, 1, 60, 5, 2, 1, 1]
    static let years = [1900, 2100]
    static let punctuation: [UInt32] = [0x2D, 0x27, 0x2019, 0, 0x2D, 0x27, 0x2019, 0x2E, 0x2C, 0x26, 0x28, 0x29, 0x21, 0x25, 0, 0x2D, 0x27, 0x2019, 0x2E, 0x2C, 0x26, 0x28, 0x29, 0x21, 0x25, 0]
}
