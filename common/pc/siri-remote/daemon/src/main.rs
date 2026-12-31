//! Apple TV Siri Remote (3rd generation, A2854) as a keyboard.
//!
//! BlueZ pairs the remote and hands it to the kernel as an HID device, but
//! the descriptor the remote publishes hides its real reports, so nothing
//! reaches userspace. For every connection this daemon:
//!
//!   1. attaches an HID-BPF program that swaps in a descriptor declaring the
//!      real reports (bpf/rdesc.bpf.c),
//!   2. opens the hidraw node and writes the feature report that makes the
//!      remote start sending,
//!   3. turns button reports into key presses on a uinput keyboard, and
//!      touch reports into arrow keys, scrolling or pointer motion (touch.rs).
//!
//! The HID device goes away when the remote disconnects and comes back with a
//! new id, so all three steps repeat on every reconnect.

mod touch;

use std::collections::BTreeMap;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read};
use std::os::fd::AsRawFd;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::str::FromStr;
use std::thread::sleep;
use std::time::{Duration, Instant};

use evdev::uinput::VirtualDevice;
use evdev::{AttributeSet, EventType, InputEvent, KeyCode, RelativeAxisCode};
use touch::{Direction, Frame, Output, Touch, UNITS_PER_MM};
use libbpf_rs::{Link, MapCore, Object, ObjectBuilder};
use serde::Deserialize;

/// Bluetooth (0005), Apple (004C), Siri Remote 3rd generation (0315).
const HID_ID_PREFIX: &str = "0005:004C:0315.";
const HID_DEVICES: &str = "/sys/bus/hid/devices";

static RDESC_BPF: &[u8] = include_bytes!(env!("SIRI_REMOTE_BPF"));
/// Name of the struct_ops map in the BPF object.
const BPF_OPS: &str = "siri_remote";
/// Length of the descriptor the remote publishes itself.
const ORIGINAL_RDESC_LEN: usize = 38;

const REPORT_BUTTONS: u8 = 0xfb;
const REPORT_TOUCH: u8 = 0xfc;
/// Feature report 0xF0 with payload F0 00: the remote sends nothing until it
/// has been written, on every connection.
const ENABLE: [u8; 3] = [0xf0, 0xf0, 0x00];

/// Bits of the 16-bit little-endian button report, by config name.
const BUTTONS: [(&str, u16); 13] = [
    ("tv", 0x0001),
    ("volume_up", 0x0002),
    ("volume_down", 0x0004),
    ("select", 0x0008),
    ("power", 0x0010),
    ("siri", 0x0020),
    ("back", 0x0040),
    ("mute", 0x0080),
    ("play_pause", 0x0100),
    ("up", 0x0200),
    ("right", 0x0400),
    ("down", 0x0800),
    ("left", 0x1000),
];
/// A press that wakes the machine from sleep also reaches it as a press once
/// the remote has reconnected, where it would be acted on a second time (the
/// power button would send the machine straight back to sleep). Buttons found
/// down this soon after a connection that follows a resume are not acted on.
const WAKE_PRESS_WINDOW: Duration = Duration::from_secs(2);

