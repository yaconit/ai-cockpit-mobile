# mobile_scanner / CameraX：release R8 会裁掉 CameraX 反射调用的类导致 genericError
-keep class androidx.camera.** { *; }
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.vision.** { *; }
-keep class net.touchcapture.qr.flutterbscan.** { *; }
-keep class com.cockpit.cockpit_mobile.** { *; }
-dontwarn androidx.camera.**
