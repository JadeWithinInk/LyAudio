use std::path::Path;

fn main() {
    let source = Path::new("vendor/speexdsp-1.2.1");
    println!("cargo:rerun-if-changed={}", source.display());
    let src = source.join("libspeexdsp");
    let mut build = cc::Build::new();
    build
        .include(source.join("include"))
        .define("EXPORT", "")
        .define("FLOATING_POINT", None)
        .define("USE_SMALLFT", None)
        .warnings(false)
        .file(src.join("mdf.c"))
        .file(src.join("fftwrap.c"))
        .file(src.join("smallft.c"));
    if matches!(
        std::env::var("CARGO_CFG_TARGET_ARCH").as_deref(),
        Ok("x86" | "x86_64")
    ) {
        build.define("USE_SSE", None).define("USE_SSE2", None);
    }
    build.compile("lyaudio_speexdsp");
}
