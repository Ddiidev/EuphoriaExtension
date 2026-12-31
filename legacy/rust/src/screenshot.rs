use crate::workspace::Workspace;
use serde_json::json;
use std::ffi::{OsStr, c_void};
use std::io;
use std::mem;
use std::os::windows::ffi::OsStrExt;
use std::path::Path;
use std::ptr::{null, null_mut};
use std::time::{Duration, Instant};
use url::Url;

type Handle = *mut c_void;
const WIDTH: i32 = 940;
const HEIGHT: i32 = 570;
const FRAMES: u32 = 120;
const FRAME_TIME: Duration = Duration::from_nanos(1_000_000_000 / 60);
const WINDOW_STYLE: u32 = 0x00c8_0000; // WS_CAPTION | WS_SYSMENU
const PREVIEW_STYLE: u32 = 0x0800_0080; // WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW

const INK: u32 = 0x182836;
const MUTED: u32 = 0x516574;
const ACCENT: u32 = 0x006d63;
const BORDER: u32 = 0xd8e1e5;
const PAPER: u32 = 0xffffff;

const SOURCE: &str = concat!(
    "namespace calculadora\n",
    "\n",
    "public function soma(integer a, integer b)\n",
    "    return a + b\n",
    "end function\n",
    "\n",
    "integer total = soma(8, 5)\n",
    "? total\n",
);

struct Preview {
    completion: String,
    definition: String,
    signature: String,
}

impl Preview {
    fn new() -> io::Result<Self> {
        let file = std::env::current_dir()?.join("calculadora.ex");
        let uri: String = Url::from_file_path(file)
            .map_err(|_| io::Error::other("Could not create the sample document URI"))?
            .into();
        let mut workspace = Workspace::default();
        workspace.notify(
            "textDocument/didOpen",
            &json!({"textDocument": {"uri": uri, "text": SOURCE, "version": 1}}),
        );
        let at = |character| json!({"textDocument": {"uri": uri}, "position": {"line": 6, "character": character}});
        let completion = workspace.query("textDocument/completion", &at(19));
        let definition = workspace.query("textDocument/definition", &at(18));
        let signature = workspace.query("textDocument/signatureHelp", &at(24));
        let label = completion["items"]
            .as_array()
            .and_then(|items| items.iter().find(|item| item["label"] == "soma"))
            .and_then(|item| item["label"].as_str());
        let line = definition[0]["range"]["start"]["line"].as_u64();
        let arguments = &signature["signatures"][0];
        let parameter = arguments["activeParameter"]
            .as_u64()
            .and_then(|index| arguments["parameters"][index as usize]["label"].as_str());
        match (label, line, parameter) {
            (Some(label), Some(line), Some(parameter)) => Ok(Self {
                completion: label.into(),
                definition: format!("calculadora.ex  ·  linha {}", line + 1),
                signature: format!("Argumento atual: {parameter}"),
            }),
            _ => Err(io::Error::other(
                "The preview's language queries did not return results",
            )),
        }
    }

    fn draw(&self, surface: &Surface) {
        surface.fill(0, 0, WIDTH, HEIGHT, 0xf4f7f8);
        surface.fill(0, 0, WIDTH, 4, 0x008176);
        surface.text(34, 23, "Euphoria LSP", 29, 700, INK, false);
        surface.text(
            35,
            63,
            "Prévia do servidor de linguagem",
            16,
            400,
            MUTED,
            false,
        );
        surface.fill(34, 100, 546, 394, BORDER);
        surface.fill(35, 101, 544, 392, PAPER);
        surface.fill(35, 101, 544, 43, 0xeaf0f2);
        surface.fill(35, 144, 47, 349, 0xf7f9fa);
        surface.text(51, 114, "calculadora.ex", 15, 600, INK, true);
        surface.fill(35, 354, 544, 36, 0xe7f4f1);
        for (index, line) in SOURCE.lines().enumerate() {
            let y = 158 + index as i32 * 34;
            let number = format!("{}", index + 1);
            let color = if matches!(index, 0 | 2 | 4) {
                ACCENT
            } else {
                INK
            };
            surface.text(54, y, &number, 15, 400, MUTED, true);
            surface.text(98, y, line, 17, 400, color, true);
        }
        surface.text(610, 104, "Respostas do servidor", 20, 700, INK, false);
        let rows = [
            ("Autocompletar", self.completion.as_str()),
            ("Ir à definição", self.definition.as_str()),
            ("Ajuda de assinatura", self.signature.as_str()),
        ];
        for (index, (title, answer)) in rows.into_iter().enumerate() {
            let y = 146 + index as i32 * 113;
            surface.fill(609, y, 297, 95, BORDER);
            surface.fill(610, y + 1, 295, 93, PAPER);
            surface.fill(610, y + 1, 3, 93, ACCENT);
            surface.text(627, y + 14, title, 16, 700, INK, false);
            surface.text(627, y + 47, answer, 15, 400, ACCENT, false);
        }
        surface.fill(34, 518, 872, 1, BORDER);
        surface.text(35, 534, "OpenEuphoria", 14, 600, MUTED, false);
        surface.text(789, 534, "LSP  ·  UTF-16", 14, 400, MUTED, false);
    }
}

