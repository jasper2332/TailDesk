use std::{
    collections::HashMap,
    net::{IpAddr, Ipv4Addr, SocketAddrV4},
};

use serde::Deserialize;

#[cfg(all(feature = "tailnet", not(target_os = "android")))]
use std::{io::ErrorKind, path::PathBuf};
#[cfg(all(feature = "tailnet", unix))]
use std::os::unix::io::AsRawFd;
#[cfg(all(feature = "tailnet", target_os = "windows"))]
use std::os::windows::io::AsRawSocket;
#[cfg(feature = "tailnet")]
use std::{
    net::SocketAddr,
    sync::{Mutex, OnceLock},
    time::Duration,
};

#[cfg(feature = "tailnet")]
use base::config::keys::OPTION_DIRECT_SERVER;
#[cfg(all(feature = "tailnet", not(target_os = "android")))]
use hbb_common::tokio::process::Command;
#[cfg(feature = "tailnet")]
use hbb_common::{
    config::{self, option2bool, Config},
    log,
    tokio::{
        self,
        net::{TcpListener, TcpStream},
        time::Instant,
    },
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

const MAX_TRANSIENT_PROBE_FAILURES: u8 = 3;
#[cfg(all(feature = "tailnet", not(target_os = "android")))]
const STEADY_POLL_INTERVAL: Duration = Duration::from_secs(20);
#[cfg(all(feature = "tailnet", target_os = "android"))]
const STEADY_POLL_INTERVAL: Duration = Duration::from_secs(5);
#[cfg(feature = "tailnet")]
const RECOVERY_POLL_INTERVAL: Duration = Duration::from_secs(5);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum LocalIpProbe {
    Running(Ipv4Addr),
    Stopped,
    TransientError,
}

#[derive(Default)]
struct LocalIpTracker {
    current: Option<Ipv4Addr>,
    transient_failures: u8,
}

impl LocalIpTracker {
    fn apply(&mut self, probe: LocalIpProbe) -> Option<Ipv4Addr> {
        match probe {
            LocalIpProbe::Running(ip) => {
                self.current = Some(ip);
                self.transient_failures = 0;
            }
            LocalIpProbe::Stopped => {
                self.current = None;
                self.transient_failures = 0;
            }
            LocalIpProbe::TransientError => {
                self.transient_failures = self.transient_failures.saturating_add(1);
                if self.transient_failures >= MAX_TRANSIENT_PROBE_FAILURES {
                    self.current = None;
                }
            }
        }
        self.current
    }

    #[cfg(feature = "tailnet")]
    fn reset(&mut self) {
        self.current = None;
        self.transient_failures = 0;
    }

    #[cfg(feature = "tailnet")]
    fn has_transient_failures(&self) -> bool {
        self.transient_failures > 0
    }
}

fn take_replaced_connections(
    active: &mut HashMap<String, Vec<i32>>,
    peer_ip: &str,
    new_id: i32,
) -> Vec<i32> {
    if peer_ip.is_empty() {
        return Vec::new();
    }
    let replaced = active
        .get(peer_ip)
        .map(|ids| ids.iter().copied().filter(|&id| id != new_id).collect())
        .unwrap_or_default();
    active.insert(peer_ip.to_owned(), vec![new_id]);
    replaced
}

fn remove_connection_id(active: &mut HashMap<String, Vec<i32>>, id: i32) {
    active.retain(|_, ids| {
        ids.retain(|&existing| existing != id);
        !ids.is_empty()
    });
}

#[cfg(feature = "tailnet")]
static ACTIVE_REMOTES: OnceLock<Mutex<HashMap<String, Vec<i32>>>> = OnceLock::new();

#[cfg(feature = "tailnet")]
fn active_remotes() -> &'static Mutex<HashMap<String, Vec<i32>>> {
    ACTIVE_REMOTES.get_or_init(|| Mutex::new(HashMap::new()))
}

