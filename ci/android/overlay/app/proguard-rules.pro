# WorkManager's Room database implementation is created reflectively during
# AndroidX Startup. Keep the runtime/generated classes and no-arg database
# constructor in the optimized release variant (otherwise R8 removes it).
-keep class androidx.room.** { *; }
-keep class androidx.work.** { *; }
-keep class com.gochi.kensaku.mob.IndexWorker { *; }

# Called from Rust by name (lib.rs).
-keepclassmembers class com.gochi.kensaku.MainActivity { native <methods>; }
