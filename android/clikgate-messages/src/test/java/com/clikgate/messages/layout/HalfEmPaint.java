package com.clikgate.messages.layout;

import android.graphics.Paint;
import org.robolectric.annotation.Implementation;
import org.robolectric.annotation.Implements;
import org.robolectric.annotation.RealObject;
import org.robolectric.shadows.ShadowNativePaint;

/**
 * The font-free text measure of the shared layout conformance suite: every character is half an em wide, whatever
 * the font, the weight or the letters around it. Only {@code measureText(String)} is replaced (what the module's
 * text meter calls); everything else a paint does stays the platform's own.
 */
@Implements(value = Paint.class, isInAndroidSdk = false, callNativeMethodsByDefault = true, minSdk = 26)
public class HalfEmPaint extends ShadowNativePaint {
    @RealObject private Paint paint;

    @Implementation
    protected float measureText(String text) {
        return text.codePointCount(0, text.length()) * 0.5f * paint.getTextSize();
    }
}
