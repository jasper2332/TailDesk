use base::message_proto::{message, Message};
use hbb_common::{
    bytes::{Bytes, BytesMut},
    futures::{Sink, SinkExt, Stream as ReadStream},
    protobuf::Message as _,
    tokio::time::{timeout_at, Instant},
    ResultType, Stream,
};
use std::{
    io,
    pin::Pin,
    sync::{Arc, Mutex},
    task::Poll,
    time::Duration,
};

/// Cursor coordinates are replaceable. Cursor shapes and display changes are ordered.
#[derive(Clone, Default)]
pub(crate) struct CursorSlot(Arc<Mutex<Option<Arc<Message>>>>);

impl CursorSlot {
    pub fn publish(&self, position: &Arc<Message>) -> bool {
        self.0.lock().unwrap().replace(position.clone()).is_none()
    }

    pub fn take(&self) -> Option<Arc<Message>> {
        self.0.lock().unwrap().take()
    }
}

type Frame = (usize, Instant);

struct PendingWrite {
    deadline: Instant,
    frame: Option<Frame>,
}

/// Exactly one outstanding write per peer. A locally acknowledged video
/// frame is released only when its bytes have been flushed to the socket.
pub(crate) struct SessionWire {
    timeout: Duration,
    pending: Option<PendingWrite>,
}

impl SessionWire {
    pub fn new(timeout: Duration) -> Self {
        Self { timeout, pending: None }
    }

    pub fn busy(&self) -> bool {
        self.pending.is_some()
    }

    pub async fn next(&self, stream: &mut Stream) -> Event {
        next(stream, self.pending.as_ref().map(|p| p.deadline)).await
    }

    pub fn flushed(&mut self) -> Option<Frame> {
        self.pending.take().and_then(|p| p.frame)
    }

    pub async fn send_video(
        &mut self,
        stream: &mut Stream,
        mut msg: Arc<Message>,
        queued: Instant,
        peer_ack: bool,
    ) -> ResultType<Option<Frame>> {
        let mut frame = None;
        if let Some(message::Union::VideoFrame(vf)) = &mut Arc::make_mut(&mut msg).union {
            if let Some(timing) = vf.taildesk_timing.as_mut() {
                timing.queue_us = queued.elapsed().as_micros() as u64;
            }
            if !peer_ack {
                frame = Some((vf.display as usize, queued));
            }
        }
        self.send(stream, &msg, frame).await
    }

    pub async fn send_control(&mut self, stream: &mut Stream, msg: &Message) -> ResultType<()> {
        self.send(stream, msg, None).await.map(|_| ())
    }

    async fn send(&mut self, stream: &mut Stream, msg: &Message, frame: Option<Frame>) -> ResultType<Option<Frame>> {
        if enqueue(stream, msg).await? {
            self.pending = Some(PendingWrite { deadline: Instant::now() + self.timeout, frame });
            Ok(None)
        } else {
            Ok(frame)
        }
    }
}

pub(crate) enum Event {
    Received(Option<io::Result<BytesMut>>),
    Flushed,
}

// The framed sink owns the entire pending message, including any partial write.
// Dropping this future in select! never restarts a frame or loses read progress.
async fn next(stream: &mut Stream, deadline: Option<Instant>) -> Event {
    if let (Some(deadline), Stream::Tcp(tcp)) = (deadline, &mut *stream) {
        return progress(&mut tcp.0, deadline).await;
    }
    Event::Received(stream.next().await)
}

async fn progress<T>(framed: &mut T, deadline: Instant) -> Event
where
    T: Sink<Bytes, Error = io::Error> + ReadStream<Item = io::Result<BytesMut>> + Unpin,
{
    let drive = std::future::poll_fn(|cx| {
        // A continuously readable peer must not extend a stalled write forever.
        if Instant::now() >= deadline {
            return Poll::Ready(Event::Received(Some(Err(io::ErrorKind::TimedOut.into()))));
        }
        let mut io = Pin::new(&mut *framed);
        match io.as_mut().poll_flush(cx) {
            Poll::Ready(Ok(())) => Poll::Ready(Event::Flushed),
            Poll::Ready(Err(e)) => Poll::Ready(Event::Received(Some(Err(e)))),
            Poll::Pending => io.poll_next(cx).map(Event::Received),
        }
    });
    timeout_at(deadline, drive).await.unwrap_or_else(|_| {
        Event::Received(Some(Err(io::ErrorKind::TimedOut.into())))
    })
}

