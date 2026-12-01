use std::net::{IpAddr, Ipv4Addr, SocketAddrV4};

use serde::Deserialize;

#[cfg(all(feature = "tailnet", not(target_os = "android")))]
use std::{io::ErrorKind, path::PathBuf};
#[cfg(feature = "tailnet")]
use std::{net::SocketAddr, time::Duration};

#[cfg(feature = "tailnet")]
use base::config::keys::OPTION_DIRECT_SERVER;
#[cfg(all(feature = "tailnet", not(target_os = "android")))]
use hbb_common::tokio::process::Command;
#[cfg(feature = "tailnet")]
use hbb_common::{
    config::{self, option2bool, Config},
    log,
    tokio::{self, net::TcpListener, time::Instant},
};

pub(crate) fn is_tailnet_ip(ip: IpAddr) -> bool {
    matches!(ip, IpAddr::V4(ip) if ip.octets()[0] == 100 && (64..=127).contains(&ip.octets()[1]))
}

pub(crate) fn validate_peer(peer: &str) -> hbb_common::ResultType<()> {
    let ip = peer.parse::<Ipv4Addr>().ok().or_else(|| {
        peer.parse::<SocketAddrV4>()
            .ok()
            .filter(|addr| addr.port() == 21118)
            .map(|addr| *addr.ip())
    });
    if ip.map_or(false, |ip| is_tailnet_ip(IpAddr::V4(ip))) {
        Ok(())
    } else {
        hbb_common::bail!("Enter a Tailscale IPv4 address in 100.64.0.0/10 (port 21118)")
    }
}

#[derive(Deserialize)]
struct Status {
    #[serde(rename = "BackendState")]
    backend_state: String,
    #[serde(rename = "Self")]
    self_node: Option<SelfNode>,
}

#[derive(Deserialize)]
struct SelfNode {
    #[serde(rename = "TailscaleIPs", default)]
    ips: Vec<String>,
}

fn status_ipv4(data: &[u8]) -> Result<Option<Ipv4Addr>, serde_json::Error> {
    let status: Status = serde_json::from_slice(data)?;
    if status.backend_state != "Running" {
        return Ok(None);
    }
    Ok(status.self_node.and_then(|node| {
        node.ips.into_iter().find_map(|ip| {
            ip.parse::<Ipv4Addr>()
                .ok()
                .filter(|ip| is_tailnet_ip(IpAddr::V4(*ip)))
        })
    }))
}

#[cfg(all(feature = "tailnet", not(target_os = "android")))]
fn cli_candidates() -> Vec<PathBuf> {
    let mut paths = Vec::new();
    #[cfg(target_os = "macos")]
    paths.extend([
        PathBuf::from("/Applications/Tailscale.app/Contents/MacOS/Tailscale"),
        PathBuf::from("/opt/homebrew/bin/tailscale"),
        PathBuf::from("/usr/local/bin/tailscale"),
    ]);
    #[cfg(target_os = "windows")]
    paths.push(
        std::env::var_os("ProgramFiles")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from(r"C:\Program Files"))
            .join("Tailscale")
            .join("tailscale.exe"),
    );
    paths.push(PathBuf::from("tailscale"));
    paths
}

#[cfg(all(feature = "tailnet", not(target_os = "android")))]
async fn local_ipv4() -> Option<Ipv4Addr> {
    for executable in cli_candidates() {
        let mut command = Command::new(executable);
        command.args(["status", "--json"]).kill_on_drop(true);
        #[cfg(target_os = "macos")]
        command.env("TAILSCALE_BE_CLI", "1");
        #[cfg(target_os = "windows")]
        command.creation_flags(0x08000000); // CREATE_NO_WINDOW
        match tokio::time::timeout(Duration::from_secs(3), command.output()).await {
            Ok(Ok(output)) if output.status.success() => match status_ipv4(&output.stdout) {
                Ok(ip) => return ip,
                Err(err) => {
                    hbb_common::throttled_log!(
                        Duration::from_secs(30),
                        warn,
                        "Invalid Tailscale status: {err}"
                    );
                    continue;
                }
            },
            Ok(Err(err)) if err.kind() == ErrorKind::NotFound => continue,
            Ok(Ok(_)) => {
                hbb_common::throttled_log!(
                    Duration::from_secs(30),
                    warn,
                    "Tailscale status command failed"
                );
                continue;
            }
            Ok(Err(err)) => {
                hbb_common::throttled_log!(
                    Duration::from_secs(30),
                    warn,
                    "Cannot run Tailscale: {err}"
                );
                continue;
            }
            Err(_) => {
                hbb_common::throttled_log!(
                    Duration::from_secs(30),
                    warn,
                    "Tailscale status command timed out"
                );
                continue;
            }
        }
    }
    hbb_common::throttled_log!(
        Duration::from_secs(30),
        warn,
        "Waiting for the Tailscale CLI to be installed"
    );
    None
}

