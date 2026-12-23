import 'dart:ffi' show Abi;

/// Whether this copy of the app is running 64-bit ARM code on Android, so an
/// APK carrying only that code can replace it.
bool get isArm64Android => Abi.current() == Abi.androidArm64;
