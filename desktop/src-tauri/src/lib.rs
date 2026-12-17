//! Da Barre for Windows: a small Tauri shell around the web app.
//!
//! The window is frameless (`decorations: false`) with Windows' own shadow, so Windows 11 rounds it, and moving it
//! by the title bar (`start_dragging`) goes through Windows' own move loop: Snap, drag-to-maximize, Win+arrows and
//! resizing at the edges all behave like any Windows app.
//!
//! The web app was written against Neutralino's API (`window.Neutralino` + `NL_*` globals); `bridge.js` provides
//! the same API and every call lands in [`nl`] here. Music, covers and the app itself are served by a tiny local
//! HTTP server (with range requests, so seeking is instant) — the same URLs the app has always used.

use percent_encoding::percent_decode_str;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::fs;
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use tauri::menu::{CheckMenuItem, Menu, MenuItem, PredefinedMenuItem};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::{AppHandle, Emitter, EventTarget, Manager, WebviewUrl, WebviewWindow, WebviewWindowBuilder, WindowEvent};

static BUNDLED: include_dir::Dir<'_> = include_dir::include_dir!("$CARGO_MANIFEST_DIR/../bundled");
const BRIDGE_JS: &str = include_str!("../../bridge.js");
const BG: tauri::window::Color = tauri::window::Color(11, 11, 15, 255);

// ---------------------------------------------------------------------------------------------------------------
// shared state

struct Proc {
    child: Arc<Mutex<Child>>,
    stdin: Option<ChildStdin>,
    pid: u32,
}

#[derive(Default)]
struct State {
    port: AtomicU64,
    data_path: String,
    mounts: Arc<RwLock<Vec<(String, PathBuf)>>>,
    procs: Mutex<HashMap<u64, Proc>>,
    watchers: Mutex<HashMap<u64, notify::RecommendedWatcher>>,
    seq: AtomicU64,
    maxed: Mutex<HashMap<String, bool>>,
}

fn next_id(st: &State) -> u64 {
    st.seq.fetch_add(1, Ordering::SeqCst) + 1
}

/// Send an event to the window that asked for it ({ name, detail }); bridge.js passes it to the app's listeners.
fn send(app: &AppHandle, label: &str, name: &str, detail: Value) {
    let _ = app.emit_to(EventTarget::webview_window(label), "nl-event", json!({ "win": label, "name": name, "detail": detail }));
}

// ---------------------------------------------------------------------------------------------------------------
// data folder: keep using the one the earlier versions wrote, wherever it is

fn find_data_path() -> PathBuf {
    let roam = dirs::data_dir().unwrap_or_else(|| PathBuf::from("."));
    let local = dirs::data_local_dir().unwrap_or_else(|| roam.clone());
    let named = ["app.pulse.player", "Da Barre", "DaBarre", "Pulse", "Pulse-win_x64"];
    let mut cands: Vec<PathBuf> = vec![];
    for base in [&roam, &local] {
        for n in named {
            cands.push(base.join(n));
        }
        if let Ok(rd) = fs::read_dir(base) {
            for e in rd.flatten() {
                cands.push(e.path());
            }
        }
    }
    let mut best: Option<(PathBuf, std::time::SystemTime)> = None;
    for c in cands {
        if let Ok(m) = fs::metadata(c.join("PulseData").join("library.json")) {
            if let Ok(t) = m.modified() {
                if best.as_ref().map_or(true, |(_, bt)| t > *bt) {
                    best = Some((c, t));
                }
            }
        }
    }
    best.map(|b| b.0).unwrap_or_else(|| roam.join("app.pulse.player"))
}

fn slash(p: &Path) -> String {
    p.to_string_lossy().replace('\\', "/")
}

// ---------------------------------------------------------------------------------------------------------------
// local web server: the app (from the embedded assets), your music folders under /m_<id>, covers, video cache

fn mime(path: &str) -> &'static str {
    let ext = path.rsplit('.').next().unwrap_or("").to_ascii_lowercase();
    match ext.as_str() {
        "html" => "text/html; charset=utf-8",
        "js" | "mjs" => "text/javascript; charset=utf-8",
        "css" => "text/css; charset=utf-8",
        "json" => "application/json; charset=utf-8",
        "webmanifest" => "application/manifest+json",
        "svg" => "image/svg+xml",
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "bmp" => "image/bmp",
        "ico" => "image/x-icon",
        "mp3" => "audio/mpeg",
        "m4a" | "alac" | "m4b" => "audio/mp4",
        "aac" => "audio/aac",
        "flac" => "audio/flac",
        "wav" => "audio/wav",
        "ogg" | "oga" | "opus" => "audio/ogg",
        "weba" => "audio/webm",
        "wma" => "audio/x-ms-wma",
        "aif" | "aiff" => "audio/aiff",
        "mp4" | "m4v" => "video/mp4",
        "mov" | "qt" => "video/quicktime",
        "webm" => "video/webm",
        "mkv" => "video/x-matroska",
        "ogv" => "video/ogg",
        "vtt" => "text/vtt; charset=utf-8",
        "srt" | "lrc" | "txt" => "text/plain; charset=utf-8",
        "wasm" => "application/wasm",
        "woff2" => "font/woff2",
        "woff" => "font/woff",
        "ttf" => "font/ttf",
        _ => "application/octet-stream",
    }
}

fn header(k: &str, v: &str) -> tiny_http::Header {
    tiny_http::Header::from_bytes(k.as_bytes(), v.as_bytes()).unwrap()
}

fn serve(app: AppHandle, server: tiny_http::Server, mounts: Arc<RwLock<Vec<(String, PathBuf)>>>) {
    let server = Arc::new(server);
    // a few workers so a long video stream never holds up the rest
    for _ in 0..6 {
        let server = server.clone();
        let mounts = mounts.clone();
        let app = app.clone();
        std::thread::spawn(move || {
            for req in server.incoming_requests() {
                handle(&app, &mounts, req);
            }
        });
    }
}