#[cfg(feature = "tailnet")]
pub(crate) fn replace_remote_connection(
    server: &mut crate::server::Server,
    id: i32,
    peer_ip: &str,
) {
    let replaced = {
        let mut active = active_remotes().lock().unwrap();
        take_replaced_connections(&mut active, peer_ip, id)
    };
    for old_id in replaced {
        log::info!("Tailnet replaced stale remote connection #{old_id} from {peer_ip} with #{id}");
        server.close_connection(old_id);
    }
}

#[cfg(feature = "tailnet")]
pub(crate) fn unregister_remote_connection(id: i32) {
    let mut active = active_remotes().lock().unwrap();
    remove_connection_id(&mut active, id);
}

#[cfg(all(feature = "tailnet", unix))]
fn set_sockopt_int(
    fd: hbb_common::libc::c_int,
    level: hbb_common::libc::c_int,
    name: hbb_common::libc::c_int,
    value: hbb_common::libc::c_int,
) -> std::io::Result<()> {
    let rc = unsafe {
        hbb_common::libc::setsockopt(
            fd,
            level,
            name,
            (&value as *const hbb_common::libc::c_int).cast(),
            std::mem::size_of::<hbb_common::libc::c_int>() as hbb_common::libc::socklen_t,
        )
    };
    if rc == 0 {
        Ok(())
    } else {
        Err(std::io::Error::last_os_error())
    }
}

#[cfg(all(feature = "tailnet", unix))]
fn enable_tcp_keepalive(stream: &TcpStream) -> std::io::Result<()> {
    let fd = stream.as_raw_fd();
    set_sockopt_int(fd, hbb_common::libc::SOL_SOCKET, hbb_common::libc::SO_KEEPALIVE, 1)?;
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    let idle_opt = hbb_common::libc::TCP_KEEPALIVE;
    #[cfg(not(any(target_os = "macos", target_os = "ios")))]
    let idle_opt = hbb_common::libc::TCP_KEEPIDLE;
    set_sockopt_int(fd, hbb_common::libc::IPPROTO_TCP, idle_opt, 10)?;
    set_sockopt_int(fd, hbb_common::libc::IPPROTO_TCP, hbb_common::libc::TCP_KEEPINTVL, 3)?;
    set_sockopt_int(fd, hbb_common::libc::IPPROTO_TCP, hbb_common::libc::TCP_KEEPCNT, 3)?;
    Ok(())
}

#[cfg(all(feature = "tailnet", target_os = "windows"))]
fn enable_tcp_keepalive(stream: &TcpStream) -> std::io::Result<()> {
    use std::ffi::c_void;

    const SIO_KEEPALIVE_VALS: u32 = 0x9800_0004;
    const SOCKET_ERROR: i32 = -1;

    #[repr(C)]
    struct TcpKeepalive {
        onoff: u32,
        keepalivetime: u32,
        keepaliveinterval: u32,
    }

    #[link(name = "ws2_32")]
    extern "system" {
        fn WSAIoctl(
            s: usize,
            dw_io_control_code: u32,
            lpv_in_buffer: *const c_void,
            cb_in_buffer: u32,
            lpv_out_buffer: *mut c_void,
            cb_out_buffer: u32,
            lpcb_bytes_returned: *mut u32,
            lp_overlapped: *mut c_void,
            lp_completion_routine: *mut c_void,
        ) -> i32;
    }

    let mut keepalive = TcpKeepalive {
        onoff: 1,
        keepalivetime: 10_000,
        keepaliveinterval: 2_000,
    };
    let mut returned = 0u32;
    let rc = unsafe {
        WSAIoctl(
            stream.as_raw_socket() as usize,
            SIO_KEEPALIVE_VALS,
            (&mut keepalive as *mut TcpKeepalive).cast(),
            std::mem::size_of::<TcpKeepalive>() as u32,
            std::ptr::null_mut(),
            0,
            &mut returned,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
        )
    };
    if rc == SOCKET_ERROR {
        Err(std::io::Error::last_os_error())
    } else {
        Ok(())
    }
}

