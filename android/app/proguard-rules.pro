-keep class com.prismx.app.NativeBridge { *; }
-keep interface com.prismx.app.NativeEventCallback { *; }
-keepclassmembers class * implements com.prismx.app.NativeEventCallback {
    public void onTaskEvent(java.lang.String, java.lang.String, double, long, long, java.lang.String, java.lang.String, java.lang.String, java.lang.String, boolean);
}
-keepclassmembers class com.prismx.app.DownloadForegroundService {
    public void onTaskEvent(java.lang.String, java.lang.String, double, long, long, java.lang.String, java.lang.String, java.lang.String, java.lang.String, boolean);
}
-keep @androidx.annotation.Keep class * { *; }
-keepclassmembers class * {
    @androidx.annotation.Keep *;
}
