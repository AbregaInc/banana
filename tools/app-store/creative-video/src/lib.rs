use fframes::{
    AudioMap, Color, Duration, FFramesContext, Frame, Svgr, Transform, Video, include_media_dir,
};
use std::f32::consts::PI;

include_media_dir!(pub struct BananaEmailBannerMedia, "media");

pub const HEADER_WIDTH: usize = 3840;
pub const HEADER_HEIGHT: usize = 1646;
pub const SEARCH_WIDTH: usize = 2880;
pub const SEARCH_HEIGHT: usize = 1920;

const FONT: &str = "IBM Plex Mono";
const DURATION_SECONDS: f32 = 15.0;
const REPLY_BODY: &str = "2 PM works. See you then!";

const HOPS: [Hop; 3] = [
    Hop { start: 1.75, end: 2.85, p0: (274.0, 186.0), ctrl: (414.0, 78.0), p1: (584.0, 186.0) },
    Hop { start: 4.35, end: 5.45, p0: (584.0, 186.0), ctrl: (414.0, 92.0), p1: (246.0, 286.0) },
    Hop { start: 9.65, end: 10.75, p0: (254.0, 356.0), ctrl: (436.0, 204.0), p1: (584.0, 214.0) },
];

struct Hop {
    start: f32,
    end: f32,
    p0: (f32, f32),
    ctrl: (f32, f32),
    p1: (f32, f32),
}

fn clamp(v: f32, lo: f32, hi: f32) -> f32 {
    v.max(lo).min(hi)
}

fn lerp(a: f32, b: f32, t: f32) -> f32 {
    a + (b - a) * t
}

fn span(t: f32, a: f32, b: f32) -> f32 {
    clamp((t - a) / (b - a), 0.0, 1.0)
}

fn ease_out_cubic(t: f32) -> f32 {
    let x = clamp(t, 0.0, 1.0);
    1.0 - (1.0 - x).powi(3)
}

fn ease_in_out_cubic(t: f32) -> f32 {
    let x = clamp(t, 0.0, 1.0);
    if x < 0.5 {
        4.0 * x * x * x
    } else {
        1.0 - (-2.0 * x + 2.0).powi(3) / 2.0
    }
}

fn ease_out_back(t: f32) -> f32 {
    let x = clamp(t, 0.0, 1.0);
    let c1 = 1.45;
    let c3 = c1 + 1.0;
    1.0 + c3 * (x - 1.0).powi(3) + c1 * (x - 1.0).powi(2)
}

fn quad_point(p0: (f32, f32), ctrl: (f32, f32), p1: (f32, f32), u: f32) -> (f32, f32) {
    let m = 1.0 - u;
    (
        m * m * p0.0 + 2.0 * m * u * ctrl.0 + u * u * p1.0,
        m * m * p0.1 + 2.0 * m * u * ctrl.1 + u * u * p1.1,
    )
}

fn quad_tangent(p0: (f32, f32), ctrl: (f32, f32), p1: (f32, f32), u: f32) -> (f32, f32) {
    (
        2.0 * (1.0 - u) * (ctrl.0 - p0.0) + 2.0 * u * (p1.0 - ctrl.0),
        2.0 * (1.0 - u) * (ctrl.1 - p0.1) + 2.0 * u * (p1.1 - ctrl.1),
    )
}

fn quad_segment_path(p0: (f32, f32), ctrl: (f32, f32), p1: (f32, f32), start_u: f32, end_u: f32) -> String {
    if end_u - start_u <= 0.001 {
        return String::new();
    }
    let steps = 28;
    let mut d = String::with_capacity(steps * 18);
    for i in 0..=steps {
        let u = lerp(start_u, end_u, i as f32 / steps as f32);
        let (x, y) = quad_point(p0, ctrl, p1, u);
        if i == 0 {
            d.push_str(&format!("M {x:.2} {y:.2}"));
        } else {
            d.push_str(&format!(" L {x:.2} {y:.2}"));
        }
    }
    d
}