pub fn capture(path: &Path) -> io::Result<()> {
    let preview = Preview::new()?;
    let window = Window::open()?;
    let surface = Surface::new()?;
    for frame in 0..FRAMES {
        let began = Instant::now();
        window.process_messages()?;
        preview.draw(&surface);
        window.present(&surface)?;
        if frame + 1 < FRAMES {
            std::thread::sleep(FRAME_TIME.saturating_sub(began.elapsed()));
        }
    }
    surface.save(path)
}

fn wide(value: impl AsRef<OsStr>) -> Vec<u16> {
    value.as_ref().encode_wide().chain([0]).collect()
}

fn color_ref(rgb: u32) -> u32 {
    ((rgb & 0xff0000) >> 16) | (rgb & 0x00ff00) | ((rgb & 0xff) << 16)
}

struct Window(Handle);

impl Window {
    fn open() -> io::Result<Self> {
        let mut area = Rect::new(0, 0, WIDTH, HEIGHT);
        let title = wide("Euphoria LSP — Prévia");
        let class = wide("STATIC");
        // The built-in class handles close and paint messages. The preview owns
        // the offscreen bitmap used for both presentation and PNG export.
        unsafe {
            SetProcessDPIAware();
            if AdjustWindowRectEx(&mut area, WINDOW_STYLE, 0, PREVIEW_STYLE) == 0 {
                return Err(io::Error::last_os_error());
            }
            let handle = CreateWindowExW(
                PREVIEW_STYLE,
                class.as_ptr(),
                title.as_ptr(),
                WINDOW_STYLE,
                i32::MIN,
                i32::MIN,
                area.right - area.left,
                area.bottom - area.top,
                null_mut(),
                null_mut(),
                null_mut(),
                null_mut(),
            );
            if handle.is_null() {
                return Err(io::Error::last_os_error());
            }
            let window = Self(handle);
            // HWND_BOTTOM and SWP_NOACTIVATE | SWP_SHOWWINDOW | SWP_NOMOVE | SWP_NOSIZE.
            if SetWindowPos(handle, 1_usize as Handle, 0, 0, 0, 0, 0x0053) == 0 {
                return Err(io::Error::last_os_error());
            }
            Ok(window)
        }
    }

    fn process_messages(&self) -> io::Result<()> {
        let mut message: Message = unsafe { mem::zeroed() };
        unsafe {
            while PeekMessageW(&mut message, null_mut(), 0, 0, 1) != 0 {
                if message.id == 0x0012 {
                    return Err(io::Error::other("The preview closed before capture"));
                }
                TranslateMessage(&message);
                DispatchMessageW(&message);
            }
        }
        Ok(())
    }

    fn present(&self, surface: &Surface) -> io::Result<()> {
        unsafe {
            let screen = GetDC(self.0);
            if screen.is_null() {
                return Err(io::Error::last_os_error());
            }
            // A covered client may have an empty clipping region. The bitmap
            // remains available in memory even when no pixels reach the screen.
            BitBlt(screen, 0, 0, WIDTH, HEIGHT, surface.dc, 0, 0, 0x00cc_0020);
            ReleaseDC(self.0, screen);
        }
        Ok(())
    }
}

impl Drop for Window {
    fn drop(&mut self) {
        unsafe { DestroyWindow(self.0) };
    }
}

