use super::localapi::{self, PathSample};
use hbb_common::{
    log,
    tokio::{
        self,
        sync::{Notify, Semaphore},
        time::{sleep, timeout},
    },
};
use std::{
    collections::HashMap,
    net::Ipv4Addr,
    sync::{Arc, Mutex, OnceLock},
    time::{Duration, SystemTime},
};

const TTL: Duration = Duration::from_secs(10);
const WARMUP: Duration = Duration::from_secs(12);
const DERP_RETRY: Duration = Duration::from_secs(180);

// Wall time includes time asleep on macOS. A clock adjustment invalidates old samples.
fn fresh(at: SystemTime, now: SystemTime) -> bool {
    now.duration_since(at).is_ok_and(|age| age < TTL)
}

#[derive(Default)]
struct Cache {
    sample: Option<(SystemTime, PathSample)>,
    completed: Option<SystemTime>,
    warmed: Option<SystemTime>,
    pending: Option<(SystemTime, bool)>,
    sent_tsmp: bool,
}

impl Cache {
    fn sample(&self, now: SystemTime) -> Option<&PathSample> {
        self.sample
            .as_ref()
            .filter(|(at, _)| fresh(*at, now))
            .map(|(_, sample)| sample)
    }

    fn schedule(&mut self, now: SystemTime, warm: bool) -> bool {
        let last = if warm { self.warmed } else { self.completed };
        if last.is_some_and(|at| fresh(at, now))
            || self.sample(now).is_some_and(|s| s.path == "direct")
        {
            return false;
        }
        if let Some((_, warming)) = &mut self.pending {
            *warming |= warm;
            return false;
        }
        self.pending = Some((now, warm));
        self.sent_tsmp = false;
        true
    }

    // A periodic DISCO reply can be the first evidence of a live session
    // falling back to DERP. Promote that same probe instead of waiting for UI input.
    fn observe(&mut self, now: SystemTime, sample: PathSample) -> bool {
        let derp = sample.path == "derp";
        let new_relay = !self.sample.as_ref().is_some_and(|(_, s)| s.path == "derp");
        self.sample = Some((now, sample));
        let Some((_, warming)) = &mut self.pending else {
            return false;
        };
        if !derp {
            return false;
        }
        let retry_due = self
            .warmed
            .and_then(|at| now.duration_since(at).ok())
            .map_or(true, |d| d >= DERP_RETRY);
        *warming |= new_relay || retry_due;
        *warming && !std::mem::replace(&mut self.sent_tsmp, true)
    }

    fn finish(&mut self, now: SystemTime) {
        let Some((started, warming)) = self.pending.take() else {
            return;
        };
        // A suspended worker must not mask a stale path for another TTL on resume.
        if now
            .duration_since(started)
            .map_or(true, |d| d > WARMUP + Duration::from_secs(1))
        {
            self.completed = None;
            self.warmed = None;
            return;
        }
        if warming {
            self.warmed = Some(now);
        }
        self.completed = Some(now);
    }

    fn snapshot(&self, now: SystemTime) -> serde_json::Value {
        let sample = self.sample(now);
        serde_json::json!({
            "path": sample.map_or("unknown", |s| s.path),
            "region": sample.and_then(|s| s.region.as_deref()),
            "path_rtt_ms": sample.and_then(|s| s.rtt_ms),
            "warming": matches!(self.pending, Some((_, true))),
        })
    }
}

struct Peer {
    cache: Mutex<Cache>,
    wake: Notify,
    owner: Semaphore,
}

fn peers() -> &'static Mutex<HashMap<Ipv4Addr, Arc<Peer>>> {
    static PEERS: OnceLock<Mutex<HashMap<Ipv4Addr, Arc<Peer>>>> = OnceLock::new();
    PEERS.get_or_init(Mutex::default)
}

fn lookup(ip: Ipv4Addr) -> Option<Arc<Peer>> {
    let peers = peers().lock().unwrap();
    let peer = peers.get(&ip)?;
    (Arc::strong_count(peer) > 1).then(|| peer.clone())
}

fn acquire(ip: Ipv4Addr) -> Arc<Peer> {
    let mut peers = peers().lock().unwrap();
    let now = SystemTime::now();
    peers.retain(|_, peer| {
        if Arc::strong_count(peer) > 1 {
            return true;
        }
        // Keep the cooldown across fast reconnects, including a cancelled connect.
        let mut cache = peer.cache.lock().unwrap();
        if let Some((started, _)) = cache.pending {
            cache.finish(started);
        }
        cache.completed.is_some_and(|at| fresh(at, now))
    });
    peers
        .entry(ip)
        .or_insert_with(|| {
            Arc::new(Peer {
                cache: Mutex::default(),
                wake: Notify::new(),
                owner: Semaphore::new(1),
            })
        })
        .clone()
}

// Every io_loop has its own runtime. A second session can take over an unfinished
// probe when the first runtime exits. FFI callers only wake a live session.
pub(super) fn attach(ip: Ipv4Addr) -> tokio::task::JoinHandle<()> {
    let peer = acquire(ip);
    peer.schedule(true);
    tokio::spawn(async move {
        let Ok(_owner) = peer.owner.acquire().await else {
            return;
        };
        loop {
            if peer.cache.lock().unwrap().pending.is_none() {
                peer.wake.notified().await;
                continue;
            }
            peer.run_pending(ip, false).await;
        }
    })
}

