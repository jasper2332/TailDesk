use std::{
    collections::HashMap,
    net::{IpAddr, Ipv4Addr, SocketAddrV4},
};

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

#[cfg(all(feature = "tailnet", not(target_os = "android")))]
#[path = "tailnet_localapi.rs"]
pub(crate) mod localapi;
#[cfg(all(feature = "tailnet", not(target_os = "android")))]
#[path = "tailnet_path.rs"]
mod path;
#[cfg(feature = "tailnet")]
use base::config::keys::OPTION_DIRECT_SERVER;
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
#[cfg(all(feature = "tailnet", not(target_os = "android")))]
use localapi::Status;

pub(crate) fn is_tailnet_ip(ip: IpAddr) -> bool {
    matches!(ip, IpAddr::V4(ip) if ip.octets()[0] == 100 && (64..=127).contains(&ip.octets()[1]))
}

fn peer_ipv4(peer: &str) -> Option<Ipv4Addr> {
    peer.parse::<Ipv4Addr>()
        .ok()
        .or_else(|| {
            peer.parse::<SocketAddrV4>()
                .ok()
                .filter(|addr| addr.port() == 21118)
                .map(|addr| *addr.ip())
        })
        .filter(|ip| is_tailnet_ip(IpAddr::V4(*ip)))
}

pub(crate) fn validate_peer(peer: &str) -> hbb_common::ResultType<()> {
    if peer_ipv4(peer).is_some() {
        Ok(())
    } else {
        hbb_common::bail!("Enter a Tailscale IPv4 address in 100.64.0.0/10 (port 21118)")
    }
}

#[cfg(feature = "tailnet")]
pub(crate) fn warmup_peer(addr: &str) {
    #[cfg(not(target_os = "android"))]
    if let Some(ip) = peer_ipv4(addr) {
        path::request(ip);
    }
    #[cfg(target_os = "android")]
    let _ = addr;
}

#[cfg(feature = "tailnet")]
pub(crate) fn path_snapshot(addr: &str) -> serde_json::Value {
    #[cfg(not(target_os = "android"))]
    if let Some(snapshot) = peer_ipv4(addr).and_then(path::snapshot) {
        return snapshot;
    }
    #[cfg(target_os = "android")]
    let _ = addr;
    serde_json::json!({
        "path": "unknown", "region": null, "path_rtt_ms": null, "warming": false
    })
}

#[cfg(all(feature = "tailnet", not(target_os = "android")))]
const TRUST_TAILNET_OWNER: &str = "trust-tailnet-owner";

#[cfg(all(feature = "tailnet", not(target_os = "android")))]
fn trust_enabled(value: &str) -> bool {
    // Generic option2bool treats an unset, unrecognised key as enabled.
    value == "Y" && option2bool(TRUST_TAILNET_OWNER, value)
}

#[cfg(all(feature = "tailnet", not(target_os = "android")))]
fn owner_login_enabled() -> bool {
    use hbb_common::password_security::{approve_mode, ApproveMode};
    trust_enabled(&Config::get_option(TRUST_TAILNET_OWNER))
        && option2bool(
            OPTION_DIRECT_SERVER,
            &Config::get_option(OPTION_DIRECT_SERVER),
        )
        && !option2bool("stop-service", &Config::get_option("stop-service"))
        && approve_mode() != ApproveMode::Click
}

#[cfg(all(feature = "tailnet", not(target_os = "android")))]
fn is_same_owner_peer(status: &Status, whois: &localapi::Whois) -> bool {
    let Some(local) = &status.self_node else {
        return false;
    };
    let node = &whois.node;
    status.backend_state == "Running"
        && !local.id.is_empty()
        && local.tags.as_deref().unwrap_or_default().is_empty()
        && local.user_id != 0
        && node.user == local.user_id
        && node.id != 0
        && !node.stable_id.is_empty()
        && node.stable_id != local.id
        && node.tags.as_deref().unwrap_or_default().is_empty()
        && node.sharer == 0
        && !node.hostinfo.as_ref().is_some_and(|host| host.sharee_node)
        && !node.name.is_empty()
        && !whois.user_profile.login_name.is_empty()
}

