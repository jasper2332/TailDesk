//! Session-owned state shared by the media worker, status timer and UI commands.
//! A reconnect installs a fresh engine. A late producer retains only its old round.
#[path = "display.rs"]
mod display;
#[path = "profile.rs"]
mod profile;
#[path = "telemetry.rs"]
mod telemetry;

use base::message_proto::{PeerInfo, SwitchDisplay};
use std::sync::{Arc, Mutex};
use display::{Displays, Viewport};
use telemetry::{Presentation, Telemetry};

pub(crate) use telemetry::Sample;
pub(crate) use profile::{apply_profile, Profile, KEY};

#[derive(Clone, Default)]
pub(crate) struct TaildeskEngine {
    telemetry: Arc<Mutex<Telemetry>>,
    displays: Arc<Mutex<Displays>>,
}

#[derive(Debug, PartialEq)]
pub(crate) enum Action {
    ReleaseModifiers,
    Warmup,
    ChangeResolution(i32, i32, i32),
}

impl TaildeskEngine {
    pub fn command(&self, key: &str, value: &str) -> Option<Action> {
        match key {
            "taildesk-release-modifiers" if value == "1" => Some(Action::ReleaseModifiers),
            "taildesk-warmup" if value == "1" => Some(Action::Warmup),
            "taildesk-present" => {
                let receipt: Presentation = serde_json::from_str(value).ok()?;
                self.telemetry.lock().unwrap().present(receipt);
                None
            }
            "taildesk-fit-display" => {
                let target: Viewport = serde_json::from_str(value).ok()?;
                let (width, height) = self.displays.lock().unwrap().fit(&target)?;
                Some(Action::ChangeResolution(target.display, width, height))
            }
            _ => None,
        }
    }

    pub fn peer_info(&self, info: &PeerInfo) {
        self.displays.lock().unwrap().update(info);
    }

    pub fn switch_display(&self, display: &SwitchDisplay) -> bool {
        self.displays.lock().unwrap().switch(display)
    }

    pub fn record(&self, sample: Sample) {
        self.telemetry.lock().unwrap().record(sample);
    }

    pub fn quality(&self, network: &serde_json::Value, profile: Profile) -> String {
        let (sample, present_ms) = self.telemetry.lock().unwrap().take();
        sample.json(network, profile, present_ms)
    }

    pub fn set_viewer_profile(id: i32, name: &str) {
        profile::update(id, name);
    }

    pub fn remove_viewer(id: i32) {
        profile::remove(id);
    }

    pub fn active_profile() -> &'static str {
        profile::active_profile()
    }
}

#[cfg(test)]
#[path = "engine_tests.rs"]
mod tests;
