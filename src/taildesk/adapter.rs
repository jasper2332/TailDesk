//! Adapters to upstream primitives. No Flutter types, account or ID resolver here.
use super::engine::{apply_profile, Action, Profile, TaildeskEngine, KEY};
use super::tailnet;
use crate::{
    client::{Data, Interface, LoginConfigHandler},
    ui_session_interface::{InvokeUiSession, Session},
};
use base::message_proto::{Message, Misc, OptionMessage};
use hbb_common::{ResultType, Stream};

impl TaildeskEngine {
    pub fn transport(timeout: std::time::Duration) -> super::wire::SessionWire {
        super::wire::SessionWire::new(timeout)
    }

    pub fn begin_round<T: InvokeUiSession>(session: &Session<T>) -> Self {
        let engine = Self::default();
        session.lc.write().unwrap().engine = engine.clone();
        engine
    }

    pub fn set_common<T: InvokeUiSession>(session: &Session<T>, key: &str, value: &str) {
        if !session.is_default() {
            return;
        }
        let engine = {
            let lc = session.lc.read().unwrap();
            // Legacy change_resolution has no display index. Never let a fit for
            // another screen silently modify the active monitor on an old host.
            if key == "taildesk-fit-display"
                && !crate::common::is_support_multi_ui_session_num(lc.version)
            {
                return;
            }
            lc.engine.clone()
        };
        match engine.command(key, value) {
            Some(Action::ReleaseModifiers) => {
                let mut misc = Misc::new();
                misc.set_taildesk_release_modifiers(true);
                let mut message = Message::new();
                message.set_misc(misc);
                session.send(Data::Message(message));
            }
            Some(Action::Warmup) => tailnet::warmup_peer(&session.get_id()),
            Some(Action::ChangeResolution(display, width, height)) => {
                // Automatic viewport fits are transient, not a saved manual preference.
                session.do_change_resolution(display, width, height);
            }
            None => {}
        }
    }

    pub fn get_common<T: InvokeUiSession>(
        session: &Session<T>,
        key: &str,
        param: &str,
        submitted: impl FnOnce(usize) -> Option<u64>,
    ) -> Option<String> {
        match key {
            "taildesk-path" => Some(tailnet::path_snapshot(&session.get_id()).to_string()),
            "taildesk-frame" => submitted(param.parse().ok()?).map(|id| id.to_string()),
            _ => None,
        }
    }

    pub fn set_option<T: InvokeUiSession>(session: &Session<T>, key: &str, value: &str) -> bool {
        if key != KEY {
            return false;
        }
        let profile = if value.is_empty() {
            Some(Profile::default())
        } else {
            Profile::parse(value)
        };
        if let Some(profile) = profile.filter(|_| session.is_default()) {
            session.lc.write().unwrap()
                .set_option(KEY.to_owned(), profile.name().to_owned());
            session.update_supported_decodings();
        }
        true
    }

    fn profile(config: &LoginConfigHandler) -> Profile {
        Profile::parse(&config.get_option(KEY)).unwrap_or_default()
    }

    pub fn configure(config: &LoginConfigHandler, msg: &mut OptionMessage) {
        let profile = Self::profile(config);
        apply_profile(profile, msg);
        *config.custom_fps.lock().unwrap() = Some(profile.fps() as usize);
    }

    pub fn status(&self, config: &LoginConfigHandler) -> String {
        self.quality(&tailnet::path_snapshot(config.get_id()), Self::profile(config))
    }

    pub fn validate_peer(peer: &str) -> ResultType<()> {
        tailnet::validate_peer(peer)
    }

    pub async fn connect(peer: &str, timeout_ms: u64) -> ResultType<Stream> {
        tailnet::connect_direct(peer, timeout_ms).await
    }

    pub async fn start() {
        tailnet::start().await;
    }

    pub fn connected(id: i32, peer: &str) {
        tailnet::register_remote_connection(id, peer);
    }

    pub fn disconnected(id: i32) {
        tailnet::unregister_remote_connection(id);
    }

    #[cfg(not(target_os = "android"))]
    pub async fn trusted_owner(peer: std::net::SocketAddr) -> bool {
        tailnet::is_trusted_tailnet_owner(peer).await
    }
}