fn render_mascot<'a>(
    media: &'a BananaEmailBannerMedia,
    id_prefix: &str,
    size: f32,
    gx: f32,
    gy: f32,
) -> Svgr<'a> {
    let clip_id = format!("{id_prefix}-tile");
    let eye_mask_id = format!("{id_prefix}-eyes");
    let radius = size * 0.225;
    let step = size / 16.0;
    let px = gx * step;
    let py = gy * step;

    fframes::svgr!(
        <g>
            <defs>
                <clipPath id={clip_id.clone()}>
                    <rect x="0" y="0" width={size} height={size} rx={radius} ry={radius} />
                </clipPath>
                <mask id={eye_mask_id.clone()} maskUnits="userSpaceOnUse" x="0" y="0" width={size} height={size}>
                    <image href={media.gaze_mask_png.href()} x="0" y="0" width={size} height={size} />
                </mask>
            </defs>
            <g clip-path={format!("url(#{clip_id})")}>
                <rect x="0" y="0" width={size} height={size} fill="#ffd84a" />
                <image href={media.gaze_face_png.href()} x="0" y="0" width={size} height={size} />
                <g mask={format!("url(#{eye_mask_id})")}>
                    <image
                        href={media.gaze_pupils_png.href()}
                        x={px}
                        y={py}
                        width={size}
                        height={size}
                    />
                </g>
            </g>
        </g>
    )
}

fn render_hatched_busy<'a>(x: f32, y: f32, w: f32, h: f32, clip_id: &str) -> Svgr<'a> {
    let stripes: Vec<Svgr<'a>> = (-2..28)
        .map(|i| {
            let sx = x + i as f32 * 8.0;
            fframes::svgr!(
                <line
                    x1={sx}
                    y1={y + h}
                    x2={sx + 8.0}
                    y2={y + h - 8.0}
                    stroke="#efc541"
                    stroke-width="3.2"
                />
            )
        })
        .collect();

    fframes::svgr!(
        <g>
            <defs>
                <clipPath id={clip_id.to_owned()}>
                    <rect x={x} y={y + h - 6.0} width={w} height="6" rx="2" />
                </clipPath>
            </defs>
            <rect x={x} y={y + 2.0} width={w} height={h} rx="6" fill="#221d38" opacity="0.08" />
            <rect x={x} y={y} width={w} height={h} rx="6" fill="#ffe07a" stroke="#d3a820" stroke-width="1.5" />
            <g clip-path={format!("url(#{clip_id})")}>{stripes}</g>
            <text x={x + 10.0} y={y + 28.0} font-family={FONT} font-size="12.5" font-weight="700" fill="#221d38">
                "Busy"
            </text>
        </g>
    )
}

