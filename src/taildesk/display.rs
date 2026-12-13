use base::message_proto::{PeerInfo, SupportedResolutions, SwitchDisplay};
use serde_derive::Deserialize;
use std::time::{Duration, Instant};

#[derive(Deserialize)]
pub(super) struct Viewport {
    pub display: i32,
    width: f64,
    height: f64,
    dpr: f64,
}

type Size = (i32, i32);

struct Screen {
    name: String,
    pixels: Size,
    scale: f64,
    online: bool,
    modes: Vec<Size>,
    pending: Option<(Size, Instant)>,
}

#[derive(Default)]
pub(super) struct Displays(Vec<Screen>);

fn modes(list: Option<&SupportedResolutions>) -> Vec<Size> {
    list.into_iter()
        .flat_map(|l| &l.resolutions)
        .filter(|r| r.width > 0 && r.height > 0)
        .map(|r| (r.width, r.height))
        .collect()
}

impl Displays {
    pub(super) fn update(&mut self, info: &PeerInfo) {
        // A hotplug PeerInfo has no mode list and current_display is a placeholder.
        // Keep modes only for the same online monitor at the same index.
        let mut screens = Vec::with_capacity(info.displays.len());
        for (index, d) in info.displays.iter().enumerate() {
            let scale = if d.scale > 0.0 && d.scale.is_finite() { d.scale } else { 1.0 };
            let previous = self.0.get_mut(index).filter(|s| {
                s.online && d.online && !s.name.is_empty() && s.name == d.name
            });
            let pending = previous.as_ref().and_then(|s| s.pending);
            let list = if info.current_display == index as i32 && info.resolutions.is_some() {
                modes(info.resolutions.as_ref())
            } else {
                previous.map(|s| std::mem::take(&mut s.modes)).unwrap_or_default()
            };
            screens.push(Screen {
                name: d.name.clone(),
                pixels: (d.width, d.height),
                scale,
                online: d.online,
                modes: list,
                pending,
            });
        }
        self.0 = screens;
    }

    // Report whether this confirms an automatic fit so the caller can preserve
    // a manually saved resolution across viewport changes.
    pub(super) fn switch(&mut self, display: &SwitchDisplay) -> bool {
        if let Some(screen) = self.0.get_mut(display.display as usize) {
            screen.pixels = (display.width, display.height);
            screen.modes = modes(display.resolutions.as_ref());
            return screen.pending.take().is_some_and(|(size, at)| {
                size == screen.current_mode() && at.elapsed() < Duration::from_secs(15)
            });
        }
        false
    }

    pub(super) fn fit(&mut self, view: &Viewport) -> Option<Size> {
        let screen = self.0.get_mut(view.display as usize)?;
        if !screen.online || screen.pixels.0 <= 0 || screen.pixels.1 <= 0 {
            return None;
        }
        // Windows modes are pixels. macOS advertises logical modes and applies
        // the HiDPI variant preferentially. Use the peer scale, never local DPR twice.
        let width = view.width * view.dpr / screen.scale;
        let height = view.height * view.dpr / screen.scale;
        if view.dpr <= 0.0 || !width.is_finite() || !height.is_finite() || width < 1.0 || height < 1.0 {
            return None;
        }
        // Penalize non-uniform scaling more than a small uniform resize.
        let cost = |&(w, h): &Size| {
            let x = (w as f64 / width).ln();
            let y = (h as f64 / height).ln();
            x.abs().max(y.abs()) + 2.0 * (x - y).abs()
        };
        let size = screen.modes.iter().copied().min_by(|a, b| {
            cost(a).total_cmp(&cost(b)).then_with(|| b.cmp(a))
        })?;
        if screen.current_mode() == size || screen.pending.is_some_and(|(last, at)| {
            last == size && at.elapsed() < Duration::from_secs(2)
        }) {
            return None;
        }
        screen.pending = Some((size, Instant::now()));
        Some(size)
    }
}

impl Screen {
    fn current_mode(&self) -> Size {
        (
            (self.pixels.0 as f64 / self.scale).round() as i32,
            (self.pixels.1 as f64 / self.scale).round() as i32,
        )
    }
}
