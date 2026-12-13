use hbb_common::ResultType;
use serde::de::DeserializeOwned;
use serde_json::{Map, Value};

#[cfg(feature = "flutter")]
pub mod account;
pub mod downloader;
mod http_client;
pub mod record_upload;
pub mod sync;
pub use http_client::{
    create_http_client_async, create_http_client_async_with_url_strict,
    create_http_client_with_url, create_http_client_with_url_strict, get_url_for_tls,
};

pub(crate) const CLOUD_DISABLED: &str = "Cloud services are disabled in TailDesk";

pub(crate) fn require_cloud() -> ResultType<()> {
    if !crate::taildesk::TaildeskEngine::allows_cloud() {
        hbb_common::bail!("{}", CLOUD_DISABLED);
    }
    Ok(())
}

#[derive(Debug)]
pub enum HbbHttpResponse<T> {
    ErrorFormat,
    Error(String),
    DataTypeFormat,
    Data(T),
}

impl<T: DeserializeOwned> HbbHttpResponse<T> {
    pub fn parse(body: &str) -> ResultType<Self> {
        let map = serde_json::from_str::<Map<String, Value>>(body)?;
        if let Some(error) = map.get("error") {
            if let Some(err) = error.as_str() {
                Ok(Self::Error(err.to_owned()))
            } else {
                Ok(Self::ErrorFormat)
            }
        } else {
            match serde_json::from_value(Value::Object(map)) {
                Ok(v) => Ok(Self::Data(v)),
                Err(_) => Ok(Self::DataTypeFormat),
            }
        }
    }
}

#[cfg(all(test, feature = "tailnet"))]
mod tests {
    use super::*;

    #[test]
    fn taildesk_declines_cloud_jobs_before_creating_workers() {
        assert!(require_cloud().is_err());
        assert!(!record_upload::is_enable());
        #[cfg(not(target_os = "ios"))]
        {
            use hbb_common::tokio::sync::broadcast::error::TryRecvError;
            assert!(!sync::is_pro());
            // The host select loop still requires a live, idle channel.
            assert_eq!(sync::signal_receiver().try_recv(), Err(TryRecvError::Empty));
        }
        #[cfg(all(feature = "flutter", not(any(target_os = "android", target_os = "ios"))))]
        sync::register_switch_grant("ignored".into());
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn taildesk_oidc_returns_a_terminal_error_without_an_account_or_url() {
        use account::OidcSession;
        OidcSession::account_auth(String::new(), String::new(), String::new(), String::new(), false);
        let result = OidcSession::get_result();
        assert_eq!(result.failed_msg, CLOUD_DISABLED);
        assert!(result.url.is_none() && result.auth_body.is_none());
    }
}
