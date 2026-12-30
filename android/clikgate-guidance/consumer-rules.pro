# Clikgate Engage guidance: consumer rules.
# The public API needs no keep rules (it is called directly by app code).
# The Compose anchor is compiled against Compose but never brings it: an app without Compose doesn't use it, and R8
# removes it.
-dontwarn androidx.compose.**
