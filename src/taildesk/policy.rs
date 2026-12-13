use super::TaildeskEngine;
use base::config::keys;

impl TaildeskEngine {
    pub(crate) const fn allows_cloud() -> bool {
        !cfg!(feature = "tailnet")
    }

    pub(crate) fn visible_peer(id: &str) -> bool {
        #[cfg(feature = "tailnet")]
        return Self::validate_peer(id).is_ok();
        #[cfg(not(feature = "tailnet"))]
        {
            let _ = id;
            true
        }
    }

    pub(crate) fn hides_cloud_option(key: &str) -> bool {
        !TaildeskEngine::allows_cloud()
            && (key.starts_with("preset-address-book-")
                || matches!(
                    key,
                    "access_token"
                        | "user_info"
                        | "strategy_timestamp"
                        | "rendezvous-server"
                        | "rendezvous-servers"
                        | "rendezvous_server"
                        | "rendezvous_servers"
                        | "force-always-relay"
                        | "other-server-key"
                        | keys::OPTION_CUSTOM_RENDEZVOUS_SERVER
                        | keys::OPTION_RELAY_SERVER
                        | keys::OPTION_API_SERVER
                        | keys::OPTION_KEY
                        | keys::OPTION_ICE_SERVERS
                        | keys::OPTION_PRESET_DEVICE_USERNAME
                        | keys::OPTION_PRESET_DEVICE_NAME
                        | keys::OPTION_PRESET_NOTE
                        | keys::OPTION_PRESET_DEVICE_GROUP_NAME
                        | keys::OPTION_PRESET_USERNAME
                        | keys::OPTION_PRESET_STRATEGY_NAME
                        | keys::OPTION_SYNC_AB_WITH_RECENT_SESSIONS
                        | keys::OPTION_SYNC_AB_TAGS
                        | keys::OPTION_FLUTTER_CURRENT_AB_NAME
                        | keys::OPTION_AVATAR
                ))
    }

    pub(crate) fn accepts_login_target(peer: &str) -> bool {
        #[cfg(feature = "tailnet")]
        return Self::visible_peer(peer);
        #[cfg(not(feature = "tailnet"))]
        {
            crate::common::is_direct_ip_access(peer) || peer == hbb_common::config::Config::get_id()
        }
    }
}

#[cfg(all(test, feature = "tailnet"))]
mod tests {
    use super::*;

    #[test]
    fn taildesk_cannot_route_or_authenticate_by_legacy_id() {
        assert!(!TaildeskEngine::allows_cloud());
        for id in ["123456", "100.70.252.34/r", "123456@server", "example.org:21118", "127.0.0.1"] {
            assert!(!TaildeskEngine::visible_peer(id));
            assert!(!TaildeskEngine::accepts_login_target(id));
        }
        for id in ["100.70.252.34", "100.70.252.34:21118"] {
            assert!(TaildeskEngine::visible_peer(id));
            assert!(TaildeskEngine::accepts_login_target(id));
        }
        for option in ["other-server-key", "force-always-relay", "user_info", "access_token"] {
            assert!(TaildeskEngine::hides_cloud_option(option));
        }
        assert!(!TaildeskEngine::hides_cloud_option("taildesk-quality"));
    }
}