struct Surface {
    dc: Handle,
    bitmap: Handle,
    previous: Handle,
    pixels: *mut u8,
}

impl Surface {
    fn new() -> io::Result<Self> {
        let info = BitmapHeader {
            size: mem::size_of::<BitmapHeader>() as u32,
            width: WIDTH,
            height: -HEIGHT,
            planes: 1,
            bits: 32,
            ..BitmapHeader::default()
        };
        unsafe {
            let dc = CreateCompatibleDC(null_mut());
            if dc.is_null() {
                return Err(io::Error::last_os_error());
            }
            let mut pixels = null_mut();
            let bitmap = CreateDIBSection(dc, &info, 0, &mut pixels, null_mut(), 0);
            if bitmap.is_null() {
                let error = io::Error::last_os_error();
                DeleteDC(dc);
                return Err(error);
            }
            let previous = SelectObject(dc, bitmap);
            SetBkMode(dc, 1); // TRANSPARENT
            Ok(Self {
                dc,
                bitmap,
                previous,
                pixels: pixels.cast(),
            })
        }
    }

    fn fill(&self, x: i32, y: i32, width: i32, height: i32, color: u32) {
        unsafe {
            let brush = CreateSolidBrush(color_ref(color));
            FillRect(self.dc, &Rect::new(x, y, x + width, y + height), brush);
            DeleteObject(brush);
        }
    }

    fn text(&self, x: i32, y: i32, label: &str, size: i32, weight: i32, color: u32, mono: bool) {
        let family = wide(if mono { "Consolas" } else { "Segoe UI" });
        let text = wide(label);
        unsafe {
            let font = CreateFontW(
                -size,
                0,
                0,
                0,
                weight,
                0,
                0,
                0,
                1,
                0,
                0,
                4,
                0,
                family.as_ptr(),
            );
            let previous = SelectObject(self.dc, font);
            SetTextColor(self.dc, color_ref(color));
            TextOutW(self.dc, x, y, text.as_ptr(), (text.len() - 1) as i32);
            SelectObject(self.dc, previous);
            DeleteObject(font);
        }
    }

    fn save(&self, path: &Path) -> io::Result<()> {
        if let Some(parent) = path
            .parent()
            .filter(|parent| !parent.as_os_str().is_empty())
        {
            std::fs::create_dir_all(parent)?;
        }
        let input = GdiPlusInput {
            version: 1,
            callback: null(),
            suppress_background_thread: 0,
            suppress_external_codecs: 1,
        };
        let mut token = 0;
        let mut image = null_mut();
        let path = wide(path);
        unsafe {
            GdiFlush();
            check_status(
                "initialize PNG encoder",
                GdiplusStartup(&mut token, &input, null_mut()),
            )?;
            // PixelFormat32bppRGB uses the DIB's BGR ordering without an alpha channel.
            let created = GdipCreateBitmapFromScan0(
                WIDTH,
                HEIGHT,
                WIDTH * 4,
                0x0002_2009,
                self.pixels,
                &mut image,
            );
            let result = check_status("prepare screenshot bitmap", created).and_then(|_| {
                check_status(
                    "save PNG",
                    GdipSaveImageToFile(image, path.as_ptr(), &PNG_ENCODER, null()),
                )
            });
            if !image.is_null() {
                GdipDisposeImage(image);
            }
            GdiplusShutdown(token);
            result
        }
    }
}

impl Drop for Surface {
    fn drop(&mut self) {
        unsafe {
            SelectObject(self.dc, self.previous);
            DeleteObject(self.bitmap);
            DeleteDC(self.dc);
        }
    }
}

fn check_status(operation: &str, status: i32) -> io::Result<()> {
    if status == 0 {
        Ok(())
    } else {
        Err(io::Error::other(format!(
            "Could not {operation} (GDI+ status {status})"
        )))
    }
}

#[repr(C)]
struct Rect {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,
}

impl Rect {
    fn new(left: i32, top: i32, right: i32, bottom: i32) -> Self {
        Self {
            left,
            top,
            right,
            bottom,
        }
    }
}

#[repr(C)]
struct Message {
    window: Handle,
    id: u32,
    wparam: usize,
    lparam: isize,
    time: u32,
    point: [i32; 2],
    private: u32,
}