// Only the direct Tailnet TCP path can use the unencrypted inner codec.
// All keyed streams must retain Stream::send's encryption and nonce handling.
async fn enqueue(stream: &mut Stream, message: &Message) -> ResultType<bool> {
    if let Stream::Tcp(tcp) = stream {
        if !tcp.is_secured() {
            tcp.0.feed(Bytes::from(message.write_to_bytes()?)).await?;
            return Ok(true);
        }
    }
    stream.send(message).await?;
    Ok(false)
}

#[cfg(test)]
mod tests {
    use super::*;
    use hbb_common::{
        bytes_codec::BytesCodec, futures::StreamExt, tokio, tokio_util::codec::Framed,
    };
    #[tokio::test]
    async fn taildesk_wire_flush_reports_only_frames_without_peer_ack() {
        use base::message_proto::{TaildeskTiming, VideoFrame};
        use tokio::net::{TcpListener, TcpStream};
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let tcp = TcpStream::connect(listener.local_addr().unwrap()).await.unwrap();
        let (other, _) = listener.accept().await.unwrap();
        let addr = tcp.local_addr().unwrap();
        let mut stream = Stream::from(tcp, addr);
        let mut receiver = Framed::new(other, BytesCodec::new());
        let mut wire = SessionWire::new(Duration::from_secs(2));
        let queued = Instant::now() - Duration::from_millis(1);
        let mut message = Message::new();
        message.set_video_frame(VideoFrame {
            display: 2,
            taildesk_timing: Some(TaildeskTiming::new()).into(),
            ..Default::default()
        });
        let original = Arc::new(message);
        for peer_ack in [false, true] {
            assert!(wire.send_video(&mut stream, original.clone(), queued, peer_ack).await.unwrap().is_none());
            assert!(wire.busy());
            assert!(matches!(wire.next(&mut stream).await, Event::Flushed));
            assert_eq!(wire.flushed(), (!peer_ack).then_some((2, queued)));
            assert!(!wire.busy());
            let packet = receiver.next().await.unwrap().unwrap();
            let decoded = Message::parse_from_bytes(&packet).unwrap();
            assert!(decoded.video_frame().taildesk_timing.queue_us >= 1000);
            assert_eq!(original.video_frame().taildesk_timing.queue_us, 0);
        }
        wire.send_control(&mut stream, &original).await.unwrap();
        assert!(matches!(wire.next(&mut stream).await, Event::Flushed));
        assert!(wire.flushed().is_none());
    }


    #[test]
    fn taildesk_cursor_stores_one_notification_and_the_latest_position() {
        let slot = CursorSlot::default();
        let producer = slot.clone();
        let position = |x| {
            let mut msg = Message::new();
            msg.set_cursor_position(base::message_proto::CursorPosition {
                x,
                ..Default::default()
            });
            Arc::new(msg)
        };
        assert!(producer.publish(&position(1)));
        for x in 2..=100 {
            assert!(!producer.publish(&position(x)));
        }
        assert_eq!(slot.take().unwrap().cursor_position().x, 100);
        assert!(slot.take().is_none());
        assert!(producer.publish(&position(101)));
    }

    #[tokio::test]
    async fn taildesk_reads_input_while_video_is_blocked() {
        let (server, client) = tokio::io::duplex(64);
        let mut server = Framed::new(server, BytesCodec::new());
        let mut client = Framed::new(client, BytesCodec::new());
        let frame = Bytes::from(vec![42; 4096]);
        server.feed(frame.clone()).await.unwrap();
        let deadline = Instant::now() + Duration::from_secs(2);
        for command in [b"down".as_slice(), b"up".as_slice()] {
            client.send(Bytes::from_static(command)).await.unwrap();
            match progress(&mut server, deadline).await {
                Event::Received(Some(Ok(data))) => assert_eq!(&data[..], command),
                _ => panic!("input blocked by pending video"),
            }
        }
        let (sent, received) = timeout_at(deadline, async {
            tokio::join!(progress(&mut server, deadline), client.next())
        })
        .await
        .unwrap();
        assert!(matches!(sent, Event::Flushed));
        assert_eq!(received.unwrap().unwrap(), frame);
    }

    #[tokio::test]
    async fn taildesk_stalled_peer_respects_write_deadline() {
        let (server, client) = tokio::io::duplex(64);
        let mut client = Framed::new(client, BytesCodec::new());
        client.send(Bytes::from_static(b"still readable")).await.unwrap();
        let mut server = Framed::new(server, BytesCodec::new());
        server.feed(Bytes::from(vec![42; 4096])).await.unwrap();
        match progress(&mut server, Instant::now()).await {
            Event::Received(Some(Err(e))) => assert_eq!(e.kind(), io::ErrorKind::TimedOut),
            _ => panic!("stalled write did not time out"),
        }
    }
}