fn handle(app: &AppHandle, mounts: &RwLock<Vec<(String, PathBuf)>>, req: tiny_http::Request) {
    let raw = req.url().split('?').next().unwrap_or("/").to_string();
    let path = percent_decode_str(&raw).decode_utf8_lossy().to_string();
    let head = req.method() == &tiny_http::Method::Head;
    let range = req.headers().iter().find(|h| h.field.equiv("Range")).map(|h| h.value.as_str().to_string());

    // mounted folder?
    let mut best: Option<(String, PathBuf)> = None;
    for (m, dir) in mounts.read().unwrap().iter() {
        if (path == *m || path.starts_with(&(m.clone() + "/"))) && best.as_ref().map_or(true, |b| m.len() > b.0.len()) {
            best = Some((m.clone(), dir.clone()));
        }
    }
    if let Some((m, dir)) = best {
        let rel = path[m.len()..].trim_start_matches('/');
        if rel.split('/').any(|seg| seg == "..") {
            let _ = req.respond(tiny_http::Response::empty(403));
            return;
        }
        let file = dir.join(rel);
        return serve_file(req, &file, range, head);
    }

    // the app itself
    let p = if path == "/" { "/index.html".to_string() } else { path.clone() };
    match app.asset_resolver().get(p.clone()) {
        Some(asset) => {
            let mut r = tiny_http::Response::from_data(asset.bytes().to_vec()).with_header(header("Content-Type", mime(&p)));
            r.add_header(header("Cache-Control", "no-cache"));
            let _ = req.respond(r);
        }
        None => {
            let _ = req.respond(tiny_http::Response::empty(404));
        }
    }
}

fn serve_file(req: tiny_http::Request, file: &Path, range: Option<String>, head: bool) {
    let meta = match fs::metadata(file) {
        Ok(m) if m.is_file() => m,
        _ => {
            let _ = req.respond(tiny_http::Response::empty(404));
            return;
        }
    };
    let size = meta.len();
    let ctype = mime(&file.to_string_lossy());
    let mut f = match fs::File::open(file) {
        Ok(f) => f,
        Err(_) => {
            let _ = req.respond(tiny_http::Response::empty(404));
            return;
        }
    };
    let base = |status: u16, len: u64, extra: Option<tiny_http::Header>, reader: Box<dyn Read + Send>| {
        let mut hs = vec![
            header("Content-Type", ctype),
            header("Accept-Ranges", "bytes"),
            header("Cache-Control", "no-cache"),
            header("Access-Control-Allow-Origin", "*"),
        ];
        if let Some(h) = extra {
            hs.push(h);
        }
        tiny_http::Response::new(tiny_http::StatusCode(status), hs, reader, Some(len as usize), None)
    };
    if let Some(r) = range.as_deref().and_then(|r| r.strip_prefix("bytes=")) {
        let (a, b) = r.split_once('-').unwrap_or((r, ""));
        let (start, end) = if a.is_empty() {
            let n: u64 = b.parse().unwrap_or(0);
            (size.saturating_sub(n), size.saturating_sub(1))
        } else {
            let s: u64 = a.parse().unwrap_or(0);
            let e: u64 = if b.is_empty() { size.saturating_sub(1) } else { b.parse().unwrap_or(size.saturating_sub(1)) };
            (s, e.min(size.saturating_sub(1)))
        };
        if start >= size || start > end {
            let _ = req.respond(tiny_http::Response::empty(416).with_header(header("Content-Range", &format!("bytes */{size}"))));
            return;
        }
        let len = end - start + 1;
        let _ = f.seek(SeekFrom::Start(start));
        let cr = header("Content-Range", &format!("bytes {start}-{end}/{size}"));
        let reader: Box<dyn Read + Send> = if head { Box::new(std::io::empty()) } else { Box::new(f.take(len)) };
        let _ = req.respond(base(206, len, Some(cr), reader));
        return;
    }
    let reader: Box<dyn Read + Send> = if head { Box::new(std::io::empty()) } else { Box::new(f) };
    let _ = req.respond(base(200, size, None, reader));
}

// ---------------------------------------------------------------------------------------------------------------
// windows

fn init_script(app: &AppHandle, label: &str) -> String {
    let st = app.state::<State>();
    let exe = std::env::current_exe().unwrap_or_default();
    let args: Vec<String> = std::env::args().collect();
    let mut nl_args = vec![slash(&exe)];
    nl_args.extend(args.into_iter().skip(1));
    let info = json!({
        "NL_OS": if cfg!(windows) { "Windows" } else { "Linux" },
        "NL_PID": std::process::id(),
        "NL_PATH": exe.parent().map(slash).unwrap_or_default(),
        "NL_DATAPATH": st.data_path,
        "NL_ARGS": nl_args,
        "NL_APPVERSION": app.package_info().version.to_string(),
        "NL_PORT": st.port.load(Ordering::SeqCst),
        "NL_TOKEN": "tauri",
        "NL_MAIN": label == "main",
        "NL_LABEL": label,
        "PULSE_TAURI": true
    });
    let mut js = format!("window.__NL_INFO = {info};\n{BRIDGE_JS}");
    // developer self-test: DABARRE_TEST=<file.js> runs that script in the main window after it loads
    if label == "main" {
        if let Ok(t) = std::env::var("DABARRE_TEST").and_then(|f| fs::read_to_string(f).map_err(|_| std::env::VarError::NotPresent)) {
            js.push_str(&format!("\naddEventListener('load', () => setTimeout(async () => {{ {t} }}, 4000));"));
        }
    }
    js
}

fn base_url(app: &AppHandle) -> String {
    format!("http://127.0.0.1:{}", app.state::<State>().port.load(Ordering::SeqCst))
}

fn create_main(app: &AppHandle) -> tauri::Result<WebviewWindow> {
    let url: tauri::Url = format!("{}/index.html", base_url(app)).parse().unwrap();
    let w = WebviewWindowBuilder::new(app, "main", WebviewUrl::External(url))
        .title("Da Barre")
        .inner_size(1280.0, 800.0)
        .min_inner_size(720.0, 480.0)
        .center()
        .decorations(false)
        .shadow(true)
        .resizable(true)
        .visible(false)
        .background_color(BG)
        .initialization_script(&init_script(app, "main"))
        .build()?;
    let _ = w.set_icon(tauri::image::Image::from_bytes(include_bytes!("../icons/icon.png"))?);
    // show once the page has painted (no white flash)
    let w2 = w.clone();
    std::thread::spawn(move || {
        std::thread::sleep(std::time::Duration::from_millis(1500));
        if !w2.is_visible().unwrap_or(true) {
            let _ = w2.show();
            let _ = w2.set_focus();
        }
    });
    Ok(w)
}