#[cfg(all(feature = "tailnet", not(target_os = "android")))]
pub(crate) async fn is_trusted_tailnet_owner(peer_addr: SocketAddr) -> bool {
    if !is_tailnet_ip(peer_addr.ip()) || !owner_login_enabled() {
        return false;
    }
    let check = async { tokio::try_join!(localapi::fetch_status(), localapi::whois(peer_addr)) };
    if let Ok(Ok((status, whois))) = tokio::time::timeout(Duration::from_secs(4), check).await {
        if is_same_owner_peer(&status, &whois) && owner_login_enabled() {
            log::info!(
                "TailDesk owner identity verified: peer={peer_addr}, node={:?}, login={:?}",
                whois.node.name,
                whois.user_profile.login_name
            );
            return true;
        }
    }
    false
}

#[cfg(all(feature = "tailnet", not(target_os = "android")))]
fn status_ipv4(status: &Status) -> Option<Ipv4Addr> {
    if status.backend_state != "Running" {
        return None;
    }
    status.self_node.as_ref()?.ips.iter().find_map(|ip| {
        ip.parse::<Ipv4Addr>()
            .ok()
            .filter(|ip| is_tailnet_ip(IpAddr::V4(*ip)))
    })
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
    Rebind(Ipv4Addr),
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
            LocalIpProbe::Running(ip) | LocalIpProbe::Rebind(ip) => {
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

fn register_connection_id(
    active: &mut HashMap<String, Vec<i32>>,
    peer_ip: &str,
    new_id: i32,
) {
    if peer_ip.is_empty() {
        return;
    }
    let ids = active.entry(peer_ip.to_owned()).or_default();
    if !ids.contains(&new_id) {
        ids.push(new_id);
    }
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
pub(crate) fn register_remote_connection(id: i32, peer_ip: &str) {
    // A single node can legitimately have several independent monitor sessions.
    register_connection_id(&mut active_remotes().lock().unwrap(), peer_ip, id);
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
    set_sockopt_int(fd, hbb_common::libc::IPPROTO_TCP, idle_opt, 25)?;
    set_sockopt_int(fd, hbb_common::libc::IPPROTO_TCP, hbb_common::libc::TCP_KEEPINTVL, 15)?;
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
        keepalivetime: 25_000,
        keepaliveinterval: 15_000,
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

#[cfg(feature = "tailnet")]
fn tune_tcp(stream: &TcpStream) {
    if let Err(err) = stream.set_nodelay(true) {
        log::trace!("Cannot enable TCP_NODELAY: {err}");
    }
    if let Err(err) = enable_tcp_keepalive(stream) {
        log::trace!("Cannot enable TCP keepalive: {err}");
    }
}

#[cfg(feature = "tailnet")]
async fn connect_socket(addr: SocketAddr, timeout_ms: u64) -> hbb_common::ResultType<TcpStream> {
    let socket =
        tokio::time::timeout(Duration::from_millis(timeout_ms), TcpStream::connect(addr)).await??;
    tune_tcp(&socket);
    Ok(socket)
}

#[cfg(feature = "tailnet")]
pub(crate) async fn connect_direct(
    target: &str,
    timeout_ms: u64,
) -> hbb_common::ResultType<hbb_common::Stream> {
    let Some(ip) = peer_ipv4(target) else {
        hbb_common::bail!("Invalid Tailnet address")
    };
    #[cfg(not(target_os = "android"))]
    let probe = path::attach(ip);
    let connected = connect_socket((ip, 21118).into(), timeout_ms).await;
    #[cfg(not(target_os = "android"))]
    if connected.is_err() {
        probe.abort();
    }
    let socket = connected?;
    let local_addr = socket.local_addr()?;
    Ok(hbb_common::Stream::from(socket, local_addr))
}

#[cfg(all(feature = "tailnet", not(target_os = "android")))]
#[derive(Default)]
struct RelayRecoveryTracker {
    sessions: HashMap<Ipv4Addr, RelayStreak>,
}

#[cfg(all(feature = "tailnet", not(target_os = "android")))]
#[derive(Default)]
struct RelayStreak {
    connections: Vec<i32>,
    since: Option<Instant>,
    retry_at: Option<Instant>,
    backoff_step: usize,
}

#[cfg(all(feature = "tailnet", not(target_os = "android")))]
impl RelayRecoveryTracker {
    fn update(
        &mut self,
        now: Instant,
        active: &HashMap<String, Vec<i32>>,
        status: &Status,
    ) -> Vec<Ipv4Addr> {
        let mut previous = std::mem::take(&mut self.sessions);
        let mut retry = Vec::new();
        if status.backend_state != "Running" || active.is_empty() {
            return retry;
        }
        for peer in status.peers.values() {
            if !peer.cur_addr.is_empty()
                || !peer.peer_relay.is_empty()
                || peer.os.eq_ignore_ascii_case("android")
                || peer.os.eq_ignore_ascii_case("ios")
            {
                continue;
            }
            for address in &peer.ips {
                let Some(ids) = active.get(address).filter(|ids| !ids.is_empty()) else {
                    continue;
                };
                let Ok(ip) = address.parse::<Ipv4Addr>() else {
                    continue;
                };
                let mut streak = previous
                    .remove(&ip)
                    .filter(|prior| prior.connections.iter().any(|id| ids.contains(id)))
                    .unwrap_or_default();
                streak.connections.clone_from(ids);
                if peer.active && !peer.relay.is_empty() {
                    let since = *streak.since.get_or_insert(now);
                    if now.duration_since(since) >= Duration::from_secs(20)
                        && streak.retry_at.map_or(true, |at| now >= at)
                    {
                        let delay = [180, 600, 1800][streak.backoff_step];
                        streak.retry_at = Some(now + Duration::from_secs(delay));
                        streak.backoff_step = (streak.backoff_step + 1).min(2);
                        retry.push(ip);
                    }
                } else {
                    streak.since = None;
                }
                self.sessions.insert(ip, streak);
            }
        }
        retry
    }
}

#[cfg(all(feature = "tailnet", not(target_os = "android")))]
#[derive(Default)]
struct DesktopPoll {
    pending: tokio::task::JoinSet<std::io::Result<Status>>,
    active_check: Option<Instant>,
    recovery: RelayRecoveryTracker,
    endpoints: Option<Vec<String>>,
    resumed: bool,
}

#[cfg(all(feature = "tailnet", not(target_os = "android")))]
impl DesktopPoll {
    fn listener_probe(&mut self, status: Status) -> LocalIpProbe {
        let Some(ip) = status_ipv4(&status) else {
            self.endpoints = None;
            return LocalIpProbe::Stopped;
        };
        // A Wi-Fi roam can change the physical endpoints without changing the tailnet IP.
        let mut endpoints = status.self_node.map(|node| node.addrs).unwrap_or_default();
        endpoints.sort_unstable();
        let moved = self.endpoints.as_ref().is_some_and(|old| old != &endpoints);
        self.endpoints = Some(endpoints);
        if std::mem::take(&mut self.resumed) || moved {
            LocalIpProbe::Rebind(ip)
        } else {
            LocalIpProbe::Running(ip)
        }
    }

    fn poll(&mut self, next_check: Instant) -> Option<LocalIpProbe> {
        let now = Instant::now();
        if let Some(result) = self.pending.try_join_next() {
            let probe = match result
                .map_err(std::io::Error::other)
                .and_then(|result| result)
            {
                Ok(status) => {
                    let active = active_remotes()
                        .lock()
                        .map(|active| active.clone())
                        .unwrap_or_default();
                    let peers = self.recovery.update(now, &active, &status);
                    for ip in peers {
                        tokio::spawn(path::recover(ip));
                    }
                    self.listener_probe(status)
                }
                Err(err) => {
                    for streak in self.recovery.sessions.values_mut() {
                        streak.since = None;
                    }
                    hbb_common::throttled_log!(
                        Duration::from_secs(30),
                        warn,
                        "Cannot read Tailscale status: {err}"
                    );
                    LocalIpProbe::TransientError
                }
            };
            // A recovery-only sample must not advance the listener's failure counter.
            return (now >= next_check || probe != LocalIpProbe::TransientError).then_some(probe);
        }
        if self.pending.is_empty() {
            let active_due = self.active_check.map_or(true, |at| now >= at)
                && active_remotes()
                    .lock()
                    .is_ok_and(|active| !active.is_empty());
            if now >= next_check || active_due {
                self.active_check = Some(now + Duration::from_secs(10));
                self.pending.spawn(localapi::fetch_status());
            }
        }
        None
    }
}

#[cfg(any(target_os = "android", test))]
fn android_ipv4(address: &str) -> Option<Ipv4Addr> {
    address
        .parse::<Ipv4Addr>()
        .ok()
        .filter(|ip| is_tailnet_ip(IpAddr::V4(*ip)))
}

#[cfg(all(feature = "tailnet", target_os = "android", not(feature = "taildesk-controller")))]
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

#[cfg(all(feature = "tailnet", target_os = "android", feature = "taildesk-controller"))]
pub(crate) async fn start() {}

#[cfg(all(feature = "tailnet", not(all(target_os = "android", feature = "taildesk-controller"))))]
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

#[cfg(all(feature = "tailnet", not(all(target_os = "android", feature = "taildesk-controller"))))]
async fn direct_server(server: crate::server::ServerPtr) {
    let mut listener = None;
    let mut bound_addr = None;
    let mut tracker = LocalIpTracker::default();
    let mut next_check = Instant::now();
    #[cfg(not(target_os = "android"))]
    let mut desktop_poll = DesktopPoll::default();
    #[cfg(not(target_os = "android"))]
    let mut last_tick = std::time::SystemTime::now();
    loop {
        let service_stopped = option2bool("stop-service", &Config::get_option("stop-service"));
        let enabled = option2bool(
            OPTION_DIRECT_SERVER,
            &Config::get_option(OPTION_DIRECT_SERVER),
        ) && !service_stopped;
        #[cfg(not(target_os = "android"))]
        let probe = if enabled {
            let now = std::time::SystemTime::now();
            if now
                .duration_since(last_tick)
                .map_or(true, |gap| gap >= RECOVERY_POLL_INTERVAL)
            {
                desktop_poll = DesktopPoll {
                    resumed: true,
                    ..Default::default()
                };
                next_check = Instant::now();
            }
            last_tick = now;
            desktop_poll.poll(next_check)
        } else {
            desktop_poll = DesktopPoll::default();
            None
        };
        #[cfg(target_os = "android")]
        let probe = if enabled && Instant::now() >= next_check {
            Some(local_ipv4().await)
        } else {
            None
        };
        let checked = probe.is_some();
        if let Some(probe) = probe {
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
        if target != bound_addr || matches!(probe, Some(LocalIpProbe::Rebind(_))) {
            if bound_addr.is_some() && target != bound_addr {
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
                    tune_tcp(&stream);
                    let server = server.clone();
                    tokio::spawn(async move {
                        if let Err(err) = crate::server::create_tcp_connection(
                            server,
                            hbb_common::Stream::from(stream, local_addr),
                            peer,
                            false,
                            crate::server::ConnectionMeta {
                                #[cfg(not(target_os = "android"))]
                                tailnet_peer: Some(peer),
                                ..Default::default()
                            },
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

    #[cfg(all(feature = "tailnet", not(target_os = "android")))]
    #[test]
    fn owner_trust_requires_explicit_opt_in_and_a_personal_peer() {
        use serde_json::{json, Value};
        assert!(trust_enabled("Y"));
        for value in ["", "N", "true", "1"] {
            assert!(!trust_enabled(value));
        }
        let status = json!({"BackendState":"Running","Self":{"ID":"host","UserID":42}});
        let whois = json!({"Node":{"ID":7,"StableID":"peer","User":42,"Name":"pc."},
                           "UserProfile":{"LoginName":"owner@example.org"}});
        let allowed = |status: &Value, whois: &Value| {
            let status = serde_json::from_value(status.clone());
            let whois = serde_json::from_value(whois.clone());
            matches!((status, whois), (Ok(status), Ok(whois)) if is_same_owner_peer(&status, &whois))
        };
        assert!(allowed(&status, &whois));
        for (field, value) in [
            ("User", json!(19)),
            ("User", json!(0)),
            ("StableID", json!("host")),
            ("StableID", json!("")),
            ("Name", Value::Null),
            ("Tags", json!(["tag:lab"])),
            ("Sharer", json!(42)),
            ("Hostinfo", json!({"ShareeNode":true})),
        ] {
            let mut peer = whois.clone();
            peer["Node"][field] = value;
            assert!(!allowed(&status, &peer), "{field}");
        }
        let mut zero = whois.clone();
        zero["Node"]["User"] = json!(0);
        let mut host = status.clone();
        host["Self"]["UserID"] = json!(0);
        assert!(!allowed(&host, &zero));
        for host in [
            json!({"BackendState":"Stopped","Self":{"ID":"host","UserID":42}}),
            json!({"BackendState":"Running","Self":null}),
            json!({"BackendState":"Running","Self":{"ID":"host","UserID":42,"Tags":["tag:host"]}}),
            json!({"BackendState":"Running","Self":{"ID":"","UserID":42}}),
        ] {
            assert!(!allowed(&host, &whois));
        }
    }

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

    #[cfg(all(feature = "tailnet", target_os = "windows"))]
    #[tokio::test(flavor = "current_thread")]
    async fn windows_listener_rebind_preserves_the_accepted_session() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let listener = bind_windows_listener((Ipv4Addr::LOCALHOST, 0).into()).unwrap();
        let addr = listener.local_addr().unwrap();
        let (client, accepted) = tokio::join!(connect_socket(addr, 3000), listener.accept());
        let mut client = client.unwrap();
        let (mut server, _) = accepted.unwrap();
        drop(listener);
        let listener = bind_windows_listener(addr).unwrap();
        assert_eq!(listener.local_addr().unwrap(), addr);
        client.write_all(b"x").await.unwrap();
        let byte = tokio::time::timeout(Duration::from_secs(1), server.read_u8())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(byte, b'x');
    }

    #[cfg(all(feature = "tailnet", any(unix, target_os = "windows")))]
    #[tokio::test(flavor = "current_thread")]
    async fn client_and_accepted_stream_use_low_latency_socket_options() {
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (client, accepted) = tokio::join!(connect_socket(addr, 3000), listener.accept());
        let (server, _) = accepted.unwrap();
        tune_tcp(&server);
        for stream in [client.unwrap(), server] {
            assert!(stream.nodelay().unwrap());
            #[cfg(unix)]
            {
                use hbb_common::libc::*;
                let get = |level, name| {
                    let mut val: c_int = 0;
                    let mut len = std::mem::size_of::<c_int>() as socklen_t;
                    let rc = unsafe {
                        getsockopt(
                            stream.as_raw_fd(),
                            level,
                            name,
                            (&mut val as *mut c_int).cast(),
                            &mut len,
                        )
                    };
                    assert_eq!(rc, 0, "{}", std::io::Error::last_os_error());
                    val
                };
                assert_ne!(get(SOL_SOCKET, SO_KEEPALIVE), 0);
                #[cfg(any(target_os = "macos", target_os = "ios"))]
                let idle = TCP_KEEPALIVE;
                #[cfg(not(any(target_os = "macos", target_os = "ios")))]
                let idle = TCP_KEEPIDLE;
                assert_eq!(get(IPPROTO_TCP, idle), 25);
                assert_eq!(get(IPPROTO_TCP, TCP_KEEPINTVL), 15);
            }
            #[cfg(windows)]
            {
                use winapi::um::winsock2::{getsockopt, SOL_SOCKET, SO_KEEPALIVE};
                let mut value = 0i32;
                let mut len = std::mem::size_of_val(&value) as i32;
                let rc = unsafe {
                    getsockopt(
                        stream.as_raw_socket() as _,
                        SOL_SOCKET,
                        SO_KEEPALIVE,
                        (&mut value as *mut i32).cast(),
                        &mut len,
                    )
                };
                assert_eq!(rc, 0);
                assert_ne!(value, 0);
            }
        }
    }

    #[cfg(all(feature = "tailnet", not(target_os = "android")))]
    #[test]
    fn relay_recovery_threshold_backoff_and_reset() {
        let start = Instant::now();
        let ip = Ipv4Addr::new(100, 64, 1, 2);
        let mut tracker = RelayRecoveryTracker::default();
        let mut active = HashMap::from([(ip.to_string(), vec![1])]);
        let mut status: Status = serde_json::from_value(serde_json::json!({
            "BackendState": "Running", "Peer": {"key": {"OS": "linux", "TailscaleIPs": [ip.to_string()], "Active": true, "Relay": "tok"}}
        })).unwrap();
        let mut observe = |t, status: &Status, active: &HashMap<_, _>, fire| {
            let peers = tracker.update(start + Duration::from_secs(t), active, status);
            assert_eq!(peers, if fire { vec![ip] } else { vec![] }, "at {t}s");
        };
        for (sec, fire) in [
            (0, false),
            (19, false),
            (20, true),
            (199, false),
            (200, true),
            (799, false),
            (800, true),
            (2599, false),
            (2600, true),
            (4399, false),
            (4400, true),
        ] {
            observe(sec, &status, &active, fire);
        }
        status.peers.get_mut("key").unwrap().cur_addr = "192.0.2.1:42".into();
        observe(4401, &status, &active, false);
        status.peers.get_mut("key").unwrap().cur_addr.clear();
        observe(4402, &status, &active, false);
        observe(4422, &status, &active, true);
        active.clear();
        observe(4423, &status, &active, false);
        active.insert(ip.to_string(), vec![2]);
        observe(4450, &status, &active, false);
        observe(4470, &status, &active, true);
        // Even a disconnect/reconnect between polls starts a new streak.
        active.insert(ip.to_string(), vec![3]);
        observe(4500, &status, &active, false);
        observe(4520, &status, &active, true);
        // Overlapping sessions share the existing cooldown even when the first ends.
        active.insert(ip.to_string(), vec![3, 4]);
        observe(4521, &status, &active, false);
        active.insert(ip.to_string(), vec![4]);
        observe(4541, &status, &active, false);
        observe(4700, &status, &active, true);
        status.peers.get_mut("key").unwrap().peer_relay = "192.0.2.2:42:vni:7".into();
        observe(5300, &status, &active, false);
    }

    #[cfg(all(feature = "tailnet", not(target_os = "android")))]
    #[test]
    fn relay_recovery_only_counts_continuous_active_desktop_sessions() {
        let start = Instant::now();
        let ip = Ipv4Addr::new(100, 64, 1, 2);
        let active = HashMap::from([(ip.to_string(), vec![1])]);
        let mut tracker = RelayRecoveryTracker::default();
        let mut t = start;
        for (os, is_active, relay, registered, delay, fire) in [
            ("Android", true, "tok", true, 0, false),
            ("Android", true, "tok", true, 20, false),
            ("iOS", true, "tok", true, 20, false),
            ("iOS", true, "tok", true, 20, false),
            ("macOS", true, "tok", false, 20, false),
            ("macOS", true, "tok", false, 20, false),
            ("macOS", true, "tok", true, 20, false),
            ("macOS", false, "tok", true, 19, false),
            ("macOS", true, "tok", true, 2, false),
            ("macOS", true, "", true, 19, false),
            ("macOS", true, "tok", true, 2, false),
            ("macOS", true, "tok", true, 20, true),
        ] {
            let status = serde_json::from_value(serde_json::json!({
                "BackendState": "Running", "Peer": {"key": {
                    "TailscaleIPs": [if registered { ip.to_string() } else { "100.64.1.3".into() }],
                    "OS": os, "Active": is_active, "Relay": relay
                }}
            }))
            .unwrap();
            t += Duration::from_secs(delay);
            assert_eq!(
                tracker.update(t, &active, &status),
                if fire { vec![ip] } else { vec![] }
            );
        }
    }

    #[test]
    fn independent_remote_sessions_share_one_node_until_individually_closed() {
        let mut active = HashMap::new();
        register_connection_id(&mut active, "100.82.7.4", 10);
        register_connection_id(&mut active, "100.82.7.4", 11);
        register_connection_id(&mut active, "100.99.80.7", 20);
        register_connection_id(&mut active, "100.82.7.4", 11);
        assert_eq!(active["100.82.7.4"], [10, 11]);
        remove_connection_id(&mut active, 11);
        assert_eq!(active["100.82.7.4"], [10]);
        remove_connection_id(&mut active, 10);
        assert!(!active.contains_key("100.82.7.4"));
        assert_eq!(active["100.99.80.7"], [20]);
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

    #[cfg(all(feature = "tailnet", not(target_os = "android")))]
    #[test]
    fn wake_or_network_change_refreshes_a_listener_even_on_the_same_tailnet_ip() {
        let mut poll = DesktopPoll::default();
        let ip = Ipv4Addr::new(100, 64, 1, 2);
        let probe = |poll: &mut DesktopPoll, endpoints: &[&str]| {
            let status = serde_json::json!({
                "BackendState": "Running",
                "Self": {"ID": "host", "UserID": 1, "TailscaleIPs": [ip], "Addrs": endpoints}
            });
            poll.listener_probe(serde_json::from_value(status).unwrap())
        };
        let original = &["192.0.2.1:42", "192.0.2.2:42"];
        assert_eq!(probe(&mut poll, original), LocalIpProbe::Running(ip));
        assert_eq!(probe(&mut poll, &[original[1], original[0]]), LocalIpProbe::Running(ip));
        poll.resumed = true;
        assert_eq!(probe(&mut poll, original), LocalIpProbe::Rebind(ip));
        assert_eq!(probe(&mut poll, original), LocalIpProbe::Running(ip));
        assert_eq!(probe(&mut poll, &["192.0.2.3:42"]), LocalIpProbe::Rebind(ip));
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
            #[cfg(feature = "tailnet")]
            assert_eq!(path_snapshot(peer)["path"], "unknown");
        }
    }

    #[cfg(all(feature = "tailnet", not(target_os = "android")))]
    #[test]
    fn status_uses_only_running_local_device() {
        let status = br#"{"BackendState":"Running","Self":{"ID":"self","UserID":42,"TailscaleIPs":["fd7a:115c:a1e0::1","100.88.1.2"]},"Peer":{"x":{"TailscaleIPs":["100.77.1.2"]}}}"#;
        assert_eq!(
            status_ipv4(&serde_json::from_slice(status).unwrap()),
            Some(Ipv4Addr::new(100, 88, 1, 2))
        );
        assert_eq!(
            status_ipv4(&serde_json::from_slice(br#"{"BackendState":"Stopped","Self":{"ID":"self","UserID":42,"TailscaleIPs":["100.88.1.2"]}}"#)
                .unwrap()),
            None
        );
    }

    #[cfg(all(feature = "tailnet", not(target_os = "android")))]
    #[test]
    fn status_does_not_fall_back_to_other_addresses() {
        for status in [
            br#"{"BackendState":"Running","Self":{"ID":"self","UserID":42,"TailscaleIPs":["192.168.1.2"]}}"#.as_slice(),
            br#"{"BackendState":"Running","Self":null}"#.as_slice(),
        ] {
            assert_eq!(status_ipv4(&serde_json::from_slice(status).unwrap()), None);
        }
        assert!(serde_json::from_slice::<Status>(b"not JSON").is_err());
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