impl Peer {
    fn schedule(&self, warm: bool) {
        if self.cache.lock().unwrap().schedule(SystemTime::now(), warm) {
            self.wake.notify_one();
        }
    }

    async fn run_pending(&self, ip: Ipv4Addr, inbound: bool) {
        let pending = self.cache.lock().unwrap().pending;
        let Some((start, _)) = pending else {
            return;
        };
        if let Some(remaining) = start.elapsed().ok().and_then(|d| WARMUP.checked_sub(d)) {
            if timeout(remaining, self.probe(ip, inbound, start))
                .await
                .is_err()
            {
                log::trace!("Tailnet path probe timed out");
            }
        }
        self.cache.lock().unwrap().finish(SystemTime::now());
    }

    async fn probe(&self, ip: Ipv4Addr, inbound: bool, start: SystemTime) {
        while start.elapsed().is_ok_and(|d| d < WARMUP) {
            if inbound
                && !super::active_remotes()
                    .lock()
                    .unwrap()
                    .contains_key(&ip.to_string())
            {
                break;
            }
            let sent = SystemTime::now();
            match localapi::ping_peer(ip).await {
                Ok(sample) => {
                    if !fresh(sent, SystemTime::now()) {
                        break;
                    }
                    let path = sample.path;
                    let tsmp = self.cache.lock().unwrap().observe(SystemTime::now(), sample);
                    if path == "direct" {
                        break;
                    }
                    if tsmp {
                        // TSMP exercises the tunnel but cannot identify a path or its RTT.
                        if let Err(err) = localapi::ping_tsmp(ip).await {
                            log::trace!("Tailnet TSMP failed: {err}");
                        }
                    }
                }
                Err(err) => log::trace!("Tailnet DISCO failed: {err}"),
            }
            if !matches!(self.cache.lock().unwrap().pending, Some((_, true))) {
                break;
            }
            sleep(Duration::from_secs(1)).await;
        }
    }
}

// On the controlled machine, recover only the affected active peer. A daemon-wide
// rebind would also interrupt unrelated sessions and applications.
pub(super) async fn recover(ip: Ipv4Addr) {
    let peer = acquire(ip);
    peer.schedule(true);
    if let Ok(_owner) = peer.owner.try_acquire() {
        peer.run_pending(ip, true).await;
    };
}

pub(super) fn request(ip: Ipv4Addr) {
    if let Some(peer) = lookup(ip) {
        peer.schedule(true);
    }
}

pub(super) fn snapshot(ip: Ipv4Addr) -> Option<serde_json::Value> {
    let peer = lookup(ip)?;
    peer.schedule(false);
    let snapshot = peer.cache.lock().unwrap().snapshot(SystemTime::now());
    Some(snapshot)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample(path: &'static str) -> PathSample {
        PathSample {
            path,
            region: None,
            rtt_ms: None,
        }
    }

    #[test]
    fn live_path_transition_warms_once_and_persistent_derp_is_rate_limited() {
        let mut cache = Cache::default();
        let start = SystemTime::now();
        assert!(cache.schedule(start, true));
        assert!(!cache.observe(start, sample("direct")));
        cache.finish(start);
        let relay = start + TTL;
        assert!(cache.schedule(relay, false));
        assert!(cache.observe(relay, sample("derp")));
        assert_eq!(cache.snapshot(relay)["warming"], true);
        assert!(!cache.observe(relay, sample("derp")));
        let done = relay + WARMUP;
        cache.finish(done);
        assert!(cache.schedule(done + TTL, false));
        assert!(!cache.observe(done + TTL, sample("derp")));
        assert_eq!(cache.snapshot(done + TTL)["warming"], false);
        cache.finish(done + TTL);
        assert!(cache.schedule(done + DERP_RETRY, false));
        assert!(cache.observe(done + DERP_RETRY, sample("derp")));
    }

    #[test]
    fn explicit_retry_upgrades_pending_probe_and_suspend_drops_cooldown() {
        let mut cache = Cache::default();
        let now = SystemTime::now();
        assert!(cache.schedule(now, false));
        assert!(!cache.schedule(now, true));
        assert_eq!(cache.snapshot(now)["warming"], true);
        assert!(!cache.observe(now, sample("peer_relay")));
        let wake = now + Duration::from_secs(60);
        cache.finish(wake);
        assert!(cache.schedule(wake, false));
        assert_eq!(cache.snapshot(wake)["path"], "unknown");
    }

    #[test]
    fn concurrent_warmups_coalesce_and_expired_rtt_is_unknown() {
        let mut cache = Cache::default();
        let now = SystemTime::now();
        assert!(cache.schedule(now, true));
        assert!(!cache.schedule(now, true));
        assert!(!cache.schedule(now, false));
        assert_eq!(cache.snapshot(now)["warming"], true);
        cache.sample = Some((
            now,
            PathSample {
                path: "derp",
                region: Some("tok".into()),
                rtt_ms: Some(150.),
            },
        ));
        cache.finish(now);
        assert_eq!(cache.snapshot(now)["path"], "derp");
        assert!(!cache.schedule(now + Duration::from_secs(9), true));
        assert_eq!(
            cache.snapshot(now + TTL),
            serde_json::json!({
                "path": "unknown", "region": null, "path_rtt_ms": null, "warming": false
            })
        );
        assert!(cache.schedule(now + TTL, true));
    }
}