fn create_child(app: &AppHandle, url: &str, o: &Value) -> Result<(), String> {
    let n = next_id(&app.state::<State>());
    let label = format!("w{n}");
    let full: tauri::Url = format!("{}{}{}", base_url(app), if url.starts_with('/') { "" } else { "/" }, url).parse().map_err(|e| format!("{e}"))?;
    let f = |k: &str, d: f64| o.get(k).and_then(|v| v.as_f64()).unwrap_or(d);
    let b = |k: &str| o.get(k).and_then(|v| v.as_bool()).unwrap_or(false);
    let transparent = b("transparent");
    let mut wb = WebviewWindowBuilder::new(app, &label, WebviewUrl::External(full))
        .title(o.get("title").and_then(|v| v.as_str()).unwrap_or("Da Barre"))
        .inner_size(f("width", 400.0), f("height", 120.0))
        .decorations(false)
        .shadow(!transparent)
        .transparent(transparent)
        .always_on_top(b("alwaysOnTop"))
        .resizable(o.get("resizable").and_then(|v| v.as_bool()).unwrap_or(true))
        .skip_taskbar(b("skipTaskbar"))
        .initialization_script(&init_script(app, &label));
    if !transparent {
        wb = wb.background_color(BG);
    }
    if let (Some(x), Some(y)) = (o.get("x").and_then(|v| v.as_f64()), o.get("y").and_then(|v| v.as_f64())) {
        // the app keeps positions in physical pixels
        let scale = app.primary_monitor().ok().flatten().map(|m| m.scale_factor()).unwrap_or(1.0);
        wb = wb.position(x / scale, y / scale);
    } else {
        wb = wb.center();
    }
    wb.build().map_err(|e| format!("{e}"))?;
    Ok(())
}

// ---------------------------------------------------------------------------------------------------------------
// processes

#[cfg(windows)]
fn shell_cmd(cmd: &str) -> Command {
    use std::os::windows::process::CommandExt;
    let mut c = Command::new("cmd.exe");
    c.raw_arg(format!("/D /S /C \"{cmd}\""));
    c.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
    c
}
#[cfg(not(windows))]
fn shell_cmd(cmd: &str) -> Command {
    let mut c = Command::new("sh");
    c.arg("-c").arg(cmd);
    c
}

fn kill_tree(pid: u32) {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        let _ = Command::new("taskkill").args(["/PID", &pid.to_string(), "/T", "/F"]).creation_flags(0x0800_0000).status();
    }
    #[cfg(not(windows))]
    {
        let _ = Command::new("kill").arg(pid.to_string()).status();
    }
}

fn pipe_reader<R: Read + Send + 'static>(app: AppHandle, label: String, id: u64, pid: u32, mut r: R, action: &'static str) -> std::thread::JoinHandle<()> {
    std::thread::spawn(move || {
        let mut buf = [0u8; 8192];
        let mut pending: Vec<u8> = vec![];
        loop {
            match r.read(&mut buf) {
                Ok(0) | Err(_) => break,
                Ok(n) => {
                    pending.extend_from_slice(&buf[..n]);
                    // send whole UTF-8 characters only
                    let cut = match std::str::from_utf8(&pending) {
                        Ok(_) => pending.len(),
                        Err(e) => e.valid_up_to(),
                    };
                    if cut > 0 {
                        let s = String::from_utf8_lossy(&pending[..cut]).to_string();
                        pending.drain(..cut);
                        send(&app, &label, "spawnedProcess", json!({ "id": id, "pid": pid, "action": action, "data": s }));
                    }
                }
            }
        }
        if !pending.is_empty() {
            send(&app, &label, "spawnedProcess", json!({ "id": id, "pid": pid, "action": action, "data": String::from_utf8_lossy(&pending) }));
        }
    })
}

// ---------------------------------------------------------------------------------------------------------------
// the bridge

type R = Result<Value, Value>;

fn err<E: std::fmt::Display>(e: E) -> Value {
    let msg = e.to_string();
    let code = if msg.contains("os error 2") || msg.contains("os error 3") || msg.contains("No such file") || msg.contains("cannot find") {
        "NE_FS_NOPATHE"
    } else {
        "NE_RT_NATRTER"
    };
    json!({ "code": code, "message": msg })
}

fn s(a: &[Value], i: usize) -> String {
    a.get(i).and_then(|v| v.as_str()).unwrap_or("").to_string()
}
fn o(a: &[Value], i: usize) -> Value {
    a.get(i).cloned().unwrap_or(Value::Null)
}

fn read_part(p: &str, opt: &Value) -> std::io::Result<Vec<u8>> {
    let mut f = fs::File::open(p)?;
    let size = f.metadata()?.len();
    let pos = opt.get("pos").and_then(|v| v.as_u64()).unwrap_or(0).min(size);
    let len = opt.get("size").and_then(|v| v.as_u64()).unwrap_or(size - pos).min(size - pos);
    f.seek(SeekFrom::Start(pos))?;
    let mut b = vec![0u8; len as usize];
    f.read_exact(&mut b)?;
    Ok(b)
}

fn copy_rec(a: &Path, b: &Path, overwrite: bool) -> std::io::Result<()> {
    if a.is_dir() {
        fs::create_dir_all(b)?;
        for e in fs::read_dir(a)? {
            let e = e?;
            copy_rec(&e.path(), &b.join(e.file_name()), overwrite)?;
        }
        Ok(())
    } else {
        if !overwrite && b.exists() {
            return Ok(());
        }
        if let Some(p) = b.parent() {
            fs::create_dir_all(p)?;
        }
        fs::copy(a, b).map(|_| ())
    }
}

