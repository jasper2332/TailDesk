use base::message_proto::{
    supported_decoding::PreferCodec, Chroma, ImageQuality, OptionMessage,
};

use std::{
    collections::BTreeMap,
    sync::{Mutex, OnceLock},
};

pub(crate) const KEY: &str = "taildesk-quality";

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum Profile {
    #[default]
    Office,
    Text,
    Smooth,
}

impl Profile {
    pub fn parse(value: &str) -> Option<Self> {
        match value {
            "smart_office" => Some(Self::Office),
            "text_ultra" => Some(Self::Text),
            "smooth" => Some(Self::Smooth),
            _ => None,
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::Office => "smart_office",
            Self::Text => "text_ultra",
            Self::Smooth => "smooth",
        }
    }

    pub fn fps(self) -> i32 {
        if self == Self::Text { 30 } else { 60 }
    }
}

// The upstream encoder is shared. A single viewer must not disable refinement
// for other viewers, or switch them all to a CPU-only codec.
fn shared_profile(peers: &BTreeMap<i32, Profile>) -> Profile {
    peers.values().copied().reduce(|a, b| if a == b { a } else { Profile::Office })
        .unwrap_or_default()
}

fn viewers() -> &'static Mutex<BTreeMap<i32, Profile>> {
    static VIEWERS: OnceLock<Mutex<BTreeMap<i32, Profile>>> = OnceLock::new();
    VIEWERS.get_or_init(Default::default)
}

pub(crate) fn update(id: i32, value: &str) {
    if let Some(p) = Profile::parse(value) {
        viewers().lock().unwrap().insert(id, p);
    }
}

pub(crate) fn remove(id: i32) {
    viewers().lock().unwrap().remove(&id);
}

pub(crate) fn active_profile() -> &'static str {
    shared_profile(&viewers().lock().unwrap()).name()
}

pub(crate) fn apply_profile(profile: Profile, option: &mut OptionMessage) {
    option.taildesk_profile = profile.name().to_owned();
    option.custom_fps = profile.fps();
    option.custom_image_quality = 0;
    option.image_quality = match profile {
        Profile::Text => ImageQuality::Best,
        Profile::Office => ImageQuality::Balanced,
        Profile::Smooth => ImageQuality::Low,
    }
    .into();
    if let Some(decoding) = option.supported_decoding.as_mut() {
        let text = profile == Profile::Text && decoding.ability_vp9 > 0;
        decoding.prefer = if text { PreferCodec::VP9 } else { PreferCodec::Auto }.into();
        decoding.prefer_chroma = if text { Chroma::I444 } else { Chroma::I420 }.into();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use base::message_proto::SupportedDecoding;

    #[test]
    fn taildesk_office_restores_color_and_fps_after_text() {
        let mut opt = OptionMessage::new();
        opt.supported_decoding = Some(SupportedDecoding { ability_vp9: 1, ..Default::default() }).into();
        apply_profile(Profile::Text, &mut opt);
        let dec = opt.supported_decoding.as_ref().unwrap();
        assert_eq!(dec.prefer.enum_value(), Ok(PreferCodec::VP9));
        assert_eq!(dec.prefer_chroma.enum_value(), Ok(Chroma::I444));
        apply_profile(Profile::Office, &mut opt);
        assert_eq!(opt.custom_fps, 60);
        assert_eq!(opt.supported_decoding.as_ref().unwrap().prefer_chroma.enum_value(), Ok(Chroma::I420));
    }

    #[test]
    fn taildesk_profiles_match_wire_options() {
        for p in [Profile::Office, Profile::Text, Profile::Smooth] {
            assert_eq!(Profile::parse(p.name()), Some(p));
        }
        assert_eq!(Profile::parse("legacy"), None);
        assert_eq!(Profile::default().fps(), 60);
        assert_eq!(Profile::Text.fps(), 30);
        assert_eq!(KEY, "taildesk-quality");
    }

    #[test]
    fn taildesk_shared_encoder_follows_live_viewers() {
        let mut peers = BTreeMap::new();
        assert_eq!(shared_profile(&peers), Profile::Office);
        peers.insert(3, Profile::Smooth);
        peers.insert(7, Profile::Text);
        assert_eq!(shared_profile(&peers), Profile::Office);
        peers.remove(&3);
        assert_eq!(shared_profile(&peers), Profile::Text);
        update(-700, "invalid");
        remove(-700);
        assert!(Profile::parse(active_profile()).is_some());
    }
}
