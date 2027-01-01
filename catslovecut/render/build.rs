//! Compiles the Mac's media code (src/os/mac.m): AVFoundation is Objective-C.
fn main() {
    println!("cargo:rerun-if-changed=src/os/mac.m");
    if std::env::var("CARGO_CFG_TARGET_VENDOR").as_deref() == Ok("apple") {
        cc::Build::new().file("src/os/mac.m").flag("-fobjc-arc").flag("-Wno-deprecated-declarations").compile("am_mac_media");
        for f in ["AVFoundation", "AudioToolbox", "CoreMedia", "CoreVideo", "Foundation"] {
            println!("cargo:rustc-link-lib=framework={f}");
        }
    }
}