#[cfg(any(target_os = "android", test))]
fn android_ipv4(address: &str) -> Option<Ipv4Addr> {
    address
        .parse::<Ipv4Addr>()
        .ok()
        .filter(|ip| is_tailnet_ip(IpAddr::V4(*ip)))
}

#[cfg(all(feature = "tailnet", target_os = "android"))]
async fn local_ipv4() -> Option<Ipv4Addr> {
    match tokio::task::spawn_blocking(|| {
        scrap::android::call_main_service_get_by_name("tailnet-ipv4")
    })
    .await
    {
        Ok(Ok(address)) => android_ipv4(&address),
        result => {
            hbb_common::throttled_log!(
                Duration::from_secs(30),
                warn,
                "Cannot read Android VPN address: {result:?}"
            );
            None
        }
    }
}

#[cfg(feature = "tailnet")]
pub(crate) async fn start() {
    if config::is_outgoing_only() {
        loop {
            hbb_common::sleep(1.).await;
        }
    }
    crate::server::check_zombie();
    scrap::codec::test_av1();
    direct_server(crate::server::new()).await;
}

#[cfg(all(feature = "tailnet", target_os = "windows"))]
fn bind_windows_listener(addr: SocketAddr) -> std::io::Result<TcpListener> {
    // The pinned Mio listener creates an inheritable socket on Windows.
    let listener = std::net::TcpListener::bind(addr)?;
    listener.set_nonblocking(true)?;
    TcpListener::from_std(listener)
}

