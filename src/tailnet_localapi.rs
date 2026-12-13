use std::{
    collections::HashMap,
    io::{self, ErrorKind},
    net::{Ipv4Addr, SocketAddr},
    path::PathBuf,
    time::Duration,
};

use hbb_common::tokio::{
    self,
    io::{
        AsyncBufRead, AsyncBufReadExt, AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt,
        BufReader,
    },
    process::Command,
    time::timeout,
};
use serde::{de::DeserializeOwned, Deserialize, Deserializer};

const TIMEOUT: Duration = Duration::from_secs(3);
const MAX_BODY: usize = 16 * 1024 * 1024;

fn null_as_default<'de, T: Deserialize<'de> + Default, D: Deserializer<'de>>(
    d: D,
) -> Result<T, D::Error> {
    Ok(Option::<T>::deserialize(d)?.unwrap_or_default())
}

#[derive(serde_derive::Deserialize)]
pub(crate) struct Status {
    #[serde(rename = "BackendState")]
    pub backend_state: String,
    #[serde(rename = "Self")]
    pub self_node: Option<SelfNode>,
    #[serde(rename = "Peer", default, deserialize_with = "null_as_default")]
    pub peers: HashMap<String, Peer>,
}

#[derive(serde_derive::Deserialize)]
pub(crate) struct SelfNode {
    #[serde(rename = "ID")]
    pub id: String,
    #[serde(rename = "UserID")]
    pub user_id: u64,
    #[serde(rename = "Tags")]
    pub tags: Option<Vec<String>>,
    #[serde(rename = "TailscaleIPs", default, deserialize_with = "null_as_default")]
    pub ips: Vec<String>,
    #[serde(rename = "Addrs", default, deserialize_with = "null_as_default")]
    pub addrs: Vec<String>,
}

#[derive(Default, serde_derive::Deserialize)]
#[serde(default, rename_all = "PascalCase")]
pub(crate) struct Peer {
    #[serde(rename = "TailscaleIPs", deserialize_with = "null_as_default")]
    pub ips: Vec<String>,
    #[serde(rename = "OS")]
    pub os: String,
    pub online: bool,
    pub active: bool,
    pub cur_addr: String,
    pub relay: String,
    pub peer_relay: String,
    pub host_name: String,
}

#[derive(serde_derive::Deserialize)]
#[serde(rename_all = "PascalCase")]
pub(crate) struct Whois {
    pub node: Node,
    pub user_profile: UserProfile,
}

#[derive(serde_derive::Deserialize)]
#[serde(rename_all = "PascalCase")]
pub(crate) struct Node {
    #[serde(rename = "ID")]
    pub id: u64,
    #[serde(rename = "StableID")]
    pub stable_id: String,
    pub user: u64,
    #[serde(default)]
    pub sharer: u64,
    pub hostinfo: Option<Hostinfo>,
    pub tags: Option<Vec<String>>,
    pub name: String,
}

#[derive(serde_derive::Deserialize)]
#[serde(rename_all = "PascalCase")]
pub(crate) struct Hostinfo {
    #[serde(default)]
    pub sharee_node: bool,
}

#[derive(serde_derive::Deserialize)]
#[serde(rename_all = "PascalCase")]
pub(crate) struct UserProfile {
    pub login_name: String,
}

fn invalid(detail: &'static str) -> io::Error {
    io::Error::new(ErrorKind::InvalidData, detail)
}

async fn line(reader: &mut (impl AsyncBufRead + Unpin)) -> io::Result<String> {
    let mut line = String::new();
    reader.take(8192).read_line(&mut line).await?;
    if !line.ends_with("\r\n") {
        return Err(invalid("Incomplete HTTP line"));
    }
    line.truncate(line.len() - 2);
    Ok(line)
}