fn read_dir(p: &Path, recursive: bool, out: &mut Vec<Value>, top: bool) -> std::io::Result<()> {
    let rd = match fs::read_dir(p) {
        Ok(r) => r,
        Err(e) => return if top { Err(e) } else { Ok(()) },
    };
    for e in rd.flatten() {
        let path = e.path();
        let is_dir = e.file_type().map(|t| t.is_dir()).unwrap_or(false);
        out.push(json!({ "entry": e.file_name().to_string_lossy(), "path": slash(&path), "parentPath": slash(p), "type": if is_dir { "DIRECTORY" } else { "FILE" } }));
        if is_dir && recursive {
            read_dir(&path, true, out, false)?;
        }
    }
    Ok(())
}

fn known_path(name: &str) -> Option<PathBuf> {
    match name {
        "music" => dirs::audio_dir(),
        "downloads" => dirs::download_dir(),
        "documents" => dirs::document_dir(),
        "pictures" => dirs::picture_dir(),
        "video" | "videos" => dirs::video_dir(),
        "desktop" => dirs::desktop_dir(),
        "temp" | "cache" => Some(std::env::temp_dir()),
        "data" | "config" => dirs::data_dir(),
        "home" => dirs::home_dir(),
        _ => None,
    }
}

fn set_tray(app: &AppHandle, label: &str, opts: &Value) -> tauri::Result<()> {
    let menu = Menu::new(app)?;
    if let Some(items) = opts.get("menuItems").and_then(|v| v.as_array()) {
        for it in items {
            let text = it.get("text").and_then(|v| v.as_str()).unwrap_or("");
            let id = it.get("id").and_then(|v| v.as_str()).unwrap_or(text).to_string();
            if text == "-" {
                menu.append(&PredefinedMenuItem::separator(app)?)?;
                continue;
            }
            let enabled = !it.get("isDisabled").and_then(|v| v.as_bool()).unwrap_or(false);
            if let Some(c) = it.get("isChecked").and_then(|v| v.as_bool()) {
                menu.append(&CheckMenuItem::with_id(app, format!("tray:{id}"), text, enabled, c, None::<&str>)?)?;
            } else {
                menu.append(&MenuItem::with_id(app, format!("tray:{id}"), text, enabled, None::<&str>)?)?;
            }
        }
    }
    if let Some(t) = app.tray_by_id("main") {
        t.set_menu(Some(menu))?;
    } else {
        let lbl = label.to_string();
        TrayIconBuilder::with_id("main")
            .icon(tauri::image::Image::from_bytes(include_bytes!("../icons/tray.png"))?)
            .tooltip("Da Barre")
            .menu(&menu)
            .show_menu_on_left_click(false)
            .on_menu_event(move |app, ev| {
                if let Some(id) = ev.id().as_ref().strip_prefix("tray:") {
                    send(app, &lbl, "trayMenuItemClicked", json!({ "id": id }));
                }
            })
            .on_tray_icon_event(|tray, ev| {
                if let TrayIconEvent::Click { button: MouseButton::Left, button_state: MouseButtonState::Up, .. } = ev {
                    if let Some(w) = tray.app_handle().get_webview_window("main") {
                        let _ = w.unminimize();
                        webview_memory_low(&w, false);
                        let _ = w.show();
                        let _ = w.set_focus();
                    }
                }
            })
            .build(app)?;
    }
    Ok(())
}