#[cfg(all(feature = "tailnet", not(target_os = "android")))]
async fn local_ipv4(cached_cli: &mut Option<PathBuf>) -> LocalIpProbe {
    let mut candidates = Vec::new();
    if let Some(cached) = cached_cli.clone() {
        candidates.push(cached);
    }
    for path in cli_candidates() {
        if !candidates.contains(&path) {
            candidates.push(path);
        }
    }
    let mut saw_transient = false;
    for executable in candidates {
        if executable.components().count() > 1 && !executable.is_file() {
            if cached_cli.as_ref() == Some(&executable) {
                *cached_cli = None;
            }
            continue;
        }
        let mut command = Command::new(&executable);
        command.args(["status", "--json"]).kill_on_drop(true);
        #[cfg(target_os = "macos")]
        command.env("TAILSCALE_BE_CLI", "1");
        #[cfg(target_os = "windows")]
        command.creation_flags(0x08000000); // CREATE_NO_WINDOW
        match tokio::time::timeout(Duration::from_secs(3), command.output()).await {
            Ok(Ok(output)) if output.status.success() => match status_ipv4(&output.stdout) {
                Ok(Some(ip)) => {
                    *cached_cli = Some(executable);
                    return LocalIpProbe::Running(ip);
                }
                Ok(None) => {
                    *cached_cli = Some(executable);
                    return LocalIpProbe::Stopped;
                }
                Err(err) => {
                    saw_transient = true;
                    hbb_common::throttled_log!(
                        Duration::from_secs(30),
                        warn,
                        "Invalid Tailscale status: {err}"
                    );
                }
            },
            Ok(Err(err)) if err.kind() == ErrorKind::NotFound => {
                if cached_cli.as_ref() == Some(&executable) {
                    *cached_cli = None;
                }
            }
            Ok(Ok(_)) => {
                saw_transient = true;
                hbb_common::throttled_log!(
                    Duration::from_secs(30),
                    warn,
                    "Tailscale status command failed"
                );
            }
            Ok(Err(err)) => {
                saw_transient = true;
                hbb_common::throttled_log!(
                    Duration::from_secs(30),
                    warn,
                    "Cannot run Tailscale: {err}"
                );
            }
            Err(_) => {
                saw_transient = true;
                hbb_common::throttled_log!(
                    Duration::from_secs(30),
                    warn,
                    "Tailscale status command timed out"
                );
            }
        }
    }
    if saw_transient {
        return LocalIpProbe::TransientError;
    }
    hbb_common::throttled_log!(
        Duration::from_secs(30),
        warn,
        "Waiting for the Tailscale CLI to be installed"
    );
    LocalIpProbe::Stopped
}

#[cfg(any(target_os = "android", test))]
fn android_ipv4(address: &str) -> Option<Ipv4Addr> {
    address
        .parse::<Ipv4Addr>()
        .ok()
        .filter(|ip| is_tailnet_ip(IpAddr::V4(*ip)))
}

