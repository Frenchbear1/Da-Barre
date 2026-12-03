fn main() {
    tauri_build::try_build(
        tauri_build::Attributes::new()
            .app_manifest(tauri_build::AppManifest::new().commands(&["nl", "nl_bin", "nl_write"])),
    )
    .expect("failed to run tauri-build");
}