#[tauri::command]
async fn nl(app: AppHandle, window: WebviewWindow, name: String, args: Vec<Value>) -> R {
    let st = app.state::<State>();
    let a = &args[..];
    let label = window.label().to_string();
    let ok = |v: Value| -> R { Ok(v) };
    match name.as_str() {
        // ---- app ----
        "app.exit" => {
            if label == "main" {
                for (_, p) in st.procs.lock().unwrap().drain() {
                    kill_tree(p.pid);
                }
                app.exit(0);
            } else {
                let _ = window.destroy();
            }
            ok(Value::Null)
        }
        "app.restartProcess" => app.restart(),

        // ---- window ----
        "window.minimize" => window.minimize().map(|_| Value::Null).map_err(err),
        "window.maximize" => window.maximize().map(|_| Value::Null).map_err(err),
        "window.unmaximize" => window.unmaximize().map(|_| Value::Null).map_err(err),
        "window.toggleMaximize" => {
            if window.is_maximized().unwrap_or(false) { window.unmaximize() } else { window.maximize() }.map(|_| Value::Null).map_err(err)
        }
        "window.isMaximized" => ok(json!(window.is_maximized().unwrap_or(false))),
        "window.show" => {
            let _ = window.unminimize();
            webview_memory_low(&window, false);
            let _ = window.show();
            ok(Value::Null)
        }
        "window.hide" => { webview_memory_low(&window, true); window.hide().map(|_| Value::Null).map_err(err) }
        "window.focus" => window.set_focus().map(|_| Value::Null).map_err(err),
        "window.setAlwaysOnTop" => window.set_always_on_top(a.first().and_then(|v| v.as_bool()).unwrap_or(false)).map(|_| Value::Null).map_err(err),
        "window.setBorderless" | "window.setDraggableRegion" | "window.unsetDraggableRegion" => ok(Value::Null),
        "window.startDragging" => window.start_dragging().map(|_| Value::Null).map_err(err),
        // positions in physical pixels (what the app was written for); sizes in CSS pixels
        "window.getPosition" => {
            let p = window.outer_position().map_err(err)?;
            ok(json!({ "x": p.x, "y": p.y }))
        }
        "window.move" => {
            let x = a.first().and_then(|v| v.as_f64()).unwrap_or(0.0) as i32;
            let y = a.get(1).and_then(|v| v.as_f64()).unwrap_or(0.0) as i32;
            window.set_position(tauri::PhysicalPosition::new(x, y)).map(|_| Value::Null).map_err(err)
        }
        "window.setSize" => {
            let v = o(a, 0);
            if window.is_maximized().unwrap_or(false) {
                return ok(Value::Null);
            }
            let g = |k: &str| v.get(k).and_then(|x| x.as_f64());
            if g("minWidth").is_some() || g("minHeight").is_some() {
                let _ = window.set_min_size(Some(tauri::LogicalSize::new(g("minWidth").unwrap_or(1.0).max(1.0), g("minHeight").unwrap_or(1.0).max(1.0))));
            }
            if let Some(r) = v.get("resizable").and_then(|x| x.as_bool()) {
                let _ = window.set_resizable(r);
            }
            if let (Some(w), Some(h)) = (g("width"), g("height")) {
                // inner size = the page; the frameless window has no border, so outer == inner
                window.set_size(tauri::LogicalSize::new(w, h)).map_err(err)?;
            }
            ok(Value::Null)
        }
        "window.getSize" => {
            let sf = window.scale_factor().unwrap_or(1.0);
            let s = window.inner_size().map_err(err)?.to_logical::<f64>(sf);
            ok(json!({ "width": s.width, "height": s.height }))
        }
        "window.create" => create_child(&app, &s(a, 0), &o(a, 1)).map(|_| Value::Null).map_err(err),

        // ---- filesystem ----
        "filesystem.createDirectory" => fs::create_dir_all(s(a, 0)).map(|_| Value::Null).map_err(err),
        "filesystem.writeFile" => fs::write(s(a, 0), s(a, 1)).map(|_| Value::Null).map_err(err),
        "filesystem.appendFile" => fs::OpenOptions::new().create(true).append(true).open(s(a, 0)).and_then(|mut f| f.write_all(s(a, 1).as_bytes())).map(|_| Value::Null).map_err(err),
        "filesystem.readFile" => {
            let opt = o(a, 1);
            if opt.get("pos").is_some() || opt.get("size").is_some() {
                read_part(&s(a, 0), &opt).map(|b| json!(String::from_utf8_lossy(&b))).map_err(err)
            } else {
                fs::read(s(a, 0)).map(|b| json!(String::from_utf8_lossy(&b))).map_err(err)
            }
        }
        "filesystem.getStats" => {
            let m = fs::metadata(s(a, 0)).map_err(err)?;
            let ms = |t: std::io::Result<std::time::SystemTime>| t.ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_millis() as u64).unwrap_or(0);
            ok(json!({ "size": m.len(), "isFile": m.is_file(), "isDirectory": m.is_dir(), "createdAt": ms(m.created()), "modifiedAt": ms(m.modified()) }))
        }
        "filesystem.remove" => {
            let p = PathBuf::from(s(a, 0));
            if p.is_dir() { fs::remove_dir_all(&p) } else { fs::remove_file(&p) }.map(|_| Value::Null).map_err(err)
        }
        "filesystem.move" => {
            let (x, y) = (PathBuf::from(s(a, 0)), PathBuf::from(s(a, 1)));
            match fs::rename(&x, &y) {
                Ok(_) => ok(Value::Null),
                Err(_) => {
                    copy_rec(&x, &y, true).map_err(err)?;
                    if x.is_dir() { fs::remove_dir_all(&x) } else { fs::remove_file(&x) }.map(|_| Value::Null).map_err(err)
                }
            }
        }
        "filesystem.copy" => {
            let ov = o(a, 2).get("overwrite").and_then(|v| v.as_bool()).unwrap_or(true);
            copy_rec(Path::new(&s(a, 0)), Path::new(&s(a, 1)), ov).map(|_| Value::Null).map_err(err)
        }
        "filesystem.readDirectory" => {
            let rec = o(a, 1).get("recursive").and_then(|v| v.as_bool()).unwrap_or(false);
            let mut out = vec![];
            read_dir(Path::new(&s(a, 0)), rec, &mut out, true).map_err(err)?;
            ok(Value::Array(out))
        }
        "filesystem.createWatcher" => {
            use notify::Watcher;
            let id = next_id(&st);
            let (app2, lbl) = (app.clone(), label.clone());
            let mut w = notify::recommended_watcher(move |res: notify::Result<notify::Event>| {
                if let Ok(ev) = res {
                    let file = ev.paths.first().map(|p| slash(p)).unwrap_or_default();
                    send(&app2, &lbl, "watchFile", json!({ "id": id, "action": format!("{:?}", ev.kind), "filename": file }));
                }
            })
            .map_err(err)?;
            w.watch(Path::new(&s(a, 0)), notify::RecursiveMode::Recursive).map_err(err)?;
            st.watchers.lock().unwrap().insert(id, w);
            ok(json!(id))
        }
        "filesystem.removeWatcher" => {
            let id = a.first().and_then(|v| v.as_u64()).unwrap_or(0);
            st.watchers.lock().unwrap().remove(&id);
            ok(json!(id))
        }

        // ---- os ----
        "os.execCommand" => {
            let cmd = s(a, 0);
            let opt = o(a, 1);
            let mut c = shell_cmd(&cmd);
            if let Some(cwd) = opt.get("cwd").and_then(|v| v.as_str()) {
                c.current_dir(cwd);
            }
            if opt.get("background").and_then(|v| v.as_bool()).unwrap_or(false) {
                let ch = c.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).spawn().map_err(err)?;
                return ok(json!({ "pid": ch.id(), "stdOut": "", "stdErr": "", "exitCode": 0 }));
            }
            let stdin = opt.get("stdIn").and_then(|v| v.as_str()).map(|x| x.to_string());
            let res = tauri::async_runtime::spawn_blocking(move || -> std::io::Result<(u32, std::process::Output)> {
                let mut ch = c.stdin(if stdin.is_some() { Stdio::piped() } else { Stdio::null() }).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn()?;
                let pid = ch.id();
                if let (Some(t), Some(mut si)) = (stdin, ch.stdin.take()) {
                    let _ = si.write_all(t.as_bytes());
                }
                Ok((pid, ch.wait_with_output()?))
            })
            .await
            .map_err(err)?
            .map_err(err)?;
            let (pid, out) = res;
            ok(json!({ "pid": pid, "stdOut": String::from_utf8_lossy(&out.stdout), "stdErr": String::from_utf8_lossy(&out.stderr), "exitCode": out.status.code().unwrap_or(1) }))
        }
        "os.spawnProcess" => {
            let mut c = shell_cmd(&s(a, 0));
            if let Some(cwd) = o(a, 1).get("cwd").and_then(|v| v.as_str()) {
                c.current_dir(cwd);
            }
            let mut ch = c.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn().map_err(err)?;
            let id = next_id(&st);
            let pid = ch.id();
            let out = ch.stdout.take().unwrap();
            let er = ch.stderr.take().unwrap();
            let stdin = ch.stdin.take();
            let child = Arc::new(Mutex::new(ch));
            st.procs.lock().unwrap().insert(id, Proc { child: child.clone(), stdin, pid });
            let t1 = pipe_reader(app.clone(), label.clone(), id, pid, out, "stdOut");
            let t2 = pipe_reader(app.clone(), label.clone(), id, pid, er, "stdErr");
            let (app2, lbl) = (app.clone(), label.clone());
            std::thread::spawn(move || {
                let _ = t1.join();
                let _ = t2.join();
                let code = loop {
                    if let Ok(Some(s)) = child.lock().unwrap().try_wait() {
                        break s.code().unwrap_or(0);
                    }
                    std::thread::sleep(std::time::Duration::from_millis(50));
                };
                app2.state::<State>().procs.lock().unwrap().remove(&id);
                send(&app2, &lbl, "spawnedProcess", json!({ "id": id, "pid": pid, "action": "exit", "data": code }));
            });
            ok(json!({ "id": id, "pid": pid }))
        }
        "os.updateSpawnedProcess" => {
            let id = a.first().and_then(|v| v.as_u64()).unwrap_or(0);
            let action = s(a, 1);
            let mut procs = st.procs.lock().unwrap();
            let p = procs.get_mut(&id).ok_or_else(|| err("NE_OS_UNLTOUP: no such process"))?;
            match action.as_str() {
                "stdIn" => {
                    if let Some(si) = p.stdin.as_mut() {
                        let d = match a.get(2) { Some(Value::String(x)) => x.clone(), Some(v) => v.to_string(), None => String::new() };
                        si.write_all(d.as_bytes()).map_err(err)?;
                        let _ = si.flush();
                    }
                }
                "stdInEnd" => {
                    p.stdin = None;
                }
                "exit" => {
                    kill_tree(p.pid);
                    let _ = p.child.lock().unwrap().kill();
                }
                _ => {}
            }
            ok(json!(true))
        }
        "os.open" => {
            let u = s(a, 0);
            let is_url = u.contains("://") || u.starts_with("mailto:") || (u.contains(':') && !u.chars().nth(1).map_or(false, |c| c == ':'));
            let target = if is_url { u } else { u.replace('/', std::path::MAIN_SEPARATOR_STR) };
            open::that_detached(target).map(|_| Value::Null).map_err(err)
        }
        "os.getPath" => known_path(&s(a, 0)).map(|p| json!(slash(&p))).ok_or_else(|| err("unknown path")),
        "os.getEnv" => ok(json!(std::env::var(s(a, 0)).unwrap_or_default())),
        "os.getEnvs" => ok(json!(std::env::vars().collect::<HashMap<_, _>>())),
        "os.showFolderDialog" | "os.showSaveDialog" | "os.showOpenDialog" => {
            use tauri_plugin_dialog::DialogExt;
            let title = s(a, 0);
            let opt = o(a, 1);
            let mut d = app.dialog().file().set_title(&title).set_parent(&window);
            if let Some(dp) = opt.get("defaultPath").and_then(|v| v.as_str()).filter(|x| !x.is_empty()) {
                let p = PathBuf::from(dp);
                if name == "os.showSaveDialog" && !p.is_dir() {
                    if let Some(parent) = p.parent().filter(|x| !x.as_os_str().is_empty()) {
                        d = d.set_directory(parent);
                    }
                    if let Some(f) = p.file_name() {
                        d = d.set_file_name(f.to_string_lossy());
                    }
                } else {
                    d = d.set_directory(p);
                }
            }
            if let Some(fl) = opt.get("filters").and_then(|v| v.as_array()) {
                for f in fl {
                    let n = f.get("name").and_then(|v| v.as_str()).unwrap_or("Files");
                    let exts: Vec<String> = f.get("extensions").and_then(|v| v.as_array()).map(|x| x.iter().filter_map(|e| e.as_str().map(|s| s.to_string())).collect()).unwrap_or_default();
                    let refs: Vec<&str> = exts.iter().map(|x| x.as_str()).collect();
                    d = d.add_filter(n, &refs);
                }
            }
            let which = name.clone();
            let r = tauri::async_runtime::spawn_blocking(move || match which.as_str() {
                "os.showFolderDialog" => json!(d.blocking_pick_folder().and_then(|p| p.into_path().ok()).map(|p| slash(&p)).unwrap_or_default()),
                "os.showSaveDialog" => json!(d.blocking_save_file().and_then(|p| p.into_path().ok()).map(|p| slash(&p)).unwrap_or_default()),
                _ => json!(d.blocking_pick_files().unwrap_or_default().into_iter().filter_map(|p| p.into_path().ok()).map(|p| slash(&p)).collect::<Vec<_>>()),
            })
            .await
            .map_err(err)?;
            ok(r)
        }
        "os.showMessageBox" => {
            use tauri_plugin_dialog::DialogExt;
            let (t, m) = (s(a, 0), s(a, 1));
            let d = app.dialog().message(m).title(t);
            tauri::async_runtime::spawn_blocking(move || d.blocking_show()).await.map_err(err)?;
            ok(json!("OK"))
        }
        "os.showNotification" => {
            use tauri_plugin_notification::NotificationExt;
            let _ = app.notification().builder().title(s(a, 0)).body(s(a, 1)).show();
            ok(Value::Null)
        }
        "os.trashItem" => trash::delete(s(a, 0).replace('/', std::path::MAIN_SEPARATOR_STR)).map(|_| Value::Null).map_err(err),
        "os.setTray" => set_tray(&app, "main", &o(a, 0)).map(|_| Value::Null).map_err(err),

        // ---- local server ----
        "server.mount" => {
            let m = s(a, 0).trim_end_matches('/').to_string();
            let mut ms = st.mounts.write().unwrap();
            ms.retain(|(k, _)| *k != m);
            ms.push((m, PathBuf::from(s(a, 1))));
            ok(Value::Null)
        }
        "server.unmount" => {
            let m = s(a, 0).trim_end_matches('/').to_string();
            st.mounts.write().unwrap().retain(|(k, _)| *k != m);
            ok(Value::Null)
        }
        "server.getMounts" => ok(json!(st.mounts.read().unwrap().iter().map(|(k, v)| (k.clone(), slash(v))).collect::<HashMap<_, _>>())),

        // ---- network (no browser CORS limits) ----
        "net.get" => {
            let url = s(a, 0);
            let opt = o(a, 1);
            let r = tauri::async_runtime::spawn_blocking(move || -> Result<Value, String> {
                let ms = opt.get("timeout").and_then(|v| v.as_u64()).unwrap_or(10000);
                let mut req = ureq::get(&url).timeout(std::time::Duration::from_millis(ms));
                if let Some(h) = opt.get("headers").and_then(|v| v.as_object()) {
                    for (k, v) in h {
                        if let Some(v) = v.as_str() {
                            req = req.set(k, v);
                        }
                    }
                }
                match req.call() {
                    Ok(res) => {
                        let status = res.status();
                        Ok(json!({ "status": status, "body": res.into_string().unwrap_or_default() }))
                    }
                    Err(ureq::Error::Status(code, res)) => Ok(json!({ "status": code, "body": res.into_string().unwrap_or_default() })),
                    Err(e) => Err(e.to_string()),
                }
            })
            .await
            .map_err(err)?;
            r.map_err(err)
        }

        // ---- clipboard ----
        "clipboard.writeText" => arboard::Clipboard::new().and_then(|mut c| c.set_text(s(a, 0))).map(|_| Value::Null).map_err(err),
        "clipboard.readText" => arboard::Clipboard::new().and_then(|mut c| c.get_text()).map(|t| json!(t)).map_err(err),

        // ---- files bundled into the app (the iPhone USB tools) ----
        "resources.getFiles" => {
            fn walk(d: &include_dir::Dir, out: &mut Vec<String>) {
                for f in d.files() {
                    out.push(format!("/resources/{}", f.path().to_string_lossy().replace('\\', "/")));
                }
                for sd in d.dirs() {
                    walk(sd, out);
                }
            }
            let mut out = vec![];
            walk(&BUNDLED, &mut out);
            ok(json!(out))
        }
        "resources.extractFile" => {
            let rel = s(a, 0).trim_start_matches('/').trim_start_matches("resources/").to_string();
            let f = BUNDLED.get_file(&rel).ok_or_else(|| err("not bundled"))?;
            fs::write(s(a, 1), f.contents()).map(|_| Value::Null).map_err(err)
        }
        "resources.extractDirectory" => {
            let rel = s(a, 0).trim_start_matches('/').trim_start_matches("resources/").trim_end_matches('/').to_string();
            let d = BUNDLED.get_dir(&rel).ok_or_else(|| err("not bundled"))?;
            let dest = PathBuf::from(s(a, 1));
            fn put(d: &include_dir::Dir, root: &Path, base: &Path) -> std::io::Result<()> {
                for f in d.files() {
                    let out = base.join(f.path().strip_prefix(root).unwrap_or(f.path()));
                    if let Some(p) = out.parent() {
                        fs::create_dir_all(p)?;
                    }
                    fs::write(out, f.contents())?;
                }
                for sd in d.dirs() {
                    put(sd, root, base)?;
                }
                Ok(())
            }
            put(d, d.path(), &dest).map(|_| Value::Null).map_err(err)
        }

        _ => Err(err(format!("Not available: {name}"))),
    }
}

