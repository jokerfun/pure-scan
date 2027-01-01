# Keep bundled Google ML Kit Chinese/Latin OCR classes under R8 shrinking
-dontwarn com.google.mlkit.**
-dontwarn com.google.android.gms.**
-keep class com.google.mlkit.vision.text.** { *; }
