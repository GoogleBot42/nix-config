//! What a finger on the touch surface means.
//!
//! The surface reports one finger position every 11 ms. Depending on how the
//! finger moves, and on whether the pointer modifier is held, that becomes:
//!
//!   * steps (arrow keys): a swipe, one step per stretch of travel, shorter
//!     stretches the faster the finger moves, and a few more steps after a
//!     flick;
//!   * scrolling: the finger circling around the pad, like a click wheel;
//!   * pointer motion: while the modifier is held, with a gain that grows
//!     with finger speed.
//!
//! Everything here is in millimetres and seconds and touches no device, so it
//! can be replayed in tests.

use std::collections::VecDeque;
use std::f64::consts::{PI, TAU};

/// Device units per millimetre: the surface is 31 mm across (Apple's
/// dimensional drawing) and reports about -1000..1000 on both axes.
pub const UNITS_PER_MM: f64 = 64.5;

/// Radius of the surface.
const PAD_RADIUS: f64 = 15.5;

/// The first frame of a touch is the finger still landing.
const LANDING_FRAMES: u32 = 1;
/// A touch with no frame for this long has ended without saying so.
const TOUCH_TIMEOUT: f64 = 0.1;
/// Speed is measured over this much of the recent past.
const SPEED_WINDOW: f64 = 0.08;
/// The last frames before a lift are the finger rolling off.
const LIFT_FRAMES: usize = 2;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Direction {
    Up,
    Down,
    Left,
    Right,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Output {
    /// One press of a direction.
    Step(Direction),
    /// Wheel motion in 1/120ths of a notch; positive scrolls up.
    Scroll(i32),
    /// Pointer motion in pixels; positive is right and down.
    Pointer(i32, i32),
}

#[derive(Clone, Copy, Debug)]
pub struct Settings {
    /// Scales swipe distances: above 1, shorter swipes move further.
    pub swipe_speed: f64,
    pub swipe_momentum: bool,
    /// Circling the pad scrolls; off leaves every touch a swipe.
    pub circular_scroll: bool,
    /// Scales how far a turn of the finger scrolls.
    pub scroll_speed: f64,
    /// Scales pointer motion.
    pub pointer_speed: f64,
    pub pointer_momentum: bool,
}

/// One frame of the first finger.
#[derive(Clone, Copy, Debug)]
pub struct Frame {
    /// Seconds since the previous frame, from the remote's own clock.
    pub dt: f64,
    /// Millimetres from the pad centre; x grows right, y grows up.
    pub x: f64,
    pub y: f64,
    /// Major axis of the contact, 0 when the finger is gone.
    pub contact: u8,
}

#[derive(Clone, Copy)]
struct Sample {
    t: f64,
    x: f64,
    y: f64,
}

// Swipes -------------------------------------------------------------------

/// Travel that decides which axis a swipe is on, and by what margin.
const AXIS_LOCK_TRAVEL: f64 = 2.0;
const AXIS_LOCK_RATIO: f64 = 1.5;
/// Travel to the first step, sooner than the later ones so that a short
/// deliberate nudge moves once.
const FIRST_STEP: f64 = 4.5;
/// Travel between later steps: far apart when slow, close when fast.
const STEP_SLOW: f64 = 7.0;
const STEP_FAST: f64 = 4.0;
const STEP_SLOW_SPEED: f64 = 40.0;
const STEP_FAST_SPEED: f64 = 200.0;
/// Turning back takes more travel than carrying on, so a finger wobbling at
/// the end of a swipe does not undo the last step.
const REVERSE_FACTOR: f64 = 1.4;
/// Travel across the locked axis that moves the swipe onto the other axis.
const AXIS_SWITCH_FACTOR: f64 = 1.25;
const MIN_STEP_INTERVAL: f64 = 0.06;
/// A lift faster than this, after at least this much travel, is a flick.
const FLICK_SPEED: f64 = 90.0;
const FLICK_TRAVEL: f64 = 3.0;
/// After a flick the steps go on at speed / this, in steps per second ...
const COAST_STEP: f64 = 12.0;
const COAST_RATE_MIN: f64 = 6.0;
const COAST_RATE_MAX: f64 = 14.0;
/// ... each one slower than the last, until they are too slow or too many.
const COAST_DECAY: f64 = 0.75;
const COAST_RATE_STOP: f64 = 5.0;
const COAST_MAX_STEPS: u32 = 5;

// Circles ------------------------------------------------------------------

/// The path is judged on points this far apart, so jitter has no heading.
const PATH_SPACING: f64 = 1.5;
/// A circle is a path whose heading keeps turning the same way; where on the
/// pad it is drawn does not matter, and people draw it small and off centre.
/// A swipe is an arc too, of the thumb around its joint, and the two cannot
/// be told apart until about a centimetre in: this much turn makes a circle.
const CIRCLE_TURN: f64 = 45.0 * PI / 180.0;
/// Once a swipe has stepped, only a much clearer turn makes it a circle.
const CIRCLE_TURN_AFTER_STEP: f64 = 90.0 * PI / 180.0;
/// A heading that swings by more than this between two points is a corner
/// or a hook at the end of a swipe, not part of a circle.
const CORNER_TURN: f64 = 50.0 * PI / 180.0;
/// The one place a circle shows at once: a finger that lands at the edge of
/// the pad and sets off along it. Swipes that start at the edge head inwards.
/// Landing this far out, the first stretch of this length, this many times
/// further along the edge than across it, is a circle.
const EDGE_RADIUS: f64 = 0.72 * PAD_RADIUS;
const EDGE_TRAVEL: f64 = 3.0;
const EDGE_RATIO: f64 = 2.0;
/// The first step of a swipe waits until the path is clearly not a circle:
/// nearly straight after the first distance, or not turned much after the
/// second. A finger that lifts first was swiping.
const STRAIGHT_TRAVEL: f64 = 6.0;
const STRAIGHT_TURN: f64 = 8.0 * PI / 180.0;
const SWIPE_TRAVEL: f64 = 10.0;
const SWIPE_TURN: f64 = 30.0 * PI / 180.0;
/// One wheel notch per this much turn at low speed.
const NOTCH_ANGLE: f64 = 20.0 * PI / 180.0;
/// Scrolling follows the finger's own turning, wherever on the pad its
/// circle is and however lopsided: each stretch of travel counts as the
/// angle it covers on a circle of the radius the finger has been turning at,
/// which stays within these bounds.
const TURN_RADIUS_MIN: f64 = 4.0;
const TURN_RADIUS_MAX: f64 = 14.0;
/// A heading that swings round by more than this at once is the finger
/// doubling back, which scrolls the other way ...
const REVERSAL_TURN: f64 = 120.0 * PI / 180.0;
/// ... as does turning against the scroll for this much in a row.
const COUNTER_TURN: f64 = 50.0 * PI / 180.0;
/// Turning faster than the first speed scrolls further per turn, up to the
/// gain at the second speed (radians per second).
const SCROLL_ACCEL_START: f64 = 120.0 * PI / 180.0;
const SCROLL_ACCEL_FULL: f64 = 540.0 * PI / 180.0;
const SCROLL_ACCEL_GAIN: f64 = 4.0;
const WHEEL_NOTCH: f64 = 120.0;

// Pointer ------------------------------------------------------------------

/// Pixels per millimetre at a crawl, and what speed adds to that.
const POINTER_GAIN_SLOW: f64 = 15.0;
const POINTER_GAIN_RANGE: f64 = 165.0;
const POINTER_GAIN_SPEED: f64 = 150.0;
const POINTER_GAIN_EXPONENT: f64 = 1.4;
/// Jitter filter (1 euro), kept light because the remote's positions are
/// already steady: it only calms a resting finger, and is out of the way of
/// one that moves. Cutoffs in Hz, slope in Hz per mm/s.
const FILTER_MIN_CUTOFF: f64 = 12.0;
const FILTER_SLOPE: f64 = 0.5;
const FILTER_SPEED_CUTOFF: f64 = 8.0;
/// Pressing the clickpad shifts the finger: the pointer holds still for this
/// long after a press or release, and until the finger has moved this far.
const CLICK_FREEZE: f64 = 0.08;
const CLICK_FREEZE_TRAVEL: f64 = 0.7;
/// A lift faster than this lets the pointer roll on, slowing with this time
/// constant, until it is this slow (pixels per second).
const GLIDE_SPEED: f64 = 100.0;
const GLIDE_DECAY: f64 = 0.1;
const GLIDE_STOP: f64 = 60.0;
const GLIDE_INTERVAL: f64 = 0.008;

fn smoothstep(low: f64, high: f64, value: f64) -> f64 {
    let t = ((value - low) / (high - low)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

/// The signed smallest rotation from one angle to another.
fn angle_between(from: f64, to: f64) -> f64 {
    let mut delta = (to - from) % TAU;
    if delta > PI {
        delta -= TAU;
    } else if delta < -PI {
        delta += TAU;
    }
    delta
}

struct LowPass {
    value: Option<f64>,
}

impl LowPass {
    fn apply(&mut self, input: f64, cutoff: f64, dt: f64) -> f64 {
        let alpha = 1.0 / (1.0 + 1.0 / (TAU * cutoff * dt));
        let value = match self.value {
            Some(previous) => previous + alpha * (input - previous),
            None => input,
        };
        self.value = Some(value);
        value
    }
}

struct OneEuro {
    position: LowPass,
    speed: LowPass,
    last: Option<f64>,
}

impl OneEuro {
    fn new() -> Self {
        Self { position: LowPass { value: None }, speed: LowPass { value: None }, last: None }
    }

    fn apply(&mut self, input: f64, dt: f64) -> f64 {
        let raw_speed = self.last.map_or(0.0, |last| (input - last) / dt);
        self.last = Some(input);
        let speed = self.speed.apply(raw_speed, FILTER_SPEED_CUTOFF, dt);
        self.position.apply(input, FILTER_MIN_CUTOFF + FILTER_SLOPE * speed.abs(), dt)
    }
}

#[derive(Clone, Copy, PartialEq)]
enum Axis {
    Horizontal,
    Vertical,
}

enum Gesture {
    /// Nothing decided yet; steps a swipe would take are counted but a
    /// finger that may be starting a circle has its first one held back.
    Swipe(Swipe),
    Circle(Circle),
    Pointer(Pointer),
}

struct Swipe {
    /// Where the next step is measured from.
    anchor: (f64, f64),
    axis: Option<Axis>,
    last: Option<Direction>,
    steps: u32,
    last_step: f64,
    /// The first step, waiting to see whether this is a circle.
    held: Option<Direction>,
    // The path so far, for telling a circle.
    start: (f64, f64),
    /// Which way round the finger set off along the edge of the pad, once
    /// it has gone far enough to say; Some(None) if it did not.
    along_edge: Option<Option<f64>>,
    travel: f64,
    path_point: (f64, f64),
    heading: Option<f64>,
    turn: f64,
}

struct Circle {
    /// The last frame's position.
    last: (f64, f64),
    /// Where the current stretch of path started, and the heading of the
    /// one before it.
    path_point: (f64, f64),
    heading: f64,
    /// +1 turning counterclockwise (scrolling up), -1 clockwise.
    sense: f64,
    radius: f64,
    /// Turning against the sense, in a row.
    counter: f64,
    /// Angular speed, smoothed.
    speed: f64,
    remainder: f64,
}

struct Pointer {
    filter: (OneEuro, OneEuro),
    last: Option<(f64, f64)>,
    remainder: (f64, f64),
    /// Until this time, and then until the finger has left this spot.
    frozen_until: f64,
    frozen_at: Option<(f64, f64)>,
    /// Recent motion in pixels, for the glide after a flick.
    recent: VecDeque<(f64, f64, f64)>,
}

struct Coast {
    direction: Direction,
    rate: f64,
    next: f64,
    left: u32,
}

struct Glide {
    velocity: (f64, f64),
    remainder: (f64, f64),
    last: f64,
}

struct Contact {
    gesture: Gesture,
    frames: u32,
    /// Seconds into the touch, on the remote's clock.
    clock: f64,
    history: VecDeque<Sample>,
    last_frame: f64,
}

pub struct Touch {
    settings: Settings,
    contact: Option<Contact>,
    coast: Option<Coast>,
    glide: Option<Glide>,
    pointer_mode: bool,
}

impl Touch {
    pub fn new(settings: Settings) -> Self {
        Self { settings, contact: None, coast: None, glide: None, pointer_mode: false }
    }

    /// The pointer modifier was pressed or released. The finger on the pad,
    /// if any, starts over as a new touch.
    pub fn set_pointer_mode(&mut self, on: bool) {
        self.pointer_mode = on;
        self.cancel();
    }

    /// The clickpad was pressed or released, which moves the finger on it.
    pub fn click(&mut self, now: f64) {
        self.coast = None;
        self.glide = None;
        match self.contact.as_mut().map(|contact| &mut contact.gesture) {
            Some(Gesture::Pointer(pointer)) => {
                pointer.frozen_until = now + CLICK_FREEZE;
                pointer.frozen_at = pointer.last;
                pointer.recent.clear();
            }
            // Whatever the finger was doing, the press was the point.
            Some(_) => self.contact = None,
            None => {}
        }
    }

    /// Forgets the finger and anything still playing out.
    pub fn cancel(&mut self) {
        self.contact = None;
        self.coast = None;
        self.glide = None;
    }

    /// When `tick` next has something to do.
    pub fn deadline(&self) -> Option<f64> {
        let ended = self.contact.as_ref().map(|contact| contact.last_frame + TOUCH_TIMEOUT);
        let coast = self.coast.as_ref().map(|coast| coast.next);
        let glide = self.glide.as_ref().map(|glide| glide.last + GLIDE_INTERVAL);
        [ended, coast, glide].into_iter().flatten().reduce(f64::min)
    }

    pub fn tick(&mut self, now: f64, out: &mut Vec<Output>) {
        if self.contact.as_ref().is_some_and(|contact| now - contact.last_frame >= TOUCH_TIMEOUT) {
            self.lift(now, out);
        }

        if let Some(coast) = &mut self.coast {
            if now >= coast.next {
                out.push(Output::Step(coast.direction));
                coast.left -= 1;
                coast.rate *= COAST_DECAY;
                coast.next = now + 1.0 / coast.rate;
                if coast.left == 0 || coast.rate < COAST_RATE_STOP {
                    self.coast = None;
                }
            }
        }

        if let Some(glide) = &mut self.glide {
            let dt = now - glide.last;
            if dt >= GLIDE_INTERVAL {
                glide.last = now;
                let decay = (-dt / GLIDE_DECAY).exp();
                glide.velocity = (glide.velocity.0 * decay, glide.velocity.1 * decay);
                emit_pointer(
                    (glide.velocity.0 * dt, glide.velocity.1 * dt),
                    &mut glide.remainder,
                    out,
                );
                if glide.velocity.0.hypot(glide.velocity.1) < GLIDE_STOP {
                    self.glide = None;
                }
            }
        }
    }

    pub fn frame(&mut self, now: f64, frame: Frame, out: &mut Vec<Output>) {
        if frame.contact == 0 {
            self.lift(now, out);
            return;
        }
        // A finger coming down stops whatever the last one set in motion.
        self.coast = None;
        self.glide = None;

        let pointer_mode = self.pointer_mode;
        let contact = self.contact.get_or_insert_with(|| Contact {
            gesture: if pointer_mode {
                Gesture::Pointer(Pointer::new())
            } else {
                Gesture::Swipe(Swipe::new((frame.x, frame.y)))
            },
            frames: 0,
            clock: 0.0,
            history: VecDeque::new(),
            last_frame: now,
        });
        contact.last_frame = now;
        contact.frames += 1;
        // Packets arrive in clumps over Bluetooth; the remote's clock does
        // not, but a gap in it is a pause, not a slow movement.
        let dt = frame.dt.clamp(0.004, 0.05);
        contact.clock += dt;
        if contact.frames <= LANDING_FRAMES {
            if let Gesture::Swipe(swipe) = &mut contact.gesture {
                *swipe = Swipe::new((frame.x, frame.y));
            }
            return;
        }

        contact.history.push_back(Sample { t: contact.clock, x: frame.x, y: frame.y });
        while contact.history.front().is_some_and(|s| contact.clock - s.t > SPEED_WINDOW * 1.5) {
            contact.history.pop_front();
        }
        let speed = velocity(&contact.history, 0).map_or(0.0, |(vx, vy)| vx.hypot(vy));

        let settings = self.settings;
        let mut become_circle = None;
        match &mut contact.gesture {
            Gesture::Swipe(swipe) => {
                swipe.track(frame.x, frame.y);
                let circle = swipe.circle(frame.x, frame.y).filter(|_| settings.circular_scroll);
                if let Some((sense, radius, covered)) = circle {
                    let mut circle = Circle {
                        last: (frame.x, frame.y),
                        path_point: swipe.path_point,
                        heading: swipe.heading.unwrap_or(0.0),
                        sense,
                        radius,
                        counter: 0.0,
                        speed: 0.0,
                        remainder: 0.0,
                    };
                    // The stretch that showed this to be a circle scrolls
                    // too, so the page has not fallen behind the finger.
                    circle.scroll(sense * covered, 1.0, &settings, out);
                    become_circle = Some(circle);
                } else {
                    swipe.advance(now, frame.x, frame.y, speed, &settings, out);
                }
            }
            Gesture::Circle(circle) => circle.advance(frame, dt, &settings, out),
            Gesture::Pointer(pointer) => pointer.advance(now, frame, dt, &settings, out),
        }
        if let Some(circle) = become_circle {
            contact.gesture = Gesture::Circle(circle);
        }
    }

    fn lift(&mut self, now: f64, out: &mut Vec<Output>) {
        let Some(contact) = self.contact.take() else {
            return;
        };
        match contact.gesture {
            Gesture::Swipe(mut swipe) => {
                // A held step that never turned into a circle was a swipe.
                if let Some(direction) = swipe.held.take() {
                    out.push(Output::Step(direction));
                    swipe.steps += 1;
                }
                let Some((vx, vy)) = velocity(&contact.history, LIFT_FRAMES) else {
                    return;
                };
                let speed = vx.hypot(vy);
                if speed < FLICK_SPEED || swipe.travel < FLICK_TRAVEL {
                    return;
                }
                let direction = if vx.abs() >= vy.abs() {
                    if vx > 0.0 { Direction::Right } else { Direction::Left }
                } else if vy > 0.0 {
                    Direction::Up
                } else {
                    Direction::Down
                };
                if swipe.steps == 0 {
                    // Too short to reach the first step, but meant.
                    out.push(Output::Step(direction));
                } else if self.settings.swipe_momentum && swipe.last == Some(direction) {
                    let rate = (speed * self.settings.swipe_speed / COAST_STEP)
                        .clamp(COAST_RATE_MIN, COAST_RATE_MAX);
                    self.coast = Some(Coast {
                        direction,
                        rate,
                        next: now + 1.0 / rate,
                        left: COAST_MAX_STEPS,
                    });
                }
            }
            Gesture::Circle(_) => {}
            Gesture::Pointer(pointer) => {
                if !self.settings.pointer_momentum {
                    return;
                }
                // Pixels per second over the recent past, without the frames
                // of the finger rolling off.
                let recent: Vec<_> = pointer.recent.iter().rev().skip(LIFT_FRAMES).collect();
                let time: f64 = recent.iter().map(|(dt, _, _)| dt).sum();
                if time <= 0.0 {
                    return;
                }
                let vx = recent.iter().map(|(_, dx, _)| dx).sum::<f64>() / time;
                let vy = recent.iter().map(|(_, _, dy)| dy).sum::<f64>() / time;
                let finger_speed = velocity(&contact.history, LIFT_FRAMES)
                    .map_or(0.0, |(vx, vy)| vx.hypot(vy));
                if finger_speed >= GLIDE_SPEED {
                    self.glide = Some(Glide { velocity: (vx, vy), remainder: (0.0, 0.0), last: now });
                }
            }
        }
    }
}

/// Finger velocity in mm/s over the speed window, leaving out the newest
/// `skip` samples.
fn velocity(history: &VecDeque<Sample>, skip: usize) -> Option<(f64, f64)> {
    let newest = history.iter().rev().nth(skip)?;
    let oldest = history.iter().find(|s| newest.t - s.t <= SPEED_WINDOW)?;
    let dt = newest.t - oldest.t;
    if dt <= 0.0 {
        return None;
    }
    Some(((newest.x - oldest.x) / dt, (newest.y - oldest.y) / dt))
}

/// Sends the whole pixels of a motion and keeps the rest for the next one.
fn emit_pointer(motion: (f64, f64), remainder: &mut (f64, f64), out: &mut Vec<Output>) {
    remainder.0 += motion.0;
    remainder.1 += motion.1;
    let whole = (remainder.0.trunc(), remainder.1.trunc());
    remainder.0 -= whole.0;
    remainder.1 -= whole.1;
    if whole != (0.0, 0.0) {
        out.push(Output::Pointer(whole.0 as i32, whole.1 as i32));
    }
}

impl Swipe {
    fn new(start: (f64, f64)) -> Self {
        Self {
            anchor: start,
            axis: None,
            last: None,
            steps: 0,
            last_step: f64::NEG_INFINITY,
            held: None,
            start,
            along_edge: None,
            travel: 0.0,
            path_point: start,
            heading: None,
            turn: 0.0,
        }
    }

    /// Follows the path: how far it has gone and how much its heading has
    /// turned.
    fn track(&mut self, x: f64, y: f64) {
        if self.along_edge.is_none() {
            let (sx, sy) = self.start;
            let (dx, dy) = (x - sx, y - sy);
            let radius = sx.hypot(sy);
            if radius < EDGE_RADIUS {
                self.along_edge = Some(None);
            } else if dx.hypot(dy) >= EDGE_TRAVEL {
                let across = (dx * sx + dy * sy) / radius;
                // Positive counterclockwise.
                let along = (dy * sx - dx * sy) / radius;
                let circling = along.abs() >= EDGE_RATIO * across.abs();
                self.along_edge = Some(circling.then_some(along.signum()));
            }
        }

        let (dx, dy) = (x - self.path_point.0, y - self.path_point.1);
        let distance = dx.hypot(dy);
        if distance < PATH_SPACING {
            return;
        }
        let heading = dy.atan2(dx);
        if let Some(previous) = self.heading {
            let turn = angle_between(previous, heading);
            if turn.abs() > CORNER_TURN {
                self.turn = 0.0;
            } else {
                self.turn += turn;
            }
        }
        self.heading = Some(heading);
        self.travel += distance;
        self.path_point = (x, y);
    }

    /// If the path is a circle: which way round (+1 counterclockwise), the
    /// radius it turns at, and the angle it has covered already.
    fn circle(&self, x: f64, y: f64) -> Option<(f64, f64, f64)> {
        if self.steps == 0 {
            if let Some(Some(sense)) = self.along_edge {
                let radius = self.start.0.hypot(self.start.1).min(TURN_RADIUS_MAX);
                let covered = (x - self.start.0).hypot(y - self.start.1) / radius;
                return Some((sense, radius, covered));
            }
        }
        let needed = if self.steps > 0 { CIRCLE_TURN_AFTER_STEP } else { CIRCLE_TURN };
        if self.turn.abs() < needed {
            return None;
        }
        let radius = (self.travel / self.turn.abs()).clamp(TURN_RADIUS_MIN, TURN_RADIUS_MAX);
        Some((self.turn.signum(), radius, self.turn.abs()))
    }

    /// Whether the path so far can no longer be the start of a circle.
    fn is_swipe(&self) -> bool {
        (self.travel >= STRAIGHT_TRAVEL && self.turn.abs() < STRAIGHT_TURN)
            || (self.travel >= SWIPE_TRAVEL && self.turn.abs() < SWIPE_TURN)
    }

    fn advance(
        &mut self,
        now: f64,
        x: f64,
        y: f64,
        speed: f64,
        settings: &Settings,
        out: &mut Vec<Output>,
    ) {
        let hold = settings.circular_scroll && self.steps == 0 && !self.is_swipe();
        if !hold {
            if let Some(direction) = self.held.take() {
                out.push(Output::Step(direction));
                self.steps += 1;
                self.last_step = now;
            }
        }

        let scale = 1.0 / settings.swipe_speed;
        let pitch = if self.steps == 0 && self.held.is_none() {
            FIRST_STEP
        } else {
            let fast = smoothstep(STEP_SLOW_SPEED, STEP_FAST_SPEED, speed);
            STEP_SLOW + (STEP_FAST - STEP_SLOW) * fast
        } * scale;

        let (dx, dy) = (x - self.anchor.0, y - self.anchor.1);
        if self.axis.is_none() {
            if dx.hypot(dy) < AXIS_LOCK_TRAVEL * scale {
                return;
            }
            if dx.abs() >= AXIS_LOCK_RATIO * dy.abs() {
                self.axis = Some(Axis::Horizontal);
            } else if dy.abs() >= AXIS_LOCK_RATIO * dx.abs() {
                self.axis = Some(Axis::Vertical);
            } else if dx.abs().max(dy.abs()) >= pitch {
                // Diagonal all the way to a step: the longer side wins.
                self.axis =
                    Some(if dx.abs() >= dy.abs() { Axis::Horizontal } else { Axis::Vertical });
            } else {
                return;
            }
        }

        let (along, across, mut axis) = match self.axis {
            Some(Axis::Horizontal) => (dx, dy, Axis::Horizontal),
            _ => (dy, dx, Axis::Vertical),
        };
        let (mut along, mut swap) = (along, false);
        if across.abs() >= AXIS_SWITCH_FACTOR * pitch && across.abs() > along.abs() {
            along = across;
            swap = true;
            axis = if axis == Axis::Horizontal { Axis::Vertical } else { Axis::Horizontal };
        }

        let direction = match (axis, along > 0.0) {
            (Axis::Horizontal, true) => Direction::Right,
            (Axis::Horizontal, false) => Direction::Left,
            (Axis::Vertical, true) => Direction::Up,
            (Axis::Vertical, false) => Direction::Down,
        };
        let reversing = self.last.is_some_and(|last| last != direction) && !swap;
        let needed = if reversing { REVERSE_FACTOR * pitch } else { pitch };
        if along.abs() < needed {
            return;
        }
        if now - self.last_step < MIN_STEP_INTERVAL {
            // Too soon: keep at most half a step of the excess, so a fast
            // swipe does not turn into a burst afterwards.
            let keep = needed + 0.5 * pitch;
            if along.abs() > keep {
                let trim = along.signum() * (along.abs() - keep);
                match axis {
                    Axis::Horizontal => self.anchor.0 += trim,
                    Axis::Vertical => self.anchor.1 += trim,
                }
            }
            return;
        }

        // The next step is measured from where this one was reached, with the
        // drift across the axis forgotten.
        match axis {
            Axis::Horizontal => self.anchor = (self.anchor.0 + along.signum() * needed, y),
            Axis::Vertical => self.anchor = (x, self.anchor.1 + along.signum() * needed),
        }
        self.axis = Some(axis);
        self.last = Some(direction);
        if hold {
            // Remember only the first; later ones would be the circle's.
            self.held.get_or_insert(direction);
            return;
        }
        out.push(Output::Step(direction));
        self.steps += 1;
        self.last_step = now;
    }
}

impl Circle {
    fn advance(&mut self, frame: Frame, dt: f64, settings: &Settings, out: &mut Vec<Output>) {
        let (x, y) = (frame.x, frame.y);
        let travelled = (x - self.last.0).hypot(y - self.last.1);
        self.last = (x, y);

        // The heading is taken over stretches long enough to have one.
        let (dx, dy) = (x - self.path_point.0, y - self.path_point.1);
        let stretch = dx.hypot(dy);
        if stretch >= PATH_SPACING {
            let heading = dy.atan2(dx);
            let turn = angle_between(self.heading, heading);
            self.heading = heading;
            self.path_point = (x, y);
            if turn.abs() >= REVERSAL_TURN {
                self.sense = -self.sense;
                self.counter = 0.0;
                self.speed = 0.0;
            } else if turn * self.sense < 0.0 {
                self.counter += turn.abs();
                if self.counter >= COUNTER_TURN {
                    self.sense = -self.sense;
                    self.counter = 0.0;
                    self.speed = 0.0;
                }
            } else {
                self.counter = 0.0;
                if turn.abs() > 0.03 {
                    let radius = (stretch / turn.abs()).clamp(TURN_RADIUS_MIN, TURN_RADIUS_MAX);
                    self.radius += (radius - self.radius) * 0.3;
                }
            }
        }

        let angle = travelled / self.radius;
        // Angular speed, smoothed over roughly 90 ms.
        let blend = (dt / 0.09).min(1.0);
        self.speed += (angle / dt - self.speed) * blend;
        let gain = 1.0
            + (SCROLL_ACCEL_GAIN - 1.0)
                * smoothstep(SCROLL_ACCEL_START, SCROLL_ACCEL_FULL, self.speed);
        self.scroll(self.sense * angle, gain, settings, out);
    }

    /// Scrolls for a signed angle; counterclockwise is positive and scrolls
    /// up.
    fn scroll(&mut self, angle: f64, gain: f64, settings: &Settings, out: &mut Vec<Output>) {
        self.remainder += angle / NOTCH_ANGLE * WHEEL_NOTCH * gain * settings.scroll_speed;
        let whole = self.remainder.trunc();
        self.remainder -= whole;
        if whole != 0.0 {
            out.push(Output::Scroll(whole as i32));
        }
    }
}

impl Pointer {
    fn new() -> Self {
        Self {
            filter: (OneEuro::new(), OneEuro::new()),
            last: None,
            remainder: (0.0, 0.0),
            frozen_until: f64::NEG_INFINITY,
            frozen_at: None,
            recent: VecDeque::new(),
        }
    }

    fn advance(
        &mut self,
        now: f64,
        frame: Frame,
        dt: f64,
        settings: &Settings,
        out: &mut Vec<Output>,
    ) {
        let x = self.filter.0.apply(frame.x, dt);
        let y = self.filter.1.apply(frame.y, dt);
        let Some((last_x, last_y)) = self.last.replace((x, y)) else {
            return;
        };

        if now < self.frozen_until {
            return;
        }
        if let Some((fx, fy)) = self.frozen_at {
            if (x - fx).hypot(y - fy) < CLICK_FREEZE_TRAVEL {
                return;
            }
            self.frozen_at = None;
            return;
        }

        let (dx, dy) = (x - last_x, y - last_y);
        let speed = dx.hypot(dy) / dt;
        let s = (speed / POINTER_GAIN_SPEED).powf(POINTER_GAIN_EXPONENT);
        let gain = (POINTER_GAIN_SLOW + POINTER_GAIN_RANGE * s / (1.0 + s)) * settings.pointer_speed;
        // The pad's y grows upwards, the screen's downwards.
        let motion = (dx * gain, -dy * gain);
        self.recent.push_back((dt, motion.0, motion.1));
        while self.recent.len() > 9 {
            self.recent.pop_front();
        }
        emit_pointer(motion, &mut self.remainder, out);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SETTINGS: Settings = Settings {
        swipe_speed: 1.0,
        swipe_momentum: true,
        circular_scroll: true,
        scroll_speed: 1.0,
        pointer_speed: 1.0,
        pointer_momentum: true,
    };
    const DT: f64 = 0.011;

    /// Plays a path of positions, one per frame, then lifts and lets
    /// anything still playing out finish.
    fn play(touch: &mut Touch, path: impl Iterator<Item = (f64, f64)>) -> Vec<Output> {
        let mut out = Vec::new();
        let mut now = 0.0;
        for (x, y) in path {
            now += DT;
            touch.frame(now, Frame { dt: DT, x, y, contact: 120 }, &mut out);
        }
        now += DT;
        touch.frame(now, Frame { dt: DT, x: 0.0, y: 0.0, contact: 0 }, &mut out);
        while let Some(deadline) = touch.deadline() {
            now = deadline;
            touch.tick(now, &mut out);
        }
        out
    }

    fn line(from: (f64, f64), to: (f64, f64), frames: usize) -> impl Iterator<Item = (f64, f64)> {
        (0..=frames).map(move |i| {
            let t = i as f64 / frames as f64;
            (from.0 + (to.0 - from.0) * t, from.1 + (to.1 - from.1) * t)
        })
    }

    fn arc(radius: f64, from: f64, sweep: f64, frames: usize) -> impl Iterator<Item = (f64, f64)> {
        (0..=frames).map(move |i| {
            let angle = (from + sweep * i as f64 / frames as f64).to_radians();
            (radius * angle.cos(), radius * angle.sin())
        })
    }

    fn steps(out: &[Output]) -> Vec<Direction> {
        out.iter().filter_map(|o| if let Output::Step(d) = o { Some(*d) } else { None }).collect()
    }

    fn scrolled(out: &[Output]) -> i32 {
        out.iter().map(|o| if let Output::Scroll(n) = o { *n } else { 0 }).sum()
    }

    /// The recorded touches before or after the mark, each as its frames.
    fn recorded(circles: bool) -> Vec<Vec<(f64, Frame)>> {
        let mut touches = Vec::new();
        let mut current: Vec<(f64, Frame)> = Vec::new();
        let (mut after_mark, mut clock) = (false, None::<u16>);
        for line in include_str!("../testdata/gestures.txt").lines() {
            if line.starts_with('#') {
                continue;
            }
            if line == "mark" {
                after_mark = true;
                continue;
            }
            let field: Vec<f64> = line.split(' ').map(|f| f.parse().unwrap()).collect();
            let now_clock = field[1] as u16;
            let dt = clock.replace(now_clock).map_or(0, |last| now_clock.wrapping_sub(last));
            let frame = Frame {
                dt: dt as f64 * 0.0005,
                x: field[2] / UNITS_PER_MM,
                y: field[3] / UNITS_PER_MM,
                contact: field[4] as u8,
            };
            if after_mark == circles {
                current.push((field[0], frame));
            }
            if frame.contact == 0 && !current.is_empty() {
                // Two frames report a lift; the second has nothing before it.
                if current.len() > 1 {
                    touches.push(std::mem::take(&mut current));
                } else {
                    current.clear();
                }
            }
        }
        touches
    }

    fn replay(touch: &[(f64, Frame)]) -> Vec<Output> {
        let mut engine = Touch::new(SETTINGS);
        let mut out = Vec::new();
        let mut now = 0.0;
        for (time, frame) in touch {
            now = *time;
            engine.frame(now, *frame, &mut out);
        }
        while let Some(deadline) = engine.deadline() {
            now = now.max(deadline);
            engine.tick(now, &mut out);
        }
        out
    }

    fn travel(touch: &[(f64, Frame)]) -> f64 {
        touch.windows(2).filter(|w| w[1].1.contact != 0).map(|w| (w[1].1.x - w[0].1.x).hypot(w[1].1.y - w[0].1.y)).sum()
    }

    #[test]
    fn recorded_swipes_are_swipes() {
        let touches = recorded(false);
        let swipes: Vec<_> = touches.iter().filter(|t| travel(t) >= 5.0).collect();
        assert!(swipes.len() >= 40, "{}", swipes.len());
        let scrolled = swipes.iter().filter(|t| scrolled(&replay(t)) != 0).count();
        let stepped = swipes.iter().filter(|t| !steps(&replay(t)).is_empty()).count();
        eprintln!("swipes: {} of which scrolled {scrolled}, stepped {stepped}", swipes.len());
        assert!(scrolled * 20 <= swipes.len(), "{scrolled} of {} swipes scrolled", swipes.len());
        assert!(stepped * 10 >= swipes.len() * 9, "{stepped} of {} swipes stepped", swipes.len());
    }

    #[test]
    fn recorded_circles_are_scrolls() {
        let touches = recorded(true);
        let circles: Vec<_> = touches.iter().filter(|t| travel(t) >= 30.0).collect();
        assert!(circles.len() >= 15, "{}", circles.len());
        let scrolled = circles.iter().filter(|t| scrolled(&replay(t)) != 0).count();
        let stepped = circles.iter().filter(|t| !steps(&replay(t)).is_empty()).count();
        eprintln!("circles: {} of which scrolled {scrolled}, stepped {stepped}", circles.len());
        assert_eq!(scrolled, circles.len());
        assert!(stepped * 10 <= circles.len(), "{stepped} of {} circles stepped", circles.len());
    }

    #[test]
    fn slow_swipe_steps_without_momentum() {
        // 20 mm to the right in a second, through the centre.
        let out = play(&mut Touch::new(SETTINGS), line((-10.0, 0.0), (10.0, 0.0), 90));
        assert_eq!(steps(&out), vec![Direction::Right; 3]);
    }

    #[test]
    fn short_nudge_is_one_step() {
        let out = play(&mut Touch::new(SETTINGS), line((0.0, -3.0), (0.0, 3.0), 40));
        assert_eq!(steps(&out), vec![Direction::Up]);
    }

    #[test]
    fn flick_keeps_going() {
        // The same 20 mm in a seventh of a second.
        let out = play(&mut Touch::new(SETTINGS), line((-10.0, 0.0), (10.0, 0.0), 13));
        let steps = steps(&out);
        assert!(steps.len() > 3, "{steps:?}");
        assert!(steps.iter().all(|d| *d == Direction::Right));
    }

    #[test]
    fn resting_finger_does_nothing() {
        let wobble = (0..200).map(|i| (5.0 + 0.2 * (i as f64).sin(), 5.0 + 0.2 * (i as f64).cos()));
        assert!(play(&mut Touch::new(SETTINGS), wobble).is_empty());
    }

    #[test]
    fn clockwise_circle_scrolls_down_only() {
        // A full turn on the ring, starting on the left, in a second.
        let out = play(&mut Touch::new(SETTINGS), arc(12.0, 180.0, -360.0, 90));
        assert_eq!(steps(&out), vec![]);
        assert!(scrolled(&out) < -8 * 120, "{}", scrolled(&out));
    }

    #[test]
    fn counterclockwise_circle_scrolls_up_only() {
        let out = play(&mut Touch::new(SETTINGS), arc(12.0, -90.0, 360.0, 90));
        assert_eq!(steps(&out), vec![]);
        assert!(scrolled(&out) > 8 * 120, "{}", scrolled(&out));
    }

    #[test]
    fn lopsided_circle_never_scrolls_backwards() {
        // Two clockwise turns of a small circle well off the pad centre,
        // which passes close to it: every bit of scrolling is downwards.
        let path = arc(5.0, 180.0, -720.0, 160).map(|(x, y)| (x + 6.0, y + 2.0));
        let out = play(&mut Touch::new(SETTINGS), path);
        let scrolls: Vec<i32> =
            out.iter().filter_map(|o| if let Output::Scroll(n) = o { Some(*n) } else { None }).collect();
        assert!(scrolls.iter().sum::<i32>() < -12 * 120, "{scrolls:?}");
        assert!(scrolls.iter().all(|n| *n < 0), "{scrolls:?}");
    }

    #[test]
    fn doubling_back_scrolls_back() {
        // Half a turn clockwise, then the same half turn back.
        let path = arc(12.0, 180.0, -180.0, 50).chain(arc(12.0, 0.0, 180.0, 50));
        let out = play(&mut Touch::new(SETTINGS), path);
        let down: i32 = out.iter().map(|o| if let Output::Scroll(n) = o { (*n).min(0) } else { 0 }).sum();
        let up: i32 = out.iter().map(|o| if let Output::Scroll(n) = o { (*n).max(0) } else { 0 }).sum();
        assert!(down < -6 * 120 && up > 6 * 120, "{down} {up}");
    }

    #[test]
    fn setting_off_along_the_edge_scrolls_at_once() {
        // 5 mm down the left-hand edge of the pad.
        let out = play(&mut Touch::new(SETTINGS), arc(14.0, 170.0, 20.0, 12));
        assert_eq!(steps(&out), vec![]);
        assert!(scrolled(&out) > 60, "{}", scrolled(&out));
    }

    #[test]
    fn swipe_along_the_edge_is_still_a_swipe() {
        // Straight down the right-hand side of the pad: along the ring at
        // first, but never turning.
        let out = play(&mut Touch::new(SETTINGS), line((11.0, 8.0), (11.0, -8.0), 60));
        assert_eq!(scrolled(&out), 0);
        assert!(!steps(&out).is_empty());
        assert!(steps(&out).iter().all(|d| *d == Direction::Down));
    }

    #[test]
    fn pointer_is_precise_slow_and_quick_fast() {
        let mut touch = Touch::new(Settings { pointer_momentum: false, ..SETTINGS });
        touch.set_pointer_mode(true);
        let travelled = |out: &[Output]| -> i32 {
            out.iter().map(|o| if let Output::Pointer(dx, _) = o { *dx } else { 0 }).sum()
        };
        // 20 mm in four seconds, then the same 20 mm in a fifth of one.
        let slow = travelled(&play(&mut touch, line((-10.0, 0.0), (10.0, 0.0), 360)));
        let fast = travelled(&play(&mut touch, line((-10.0, 0.0), (10.0, 0.0), 18)));
        assert!(slow > 240 && slow < 420, "{slow}");
        assert!(fast > 3 * slow, "{fast} vs {slow}");
    }
}