/// readBinaryFile: raw bytes back to the page (no JSON).
#[tauri::command]
async fn nl_bin(path: String, pos: Option<u64>, size: Option<u64>) -> Result<tauri::ipc::Response, Value> {
    let b = if pos.is_some() || size.is_some() {
        read_part(&path, &json!({ "pos": pos, "size": size })).map_err(err)?
    } else {
        fs::read(&path).map_err(err)?
    };
    Ok(tauri::ipc::Response::new(b))
}

/// writeBinaryFile / appendBinaryFile: raw bytes from the page; the path is in a header.
#[tauri::command]
async fn nl_write(request: tauri::ipc::Request<'_>) -> Result<Value, Value> {
    let h = |k: &str| request.headers().get(k).and_then(|v| v.to_str().ok()).map(|v| percent_decode_str(v).decode_utf8_lossy().to_string());
    let path = h("x-path").ok_or_else(|| err("no path"))?;
    let append = h("x-append").as_deref() == Some("1");
    let data: &[u8] = match request.body() {
        tauri::ipc::InvokeBody::Raw(b) => b,
        _ => return Err(err("expected bytes")),
    };
    if append {
        fs::OpenOptions::new().create(true).append(true).open(&path).and_then(|mut f| f.write_all(data)).map_err(err)?;
    } else {
        fs::write(&path, data).map_err(err)?;
    }
    Ok(Value::Null)
}

