# R8 rules applied to apps that depend on device_safety_info.

# Play Integrity is compileOnly: apps that don't add it must not fail minification because the
# plugin references it. The plugin checks for the class at runtime.
-dontwarn com.google.android.play.core.integrity.**
# The Play Integrity client also uses the Tasks API, which comes with the same dependency.
-dontwarn com.google.android.gms.tasks.**

# Pigeon-generated codec reads enum values reflectively by ordinal; keep them intact.
-keepclassmembers enum com.devamitkumartiwari.device_safety_info.generated.** { *; }