#[cfg(all(feature = "tailnet", target_os = "android"))]
async fn local_ipv4() -> LocalIpProbe {
    match tokio::task::spawn_blocking(|| {
        scrap::android::call_main_service_get_by_name("tailnet-ipv4")
    })
    .await
    {
        Ok(Ok(address)) => android_ipv4(&address).map_or(LocalIpProbe::Stopped, LocalIpProbe::Running),
        result => {
            hbb_common::throttled_log!(
                Duration::from_secs(30),
                warn,
                "Cannot read Android VPN address: {result:?}"
            );
            LocalIpProbe::TransientError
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
    // TcpSocket creates a non-inheritable Winsock socket; the pinned Mio bind does not.
    let socket = tokio::net::TcpSocket::new_v4()?;
    socket.bind(addr)?;
    socket.listen(1024)
}

#[cfg(feature = "tailnet")]
async fn direct_server(server: crate::server::ServerPtr) {
    let mut listener = None;
    let mut bound_addr = None;
    let mut tracker = LocalIpTracker::default();
    let mut next_check = Instant::now();
    #[cfg(not(target_os = "android"))]
    let mut cached_cli = None;
    loop {
        let service_stopped = option2bool("stop-service", &Config::get_option("stop-service"));
        let enabled = option2bool(
            OPTION_DIRECT_SERVER,
            &Config::get_option(OPTION_DIRECT_SERVER),
        ) && !service_stopped;
        let checked = enabled && Instant::now() >= next_check;
        if checked {
            #[cfg(not(target_os = "android"))]
            let probe = local_ipv4(&mut cached_cli).await;
            #[cfg(target_os = "android")]
            let probe = local_ipv4().await;
            tracker.apply(probe);
        }
        let target = if enabled {
            tracker
                .current
                .map(|ip| SocketAddr::new(IpAddr::V4(ip), 21118))
        } else {
            tracker.reset();
            next_check = Instant::now();
            None
        };
        if !enabled {
            server.write().unwrap().close_connections();
        }
        if target != bound_addr {
            if bound_addr.is_some() {
                server.write().unwrap().close_connections();
            }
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
        if checked {
            let interval = if listener.is_some() && !tracker.has_transient_failures() {
                STEADY_POLL_INTERVAL
            } else {
                RECOVERY_POLL_INTERVAL
            };
            next_check = Instant::now() + interval;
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
                    if let Err(err) = enable_tcp_keepalive(&stream) {
                        log::trace!("Cannot enable TCP keepalive: {err}");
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
                    next_check = Instant::now();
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

    #[cfg(all(feature = "tailnet", any(unix, target_os = "windows")))]
    #[tokio::test(flavor = "current_thread")]
    async fn accepted_stream_enables_tcp_keepalive() {
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
        let addr = listener.local_addr().unwrap();
        let client = tokio::spawn(async move { TcpStream::connect(addr).await.unwrap() });
        let (stream, _) = listener.accept().await.unwrap();
        let _client_stream = client.await.unwrap();
        enable_tcp_keepalive(&stream).unwrap();
        #[cfg(unix)]
        {
            let mut val: hbb_common::libc::c_int = 0;
            let mut len = std::mem::size_of::<hbb_common::libc::c_int>()
                as hbb_common::libc::socklen_t;
            let rc = unsafe {
                hbb_common::libc::getsockopt(
                    stream.as_raw_fd(),
                    hbb_common::libc::SOL_SOCKET,
                    hbb_common::libc::SO_KEEPALIVE,
                    (&mut val as *mut hbb_common::libc::c_int).cast(),
                    &mut len,
                )
            };
            assert_eq!(rc, 0, "{}", std::io::Error::last_os_error());
            assert_ne!(val, 0);
        }
    }

    #[test]
    fn stale_remote_connections_are_replaced_per_peer_ip() {
        let mut active = HashMap::new();
        assert!(take_replaced_connections(&mut active, "100.82.7.4", 10).is_empty());
        assert_eq!(
            take_replaced_connections(&mut active, "100.82.7.4", 11),
            vec![10]
        );
        assert!(take_replaced_connections(&mut active, "100.99.80.7", 20).is_empty());
        assert_eq!(
            take_replaced_connections(&mut active, "100.82.7.4", 11),
            Vec::<i32>::new()
        );
        remove_connection_id(&mut active, 11);
        assert!(take_replaced_connections(&mut active, "100.82.7.4", 12).is_empty());
        assert_eq!(active.get("100.99.80.7"), Some(&vec![20]));
    }

    #[test]
    fn transient_probe_errors_preserve_listener_until_threshold() {
        let mut tracker = LocalIpTracker::default();
        let ip = Ipv4Addr::new(100, 70, 252, 34);
        assert_eq!(tracker.apply(LocalIpProbe::Running(ip)), Some(ip));
        assert_eq!(tracker.apply(LocalIpProbe::TransientError), Some(ip));
        assert_eq!(tracker.apply(LocalIpProbe::TransientError), Some(ip));
        assert_eq!(tracker.apply(LocalIpProbe::Running(ip)), Some(ip));
        for _ in 0..(MAX_TRANSIENT_PROBE_FAILURES - 1) {
            assert_eq!(tracker.apply(LocalIpProbe::TransientError), Some(ip));
        }
        assert_eq!(tracker.apply(LocalIpProbe::TransientError), None);

        assert_eq!(tracker.apply(LocalIpProbe::Running(ip)), Some(ip));
        assert_eq!(tracker.apply(LocalIpProbe::Stopped), None);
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
