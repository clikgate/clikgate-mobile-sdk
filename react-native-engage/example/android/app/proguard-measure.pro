# Only for the size measure (-Pclikgate.measure=true, see build.gradle): the native Clikgate Engage
# add-on is held whole, so that it weighs the same with and without @clikgate/react-native-engage
# in the app and the difference between the two builds is that package's own code.
-keep class com.clikgate.messages.** { *; }