/// While the window is minimized or hidden to the tray, tell WebView2 to keep its memory low
/// (it trims caches and hands memory back to Windows); back to normal when the window shows again.
#[cfg(windows)]
fn webview_memory_low(w: &WebviewWindow, low: bool) {
    let _ = w.with_webview(move |wv| unsafe {
        use webview2_com::Microsoft::Web::WebView2::Win32::*;
        use windows_core::Interface;
        if let Ok(core) = wv.controller().CoreWebView2() {
            if let Ok(c) = core.cast::<ICoreWebView2_19>() {
                let _ = c.SetMemoryUsageTargetLevel(if low { COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_LOW } else { COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_NORMAL });
            }
        }
    });
}
#[cfg(not(windows))]
fn webview_memory_low(_w: &WebviewWindow, _low: bool) {}

/// Mix analysis: decode a song here (not in the page) to mono f32 at `sr` Hz and hand back just that.
/// Decoding a whole song inside WebView2 built ~100 MB of temporary buffers per song that the page
/// kept long after, so a background pass over a big library pushed it past a gigabyte. Here the
/// buffers are freed the moment the song is done. Returns little-endian f32 samples.
#[tauri::command]
async fn mix_pcm(path: String, sr: u32) -> Result<tauri::ipc::Response, Value> {
    let out = tauri::async_runtime::spawn_blocking(move || decode_mono(&path, sr)).await.map_err(err)?.map_err(err)?;
    let mut bytes = Vec::with_capacity(out.len() * 4);
    for v in out { bytes.extend_from_slice(&v.to_le_bytes()); }
    Ok(tauri::ipc::Response::new(bytes))
}