#[cfg(feature = "tailnet")]
async fn direct_server(server: crate::server::ServerPtr) {
    let mut listener = None;
    let mut bound_addr = None;
    let mut local_ip = None;
    let mut next_check = Instant::now();
    loop {
        let service_stopped = option2bool("stop-service", &Config::get_option("stop-service"));
        if service_stopped {
            server.write().unwrap().close_connections();
        }
        let enabled = option2bool(
            OPTION_DIRECT_SERVER,
            &Config::get_option(OPTION_DIRECT_SERVER),
        ) && !service_stopped;
        if enabled && Instant::now() >= next_check {
            local_ip = local_ipv4().await;
            next_check = Instant::now() + Duration::from_secs(5);
        }
        #[cfg(target_os = "android")]
        if !service_stopped && (!enabled || local_ip.is_none()) {
            server.write().unwrap().close_connections();
        }
        let target = if enabled {
            local_ip.map(|ip| SocketAddr::new(IpAddr::V4(ip), 21118))
        } else {
            local_ip = None;
            next_check = Instant::now();
            None
        };
        if target != bound_addr {
            listener = None;
            bound_addr = None;
            if let Some(addr) = target {
                #[cfg(target_os = "windows")]
                let result = bind_windows_listener(addr);
                #[cfg(not(target_os = "windows"))]
                let result = TcpListener::bind(addr).await;
                match result {
                    Ok(socket) => {
                        listener = Some(socket);
                        bound_addr = Some(addr);
                        log::info!("Tailnet direct server listening on {addr}");
                    }
                    Err(err) => {
                        hbb_common::throttled_log!(
                            Duration::from_secs(30),
                            warn,
                            "Cannot listen on Tailscale address {addr}: {err}"
                        );
                    }
                }
            }
        }
        if let Some(socket) = listener.as_ref() {
            match tokio::time::timeout(Duration::from_secs(1), socket.accept()).await {
                Ok(Ok((stream, peer))) => {
                    if !is_tailnet_ip(peer.ip()) {
                        log::trace!("Rejected a direct connection outside the tailnet: {peer}");
                        continue;
                    }
                    let local_addr = match stream.local_addr() {
                        Ok(addr) => addr,
                        Err(err) => {
                            hbb_common::throttled_log!(
                                Duration::from_secs(30),
                                warn,
                                "Cannot read direct connection address: {err}"
                            );
                            continue;
                        }
                    };
                    if let Err(err) = stream.set_nodelay(true) {
                        log::trace!("Cannot enable TCP_NODELAY: {err}");
                    }
                    let server = server.clone();
                    tokio::spawn(async move {
                        if let Err(err) = crate::server::create_tcp_connection(
                            server,
                            hbb_common::Stream::from(stream, local_addr),
                            peer,
                            false,
                            crate::server::ConnectionMeta::default(),
                        )
                        .await
                        {
                            hbb_common::throttled_log!(
                                Duration::from_secs(30),
                                warn,
                                "Tailnet connection failed: {err}"
                            );
                        }
                    });
                }
                Ok(Err(err)) => {
                    hbb_common::throttled_log!(
                        Duration::from_secs(30),
                        warn,
                        "Tailnet listener failed: {err}"
                    );
                    listener = None;
                    bound_addr = None;
                }
                Err(_) => {}
            }
        } else {
            hbb_common::sleep(1.).await;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(all(feature = "tailnet", target_os = "windows"))]
    #[tokio::test(flavor = "current_thread")]
    async fn windows_listener_cannot_be_inherited() {
        use std::os::windows::io::AsRawSocket;
        use winapi::um::{handleapi::GetHandleInformation, winbase::HANDLE_FLAG_INHERIT};

        let listener = bind_windows_listener((Ipv4Addr::LOCALHOST, 0).into()).unwrap();
        let mut flags = 0;
        // Winsock socket handles are valid inputs to GetHandleInformation.
        let ok = unsafe { GetHandleInformation(listener.as_raw_socket() as _, &mut flags) };
        assert_ne!(ok, 0, "{}", std::io::Error::last_os_error());
        assert_eq!(flags & HANDLE_FLAG_INHERIT, 0);
    }

    #[test]
    fn tailnet_address_boundaries() {
        for ip in ["100.64.0.0", "100.100.100.100", "100.127.255.255"] {
            assert!(is_tailnet_ip(ip.parse().unwrap()), "{ip}");
            assert!(validate_peer(ip).is_ok(), "{ip}");
            assert!(validate_peer(&format!("{ip}:21118")).is_ok(), "{ip}");
        }
        for ip in ["100.63.255.255", "100.128.0.0", "192.168.1.1", "::1"] {
            assert!(!is_tailnet_ip(ip.parse().unwrap()), "{ip}");
        }
        for peer in [
            "100.88.1.2:21117",
            "100.88.1.2/r",
            "123456789",
            "my-mac:21118",
            "192.168.1.1",
            "100.88.1.2?key=x",
        ] {
            assert!(validate_peer(peer).is_err(), "{peer}");
        }
    }

    #[test]
    fn status_uses_only_running_local_device() {
        let status = br#"{"BackendState":"Running","Self":{"TailscaleIPs":["fd7a:115c:a1e0::1","100.88.1.2"]},"Peer":{"x":{"TailscaleIPs":["100.77.1.2"]}}}"#;
        assert_eq!(
            status_ipv4(status).unwrap(),
            Some(Ipv4Addr::new(100, 88, 1, 2))
        );
        assert_eq!(
            status_ipv4(br#"{"BackendState":"Stopped","Self":{"TailscaleIPs":["100.88.1.2"]}}"#)
                .unwrap(),
            None
        );
    }

    #[test]
    fn status_does_not_fall_back_to_other_addresses() {
        for status in [
            br#"{"BackendState":"Running","Self":{"TailscaleIPs":["192.168.1.2"]}}"#.as_slice(),
            br#"{"BackendState":"Running","Self":null}"#.as_slice(),
        ] {
            assert_eq!(status_ipv4(status).unwrap(), None);
        }
        assert!(status_ipv4(b"not JSON").is_err());
    }

    #[test]
    fn android_vpn_address_must_be_a_local_tailnet_ipv4() {
        assert_eq!(
            android_ipv4("100.88.1.2"),
            Some(Ipv4Addr::new(100, 88, 1, 2))
        );
        for address in [
            "",
            "100.63.255.255",
            "100.128.0.0",
            "192.168.1.2",
            "fd7a:115c:a1e0::1",
            "100.88.1.2:21118",
        ] {
            assert_eq!(android_ipv4(address), None, "{address}");
        }
    }
}
