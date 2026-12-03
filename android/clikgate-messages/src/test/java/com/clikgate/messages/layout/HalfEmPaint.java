package com.clikgate.messages.layout;

import android.graphics.Paint;
import org.robolectric.annotation.Implementation;
import org.robolectric.annotation.Implements;
import org.robolectric.annotation.RealObject;
import org.robolectric.shadows.ShadowNativePaint;

/**
 * The font-free text measure of the shared layout conformance suite: every character but a direction mark is half
 * an em wide, whatever the font, the weight or the letters around it. Only {@code measureText(String)} is replaced
 * (what the module's text meter calls); everything else a paint does stays the platform's own.
 */
@Implements(value = Paint.class, isInAndroidSdk = false, callNativeMethodsByDefault = true, minSdk = 26)
public class HalfEmPaint extends ShadowNativePaint {
    @RealObject private Paint paint;

    @Implementation
    protected float measureText(String text) {
        // L50: the direction marks of L53 have no width
        int shown = 0;
        for (int i = 0; i < text.length(); ) {
            int cp = text.codePointAt(i);
            if (!(cp == 0x200E || cp == 0x200F || (cp >= 0x2066 && cp <= 0x2069))) shown++;
            i += Character.charCount(cp);
        }
        return shown * 0.5f * paint.getTextSize();
    }
}