fn decode_mono(path: &str, target: u32) -> Result<Vec<f32>, String> {
    use symphonia::core::{audio::SampleBuffer, codecs::DecoderOptions, errors::Error as SErr, formats::FormatOptions, io::MediaSourceStream, meta::MetadataOptions, probe::Hint};
    let file = fs::File::open(path).map_err(|e| e.to_string())?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());
    let mut hint = Hint::new();
    if let Some(ext) = Path::new(path).extension().and_then(|e| e.to_str()) { hint.with_extension(ext); }
    let probed = symphonia::default::get_probe()
        .format(&hint, mss, &FormatOptions::default(), &MetadataOptions::default())
        .map_err(|e| e.to_string())?;
    let mut format = probed.format;
    let track = format.default_track().ok_or("no audio track")?;
    let track_id = track.id;
    let src_rate = track.codec_params.sample_rate.unwrap_or(44100) as f64;
    let mut dec = symphonia::default::get_codecs().make(&track.codec_params, &DecoderOptions::default()).map_err(|e| e.to_string())?;
    // box-filter downsample: average every source sample that falls into each output sample
    let step = src_rate / target as f64;
    let mut out: Vec<f32> = Vec::new();
    let (mut acc, mut cnt, mut pos) = (0f64, 0u32, 0f64);
    let mut buf: Option<SampleBuffer<f32>> = None;
    loop {
        let pkt = match format.next_packet() {
            Ok(p) => p,
            Err(SErr::IoError(_)) | Err(SErr::ResetRequired) => break,
            Err(e) => return Err(e.to_string()),
        };
        if pkt.track_id() != track_id { continue; }
        let decoded = match dec.decode(&pkt) { Ok(d) => d, Err(SErr::DecodeError(_)) => continue, Err(e) => return Err(e.to_string()) };
        let spec = *decoded.spec();
        let ch = spec.channels.count().max(1);
        if buf.as_ref().map_or(true, |b| b.capacity() < decoded.capacity() * ch) { buf = Some(SampleBuffer::new(decoded.capacity() as u64, spec)); }
        let b = buf.as_mut().unwrap();
        b.copy_interleaved_ref(decoded);
        for frame in b.samples().chunks(ch) {
            let m: f32 = frame.iter().sum::<f32>() / ch as f32;
            acc += m as f64; cnt += 1; pos += 1.0;
            if pos >= step { out.push((acc / cnt as f64) as f32); acc = 0.0; cnt = 0; pos -= step; }
        }
    }
    if cnt > 0 { out.push((acc / cnt as f64) as f32); }
    if out.is_empty() { return Err("no audio".into()); }
    Ok(out)
}

// ---------------------------------------------------------------------------------------------------------------

pub fn run() {
    let data_path = find_data_path();
    tauri::Builder::default()
        // one copy at a time; a second launch (a shortcut with --play=...) goes to the running one
        .plugin(tauri_plugin_single_instance::init(|app, argv, _cwd| {
            let spec = argv.iter().find_map(|a| a.strip_prefix("--play=").map(|x| x.trim_matches('"').to_string()));
            let shuffle = argv.iter().any(|a| a == "--shuffle");
            let dir = PathBuf::from(&app.state::<State>().data_path).join("PulseData").join("ipc");
            let _ = fs::create_dir_all(&dir);
            let ms = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0);
            let _ = fs::write(dir.join("remote.json"), json!({ "at": ms, "spec": spec, "shuffle": shuffle }).to_string());
            if let Some(w) = app.get_webview_window("main") {
                let _ = w.unminimize();
                webview_memory_low(&w, false);
                        let _ = w.show();
                let _ = w.set_focus();
            }
        }))
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_notification::init())
        .manage(State { data_path: slash(&data_path), ..Default::default() })
        .invoke_handler(tauri::generate_handler![nl, nl_bin, nl_write, mix_pcm])
        .setup(|app| {
            let handle = app.handle().clone();
            let server = tiny_http::Server::http("127.0.0.1:41730").or_else(|_| tiny_http::Server::http("127.0.0.1:0")).map_err(|e| e.to_string())?;
            let port = server.server_addr().to_ip().map(|a| a.port()).unwrap_or(41730);
            let st = app.state::<State>();
            st.port.store(port as u64, Ordering::SeqCst);
            serve(handle.clone(), server, st.mounts.clone());
            create_main(&handle)?;
            Ok(())
        })
        .on_window_event(|w, ev| match ev {
            // the app decides: hide to the tray, or save and quit
            WindowEvent::CloseRequested { api, .. } => {
                api.prevent_close();
                send(w.app_handle(), w.label(), "windowClose", Value::Null);
            }
            WindowEvent::Resized(_) => {
                if let Some(wv) = w.app_handle().get_webview_window(w.label()) {
                    let min = w.is_minimized().unwrap_or(false);
                    let visible = w.is_visible().unwrap_or(true);
                    webview_memory_low(&wv, min || !visible);
                }
                let max = w.is_maximized().unwrap_or(false);
                let st = w.app_handle().state::<State>();
                let mut m = st.maxed.lock().unwrap();
                if m.get(w.label()).copied() != Some(max) {
                    m.insert(w.label().to_string(), max);
                    send(w.app_handle(), w.label(), if max { "windowMaximize" } else { "windowRestore" }, Value::Null);
                }
            }
            _ => {}
        })
        .build(tauri::generate_context!())
        .expect("error while building Da Barre")
        .run(|app, ev| {
            if let tauri::RunEvent::Exit = ev {
                for (_, p) in app.state::<State>().procs.lock().unwrap().drain() {
                    kill_tree(p.pid);
                }
            }
        });
}
