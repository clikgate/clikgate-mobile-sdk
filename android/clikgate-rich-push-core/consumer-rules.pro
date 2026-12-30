# Clikgate rich push: consumer rules.
# The public API needs no keep rules (it is called directly by app code). The screen and the receiver are named in
# the add-on's manifest, which keeps them.
# A tap that opens a page of the app hands the page to the app's Clikgate.onDeepLink listener, through the Clikgate
# SDK's dispatcher (as a Clikgate link would): kept by name.
-keepclassmembers class com.clikgate.Clikgate {
    *** dispatcher;
}
-keepclassmembers class com.clikgate.internal.Dispatcher {
    public void dispatch(java.lang.Object);
    *** listener;
}