#[repr(C)]
#[derive(Default)]
struct BitmapHeader {
    size: u32,
    width: i32,
    height: i32,
    planes: u16,
    bits: u16,
    compression: u32,
    image_size: u32,
    x_pixels_per_meter: i32,
    y_pixels_per_meter: i32,
    colors_used: u32,
    colors_important: u32,
}

#[repr(C)]
struct GdiPlusInput {
    version: u32,
    callback: *const c_void,
    suppress_background_thread: i32,
    suppress_external_codecs: i32,
}

#[repr(C)]
struct Guid {
    first: u32,
    second: u16,
    third: u16,
    rest: [u8; 8],
}

const PNG_ENCODER: Guid = Guid {
    first: 0x557cf406,
    second: 0x1a04,
    third: 0x11d3,
    rest: [0x9a, 0x73, 0, 0, 0xf8, 0x1e, 0xf3, 0x2e],
};

#[link(name = "user32")]
unsafe extern "system" {
    fn SetProcessDPIAware() -> i32;
    fn AdjustWindowRectEx(rect: *mut Rect, style: u32, menu: i32, ex_style: u32) -> i32;
    fn CreateWindowExW(
        ex_style: u32,
        class: *const u16,
        title: *const u16,
        style: u32,
        x: i32,
        y: i32,
        width: i32,
        height: i32,
        parent: Handle,
        menu: Handle,
        instance: Handle,
        parameter: Handle,
    ) -> Handle;
    fn SetWindowPos(
        window: Handle,
        after: Handle,
        x: i32,
        y: i32,
        width: i32,
        height: i32,
        flags: u32,
    ) -> i32;
    fn PeekMessageW(message: *mut Message, window: Handle, min: u32, max: u32, remove: u32) -> i32;
    fn TranslateMessage(message: *const Message) -> i32;
    fn DispatchMessageW(message: *const Message) -> isize;
    fn DestroyWindow(window: Handle) -> i32;
    fn GetDC(window: Handle) -> Handle;
    fn ReleaseDC(window: Handle, dc: Handle) -> i32;
    fn FillRect(dc: Handle, rect: *const Rect, brush: Handle) -> i32;
}

#[link(name = "gdi32")]
unsafe extern "system" {
    fn CreateCompatibleDC(dc: Handle) -> Handle;
    fn DeleteDC(dc: Handle) -> i32;
    fn CreateDIBSection(
        dc: Handle,
        info: *const BitmapHeader,
        usage: u32,
        pixels: *mut Handle,
        section: Handle,
        offset: u32,
    ) -> Handle;
    fn SelectObject(dc: Handle, item: Handle) -> Handle;
    fn DeleteObject(item: Handle) -> i32;
    fn GdiFlush() -> i32;
    fn BitBlt(
        dest: Handle,
        x: i32,
        y: i32,
        width: i32,
        height: i32,
        source: Handle,
        from_x: i32,
        from_y: i32,
        operation: u32,
    ) -> i32;
    fn SetBkMode(dc: Handle, mode: i32) -> i32;
    fn CreateSolidBrush(color: u32) -> Handle;
    fn CreateFontW(
        height: i32,
        width: i32,
        escapement: i32,
        orientation: i32,
        weight: i32,
        italic: u32,
        underline: u32,
        strike_out: u32,
        character_set: u32,
        out_precision: u32,
        clip_precision: u32,
        quality: u32,
        pitch: u32,
        family: *const u16,
    ) -> Handle;
    fn SetTextColor(dc: Handle, color: u32) -> u32;
    fn TextOutW(dc: Handle, x: i32, y: i32, text: *const u16, length: i32) -> i32;
}

#[link(name = "gdiplus")]
unsafe extern "system" {
    fn GdiplusStartup(token: *mut usize, input: *const GdiPlusInput, output: Handle) -> i32;
    fn GdiplusShutdown(token: usize);
    fn GdipCreateBitmapFromScan0(
        width: i32,
        height: i32,
        stride: i32,
        format: i32,
        pixels: *mut u8,
        image: *mut Handle,
    ) -> i32;
    fn GdipSaveImageToFile(
        image: Handle,
        path: *const u16,
        encoder: *const Guid,
        parameters: *const c_void,
    ) -> i32;
    fn GdipDisposeImage(image: Handle) -> i32;
}
