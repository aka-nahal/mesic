# Release builds don't write to logcat: R8 drops Android log calls from the app and plugins.
# (Dart-side logging is silenced in lib/main.dart.)
-assumenosideeffects class android.util.Log {
    public static int v(...);
    public static int d(...);
    public static int i(...);
    public static int w(...);
    public static int e(...);
    public static int wtf(...);
    public static boolean isLoggable(java.lang.String, int);
}