async fn response(stream: impl AsyncRead + Unpin) -> io::Result<Vec<u8>> {
    let mut reader = BufReader::new(stream);
    let status = line(&mut reader).await?;
    let mut fields = status.split_ascii_whitespace();
    let version = fields.next();
    let code = fields.next().and_then(|s| s.parse::<u16>().ok());
    if !matches!(version, Some("HTTP/1.1" | "HTTP/1.0")) || !matches!(code, Some(200..=299)) {
        return Err(invalid("Unsuccessful LocalAPI response"));
    }
    let mut length = None;
    let mut chunked = false;
    loop {
        let header = line(&mut reader).await?;
        if header.is_empty() {
            break;
        }
        let (name, value) = header
            .split_once(':')
            .ok_or_else(|| invalid("Invalid header"))?;
        if name.eq_ignore_ascii_case("content-length") {
            length = Some(
                value
                    .trim()
                    .parse()
                    .map_err(|_| invalid("Invalid content length"))?,
            );
        } else if name.eq_ignore_ascii_case("transfer-encoding") {
            if !value.trim().eq_ignore_ascii_case("chunked") {
                return Err(invalid("Unsupported transfer encoding"));
            }
            chunked = true;
        }
    }
    let mut body = Vec::new();
    if chunked {
        loop {
            let size = line(&mut reader).await?;
            let size = size
                .split_once(';')
                .map_or(size.as_str(), |(hex, _)| hex)
                .trim();
            let size =
                usize::from_str_radix(size, 16).map_err(|_| invalid("Invalid chunk size"))?;
            if size == 0 {
                while !line(&mut reader).await?.is_empty() {}
                break;
            }
            if size > MAX_BODY - body.len() {
                return Err(invalid("LocalAPI response too large"));
            }
            let start = body.len();
            body.resize(start + size, 0);
            reader.read_exact(&mut body[start..]).await?;
            if !line(&mut reader).await?.is_empty() {
                return Err(invalid("Invalid chunk terminator"));
            }
        }
    } else if let Some(length) = length {
        if length > MAX_BODY {
            return Err(invalid("LocalAPI response too large"));
        }
        body.resize(length, 0);
        reader.read_exact(&mut body).await?;
    } else if code != Some(204) {
        reader
            .take(MAX_BODY as u64 + 1)
            .read_to_end(&mut body)
            .await?;
        if body.len() > MAX_BODY {
            return Err(invalid("LocalAPI response too large"));
        }
    }
    Ok(body)
}

async fn exchange(
    mut stream: impl AsyncRead + AsyncWrite + Unpin,
    method: &str,
    path: &str,
    auth: &str,
) -> io::Result<Vec<u8>> {
    let request = format!("{method} /localapi/v0/{path} HTTP/1.1\r\nHost: local-tailscaled.sock\r\n{auth}Content-Length: 0\r\nConnection: close\r\n\r\n");
    stream.write_all(request.as_bytes()).await?;
    response(stream).await
}

#[cfg(target_os = "macos")]
async fn mac_tcp(method: &str, path: &str) -> io::Result<Vec<u8>> {
    use hbb_common::base64::{engine::general_purpose::STANDARD, Engine};
    let target = tokio::fs::read_link("/Library/Tailscale/ipnport").await?;
    let port = target
        .to_str()
        .and_then(|s| s.parse::<u16>().ok())
        .ok_or_else(|| invalid("Invalid ipnport"))?;
    let pass =
        tokio::fs::read_to_string(format!("/Library/Tailscale/sameuserproof-{port}")).await?;
    let token = STANDARD.encode(format!(":{}", pass.trim()));
    let stream = tokio::net::TcpStream::connect((Ipv4Addr::LOCALHOST, port)).await?;
    exchange(
        stream,
        method,
        path,
        &format!("Authorization: Basic {token}\r\n"),
    )
    .await
}

async fn request<T>(
    method: &str,
    path: &str,
    decode: impl Fn(&[u8]) -> io::Result<T>,
) -> io::Result<T> {
    #[cfg(target_os = "macos")]
    if let Ok(Ok(body)) = timeout(TIMEOUT, mac_tcp(method, path)).await {
        if let Ok(value) = decode(&body) {
            return Ok(value);
        }
    }
    let body = timeout(TIMEOUT, async {
        #[cfg(unix)]
        let stream = tokio::net::UnixStream::connect("/var/run/tailscaled.sock").await?;
        #[cfg(windows)]
        let stream = tokio::net::windows::named_pipe::ClientOptions::new()
            .open(r"\\.\pipe\ProtectedPrefix\Administrators\Tailscale\tailscaled")?;
        exchange(stream, method, path, "").await
    })
    .await??;
    decode(&body)
}

fn json<T: DeserializeOwned>(data: &[u8]) -> io::Result<T> {
    Ok(serde_json::from_slice(data)?)
}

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

async fn cli<T>(args: &[&str], decode: impl Fn(&[u8]) -> io::Result<T>) -> io::Result<T> {
    let mut last = io::Error::new(ErrorKind::NotFound, "Tailscale CLI missing");
    for exe in cli_candidates() {
        let mut cmd = Command::new(exe);
        cmd.args(args).kill_on_drop(true);
        #[cfg(target_os = "macos")]
        cmd.env("TAILSCALE_BE_CLI", "1");
        #[cfg(windows)]
        cmd.creation_flags(0x08000000); // CREATE_NO_WINDOW
        let result = match timeout(TIMEOUT, cmd.output()).await {
            Ok(Ok(out)) if out.status.success() => decode(&out.stdout),
            Ok(Ok(_)) => Err(io::Error::new(
                ErrorKind::Other,
                "Tailscale CLI command failed",
            )),
            Ok(Err(e)) if e.kind() == ErrorKind::NotFound => continue,
            Ok(Err(e)) => Err(e),
            Err(e) => Err(e.into()),
        };
        match result {
            Ok(value) => return Ok(value),
            // PATH and the app bundle can refer to the same executable.
            Err(e) if args.first() == Some(&"ping") => return Err(e),
            Err(e) => last = e,
        }
    }
    Err(last)
}

