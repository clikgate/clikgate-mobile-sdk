# Clikgate in-app message module: consumer rules.
# The public API needs no keep rules (it is called directly by app code).

# A message's button opens app pages through the listener the app gave Clikgate.onDeepLink. The core SDK has no
# public call for that, so the module reaches the core's dispatcher by name.
-keepclassmembers class com.clikgate.Clikgate {
    *** dispatcher;
}
-keepclassmembers class com.clikgate.internal.Dispatcher {
    public void dispatch(java.lang.Object);
    # Whether the app gave Clikgate.onDeepLink a listener: without one a button's fallback opens instead
    *** listener;
}

# The Compose layer (com.clikgate.messages.compose) is compiled against Compose but never brings it: an app without
# Compose doesn't use it, and R8 removes it.
-dontwarn androidx.compose.**

# The log that explains why a message did or didn't show (ClikgateMessages.isDebugLogEnabled) is written in
# debuggable builds only. A build that R8 shrinks never writes it, so its lines aren't carried there.
-assumenosideeffects class com.clikgate.messages.internal.safety.MsgLog {
    void d(java.lang.String);
    void failure(java.lang.String, java.lang.String, java.lang.Throwable);
}
