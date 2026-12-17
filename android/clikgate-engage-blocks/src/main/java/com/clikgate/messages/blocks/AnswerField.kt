package com.clikgate.messages.blocks

import android.content.Context
import android.graphics.Canvas
import android.graphics.Rect
import android.os.Build
import android.text.Editable
import android.text.InputFilter
import android.text.InputType
import android.text.TextWatcher
import android.text.method.ArrowKeyMovementMethod
import android.text.method.MovementMethod
import android.view.Gravity
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import android.view.inputmethod.EditorInfo
import com.clikgate.messages.internal.blocks.BlockView
import com.clikgate.messages.internal.blocks.Blocks
import com.clikgate.messages.internal.blocks.Fonts
import com.clikgate.messages.internal.layout.Align
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.view.MessageTextView

/**
 * L92, L98: the short answer's field. A plain text field at the planned box, three lines tall, that scrolls inside
 * itself: it says nothing about what is typed into it (no autofill, no kind of content), Enter does what Submit
 * does and never adds a line, and no more than the question's limit of code points gets in. It is the guarded text
 * view, made editable: what is typed stays in the field and in the message's answers until the final Submit, and is
 * never written anywhere else.
 */
internal class AnswerField(context: Context, placed: PlacedBlock, ctx: MountContext, private val stage: Stage, private val piece: Piece) : MessageTextView(context) {
    /** Draws the field's own box (its fill, corners and border) as any block's. */
    private val box = BlockView(context, placed, ctx)
    private val said: String

    override fun getDefaultEditable(): Boolean = true

    override fun getDefaultMovementMethod(): MovementMethod = ArrowKeyMovementMethod.getInstance()

    override fun getAccessibilityClassName(): CharSequence = "android.widget.EditText"

    init {
        session = ctx.session
        val ask = piece.ask!!
        val at = piece.at
        val s = placed.style
        val unit = ctx.frame.pxPerUnit
        val rtl = ctx.env.rtl
        val size = s.fontSize * ctx.env.textScale(ctx.frame.mode) * unit
        setTextSize(android.util.TypedValue.COMPLEX_UNIT_PX, size.toFloat())
        typeface = Fonts.face(Fonts.picked(s.fontWeight))
        val colour = if (s.color != 0) s.color else BlockView.INK
        setTextColor(colour)
        // L92: the placeholder in the text colour at 0.6
        setHintTextColor(colour and 0xFFFFFF or (((colour ushr 24) * 6 / 10) shl 24))
        includeFontPadding = false
        if (s.letterSpacing != 0.0 && s.fontSize > 0.0) letterSpacing = (s.letterSpacing / s.fontSize).toFloat()
        val metrics = paint.fontMetricsInt
        setLineSpacing((size * s.lineHeight).toFloat() - (metrics.descent - metrics.ascent), 1f)
        background = null
        layoutDirection = if (rtl) View.LAYOUT_DIRECTION_RTL else View.LAYOUT_DIRECTION_LTR
        setPaddingRelative(
            Math.round(s.padLeft * unit).toInt(), Math.round(s.padTop * unit).toInt(),
            Math.round(s.padRight * unit).toInt(), Math.round(s.padBottom * unit).toInt(),
        )
        gravity = Gravity.TOP or when (Blocks.textAlign(placed, false)) {
            Align.CENTER -> Gravity.CENTER_HORIZONTAL
            Align.END -> Gravity.END
            Align.START -> Gravity.START
        }
        // Sentences, with the keyboard's own spelling help; one paragraph that wraps, with a key that submits
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
        setHorizontallyScrolling(false)
        maxLines = Int.MAX_VALUE
        imeOptions = EditorInfo.IME_ACTION_DONE or EditorInfo.IME_FLAG_NO_EXTRACT_UI
        if (Build.VERSION.SDK_INT >= 26) importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
        isFocusableInTouchMode = true
        val hint = ctx.texts[ask.hintId]
        setHint(hint)
        // L99: named by the question, with the placeholder and the limit
        val words = context.getString(R.string.clikgate_blocks_words).split('|')
        said = listOfNotNull(ctx.texts[ask.textId], hint?.ifEmpty { null }, words.getOrNull(3)?.replace("#", ask.most.toString())).joinToString(", ")
        filters = arrayOf(
            InputFilter { source, start, end, dest, from, to ->
                Guard.main<CharSequence?>(GuardSite.VIEW_STATE, session, "") {
                    var text: CharSequence = source.subSequence(start, end)
                    var changed = false
                    // L98: a pasted line break becomes a space
                    if (text.indexOf('\n') >= 0 || text.indexOf('\r') >= 0) {
                        text = text.toString().replace('\n', ' ').replace('\r', ' ')
                        changed = true
                    }
                    // L95: at most the limit, in code points; more is cut at the limit
                    val room = maxOf(0, ask.most - Character.codePointCount(dest, 0, dest.length) + Character.codePointCount(dest, from, to))
                    if (Character.codePointCount(text, 0, text.length) > room) {
                        text = text.subSequence(0, Character.offsetByCodePoints(text, 0, room))
                        changed = true
                    }
                    if (changed) text else null
                }
            },
        )
        setText(stage.live.typed[at].orEmpty())
        addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(text: CharSequence?, start: Int, count: Int, after: Int) = Unit

            override fun onTextChanged(text: CharSequence?, start: Int, before: Int, count: Int) {
                Guard.mainDo(GuardSite.VIEW_STATE, session) {
                    stage.hold()
                    stage.live.typed[at] = text?.toString()
                    stage.refresh(false)
                }
            }

            override fun afterTextChanged(text: Editable?) = Unit
        })
        setOnEditorActionListener { _, _, _ ->
            Guard.mainDo(GuardSite.ACTION, session) { submit()?.let { if (it.isEnabled) it.performClick() } }
            true
        }
        setOnFocusChangeListener { _, focused ->
            Guard.mainDo(GuardSite.VIEW_STATE, session) {
                if (focused) {
                    stage.hold()
                    // L98: the field comes into view, with its Submit button when both fit
                    requestRectangleOnScreen(Rect(0, 0, width, maxOf(height, (submit()?.bottom ?: 0) - top)))
                }
            }
        }
    }

    private fun submit(): View? = stage.surface?.viewOf(piece.of!!.id + "\$submit")

    override fun draw(canvas: Canvas) {
        Guard.mainDo(GuardSite.VIEW_DRAW, session) {
            box.layout(0, 0, width, height)
            val count = canvas.save()
            canvas.translate(scrollX.toFloat(), scrollY.toFloat())
            box.draw(canvas)
            canvas.restoreToCount(count)
        }
        super.draw(canvas)
    }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        Guard.mainDo(GuardSite.VIEW_ACCESSIBILITY, session) {
            if (Build.VERSION.SDK_INT >= 26) info.hintText = said else if (text.isNullOrEmpty()) info.contentDescription = said
        }
    }
}