/// The clickpad: pressing it moves the finger resting on it.
const CLICKPAD: u16 = 0x0008 | 0x0200 | 0x0400 | 0x0800 | 0x1000;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Config {
    /// Button name -> keys pressed together while the button is held.
    buttons: BTreeMap<String, Vec<String>>,
    /// Button name -> program and arguments run when the button is pressed.
    commands: BTreeMap<String, Vec<String>>,
    /// Program and arguments run when the remote first connects after the
    /// machine has slept.
    wake_command: Option<Vec<String>>,
    swipe: Option<SwipeConfig>,
    circular_scroll: Option<ScrollConfig>,
    pointer: Option<PointerConfig>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SwipeConfig {
    speed: f64,
    momentum: bool,
    up: Vec<String>,
    down: Vec<String>,
    left: Vec<String>,
    right: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ScrollConfig {
    speed: f64,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PointerConfig {
    /// The button that turns the touch surface into a pointer while held.
    button: String,
    speed: f64,
    momentum: bool,
}

type Chord = Vec<KeyCode>;

enum Action {
    Keys(Chord),
    Command(Vec<String>),
}

struct Swipe {
    up: Chord,
    down: Chord,
    left: Chord,
    right: Chord,
}

struct Keymap {
    buttons: Vec<(u16, Action)>,
    swipe: Option<Swipe>,
    /// Bit of the pointer modifier button.
    pointer: Option<u16>,
    wake_command: Option<Vec<String>>,
    touch: touch::Settings,
}

fn parse_chord(names: &[String]) -> Result<Chord, String> {
    names
        .iter()
        .map(|name| KeyCode::from_str(name).map_err(|_| format!("unknown key {name:?}")))
        .collect()
}

fn button_bit(name: &str) -> Result<u16, String> {
    BUTTONS
        .iter()
        .find(|(button, _)| *button == name)
        .map(|(_, bit)| *bit)
        .ok_or_else(|| format!("unknown button {name:?}"))
}

fn positive(name: &str, value: f64) -> Result<f64, String> {
    if value > 0.0 && value.is_finite() {
        Ok(value)
    } else {
        Err(format!("{name} must be positive"))
    }
}

fn load_keymap(path: &Path) -> Result<Keymap, String> {
    let text = fs::read_to_string(path).map_err(|e| format!("{}: {e}", path.display()))?;
    let config: Config =
        serde_json::from_str(&text).map_err(|e| format!("{}: {e}", path.display()))?;

    let mut buttons = Vec::new();
    for (name, keys) in &config.buttons {
        buttons.push((button_bit(name)?, Action::Keys(parse_chord(keys)?)));
    }
    for (name, command) in &config.commands {
        if command.is_empty() {
            return Err(format!("empty command for {name:?}"));
        }
        buttons.push((button_bit(name)?, Action::Command(command.clone())));
    }
    if config.wake_command.as_ref().is_some_and(|command| command.is_empty()) {
        return Err("empty wake command".into());
    }
    let pointer = config.pointer.as_ref().map(|p| button_bit(&p.button)).transpose()?;
    let mut bound = 0;
    for bit in buttons.iter().map(|(bit, _)| *bit).chain(pointer) {
        if bound & bit != 0 {
            return Err("a button is bound more than once".into());
        }
        bound |= bit;
    }

    let swipe = match &config.swipe {
        None => None,
        Some(s) => Some(Swipe {
            up: parse_chord(&s.up)?,
            down: parse_chord(&s.down)?,
            left: parse_chord(&s.left)?,
            right: parse_chord(&s.right)?,
        }),
    };
    let touch = touch::Settings {
        swipe_speed: positive("swipe.speed", config.swipe.as_ref().map_or(1.0, |s| s.speed))?,
        swipe_momentum: config.swipe.as_ref().is_some_and(|s| s.momentum),
        circular_scroll: config.circular_scroll.is_some(),
        scroll_speed: positive(
            "circular_scroll.speed",
            config.circular_scroll.as_ref().map_or(1.0, |s| s.speed),
        )?,
        pointer_speed: positive("pointer.speed", config.pointer.as_ref().map_or(1.0, |p| p.speed))?,
        pointer_momentum: config.pointer.as_ref().is_some_and(|p| p.momentum),
    };

    Ok(Keymap { buttons, swipe, pointer, wake_command: config.wake_command, touch })
}

/// The two uinput devices: a keyboard for the buttons and swipes, a mouse
/// for scrolling and the pointer. Apart, so that neither is mistaken for the
/// other by whatever reads them.
struct Devices {
    keyboard: VirtualDevice,
    mouse: VirtualDevice,
    /// Wheel motion not yet amounting to a whole notch.
    wheel: i32,
}

impl Devices {
    fn new(keymap: &Keymap) -> io::Result<Self> {
        let mut keys = AttributeSet::<KeyCode>::new();
        let swipe_chords = keymap
            .swipe
            .iter()
            .flat_map(|s| [&s.up, &s.down, &s.left, &s.right]);
        let button_chords = keymap.buttons.iter().filter_map(|(_, action)| match action {
            Action::Keys(chord) => Some(chord),
            Action::Command(_) => None,
        });
        for chord in button_chords.chain(swipe_chords) {
            for key in chord {
                keys.insert(*key);
            }
        }
        let keyboard = VirtualDevice::builder()?
            .name("Siri Remote")
            .with_keys(&keys)?
            .build()?;

        let mut buttons = AttributeSet::<KeyCode>::new();
        buttons.insert(KeyCode::BTN_LEFT);
        let mut axes = AttributeSet::<RelativeAxisCode>::new();
        for axis in [
            RelativeAxisCode::REL_X,
            RelativeAxisCode::REL_Y,
            RelativeAxisCode::REL_WHEEL,
            RelativeAxisCode::REL_WHEEL_HI_RES,
        ] {
            axes.insert(axis);
        }
        let mouse = VirtualDevice::builder()?
            .name("Siri Remote Pointer")
            .with_keys(&buttons)?
            .with_relative_axes(&axes)?
            .build()?;

        Ok(Self { keyboard, mouse, wheel: 0 })
    }

    fn keys(&mut self, chord: &Chord, pressed: bool) -> io::Result<()> {
        let event = |key: &KeyCode| InputEvent::new(EventType::KEY.0, key.code(), pressed as i32);
        let events: Vec<InputEvent> = if pressed {
            chord.iter().map(event).collect()
        } else {
            chord.iter().rev().map(event).collect()
        };
        self.keyboard.emit(&events)
    }

    fn tap(&mut self, chord: &Chord) -> io::Result<()> {
        self.keys(chord, true)?;
        self.keys(chord, false)
    }

    fn left_button(&mut self, pressed: bool) -> io::Result<()> {
        let event = InputEvent::new(EventType::KEY.0, KeyCode::BTN_LEFT.code(), pressed as i32);
        self.mouse.emit(&[event])
    }

    fn pointer(&mut self, dx: i32, dy: i32) -> io::Result<()> {
        let relative = |axis: RelativeAxisCode, value| {
            InputEvent::new(EventType::RELATIVE.0, axis.0, value)
        };
        self.mouse.emit(&[
            relative(RelativeAxisCode::REL_X, dx),
            relative(RelativeAxisCode::REL_Y, dy),
        ])
    }

    /// Scrolls by 1/120ths of a notch: the fine axis for what scrolls
    /// smoothly, whole notches on the coarse one for what does not.
    fn scroll(&mut self, amount: i32) -> io::Result<()> {
        let relative = |axis: RelativeAxisCode, value| {
            InputEvent::new(EventType::RELATIVE.0, axis.0, value)
        };
        let mut events = vec![relative(RelativeAxisCode::REL_WHEEL_HI_RES, amount)];
        self.wheel += amount;
        let notches = self.wheel / 120;
        if notches != 0 {
            self.wheel -= notches * 120;
            events.push(relative(RelativeAxisCode::REL_WHEEL, notches));
        }
        self.mouse.emit(&events)
    }
}

fn run_command(command: &[String]) {
    let spawned = Command::new(&command[0])
        .args(&command[1..])
        .stdin(Stdio::null())
        .spawn();
    if let Err(e) = spawned {
        eprintln!("{}: {e}", command[0]);
    }
}

/// The first finger of a touch report. After the report id: a byte, the
/// remote's clock as 16 bits in half milliseconds, a byte, then seven bytes
/// per finger: x and y as signed 12-bit values (x grows to the right, y
/// upwards), the contact ellipse's major and minor axes, and two more.
fn parse_touch(payload: &[u8]) -> Option<(u16, Frame)> {
    if payload.len() < 11 {
        return None;
    }
    let clock = u16::from_le_bytes([payload[1], payload[2]]);
    let f = &payload[4..11];
    let sign_extend = |v: i32| if v > 2047 { v - 4096 } else { v };
    let x = sign_extend(f[0] as i32 | ((f[1] as i32 & 0x0f) << 8));
    let y = sign_extend((f[1] as i32 >> 4) | ((f[2] as i32) << 4));
    let frame = Frame {
        dt: 0.0,
        x: x as f64 / UNITS_PER_MM,
        y: y as f64 / UNITS_PER_MM,
        // Zero in the frames that report the finger gone.
        contact: f[3],
    };
    Some((clock, frame))
}

/// State of one connection.
struct Session<'a> {
    keymap: &'a Keymap,
    devices: &'a mut Devices,
    touch: Touch,
    started: Instant,
    buttons: u16,
    /// While set, buttons that go down are the press that woke the machine.
    wake_press_until: Option<Instant>,
    /// Such buttons, until they are released.
    swallowed: u16,
    /// Clickpad bits pressed while the pointer modifier was held: they are
    /// the left mouse button until released, not their keys.
    clicking: u16,
    /// The remote's clock at the last touch frame.
    touch_clock: Option<u16>,
    outputs: Vec<Output>,
}

impl Session<'_> {
    fn now(&self) -> f64 {
        self.started.elapsed().as_secs_f64()
    }

    fn pointer_mode(&self) -> bool {
        self.keymap.pointer.is_some_and(|bit| self.buttons & bit != 0)
    }

    fn buttons(&mut self, raw: u16) -> io::Result<()> {
        if self.wake_press_until.is_some_and(|until| Instant::now() < until) {
            self.swallowed |= raw;
        }
        self.swallowed &= raw;
        let mask = raw & !self.swallowed;

        let changed = mask ^ self.buttons;
        let before = self.pointer_mode();
        self.buttons = mask;
        if self.pointer_mode() != before {
            self.touch.set_pointer_mode(!before);
        }

        if changed & CLICKPAD != 0 {
            self.touch.click(self.now());
        }
        let was_clicking = self.clicking != 0;
        // A press belongs to the mouse if the modifier is held as it lands,
        // and stays the mouse's until it is released.
        let pressed = changed & mask & CLICKPAD;
        if self.pointer_mode() {
            self.clicking |= pressed;
        }
        let as_click = self.clicking & changed;
        self.clicking &= mask;
        if (self.clicking != 0) != was_clicking {
            self.devices.left_button(self.clicking != 0)?;
        }

        for (bit, action) in &self.keymap.buttons {
            if changed & bit == 0 || as_click & bit != 0 {
                continue;
            }
            match action {
                Action::Keys(chord) => self.devices.keys(chord, mask & bit != 0)?,
                Action::Command(command) if mask & bit != 0 => run_command(command),
                Action::Command(_) => {}
            }
        }
        Ok(())
    }

    fn touch(&mut self, payload: &[u8]) -> io::Result<()> {
        let Some((clock, mut frame)) = parse_touch(payload) else {
            return Ok(());
        };
        let elapsed = self.touch_clock.replace(clock).map_or(0, |last| clock.wrapping_sub(last));
        frame.dt = elapsed as f64 * 0.0005;
        let now = self.now();
        self.touch.frame(now, frame, &mut self.outputs);
        self.flush()
    }

    fn tick(&mut self) -> io::Result<()> {
        let now = self.now();
        self.touch.tick(now, &mut self.outputs);
        self.flush()
    }

    fn flush(&mut self) -> io::Result<()> {
        for output in std::mem::take(&mut self.outputs) {
            match output {
                Output::Step(direction) => {
                    if let Some(swipe) = &self.keymap.swipe {
                        let chord = match direction {
                            Direction::Up => &swipe.up,
                            Direction::Down => &swipe.down,
                            Direction::Left => &swipe.left,
                            Direction::Right => &swipe.right,
                        };
                        self.devices.tap(chord)?;
                    }
                }
                Output::Scroll(amount) => self.devices.scroll(amount)?,
                Output::Pointer(dx, dy) => self.devices.pointer(dx, dy)?,
            }
        }
        Ok(())
    }

    fn report(&mut self, report: &[u8]) -> io::Result<()> {
        match report {
            [REPORT_BUTTONS, low, high, ..] => self.buttons(u16::from_le_bytes([*low, *high])),
            [REPORT_TOUCH, payload @ ..] => self.touch(payload),
            _ => Ok(()),
        }
    }

    /// How long to wait for a report before something is due anyway.
    fn timeout(&self) -> i32 {
        match self.touch.deadline() {
            Some(deadline) => ((deadline - self.now()) * 1000.0).ceil().clamp(0.0, 1000.0) as i32,
            None => -1,
        }
    }
}

fn find_hid_device() -> Option<String> {
    fs::read_dir(HID_DEVICES)
        .ok()?
        .filter_map(|entry| entry.ok()?.file_name().into_string().ok())
        .find(|name| name.starts_with(HID_ID_PREFIX))
}

/// Loads the descriptor fixup for one HID device. The kernel re-probes the
/// device with the new descriptor; dropping the link restores the original.
fn attach_rdesc_fixup(hid_id: i32) -> Result<(Object, Link), libbpf_rs::Error> {
    let mut open = ObjectBuilder::default().open_memory(RDESC_BPF)?;
    for mut map in open.maps_mut() {
        if map.name() == BPF_OPS {
            // hid_id is the first member of struct hid_bpf_ops.
            let ops = map.initial_value_mut().expect("struct_ops map has data");
            ops[..4].copy_from_slice(&hid_id.to_ne_bytes());
        }
    }
    let mut object = open.load()?;
    let link = object
        .maps_mut()
        .find(|map| map.name() == BPF_OPS)
        .expect("BPF object has the struct_ops map")
        .attach_struct_ops()?;
    Ok((object, link))
}

/// Waits for the device to come back from the re-probe with the new
/// descriptor and returns its hidraw node.
fn wait_for_hidraw(device: &Path) -> Option<PathBuf> {
    let deadline = Instant::now() + Duration::from_secs(5);
    while Instant::now() < deadline {
        let fixed = fs::read(device.join("report_descriptor"))
            .is_ok_and(|rdesc| rdesc.len() != ORIGINAL_RDESC_LEN);
        if fixed {
            let node = fs::read_dir(device.join("hidraw"))
                .ok()
                .and_then(|mut entries| entries.next())
                .and_then(|entry| entry.ok())
                .map(|entry| Path::new("/dev").join(entry.file_name()));
            if let Some(node) = node {
                if node.exists() {
                    return Some(node);
                }
            }
        }
        sleep(Duration::from_millis(20));
    }
    None
}

fn enable(hidraw: &File) -> io::Result<()> {
    // HIDIOCSFEATURE(len): _IOC(_IOC_READ | _IOC_WRITE, 'H', 0x06, len)
    let request = (3u64 << 30) | ((ENABLE.len() as u64) << 16) | ((b'H' as u64) << 8) | 0x06;
    let mut report = ENABLE;
    // SAFETY: the ioctl reads `ENABLE.len()` bytes from `report`, which
    // outlives the call.
    let result = unsafe { libc::ioctl(hidraw.as_raw_fd(), request as _, report.as_mut_ptr()) };
    if result < 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

/// How long the machine has spent suspended since boot.
fn suspended_time() -> Duration {
    let clock = |id| {
        let mut time = libc::timespec { tv_sec: 0, tv_nsec: 0 };
        // SAFETY: a valid timespec, which outlives the call.
        unsafe { libc::clock_gettime(id, &mut time) };
        Duration::new(time.tv_sec as u64, time.tv_nsec as u32)
    };
    clock(libc::CLOCK_BOOTTIME).saturating_sub(clock(libc::CLOCK_MONOTONIC))
}

fn run_connection(
    name: &str,
    keymap: &Keymap,
    devices: &mut Devices,
    after_resume: bool,
) -> Result<(), String> {
    let hid_id = name
        .rsplit('.')
        .next()
        .and_then(|id| i32::from_str_radix(id, 16).ok())
        .ok_or_else(|| format!("no device id in {name}"))?;
    let device = Path::new(HID_DEVICES).join(name);

    let _fixup = attach_rdesc_fixup(hid_id).map_err(|e| format!("HID-BPF attach: {e}"))?;
    let node = wait_for_hidraw(&device).ok_or("no hidraw node after the descriptor fixup")?;
    let mut hidraw = OpenOptions::new()
        .read(true)
        .write(true)
        .open(&node)
        .map_err(|e| format!("{}: {e}", node.display()))?;
    enable(&hidraw).map_err(|e| format!("enable: {e}"))?;
    eprintln!("connected: {name} on {}", node.display());
    // The remote only connects when someone presses a button, so the first
    // connection after a sleep is a person: the press that woke the machine,
    // or the first one since something else did.
    if after_resume {
        if let Some(command) = &keymap.wake_command {
            run_command(command);
        }
    }

    let mut session = Session {
        keymap,
        devices,
        touch: Touch::new(keymap.touch),
        started: Instant::now(),
        buttons: 0,
        wake_press_until: after_resume.then(|| Instant::now() + WAKE_PRESS_WINDOW),
        swallowed: 0,
        clicking: 0,
        touch_clock: None,
        outputs: Vec::new(),
    };
    let mut report = [0u8; 256];
    let result = loop {
        let mut poll = libc::pollfd { fd: hidraw.as_raw_fd(), events: libc::POLLIN, revents: 0 };
        // SAFETY: one valid pollfd, which outlives the call.
        let ready = unsafe { libc::poll(&mut poll, 1, session.timeout()) };
        let step = if ready == 0 {
            session.tick()
        } else {
            match hidraw.read(&mut report) {
                // The node dies with the connection.
                Ok(0) | Err(_) => break Ok(()),
                Ok(len) => session.report(&report[..len]),
            }
        };
        if let Err(e) = step {
            break Err(format!("uinput: {e}"));
        }
    };
    // Nothing stays held when the remote drops off mid-press.
    session.buttons(0).map_err(|e| format!("uinput: {e}"))?;
    eprintln!("disconnected: {name}");
    result
}

fn main() {
    // Commands run for a button are not waited for.
    // SAFETY: changes a signal disposition before any thread or child exists.
    unsafe { libc::signal(libc::SIGCHLD, libc::SIG_IGN) };

    let path = std::env::args_os().nth(1).unwrap_or_else(|| {
        eprintln!("usage: siri-remote <keymap.json>");
        std::process::exit(2);
    });
    let keymap = load_keymap(Path::new(&path)).unwrap_or_else(|e| {
        eprintln!("{e}");
        std::process::exit(2);
    });
    let mut devices = Devices::new(&keymap).unwrap_or_else(|e| {
        eprintln!("uinput: {e}");
        std::process::exit(1);
    });

    let mut suspended = suspended_time();
    loop {
        match find_hid_device() {
            Some(name) => {
                // The two clocks are not read at the same instant, so the
                // figure wobbles by microseconds; a suspend adds seconds.
                let now = suspended_time();
                let after_resume = now.saturating_sub(suspended) > Duration::from_millis(500);
                suspended = now;
                if let Err(e) = run_connection(&name, &keymap, &mut devices, after_resume) {
                    eprintln!("{name}: {e}");
                    // The same device may still be there; do not spin on it.
                    sleep(Duration::from_secs(1));
                }
            }
            None => sleep(Duration::from_millis(250)),
        }
    }
}