fn render_banana_scene<'a>(
    media: &'a BananaEmailBannerMedia,
    frame: Frame,
    width: usize,
    height: usize,
    is_header: bool,
) -> Svgr<'a> {
    let total_frames = (DURATION_SECONDS * 60.0) as f32;
    let progress = (frame.index as f32) / total_frames;
    let t = progress * DURATION_SECONDS;
    let phase = progress * 2.0 * PI;

    let w = width as f32;
    let h = height as f32;
    let bg_scale = 1.0 + 0.008 * phase.sin();
    let bleed = 36.0;
    let rooms_w = w + bleed * 2.0;
    let rooms_h = h + bleed * 2.0;
    let col_w = rooms_w / 3.0;
    let div_w = if is_header { 20.0 } else { 16.0 };

    let (win_scale, win_x, win_y) = if is_header {
        (2.0_f32, (w - 700.0 * 2.0) * 0.5, 236.0_f32)
    } else {
        let s = 3.72_f32;
        (s, (w - 700.0 * s) * 0.5, (h - 426.0 * s) * 0.5)
    };

    let reset_progress = ease_in_out_cubic(span(t, 13.75, 14.85));

    let req_enter = ease_out_cubic(span(t, 0.08, 0.52));
    let req_opacity = 0.35 + 0.65 * req_enter;
    let req_y_offset = (1.0 - req_enter) * -6.0;
    let req_focus = clamp(
        ease_out_cubic(span(t, 0.72, 1.02)) - ease_out_cubic(span(t, 1.75, 2.05)),
        0.0,
        1.0,
    );

    let check_glow = clamp(
        ease_out_cubic(span(t, 2.75, 3.10)) - ease_out_cubic(span(t, 4.35, 4.75)),
        0.0,
        1.0,
    );

    let reply_in = ease_out_back(span(t, 5.35, 5.85));
    let reply_out = ease_in_out_cubic(span(t, 13.70, 14.35));
    let reply_vis = clamp(span(t, 5.35, 5.65) * (1.0 - reply_out), 0.0, 1.0);
    let reply_dy = (1.0 - clamp(reply_in, 0.0, 1.2)) * 12.0 + reply_out * 10.0;

    let draft_focus = clamp(
        ease_out_cubic(span(t, 5.45, 5.80)) - ease_out_cubic(span(t, 8.65, 8.95)),
        0.0,
        1.0,
    );
    let sent_pulse = clamp(
        ease_out_cubic(span(t, 8.70, 8.95)) - ease_out_cubic(span(t, 9.50, 9.90)),
        0.0,
        1.0,
    );

    let type_progress = span(t, 5.65, 6.85);
    let char_count = (type_progress * REPLY_BODY.len() as f32).round() as usize;
    let typed_slice = &REPLY_BODY[..char_count.min(REPLY_BODY.len())];
    let is_typing = (5.65..7.05).contains(&t);
    let blink_on = ((t * 4.0).floor() as i32) % 2 == 0;
    let caret_x = 26.0 + char_count as f32 * 7.8;

    let is_sent = (8.70..14.35).contains(&t);
    let badge_label = if is_sent { "Reply sent" } else { "Drafted on Mac" };
    let badge_bg = if is_sent { "#d8f2e4" } else { "#fff0c6" };
    let badge_fg = if is_sent { "#215437" } else { "#6b4d08" };
    let badge_w = if is_sent { 76.0 } else { 102.0 };

    let reply_note = if (11.75..14.35).contains(&t) {
        "Design review moved to 2 PM"
    } else if is_sent {
        "Confirmed for 2 PM"
    } else {
        "2 PM is open across 3 calendars"
    };

    let cursor_move = ease_out_cubic(span(t, 7.35, 8.05));
    let cursor_fade_out = span(t, 8.55, 8.80);
    let cursor_alpha = clamp(span(t, 7.35, 7.60) * (1.0 - cursor_fade_out), 0.0, 1.0);
    let press_amt = clamp(
        ease_in_out_cubic(span(t, 8.15, 8.38)) - ease_in_out_cubic(span(t, 8.38, 8.62)),
        0.0,
        1.0,
    );
    let sent_pop = ease_out_back(span(t, 8.70, 9.05));

    let slide_dist = 136.0;
    let work_move = clamp(ease_in_out_cubic(span(t, 10.65, 11.40)) - reset_progress, 0.0, 1.0);
    let personal_move = clamp(ease_in_out_cubic(span(t, 11.05, 11.78)) - reset_progress, 0.0, 1.0);
    let studio_move = clamp(ease_in_out_cubic(span(t, 11.20, 11.92)) - reset_progress, 0.0, 1.0);

    let status_text = if (11.85..14.2).contains(&t) {
        "All 3 calendars synced"
    } else if (8.70..11.85).contains(&t) {
        "Updating calendars"
    } else if (5.35..8.70).contains(&t) {
        "Local reply ready"
    } else if (2.75..5.35).contains(&t) {
        "Checking availability"
    } else {
        "Email · Calendar"
    };
    let pill_w = 24.0 + status_text.len() as f32 * 6.8;

    let (gx, gy) = if t < 1.8 {
        let a = ease_in_out_cubic(span(t, 0.25, 0.65));
        (lerp(0.0, 0.4, a), lerp(0.0, 0.9, a))
    } else if t < 4.5 {
        let a = ease_in_out_cubic(span(t, 1.8, 2.35));
        (lerp(0.4, 1.0, a), lerp(0.9, 0.55, a))
    } else if t < 8.9 {
        let a = ease_in_out_cubic(span(t, 4.5, 5.2));
        (lerp(1.0, 0.45, a), lerp(0.55, 1.0, a))
    } else if t < 12.1 {
        let a = ease_in_out_cubic(span(t, 9.6, 10.5));
        (lerp(0.45, 1.0, a), lerp(1.0, 0.7, a))
    } else if t < 13.8 {
        let a = ease_in_out_cubic(span(t, 12.1, 12.6));
        (lerp(1.0, 0.0, a), lerp(0.7, 0.0, a))
    } else {
        (0.0, 0.0)
    };
    let happy_bounce = (span(t, 12.0, 12.55) * PI).sin() * -3.5;

    let chrome_mascot = render_mascot(media, "chrome", 32.0, gx, gy);

    let active_hop = HOPS.iter().find(|hop| t >= hop.start && t <= hop.end);
    let bridge_layer = if let Some(hop) = active_hop {
        let dur = hop.end - hop.start;
        let u_raw = clamp((t - hop.start) / dur, 0.0, 1.0);
        let head = ease_in_out_cubic(clamp(u_raw / 0.84, 0.0, 1.0));
        let erase = clamp((u_raw - 0.24) / 0.72, 0.0, 1.0);

        let halo_tail = clamp(erase - 0.18, 0.0, head);
        let warm_tail = clamp(erase - 0.10, 0.0, head);
        let core_tail = clamp(erase, 0.0, head);

        let halo_d = quad_segment_path(hop.p0, hop.ctrl, hop.p1, halo_tail, head);
        let warm_d = quad_segment_path(hop.p0, hop.ctrl, hop.p1, warm_tail, head);
        let core_d = quad_segment_path(hop.p0, hop.ctrl, hop.p1, core_tail, head);

        let halo_op = clamp((head - halo_tail) * 32.0, 0.0, 0.34);
        let warm_op = clamp((head - warm_tail) * 32.0, 0.0, 0.58);
        let core_op = clamp((head - core_tail) * 32.0, 0.0, 0.94);

        let (tx, ty) = quad_point(hop.p0, hop.ctrl, hop.p1, head);
        let (dx, dy) = quad_tangent(hop.p0, hop.ctrl, hop.p1, head);
        let mag = (dx * dx + dy * dy).sqrt().max(1.0);
        let nx = dx / mag;
        let ny = dy / mag;
        let alpha = clamp(span(u_raw, 0.0, 0.10).min(1.0 - span(u_raw, 0.84, 0.98)), 0.0, 1.0);
        let tilt = clamp(nx * 9.0, -9.0, 9.0);
        let scale = 0.88 + 0.14 * (u_raw * PI).sin();
        let traveler_mascot = render_mascot(media, "traveler", 50.0, nx * 1.15, ny * 1.15);

        fframes::svgr!(
            <g>
                <path d={halo_d} fill="none" stroke="#ffc639" stroke-width="9" stroke-linecap="round" opacity={halo_op} />
                <path d={warm_d} fill="none" stroke="#e6a315" stroke-width="5" stroke-linecap="round" opacity={warm_op} />
                <path d={core_d} fill="none" stroke="#ffe792" stroke-width="2.4" stroke-linecap="round" opacity={core_op} />
                <g
                    opacity={alpha}
                    transform={format!("translate({:.2} {:.2}) rotate({:.2}) scale({:.3}) translate(-25 -25)", tx, ty, tilt, scale)}
                >
                    <rect x="0" y="3" width="50" height="50" rx="11.2" fill="#221d38" opacity="0.22" />
                    {traveler_mascot}
                </g>
            </g>
        )
    } else {
        Svgr::empty()
    };

    let reply_ring = if sent_pulse > 0.01 {
        fframes::svgr!(
            <rect
                x="13"
                y="233"
                width="286"
                height="136"
                rx="8"
                fill="none"
                stroke="#59b385"
                stroke-width={2.6 * sent_pulse}
                opacity={sent_pulse}
            />
        )
    } else if draft_focus > 0.01 {
        fframes::svgr!(
            <rect
                x="13"
                y="233"
                width="286"
                height="136"
                rx="8"
                fill="none"
                stroke="#edb636"
                stroke-width={2.6 * draft_focus}
                opacity={draft_focus}
            />
        )
    } else {
        Svgr::empty()
    };

    let caret_el = if is_typing && blink_on {
        fframes::svgr!(<rect x={caret_x} y="274" width="2" height="14" fill="#221d38" />)
    } else {
        Svgr::empty()
    };

    let send_area = if is_sent {
        fframes::svgr!(
            <g transform={format!("translate(262 346) scale({:.3}) translate(-262 -346)", 0.75 + 0.25 * sent_pop)}>
                <path d="M 241 346 L 244.5 349.5 L 251 342" fill="none" stroke="#215437" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" />
                <text x="286" y="350" font-family={FONT} font-size="12" font-weight="700" fill="#215437" text-anchor="end">
                    "Sent"
                </text>
            </g>
        )
    } else {
        let bx = 232.0 + press_amt * 1.5;
        let by = 333.0 + press_amt * 1.5;
        let shadow_off = 2.0 - press_amt * 1.5;
        let cx = 266.0 + (1.0 - cursor_move) * 28.0;
        let cy = 345.0 + (1.0 - cursor_move) * 24.0 + press_amt * 2.0;
        fframes::svgr!(
            <g>
                <rect x={bx + shadow_off} y={by + shadow_off} width="54" height="24" rx="5" fill="#221d38" />
                <rect x={bx} y={by} width="54" height="24" rx="5" fill="#ffd84a" stroke="#221d38" stroke-width="1.5" />
                <text x={bx + 27.0} y={by + 16.0} font-family={FONT} font-size="12" font-weight="700" fill="#221d38" text-anchor="middle">
                    "Send"
                </text>
                <g opacity={cursor_alpha} transform={format!("translate({:.2} {:.2}) scale({:.3})", cx, cy, 1.0 - press_amt * 0.08)}>
                    <path d="M2 2v18l4-4 3 7 4-2-3-6h7z" fill="#ffffff" stroke="#221d38" stroke-width="1.8" stroke-linejoin="round" />
                </g>
            </g>
        )
    };

    let busy_personal = render_hatched_busy(422.0 + personal_move * slide_dist, 240.0, 124.0, 46.0, "hatch-personal");
    let busy_studio = render_hatched_busy(422.0 + studio_move * slide_dist, 314.0, 124.0, 46.0, "hatch-studio");

    let header_scrim = if is_header {
        fframes::svgr!(
            <rect x="0" y="0" width={w} height={h} fill="url(#bottom-scrim)" />
        )
    } else {
        Svgr::empty()
    };

    fframes::svgr!(
        <svg xmlns="http://www.w3.org/2000/svg" viewBox={format!("0 0 {width} {height}")} width={width} height={height}>
            <defs>
                <radialGradient id="atmo" cx="50%" cy={if is_header { "38%" } else { "48%" }} r="65%">
                    <stop offset="0%" stop-color="#fbf6ea" stop-opacity="0.46" />
                    <stop offset="58%" stop-color="#fbf6ea" stop-opacity="0.14" />
                    <stop offset="100%" stop-color="#221d38" stop-opacity="0.20" />
                </radialGradient>
                <linearGradient id="bottom-scrim" x1="0" y1="0" x2="0" y2="1">
                    <stop offset="0%" stop-color="#221d38" stop-opacity="0.08" />
                    <stop offset="18%" stop-color="#221d38" stop-opacity="0" />
                    <stop offset="68%" stop-color="#221d38" stop-opacity="0" />
                    <stop offset="100%" stop-color="#221d38" stop-opacity="0.26" />
                </linearGradient>
                <clipPath id="window-clip">
                    <rect x="0" y="0" width="700" height="426" rx="14" ry="14" />
                </clipPath>
            </defs>

            <rect x="0" y="0" width={w} height={h} fill="#d6cdeb" />

            <g transform={format!("translate({:.2} {:.2}) scale({:.5}) translate({:.2} {:.2})", w * 0.5, h * 0.5, bg_scale, -w * 0.5, -h * 0.5)}>
                <image href={media.room_work_png.href()} x={-bleed} y={-bleed} width={col_w} height={rooms_h} preserveAspectRatio="xMidYMid slice" />
                <image href={media.room_personal_png.href()} x={-bleed + col_w} y={-bleed} width={col_w} height={rooms_h} preserveAspectRatio="xMidYMid slice" />
                <image href={media.room_studio_png.href()} x={-bleed + col_w * 2.0} y={-bleed} width={col_w} height={rooms_h} preserveAspectRatio="xMidYMid slice" />
                <rect x={-bleed + col_w - div_w * 0.5} y={-bleed} width={div_w} height={rooms_h} fill="#c8bfe3" />
                <rect x={-bleed + col_w * 2.0 - div_w * 0.5} y={-bleed} width={div_w} height={rooms_h} fill="#c8bfe3" />
            </g>

            <rect x="0" y="0" width={w} height={h} fill="url(#atmo)" />
            {header_scrim}

            <g transform={format!("translate({:.2} {:.2}) scale({:.3})", win_x, win_y, win_scale)}>
                <rect x="-4" y="-4" width="708" height="434" rx="17" fill="#fffaf2" opacity="0.88" />
                <rect x="0" y="12" width="700" height="426" rx="14" fill="#221d38" opacity="0.18" />

                <g clip-path="url(#window-clip)">
                    <rect x="0" y="0" width="700" height="426" fill="#fffaf2" />
                    <rect x="0" y="0" width="700" height="48" fill="#fff0c6" />
                    <line x1="0" y1="48" x2="700" y2="48" stroke="#dfd1c0" stroke-width="2" />

                    <g transform={format!("translate(14 {:.2})", 8.0 + happy_bounce)}>
                        {chrome_mascot}
                    </g>
                    <text x="56" y="30" font-family={FONT} font-size="16" font-weight="700" fill="#221d38">
                        "Banana"
                    </text>

                    <rect x={686.0 - pill_w} y="12" width={pill_w} height="24" rx="12" fill="#fffaf2" opacity="0.92" stroke="#d9c496" stroke-width="1" />
                    <circle cx={686.0 - pill_w + 12.0} cy="24" r="3.5" fill="#4b977e" />
                    <text x={686.0 - pill_w + 21.0} y="28" font-family={FONT} font-size="10.5" font-weight="700" fill="#534b65">
                        {status_text}
                    </text>

                    <rect x="0" y="48" width="312" height="378" fill="#fff7f5" />
                    <rect x="312" y="48" width="388" height="378" fill="#faf6ff" />
                    <rect x="0" y="48" width="312" height="34" fill="#f6d6dc" />
                    <rect x="312" y="48" width="388" height="34" fill="#e3daf6" />
                    <line x1="312" y1="48" x2="312" y2="426" stroke="#d5c5db" stroke-width="1.5" />
                    <line x1="0" y1="82" x2="700" y2="82" stroke="#6d5371" stroke-opacity="0.14" stroke-width="1" />

                    <text x="14" y="70" font-family={FONT} font-size="13" font-weight="700" fill="#221d38">"Email"</text>
                    <text x="298" y="70" font-family={FONT} font-size="11" font-weight="400" fill="#534b65" text-anchor="end">"Inbox"</text>
                    <text x="326" y="70" font-family={FONT} font-size="13" font-weight="700" fill="#221d38">"Calendar"</text>
                    <text x="686" y="70" font-family={FONT} font-size="11" font-weight="400" fill="#534b65" text-anchor="end">"Monday · 3 calendars"</text>

                    <text x="14" y="114" font-family={FONT} font-size="18" font-weight="700" fill="#221d38">"Design review"</text>

                    <g opacity={req_opacity} transform={Transform::translate(0.0, req_y_offset)}>
                        <rect x="13" y="128" width="286" height="92" rx="8" fill="#fffdf8" stroke="#e6ced4" stroke-width="1.5" />
                        <rect x="13" y="128" width="286" height="92" rx="8" fill="none" stroke="#edb636" stroke-width={2.6 * req_focus} opacity={req_focus} />
                        <circle cx="35" cy="151" r="11.5" fill="#ffdc79" />
                        <text x="35" y="155" font-family={FONT} font-size="9.5" font-weight="700" fill="#221d38" text-anchor="middle">"NH"</text>
                        <text x="54" y="155" font-family={FONT} font-size="12" font-weight="700" fill="#221d38">"Noor Haddad"</text>
                        <text x="24" y="182" font-family={FONT} font-size="12.5" font-weight="400" fill="#221d38">"Can we move the review"</text>
                        <text x="24" y="201" font-family={FONT} font-size="12.5" font-weight="400" fill="#221d38">"to 2 PM?"</text>
                    </g>

                    <g opacity={reply_vis} transform={Transform::translate(0.0, reply_dy)}>
                        <rect x="13" y="233" width="286" height="136" rx="8" fill="#fffdf8" stroke="#e6ced4" stroke-width="1.5" />
                        {reply_ring}
                        <circle cx="35" cy="255" r="11.5" fill="#e3daf6" />
                        <text x="35" y="259" font-family={FONT} font-size="10" font-weight="700" fill="#221d38" text-anchor="middle">"Y"</text>
                        <text x="54" y="259" font-family={FONT} font-size="12" font-weight="700" fill="#221d38">"You"</text>
                        <rect x={288.0 - badge_w} y="245" width={badge_w} height="19" rx="9.5" fill={badge_bg} />
                        <text x={288.0 - badge_w * 0.5} y="258" font-family={FONT} font-size="9.5" font-weight="700" fill={badge_fg} text-anchor="middle">
                            {badge_label}
                        </text>
                        <text x="24" y="286" font-family={FONT} font-size="12.5" font-weight="400" fill="#221d38">
                            {typed_slice}
                        </text>
                        {caret_el}
                        <text x="24" y="349" font-family={FONT} font-size="10" font-weight="400" fill="#625a78">
                            {reply_note}
                        </text>
                        {send_area}
                    </g>

                    <rect x="552" y="126" width="136" height="24" rx="6" fill="#ffedac" opacity={check_glow} />
                    <text x="484" y="142" font-family={FONT} font-size="12" font-weight="700" fill="#514763" text-anchor="middle">"1 PM"</text>
                    <text x={620.0 - 20.0 * check_glow} y="142" font-family={FONT} font-size="12" font-weight="700" fill="#514763" text-anchor="middle">"2 PM"</text>
                    <g opacity={check_glow}>
                        <rect x="642" y="130" width="42" height="16" rx="8" fill="#c8eddf" />
                        <text x="663" y="141.5" font-family={FONT} font-size="9.5" font-weight="700" fill="#1f5c45" text-anchor="middle">"Open"</text>
                    </g>

                    <rect x="552" y="156" width="136" height="222" fill="#fff5d6" opacity={0.95 * check_glow} />

                    <line x1="326" y1="156" x2="688" y2="156" stroke="#e0d7db" stroke-width="1" />
                    <line x1="326" y1="230" x2="688" y2="230" stroke="#e0d7db" stroke-width="1" />
                    <line x1="326" y1="304" x2="688" y2="304" stroke="#e0d7db" stroke-width="1" />
                    <line x1="326" y1="378" x2="688" y2="378" stroke="#e0d7db" stroke-width="1" />
                    <line x1="416" y1="156" x2="416" y2="378" stroke="#e0d7db" stroke-width="1" />
                    <line x1="552" y1="156" x2="552" y2="378" stroke="#e0d7db" stroke-width="1" />
                    <line x1="688" y1="156" x2="688" y2="378" stroke="#e0d7db" stroke-width="1" />

                    <circle cx="332" cy="193" r="3.8" fill="#4b977e" />
                    <text x="342" y="197" font-family={FONT} font-size="12" font-weight="700" fill="#221d38">"Work"</text>
                    <circle cx="332" cy="267" r="3.8" fill="#c76b89" />
                    <text x="342" y="271" font-family={FONT} font-size="12" font-weight="700" fill="#221d38">"Personal"</text>
                    <circle cx="332" cy="341" r="3.8" fill="#9070b4" />
                    <text x="342" y="345" font-family={FONT} font-size="12" font-weight="700" fill="#221d38">"Studio"</text>

                    <rect x="422" y="170" width="124" height="46" rx="6" fill="none" stroke="#a89bb0" stroke-width="1.5" stroke-dasharray="5 4" opacity={0.78 * work_move} />
                    <rect x="422" y="240" width="124" height="46" rx="6" fill="none" stroke="#a89bb0" stroke-width="1.5" stroke-dasharray="5 4" opacity={0.78 * personal_move} />
                    <rect x="422" y="314" width="124" height="46" rx="6" fill="none" stroke="#a89bb0" stroke-width="1.5" stroke-dasharray="5 4" opacity={0.78 * studio_move} />

                    <g>
                        <rect x={422.0 + work_move * slide_dist} y="172" width="124" height="46" rx="6" fill="#221d38" opacity="0.08" />
                        <rect x={422.0 + work_move * slide_dist} y="170" width="124" height="46" rx="6" fill="#c8eddf" stroke="#6bb29c" stroke-width="1.5" />
                        <text x={432.0 + work_move * slide_dist} y="197" font-family={FONT} font-size="12" font-weight="700" fill="#221d38">
                            "Design review"
                        </text>
                    </g>

                    {busy_personal}
                    {busy_studio}
                    {bridge_layer}
                </g>

                <rect x="0" y="0" width="700" height="426" rx="14" fill="none" stroke="#221d38" stroke-width="2" />
            </g>
        </svg>
    )
}