async fn query<T: DeserializeOwned>(path: &str, args: &[&str]) -> io::Result<T> {
    match request("GET", path, json).await {
        Ok(value) => Ok(value),
        Err(_) => cli(args, json).await,
    }
}

pub(crate) async fn fetch_status() -> io::Result<Status> {
    query("status", &["status", "--json"]).await
}

pub(crate) async fn whois(peer_addr: SocketAddr) -> io::Result<Whois> {
    let addr = peer_addr.to_string();
    let path = format!("whois?addr={}", addr.replace('%', "%25"));
    query(&path, &["whois", "--json", &addr]).await
}

#[derive(Debug, PartialEq)]
pub(super) struct PathSample {
    pub path: &'static str,
    pub region: Option<String>,
    pub rtt_ms: Option<f64>,
}

#[derive(Default, serde_derive::Deserialize)]
#[serde(default, rename_all = "PascalCase")]
struct Pong {
    err: String,
    #[serde(rename = "IsLocalIP")]
    is_local_ip: bool,
    latency_seconds: Option<f64>,
    endpoint: String,
    peer_relay: String,
    #[serde(rename = "DERPRegionID")]
    derp_id: u32,
    #[serde(rename = "DERPRegionCode")]
    region: String,
}

fn decode_pong(data: &[u8]) -> io::Result<Pong> {
    let pong: Pong = json(data)?;
    if pong.is_local_ip || !pong.err.is_empty() {
        return Err(invalid("No remote pong"));
    }
    Ok(pong)
}

fn disco_sample(data: &[u8]) -> io::Result<PathSample> {
    let pong = decode_pong(data)?;
    let path = if !pong.peer_relay.is_empty() {
        "peer_relay"
    } else if pong.derp_id != 0 {
        "derp"
    } else if pong.endpoint.parse::<SocketAddr>().is_ok() {
        "direct"
    } else {
        return Err(invalid("No DISCO path"));
    };
    Ok(PathSample {
        path,
        region: (path == "derp" && !pong.region.is_empty()).then_some(pong.region),
        rtt_ms: pong
            .latency_seconds
            .map(|s| s * 1000.)
            .filter(|ms| ms.is_finite() && *ms >= 0.),
    })
}

fn cli_sample(data: &[u8]) -> io::Result<PathSample> {
    let output = String::from_utf8_lossy(data);
    let (via, latency) = output
        .lines()
        .filter(|line| line.starts_with("pong from "))
        .find_map(|line| line.rsplit_once(" via ")?.1.split_once(" in "))
        .ok_or_else(|| invalid("No CLI pong"))?;
    let derp = via.strip_prefix("DERP(").and_then(|s| s.strip_suffix(')'));
    let (path, region) = if let Some(code) = derp {
        ("derp", (!code.is_empty()).then(|| code.to_owned()))
    } else if via.starts_with("peer-relay(") && via.ends_with(')') {
        ("peer_relay", None)
    } else if via.parse::<SocketAddr>().is_ok() {
        ("direct", None)
    } else {
        return Err(invalid("Unknown CLI path"));
    };
    let rtt_ms = if let Some(ms) = latency.strip_suffix("ms") {
        ms.parse::<f64>().ok()
    } else {
        latency
            .strip_suffix('s')
            .and_then(|s| s.parse::<f64>().ok())
            .map(|s| s * 1000.)
    };
    Ok(PathSample {
        path,
        region,
        rtt_ms: rtt_ms.filter(|ms| ms.is_finite() && *ms >= 0.),
    })
}

pub(super) async fn ping_peer(ip: Ipv4Addr) -> io::Result<PathSample> {
    let path = format!("ping?ip={ip}&type=disco");
    if let Ok(Ok(sample)) = timeout(TIMEOUT, request("POST", &path, disco_sample)).await {
        return Ok(sample);
    }
    // The default CLI exit status is failure on a successful DERP-only reply.
    cli(
        &["ping", "--until-direct=false", "-c", "1", "--timeout=2s", &ip.to_string()],
        cli_sample,
    )
    .await
}

