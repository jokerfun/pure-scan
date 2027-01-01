# ==============================================================================
# Local Scan — Android R8 Full Mode Keep Rules (AGP 8+ / Gradle 9)
# ==============================================================================
# 1. CRITICAL COLD-START FIX:
#    firebase-components:16.1.0 ships legacy "-keep class * implements ComponentRegistrar"
#    without "{ <init>(); }". Under R8 Full Mode, R8 strips the no-arg constructors of
#    CommonComponentRegistrar and VisionCommonRegistrar, causing MlKitInitProvider.onCreate()
#    to crash on app launch with NoSuchMethodException.
-keep class * implements com.google.firebase.components.ComponentRegistrar {
    public <init>();
    public java.util.List getComponents();
}

# 2. Keep bundled ML Kit core, common, vision & Chinese/Latin offline OCR classes
#    and native JNI callbacks used by libmlkit_google_ocr_pipeline.so.
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.libraries.vision.visionkit.** { *; }

# 3. Keep local Dynamite descriptors & @DynamiteApi entry points (required for
#    offline bundled ML Kit models without Google Play Services).
-keep class com.google.android.gms.dynamite.descriptors.com.google.mlkit.** { *; }
-keep @com.google.android.gms.common.util.DynamiteApi public class * {
    public <init>();
    public <fields>;
    public <methods>;
}

# 4. Keep generated protobuf fields & @Keep / @UsedByNative classes with constructors.
-keepclassmembers class * extends com.google.android.gms.internal.mlkit_vision_text_bundled_common.zbuf {
    <fields>;
}
-keep @androidx.annotation.Keep class * { *; }
-keep @com.google.android.apps.common.proguard.UsedBy* class * { *; }

# 5. Suppress harmless optional/compile-only references in ML Kit / GMS transitive jars.
-dontwarn com.google.mlkit.**
-dontwarn com.google.android.gms.**
-dontwarn com.google.firebase.**