#[derive(Debug)]
pub struct HeaderBannerVideo<'a> {
    pub media: &'a BananaEmailBannerMedia,
}

impl Video for HeaderBannerVideo<'_> {
    const FPS: usize = 60;
    const WIDTH: usize = HEADER_WIDTH;
    const HEIGHT: usize = HEADER_HEIGHT;
    const BACKGROUND_COLOR: Color = Color::WHITE;

    fn duration(&self) -> Duration<'_> {
        Duration::Seconds(DURATION_SECONDS)
    }

    fn audio(&self) -> AudioMap<'_> {
        AudioMap::none()
    }

    fn render_frame<'a>(&'a self, frame: Frame, _ctx: &FFramesContext<'a, '_>) -> Svgr<'a> {
        render_banana_scene(self.media, frame, HEADER_WIDTH, HEADER_HEIGHT, true)
    }
}

#[derive(Debug)]
pub struct SearchBannerVideo<'a> {
    pub media: &'a BananaEmailBannerMedia,
}

impl Video for SearchBannerVideo<'_> {
    const FPS: usize = 60;
    const WIDTH: usize = SEARCH_WIDTH;
    const HEIGHT: usize = SEARCH_HEIGHT;
    const BACKGROUND_COLOR: Color = Color::WHITE;

    fn duration(&self) -> Duration<'_> {
        Duration::Seconds(DURATION_SECONDS)
    }

    fn audio(&self) -> AudioMap<'_> {
        AudioMap::none()
    }

    fn render_frame<'a>(&'a self, frame: Frame, _ctx: &FFramesContext<'a, '_>) -> Svgr<'a> {
        render_banana_scene(self.media, frame, SEARCH_WIDTH, SEARCH_HEIGHT, false)
    }
}