pub(super) async fn ping_tsmp(ip: Ipv4Addr) -> io::Result<()> {
    let path = format!("ping?ip={ip}&type=TSMP");
    if timeout(TIMEOUT, request("POST", &path, decode_pong)).await?.is_ok() {
        return Ok(());
    }
    cli(
        &["ping", "--tsmp", "-c", "1", "--timeout=2s", &ip.to_string()],
        |_| Ok(()),
    )
    .await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn disco_requires_real_path_evidence_and_keeps_relay_rtt() {
        let relayed = disco_sample(
            br#"{"DERPRegionID":2,"DERPRegionCode":"tok","LatencySeconds":0.150}"#,
        )
        .unwrap();
        assert_eq!(relayed.path, "derp");
        assert_eq!(relayed.region.as_deref(), Some("tok"));
        assert_eq!(relayed.rtt_ms, Some(150.));
        assert_eq!(
            relayed,
            cli_sample(b"pong from peer (100.64.0.9) via DERP(tok) in 150ms\n").unwrap()
        );
        let peer = disco_sample(br#"{"PeerRelay":"192.0.2.2:42:vni:8"}"#).unwrap();
        assert_eq!(peer.path, "peer_relay");
        assert_eq!(peer.rtt_ms, None);
        assert_eq!(
            cli_sample(b"pong from peer (100.64.0.9) via peer-relay(192.0.2.2:42:vni:8) in 7ms")
                .unwrap()
                .path,
            "peer_relay"
        );
        assert_eq!(
            cli_sample(b"pong from peer (100.64.0.9) via [2001:db8::1]:42 in 1.2s").unwrap(),
            disco_sample(br#"{"Endpoint":"192.0.2.1:42","LatencySeconds":1.2}"#).unwrap()
        );
        assert!(disco_sample(br#"{"LatencySeconds":0.001,"Relay":"tok"}"#).is_err());
        assert!(cli_sample(b"pong from peer (100.64.0.9) via TSMP in 5ms").is_err());
    }

    #[tokio::test]
    async fn reads_framed_responses_without_waiting_for_eof() {
        for payload in [
            &b"HTTP/1.1 200 OK\r\ncOnTeNt-LeNgTh: 5\r\n\r\nhello"[..],
            &b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nhe\r\n3;ext=yes\r\nllo\r\n0\r\nX-Trailer: end\r\n\r\n"[..],
        ] {
            let (reader, mut writer) = tokio::io::duplex(8);
            let send = async { writer.write_all(payload).await.unwrap() };
            let read = timeout(Duration::from_secs(1), response(reader));
            let (body, _) = tokio::join!(read, send);
            assert_eq!(body.unwrap().unwrap(), b"hello");
        }
    }

    #[tokio::test]
    async fn rejects_unsuccessful_and_incomplete_responses() {
        for reply in [
            &b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n"[..],
            &b"HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\nab"[..],
            &b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1\r\na\r\n"[..],
        ] {
            assert!(response(reply).await.is_err());
        }
    }

    #[test]
    fn status_and_whois_keep_distinct_user_and_node_ids() {
        let status: Status = json(br#"{"BackendState":"Running","Self":{"ID":"n-self","UserID":9007199254740993,"TailscaleIPs":["100.64.0.1"]},"Peer":{"nodekey:x":{"TailscaleIPs":["100.64.0.2"],"OS":"windows","Active":true,"Online":true,"CurAddr":"","Relay":"tok","HostName":"work"}}}"#).unwrap();
        assert_eq!(status.backend_state, "Running");
        let local = status.self_node.unwrap();
        assert_eq!(local.id, "n-self");
        assert_eq!(local.ips, ["100.64.0.1"]);
        let peer = &status.peers["nodekey:x"];
        assert_eq!(peer.ips, ["100.64.0.2"]);
        assert_eq!(peer.os, "windows");
        assert!(peer.active && peer.online);
        assert_eq!(
            (&*peer.cur_addr, &*peer.relay, &*peer.host_name),
            ("", "tok", "work")
        );
        let data = serde_json::json!({
            "Node": {"ID": 66, "StableID": "n-peer", "User": 9007199254740993u64, "Name": "work.example."},
            "UserProfile": {"LoginName": "test@example.org"}
        });
        let mut tagged = data.clone();
        tagged["Node"]["Tags"] = serde_json::json!(["tag:desktop"]);
        for (data, tags) in [(data, None), (tagged, Some(vec!["tag:desktop".to_owned()]))] {
            let who: Whois = serde_json::from_value(data).unwrap();
            assert_eq!(who.node.id, 66);
            assert_eq!(who.node.stable_id, "n-peer");
            assert_eq!(who.node.user, local.user_id);
            assert_eq!(who.node.tags, tags);
            assert_eq!(who.node.name, "work.example.");
            assert_eq!(who.user_profile.login_name, "test@example.org");
        }
        let stopped: Status = json(br#"{"BackendState":"Stopped","Self":{"ID":"","UserID":0,"TailscaleIPs":null},"Peer":null}"#).unwrap();
        assert!(stopped.peers.is_empty() && stopped.self_node.unwrap().ips.is_empty());
    }
}
